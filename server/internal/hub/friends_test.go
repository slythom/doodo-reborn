package hub

import (
	"bytes"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"doodo/internal/protocol"

	"github.com/coder/websocket"
)

// Flow ami complet (§2.3) : demande par pseudo → notice à la cible →
// acceptation → liste avec présence → invitation en salle.
func TestFriendsFlow(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	alice := dial(t, wsURL)
	defer alice.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, alice, "alice")
	alice.send(t, map[string]any{"type": "register", "name": "alice", "email": "a@x.fr", "pass": "motdepasse42"})
	alice.recv(t, "account", 5*time.Second)

	bob := dial(t, wsURL)
	defer bob.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, bob, "bob")
	bob.send(t, map[string]any{"type": "register", "name": "bob", "email": "b@x.fr", "pass": "motdepasse42"})
	bob.recv(t, "account", 5*time.Second)

	// Un invité ne peut pas ajouter d'ami.
	carol := dial(t, wsURL)
	defer carol.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, carol, "carol")
	carol.send(t, map[string]any{"type": "friend_add", "target": "alice"})
	if e := recvErr(t, carol); e.Code != "guest" {
		t.Fatalf("attendu guest, got %+v", e)
	}

	// Demande par pseudo → bob reçoit une notice friend_request.
	alice.send(t, map[string]any{"type": "friend_add", "target": "bob"})
	n := decode[protocol.Notice](t, bob.recv(t, "notice", 3*time.Second))
	if n.Kind != "friend_request" || n.From != "alice" {
		t.Fatalf("notice: %+v", n)
	}
	l := decode[protocol.FriendsList](t, alice.recv(t, "friends", 3*time.Second))
	if len(l.RequestsOut) != 1 || l.RequestsOut[0].Pseudo != "bob" {
		t.Fatalf("requests_out: %+v", l)
	}
	lb := decode[protocol.FriendsList](t, bob.recv(t, "friends", 3*time.Second))
	if len(lb.RequestsIn) != 1 {
		t.Fatalf("requests_in: %+v", lb)
	}
	aliceID := lb.RequestsIn[0].ID

	// bob accepte la demande d'alice → notice + listes à jour des 2 côtés.
	bob.send(t, map[string]any{"type": "friend_accept", "friend": aliceID})
	n = decode[protocol.Notice](t, alice.recv(t, "notice", 3*time.Second))
	if n.Kind != "friend_accepted" {
		t.Fatalf("notice accepted: %+v", n)
	}
	l = decode[protocol.FriendsList](t, alice.recv(t, "friends", 3*time.Second))
	if len(l.Friends) != 1 || l.Friends[0].Pseudo != "bob" ||
		l.Friends[0].Presence != "online" {
		t.Fatalf("friends alice: %+v", l.Friends)
	}
	lb = decode[protocol.FriendsList](t, bob.recv(t, "friends", 3*time.Second))
	if len(lb.Friends) != 1 || lb.Friends[0].Pseudo != "alice" {
		t.Fatalf("friends bob: %+v", lb.Friends)
	}

	// Invitation : alice crée une salle puis invite bob → notice+code.
	alice.send(t, map[string]any{"type": "create"})
	v := decode[protocol.View](t, alice.recv(t, "room_state", 3*time.Second))
	alice.send(t, map[string]any{"type": "friend_invite", "friend": l.Friends[0].ID})
	n = decode[protocol.Notice](t, bob.recv(t, "notice", 3*time.Second))
	if n.Kind != "friend_invite" || n.Code != v.Code || n.From != "alice" {
		t.Fatalf("invite: %+v vs code %s", n, v.Code)
	}
	// Inviter sans salle → erreur.
	bob.send(t, map[string]any{"type": "friend_invite", "friend": aliceID})
	if e := recvErr(t, bob); e.Code != "no_room" {
		t.Fatalf("attendu no_room, got %+v", e)
	}
}

// Le room_state expose l'identité compte des joueurs humains
// (account/avatar/games/wins) pour l'affichage avatar+badge en jeu.
func TestPlayerViewAccountMeta(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	alice := dial(t, wsURL)
	defer alice.ws.Close(websocket.StatusNormalClosure, "")
	tokA := hello(t, alice, "alice")
	alice.send(t, map[string]any{"type": "register", "name": "alice", "email": "a@x.fr", "pass": "motdepasse42"})
	acc := decode[protocol.AccountInfo](t, alice.recv(t, "account", 5*time.Second))

	alice.send(t, map[string]any{"type": "create"})
	v := decode[protocol.View](t, alice.recv(t, "room_state", 3*time.Second))
	if len(v.Players) != 1 || v.Players[0].Account != acc.ID {
		t.Fatalf("account attendu %d : %+v", acc.ID, v.Players)
	}
	if acc.AvatarKey == "" {
		t.Fatal("account.avatar_key attendu dans la réponse register")
	}
	if v.Players[0].Avatar {
		t.Fatal("avatar ne devrait pas être présent sans upload")
	}

	// Upload d'un avatar via l'endpoint réel → le flag remonte dans la vue
	// suivante (l'upload invalide le cache méta de la session).
	var pngBuf bytes.Buffer
	_ = png.Encode(&pngBuf, image.NewRGBA(image.Rect(0, 0, 4, 4)))
	req, _ := http.NewRequest("POST", srv.URL+"/avatar", &pngBuf)
	req.Header.Set("Authorization", "Bearer "+tokA)
	resp, err := http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != http.StatusNoContent {
		t.Fatalf("upload avatar: err=%v status=%v", err, resp.StatusCode)
	}
	resp.Body.Close()
	bob := dial(t, wsURL)
	defer bob.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, bob, "bob")
	bob.send(t, map[string]any{"type": "join", "code": v.Code})
	v2 := decode[protocol.View](t, bob.recv(t, "room_state", 3*time.Second))
	var foundAlice, foundBob bool
	for _, p := range v2.Players {
		if p.Account == acc.ID {
			foundAlice = true
			if !p.Avatar {
				t.Fatal("avatar attendu après upload")
			}
			if p.AvatarKey != acc.AvatarKey {
				t.Fatalf("avatar_key attendu %q, got %q", acc.AvatarKey, p.AvatarKey)
			}
		}
		if p.Name == "bob" {
			foundBob = true
			if p.Account != 0 || p.Avatar || p.AvatarKey != "" {
				t.Fatalf("invité ne devrait pas avoir de meta compte : %+v", p)
			}
		}
	}
	if !foundAlice || !foundBob {
		t.Fatalf("joueurs manquants : %+v", v2.Players)
	}
}

// Le cache meta des vues est par session, pas par compte : quand la même
// session passe d'un compte à un autre sans se reconnecter, il ne doit pas
// recycler avatar_key/stats du compte précédent pendant ses 30 s de TTL.
func TestLoginSwitchInvalidatesAccountMetaCache(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	c := dial(t, wsURL)
	defer c.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, c, "invite")
	c.send(t, map[string]any{"type": "register", "name": "alice", "email": "a@x.fr", "pass": "motdepasse42"})
	accA := decode[protocol.AccountInfo](t, c.recv(t, "account", 5*time.Second))
	if err := st.SetAvatar(accA.ID, []byte("png")); err != nil {
		t.Fatal(err)
	}
	bobID, err := st.CreateAccount("bob", "b@x.fr", hashPass("motdepasse42"))
	if err != nil {
		t.Fatal(err)
	}

	c.send(t, map[string]any{"type": "create"})
	v := decode[protocol.View](t, c.recv(t, "room_state", 3*time.Second))
	if len(v.Players) != 1 || !v.Players[0].Avatar || v.Players[0].AvatarKey != accA.AvatarKey {
		t.Fatalf("meta alice attendue en cache initial: %+v", v.Players)
	}

	// Login direct vers un autre compte sur la même session : aucune
	// reconnexion, donc seul le reset explicite peut invalider le cache.
	c.send(t, map[string]any{"type": "login", "name": "bob", "pass": "motdepasse42"})
	accB := decode[protocol.AccountInfo](t, c.recv(t, "account", 5*time.Second))
	if accB.ID != bobID {
		t.Fatalf("login bob: %+v", accB)
	}
	c.send(t, map[string]any{"type": "set_scene", "scene": "foret"})
	v = decode[protocol.View](t, c.recv(t, "room_state", 3*time.Second))
	if len(v.Players) != 1 {
		t.Fatalf("joueur manquant: %+v", v.Players)
	}
	p := v.Players[0]
	if p.Account != bobID {
		t.Fatalf("account bob attendu, got %+v", p)
	}
	if p.Avatar || p.AvatarKey == accA.AvatarKey {
		t.Fatalf("meta du compte précédent recyclée: %+v", p)
	}
}

// Propagation du flag admin : compte admin → session.admin →
// Member.Admin → la vue montre tous les dés, et admin_kick passe.
func TestAdminFlagFlow(t *testing.T) {
	st := openStore(t)
	h := New(st)
	srv := httptest.NewServer(h.Handler())
	defer srv.Close()
	wsURL := "ws" + srv.URL[4:] + "/ws"

	// alice s'inscrit, devient admin en base, se reconnecte : sa nouvelle
	// session hérite du flag (token persisté côté client).
	alice := dial(t, wsURL)
	token := hello(t, alice, "alice")
	alice.send(t, map[string]any{"type": "register", "name": "alice", "email": "a@x.fr", "pass": "motdepasse42"})
	acc := decode[protocol.AccountInfo](t, alice.recv(t, "account", 5*time.Second))
	if err := st.SetAdmin(acc.ID, true); err != nil {
		t.Fatal(err)
	}
	alice.ws.Close(websocket.StatusNormalClosure, "")

	alice = dial(t, wsURL)
	defer alice.ws.Close(websocket.StatusNormalClosure, "")
	alice.send(t, map[string]any{"type": "hello", "name": "alice", "token": token})
	w := decode[protocol.Welcome](t, alice.recv(t, "welcome", 5*time.Second))
	if w.Account == nil || !w.Account.Admin {
		t.Fatalf("welcome.account.admin attendu : %+v", w.Account)
	}

	// Salle + bot + lancement : la vue admin montre les dés du bot.
	alice.send(t, map[string]any{"type": "create"})
	alice.recv(t, "room_state", 3*time.Second)
	alice.send(t, map[string]any{"type": "add_bot"})
	alice.recv(t, "room_state", 3*time.Second)
	alice.send(t, map[string]any{"type": "launch"})
	v := decode[protocol.View](t, alice.recv(t, "room_state", 5*time.Second))
	var sawBotDice bool
	for _, p := range v.Players {
		if p.Bot && len(p.Dice) > 0 {
			sawBotDice = true
		}
	}
	if !sawBotDice {
		t.Fatal("l'admin devrait voir les dés du bot")
	}

	// Un joueur normal ne voit rien et admin_kick lui est refusé même en
	// spectateur : le garde-fou est côté room (ErrNotAdmin → "rejected").
	bob := dial(t, wsURL)
	defer bob.ws.Close(websocket.StatusNormalClosure, "")
	hello(t, bob, "bob")
	bob.send(t, map[string]any{"type": "join", "code": v.Code})
	bob.recv(t, "room_state", 3*time.Second)
	bob.send(t, map[string]any{"type": "admin_kick", "target": "bot:1"})
	if e := recvErr(t, bob); e.Code != "rejected" {
		t.Fatalf("attendu rejected (ErrNotAdmin), got %+v", e)
	}
}
