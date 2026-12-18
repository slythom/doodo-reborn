package hub

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"

	"doodo/internal/protocol"
	"doodo/internal/store"
)

func openStore(t *testing.T) *store.Store {
	t.Helper()
	s, err := store.Open(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func decode[T any](t *testing.T, env protocol.Envelope) T {
	t.Helper()
	var v T
	raw, _ := json.Marshal(env.Data)
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatalf("decode %v: %v", env.Data, err)
	}
	return v
}

func recvErr(t *testing.T, c *testClient) protocol.Error {
	t.Helper()
	return decode[protocol.Error](t, c.recv(t, "error", 3*time.Second))
}

func TestRegisterLoginLogout(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	c := dial(t, wsURL)
	defer c.ws.Close(websocket.StatusNormalClosure, "")
	token := hello(t, c, "invite")

	// Inscription : la conversion invité → compte passe par register.
	c.send(t, map[string]any{"type": "register", "name": "alice", "email": "a@x.fr", "pass": "motdepasse42"})
	acc := decode[protocol.AccountInfo](t, c.recv(t, "account", 5*time.Second))
	if acc.Pseudo != "alice" || acc.Email != "a@x.fr" {
		t.Fatalf("account: %+v", acc)
	}

	// Un nouvel invité ne peut pas prendre un pseudo réservé (§2.1).
	c2 := dial(t, wsURL)
	defer c2.ws.Close(websocket.StatusNormalClosure, "")
	c2.send(t, map[string]any{"type": "hello", "name": "Alice"})
	e := recvErr(t, c2)
	if e.Code != "name_taken" {
		t.Fatalf("attendu name_taken, got %+v", e)
	}

	// Logout : la session redevient invitée.
	c.send(t, map[string]any{"type": "logout"})
	c.recv(t, "account", 3*time.Second)

	// Reconnexion avec le même jeton → invité (détaché).
	c.send(t, map[string]any{"type": "hello", "token": token, "name": "invite"})
	env := c.recv(t, "welcome", 3*time.Second)
	w := decode[protocol.Welcome](t, env)
	if w.Account != nil {
		t.Fatalf("après logout, account devrait être nil: %+v", w.Account)
	}

	// Login : le jeton se rattache au compte — welcome suivant porte l'account.
	c.send(t, map[string]any{"type": "login", "email": "a@x.fr", "pass": "motdepasse42"})
	acc = decode[protocol.AccountInfo](t, c.recv(t, "account", 5*time.Second))
	if acc.Pseudo != "alice" {
		t.Fatalf("login: %+v", acc)
	}
	c.send(t, map[string]any{"type": "hello", "token": token, "name": "invite"})
	w = decode[protocol.Welcome](t, c.recv(t, "welcome", 3*time.Second))
	if w.Account == nil || w.Account.Pseudo != "alice" {
		t.Fatalf("après login, account attendu: %+v", w.Account)
	}

	// Mauvais mot de passe → bad_credentials.
	c.send(t, map[string]any{"type": "logout"})
	c.recv(t, "account", 3*time.Second)
	c.send(t, map[string]any{"type": "login", "email": "a@x.fr", "pass": "fauxfauxfaux"})
	e = recvErr(t, c)
	if e.Code != "bad_credentials" {
		t.Fatalf("attendu bad_credentials, got %+v", e)
	}

	// Login par pseudo (name, #63) : même résultat que par email.
	c.send(t, map[string]any{"type": "login", "name": "Alice", "pass": "motdepasse42"})
	acc = decode[protocol.AccountInfo](t, c.recv(t, "account", 5*time.Second))
	if acc.Pseudo != "alice" {
		t.Fatalf("login par pseudo: %+v", acc)
	}
}

// Audit bas : logout révoque le bearer au lieu de le laisser réutilisable.
// Le jeton neuf est renvoyé dans account.token et la room suit la rotation
// (l'hôte garde ses pouvoirs sans réintégration).
func TestLogoutRotatesTokenAndKeepsRoomSeat(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	c := dial(t, wsURL)
	defer c.ws.Close(websocket.StatusNormalClosure, "")
	oldToken := hello(t, c, "invite")
	c.send(t, map[string]any{"type": "register", "name": "rotate", "email": "r@x.fr", "pass": "motdepasse42"})
	c.recv(t, "account", 5*time.Second)
	c.send(t, map[string]any{"type": "create"})
	v := decode[protocol.View](t, c.recv(t, "room_state", 3*time.Second))

	c.send(t, map[string]any{"type": "logout"})
	acc := decode[protocol.AccountInfo](t, c.recv(t, "account", 3*time.Second))
	if acc.Token == "" || acc.Token == oldToken {
		t.Fatalf("logout devrait rotater le jeton: old=%q account=%+v", oldToken, acc)
	}
	if st.TokenExists(oldToken) {
		t.Fatal("l'ancien jeton devrait être révoqué en base")
	}
	if !st.TokenExists(acc.Token) {
		t.Fatal("le jeton roté devrait être persisté")
	}

	// La session reste dans sa salle et conserve son rôle d'hôte : sans
	// RotateMemberID, set_scene serait refusé (room.Host = ancien jeton).
	c.send(t, map[string]any{"type": "set_scene", "scene": "foret"})
	v = decode[protocol.View](t, c.recv(t, "room_state", 3*time.Second))
	if v.Options.Scene != "foret" {
		t.Fatalf("l'hôte devrait pouvoir agir après rotation, scene=%q", v.Options.Scene)
	}

	// Une NOUVELLE connexion avec l'ancien bearer ne le reprend pas : le
	// serveur émet un jeton neuf, sans compte ni reprise de salle.
	c2 := dial(t, wsURL)
	defer c2.ws.Close(websocket.StatusNormalClosure, "")
	c2.send(t, map[string]any{"type": "hello", "token": oldToken, "name": "copie"})
	w := decode[protocol.Welcome](t, c2.recv(t, "welcome", 3*time.Second))
	if w.Token == oldToken {
		t.Fatal("l'ancien bearer ne devrait plus être adopté")
	}
	if w.Account != nil {
		t.Fatalf("l'ancien bearer ne devrait plus être lié au compte: %+v", w.Account)
	}
}

func TestRegisterValidation(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	c := dial(t, "ws"+srv.URL[4:]+"/ws")
	defer c.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, c, "x")

	cases := []struct {
		msg  map[string]any
		want string
	}{
		{map[string]any{"type": "register", "name": "a", "email": "a@x.fr", "pass": "motdepasse42"}, "bad_pseudo"},
		{map[string]any{"type": "register", "name": "bob", "email": "pasunmail", "pass": "motdepasse42"}, "bad_email"},
		{map[string]any{"type": "register", "name": "bob", "email": "b@x.fr", "pass": "court"}, "bad_pass"},
	}
	for i, tc := range cases {
		c.send(t, tc.msg)
		if e := recvErr(t, c); e.Code != tc.want {
			t.Fatalf("cas %d: attendu %s, got %+v", i, tc.want, e)
		}
	}
}

// TestGamePersisted : une vraie partie à 1 dé se termine vite — elle doit
// produire une ligne games + une participation par humain.
func TestGamePersisted(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	c := dial(t, wsURL)
	defer c.ws.Close(websocket.StatusNormalClosure, "")
	token := hello(t, c, "alice")

	// Partie courte : minimum 3 dés/joueur (Validate exige [3,5]) —
	// dudo à chaque tour fait tomber un dé par manche, fin en ~6 manches.
	c.send(t, map[string]any{"type": "create", "options": map[string]any{
		"game": map[string]any{"dice_per_player": 3, "paco_joker": true,
			"calza_enabled": true, "palifico_enabled": true},
		"timer_seconds": 0, "max_players": 6,
		"bot_replacement": true, "spectators": true, "public": false,
	}})
	c.recv(t, "room_state", 3*time.Second)
	c.send(t, map[string]any{"type": "add_bot"})
	c.recv(t, "room_state", 3*time.Second)
	c.send(t, map[string]any{"type": "launch"})

	over := false
	deadline := time.Now().Add(30 * time.Second)
	for !over && time.Now().Before(deadline) {
		select {
		case env := <-c.in:
			switch env.Type {
			case "events":
				raw, _ := json.Marshal(env.Data)
				var evs protocol.Events
				_ = json.Unmarshal(raw, &evs)
				for _, e := range evs.Events {
					if e.Type == "game_over" {
						over = true
					}
				}
			case "room_state":
				v := decodeView(t, env)
				if v.YourSeat >= 0 && v.Turn == v.YourSeat {
					if v.HasBid {
						c.send(t, map[string]any{"type": "action", "action": "dudo"})
					} else {
						c.send(t, map[string]any{"type": "action", "action": "bid", "quantity": 1, "value": 6})
					}
				}
			}
		case <-time.After(30 * time.Second):
		}
	}
	if !over {
		t.Fatal("la partie n'a pas terminé en 30 s")
	}
	// L'écriture est async : laisse-lui un instant.
	deadline = time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		var n int
		// Le token est persisté hashé (audit #16) — requête sur son sha256.
		sum := sha256.Sum256([]byte(token))
		tokHash := hex.EncodeToString(sum[:])
		_ = st.DB().QueryRow(`SELECT COUNT(*) FROM participations WHERE token = ?`, tokHash).Scan(&n)
		if n == 1 {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal("aucune participation persistée")
}

// TestProfile : le message "profile" renvoie compte + stats ; refusé
// pour un invité.
func TestProfile(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	// Invité → refus.
	g := dial(t, wsURL)
	defer g.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, g, "guest")
	g.send(t, map[string]any{"type": "profile"})
	env := g.recv(t, "error", 3*time.Second)
	raw, _ := json.Marshal(env.Data)
	if !strings.Contains(string(raw), "guest") {
		t.Fatalf("invité devrait être refusé: %s", raw)
	}

	// Compte → compte + stats (0 parties).
	c := dial(t, wsURL)
	defer c.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, c, "player")
	c.send(t, map[string]any{"type": "register", "name": "proplayer",
		"email": "pro@x.fr", "pass": "motdepasse8"})
	c.recv(t, "account", 3*time.Second)
	c.send(t, map[string]any{"type": "profile"})
	env = c.recv(t, "profile", 3*time.Second)
	raw, _ = json.Marshal(env.Data)
	var p protocol.ProfileInfo
	if err := json.Unmarshal(raw, &p); err != nil {
		t.Fatal(err)
	}
	if p.Account.Pseudo != "proplayer" || p.Stats.Games != 0 || p.Stats.Elo != 1000 {
		t.Fatalf("profil: %+v", p)
	}
	// Le pseudo du compte écrase le nom du hello (§2.1 : réservation).
	c.send(t, map[string]any{"type": "hello", "name": "usurpateur"})
	w := c.recv(t, "welcome", 3*time.Second)
	raw, _ = json.Marshal(w.Data)
	var wel protocol.Welcome
	_ = json.Unmarshal(raw, &wel)
	if wel.Name != "proplayer" {
		t.Fatalf("le hello devrait être écrasé par le pseudo du compte: %s", wel.Name)
	}
}

// set_avatar : catalogue whitelisté (§2.5 / UGC Play Store) — compte
// requis, id connu imposé, account rafraîchi poussé en retour.
func TestSetAvatar(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	c := dial(t, wsURL)
	defer c.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, c, "joueur")
	c.send(t, map[string]any{"type": "set_avatar", "text": "knight"})
	if e := recvErr(t, c); e.Code != "no_account" {
		t.Fatalf("attendu no_account, got %+v", e)
	}

	c.send(t, map[string]any{"type": "register", "name": "alice", "email": "a@x.fr", "pass": "motdepasse42"})
	c.recv(t, "account", 5*time.Second)

	c.send(t, map[string]any{"type": "set_avatar", "text": "inconnu"})
	if e := recvErr(t, c); e.Code != "bad_avatar" {
		t.Fatalf("attendu bad_avatar, got %+v", e)
	}

	c.send(t, map[string]any{"type": "set_avatar", "text": "knight"})
	acc := decode[protocol.AccountInfo](t, c.recv(t, "account", 3*time.Second))
	if !acc.Avatar || acc.AvatarKey != "knight" {
		t.Fatalf("account après set_avatar: %+v", acc)
	}
	a, err := st.AccountByPseudo("alice")
	if err != nil || a == nil || !a.HasAvatar || a.AvatarKey != "knight" {
		t.Fatalf("store: %+v err=%v", a, err)
	}
}

// delete_account (WS) : mot de passe exigé, session détachée, données
// effacées — et le formulaire web POST /delete-account fait pareil.
func TestDeleteAccount(t *testing.T) {
	attempts.Delete("127.0.0.1") // isolation du throttle global (5/min/ip)
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	c := dial(t, wsURL)
	defer c.ws.Close(websocket.StatusNormalClosure, "")
	token := hello(t, c, "invite")
	c.send(t, map[string]any{"type": "register", "name": "alice", "email": "a@x.fr", "pass": "motdepasse42"})
	c.recv(t, "account", 5*time.Second)

	// Un invité ne peut pas supprimer : pas de compte lié.
	c2 := dial(t, wsURL)
	defer c2.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, c2, "guest")
	c2.send(t, map[string]any{"type": "delete_account", "pass": "x"})
	if e := recvErr(t, c2); e.Code != "no_account" {
		t.Fatalf("attendu no_account, got %+v", e)
	}

	// Mauvais mot de passe → refusé.
	c.send(t, map[string]any{"type": "delete_account", "pass": "fauxfauxfaux"})
	if e := recvErr(t, c); e.Code != "bad_credentials" {
		t.Fatalf("attendu bad_credentials, got %+v", e)
	}
	if a, _ := st.AccountByPseudo("alice"); a == nil {
		t.Fatal("le compte doit survivre à un mauvais mot de passe")
	}

	// Bon mot de passe → account vide poussé + store nettoyé.
	c.send(t, map[string]any{"type": "delete_account", "pass": "motdepasse42"})
	env := c.recv(t, "account", 5*time.Second)
	if acc := decode[protocol.AccountInfo](t, env); acc.Pseudo != "" {
		t.Fatalf("account devrait être vide après suppression: %+v", acc)
	}
	if a, _ := st.AccountByPseudo("alice"); a != nil {
		t.Fatal("le compte doit être supprimé")
	}
	if id, _ := st.TokenAccount(token); id != 0 {
		t.Fatalf("le jeton devrait être mort: %d", id)
	}

	// Reconnexion : l'ancien jeton vit encore en mémoire (session invité
	// jusqu'au GC janitor) — ce qui compte : plus aucun compte rattaché.
	c.send(t, map[string]any{"type": "hello", "token": token, "name": "invite"})
	w := decode[protocol.Welcome](t, c.recv(t, "welcome", 3*time.Second))
	if w.Account != nil {
		t.Fatalf("session invitée attendue: %+v", w.Account)
	}
}

func TestDeleteAccountWeb(t *testing.T) {
	attempts.Delete("127.0.0.1")
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()

	if _, err := st.CreateAccount("alice", "a@x.fr", hashPass("motdepasse42")); err != nil {
		t.Fatal(err)
	}
	// GET : le formulaire se sert.
	resp, err := srv.Client().Get(srv.URL + "/delete-account")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != 200 || !strings.Contains(string(body), "SUPPRIMER") {
		t.Fatalf("GET /delete-account: %d", resp.StatusCode)
	}
	// POST mauvais mot de passe → erreur générique, compte intact.
	resp, err = srv.Client().PostForm(srv.URL+"/delete-account",
		url.Values{"ident": {"alice"}, "pass": {"faux"}})
	if err != nil {
		t.Fatal(err)
	}
	body, _ = io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if !strings.Contains(string(body), "Identifiants incorrects") {
		t.Fatal("mauvais mot de passe devrait être refusé")
	}
	if a, _ := st.AccountByPseudo("alice"); a == nil {
		t.Fatal("compte doit survivre")
	}
	// POST correct → suppression.
	resp, err = srv.Client().PostForm(srv.URL+"/delete-account",
		url.Values{"ident": {"alice"}, "pass": {"motdepasse42"}})
	if err != nil {
		t.Fatal(err)
	}
	body, _ = io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if !strings.Contains(string(body), "Compte supprim") {
		t.Fatal("suppression attendue")
	}
	if a, _ := st.AccountByPseudo("alice"); a != nil {
		t.Fatal("compte devrait être effacé")
	}
}
