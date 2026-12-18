package store

import (
	"database/sql"
	"errors"
	"path/filepath"
	"testing"
	"time"
)

func openTest(t *testing.T) *Store {
	t.Helper()
	s, err := Open(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func TestTokenLifecycle(t *testing.T) {
	s := openTest(t)
	if err := s.UpsertToken("tok1"); err != nil {
		t.Fatal(err)
	}
	id, err := s.TokenAccount("tok1")
	if err != nil || id != 0 {
		t.Fatalf("jeton neuf devrait être invité: id=%d err=%v", id, err)
	}
	accID, err := s.CreateAccount("alice", "a@x.fr", "hash")
	if err != nil {
		t.Fatal(err)
	}
	if err := s.LinkAccount("tok1", accID); err != nil {
		t.Fatal(err)
	}
	id, _ = s.TokenAccount("tok1")
	if id != accID {
		t.Fatalf("account_id attendu %d, got %d", accID, id)
	}
	// Détachement : retour invité.
	if err := s.LinkAccount("tok1", 0); err != nil {
		t.Fatal(err)
	}
	id, _ = s.TokenAccount("tok1")
	if id != 0 {
		t.Fatalf("jeton détaché devrait rendre 0, got %d", id)
	}
}

// Signalements (v6, UGC Play Store) : insertion + survie à la
// suppression des comptes (pas de FK — la trace de modération reste).
func TestAddReport(t *testing.T) {
	s := openTest(t)
	if err := s.AddReport("bob", "alice", "propos choquants", "ABC123"); err != nil {
		t.Fatal(err)
	}
	var reporter, reported, text, roomCode string
	err := s.db.QueryRow(`SELECT reporter, reported, text, room FROM reports`).Scan(
		&reporter, &reported, &text, &roomCode)
	if err != nil {
		t.Fatal(err)
	}
	if reporter != "bob" || reported != "alice" || text != "propos choquants" || roomCode != "ABC123" {
		t.Fatalf("report mal stocké: %q %q %q %q", reporter, reported, text, roomCode)
	}
}

func TestRotateTokenRevokesOldBearer(t *testing.T) {
	s := openTest(t)
	_ = s.UpsertToken("oldtok")
	accID, _ := s.CreateAccount("alice", "a@x.fr", "h")
	_ = s.LinkAccount("oldtok", accID)
	if err := s.RotateToken("oldtok", "newtok"); err != nil {
		t.Fatal(err)
	}
	if s.TokenExists("oldtok") {
		t.Fatal("l'ancien jeton devrait être révoqué")
	}
	if !s.TokenExists("newtok") {
		t.Fatal("le nouveau jeton devrait exister")
	}
	if id, _ := s.TokenAccount("newtok"); id != 0 {
		t.Fatalf("le nouveau jeton devrait être invité, account=%d", id)
	}
}

// Migration v7 (avatars prédéfinis, UGC Play Store) : une base v4 avec
// blobs + clés opaques arrive à un schéma sans colonne avatar, sans
// index unique, avatar_key vidée ('' = pas d'avatar, id catalogue).
func TestMigrateV7AvatarReset(t *testing.T) {
	path := filepath.Join(t.TempDir(), "old.db")
	db, err := sql.Open("sqlite", "file:"+path)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`
		CREATE TABLE accounts (
			id INTEGER PRIMARY KEY,
			pseudo TEXT NOT NULL UNIQUE COLLATE NOCASE,
			email TEXT NOT NULL UNIQUE COLLATE NOCASE,
			pass_hash TEXT NOT NULL,
			admin INTEGER NOT NULL DEFAULT 0,
			created_at INTEGER NOT NULL,
			avatar BLOB
		);
		CREATE TABLE auth_tokens (
			token TEXT PRIMARY KEY,
			account_id INTEGER REFERENCES accounts(id),
			created_at INTEGER NOT NULL,
			last_seen INTEGER NOT NULL
		);
		CREATE TABLE participations (
			game_id INTEGER NOT NULL,
			token TEXT NOT NULL,
			account_id INTEGER,
			pseudo TEXT NOT NULL,
			placement INTEGER NOT NULL,
			dice_lost INTEGER NOT NULL DEFAULT 0,
			calzas INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY (game_id, token)
		);
		INSERT INTO accounts (pseudo, email, pass_hash, created_at, avatar) VALUES
			('alice', 'a@x.fr', 'h', 1, x'89504e47'), ('bob', 'b@x.fr', 'h', 1, x'89504e47');
		PRAGMA user_version = 4;
	`)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}

	s, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	var version int
	if err := s.db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil || version != 7 {
		t.Fatalf("user_version=%d err=%v, want 7", version, err)
	}
	for _, id := range []int64{1, 2} {
		a, err := s.AccountByID(id)
		if err != nil {
			t.Fatal(err)
		}
		if a.HasAvatar || a.AvatarKey != "" {
			t.Fatalf("compte %d: avatar attendu effacé, got %+v", id, a)
		}
	}
	// La colonne blob n'existe plus.
	if _, err := s.db.Exec(`SELECT avatar FROM accounts`); err == nil {
		t.Fatal("colonne avatar attendue supprimée")
	}
	// L'index unique est tombé : deux comptes partagent l'id catalogue.
	if err := s.SetAvatar(1, "knight"); err != nil {
		t.Fatal(err)
	}
	if err := s.SetAvatar(2, "knight"); err != nil {
		t.Fatalf("partage d'id catalogue refusé (index unique restant ?): %v", err)
	}
}

func TestAccountUniqueness(t *testing.T) {
	s := openTest(t)
	id1, err := s.CreateAccount("Alice", "a@x.fr", "h")
	if err != nil {
		t.Fatal(err)
	}
	// Même pseudo, casse différente → ErrPseudoTaken.
	if _, err := s.CreateAccount("alice", "b@x.fr", "h"); !errors.Is(err, ErrPseudoTaken) {
		t.Fatalf("pseudo dupliqué attendu ErrPseudoTaken, got %v", err)
	}
	// Même email → ErrEmailTaken.
	if _, err := s.CreateAccount("bob", "A@x.fr", "h"); !errors.Is(err, ErrEmailTaken) {
		t.Fatalf("email dupliqué attendu ErrEmailTaken, got %v", err)
	}
	taken, _ := s.PseudoTakenByOther("ALICE", 0)
	if !taken {
		t.Fatal("Alice devrait être pris pour un autre compte")
	}
	taken, _ = s.PseudoTakenByOther("alice", id1)
	if taken {
		t.Fatal("Alice ne devrait pas être « pris » pour son propre compte")
	}
	a, err := s.AccountByEmail("a@x.fr")
	if err != nil || a.Pseudo != "Alice" {
		t.Fatalf("AccountByEmail: %+v err=%v", a, err)
	}
}

func TestRecordGameAndRetroattribution(t *testing.T) {
	s := openTest(t)
	_ = s.UpsertToken("guest")
	g := GameRecord{
		StartedAt: time.Now().Add(-5 * time.Minute),
		EndedAt:   time.Now(),
		Ranked:    true,
		Scene:     "salon",
		Players: []Participation{
			{Token: "guest", Pseudo: "gg", Placement: 2, DiceLost: 5},
			{Token: "other", Pseudo: "pp", Placement: 1, DiceLost: 0},
		},
	}
	if err := s.RecordGame(g); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM games WHERE ranked = 1`).Scan(&n); err != nil || n != 1 {
		t.Fatalf("games: n=%d err=%v", n, err)
	}
	// Conversion APRÈS la partie : le compte récupère le token, les
	// participations indexées token restent attribuables.
	accID, _ := s.CreateAccount("gg", "g@x.fr", "h")
	_ = s.LinkAccount("guest", accID)
	var tok string
	var placement int
	// Le token est persisté hashé (audit #16) — requête sur son sha256.
	err := s.db.QueryRow(`SELECT token, placement FROM participations WHERE token = ?`, hashToken("guest")).Scan(&tok, &placement)
	if err != nil || placement != 2 {
		t.Fatalf("participation invité: %+v err=%v", placement, err)
	}
}

// Stats : agrégats + ELO (K=32, score=part de sièges battus) + claim
// qui fige l'attribution au-delà du logout.
func TestStatsAndClaim(t *testing.T) {
	s := openTest(t)
	_ = s.UpsertToken("guest")
	// Deux parties classées à 4 sièges : 1ʳᵉ (score 1.0 → +16) puis
	// 4ᵉ (score 0 → −16) → ELO retourne à 1000.
	for i, pl := range []int{1, 4} {
		g := GameRecord{StartedAt: time.Now(), EndedAt: time.Now(),
			Ranked: true, Seats: 4,
			Players: []Participation{{Token: "guest", Pseudo: "gg", Placement: pl}}}
		g.StartedAt = g.StartedAt.Add(-time.Duration(i) * time.Minute)
		if err := s.RecordGame(g); err != nil {
			t.Fatal(err)
		}
	}
	// Une non classée ne doit pas peser sur l'ELO mais compter en parties.
	if err := s.RecordGame(GameRecord{StartedAt: time.Now(), EndedAt: time.Now(),
		Ranked: false, Seats: 4,
		Players: []Participation{{Token: "guest", Pseudo: "gg", Placement: 1}}}); err != nil {
		t.Fatal(err)
	}
	accID, _ := s.CreateAccount("gg", "g@x.fr", "h")
	_ = s.LinkAccount("guest", accID)
	if err := s.ClaimParticipations("guest", accID); err != nil {
		t.Fatal(err)
	}
	// Logout : le lien token→compte disparaît — le claim fige le compte.
	_ = s.LinkAccount("guest", 0)
	st, err := s.Stats(accID)
	if err != nil {
		t.Fatal(err)
	}
	if st.Games != 3 || st.Wins != 2 || st.Podiums != 2 {
		t.Fatalf("stats: %+v", st)
	}
	wantPlaces := []int{2, 0, 0, 1, 0, 0}
	if len(st.Places) != len(wantPlaces) {
		t.Fatalf("places: %v", st.Places)
	}
	for i := range wantPlaces {
		if st.Places[i] != wantPlaces[i] {
			t.Fatalf("places: %v, attendu %v", st.Places, wantPlaces)
		}
	}
	if st.Elo != 1000 {
		t.Fatalf("elo attendu 1000 (+16−16, non classée ignorée), got %d", st.Elo)
	}
}

// Amis (§2.3) : demande croisée → amis direct ; accept ne marche que
// dans le bon sens ; remove supprime la paire.
func TestFriends(t *testing.T) {
	s := openTest(t)
	a, _ := s.CreateAccount("aa", "a@x.fr", "h")
	b, _ := s.CreateAccount("bb", "b@x.fr", "h")

	// Demande a → b.
	if st, err := s.FriendAdd(a, b); err != nil || st != "pending" {
		t.Fatalf("add: %v %s", err, st)
	}
	// b accepte via FriendAdd (demande croisée) → amis direct.
	if st, err := s.FriendAdd(b, a); err != nil || st != "accepted" {
		t.Fatalf("cross-add: %v %s", err, st)
	}
	if st, err := s.FriendAdd(a, b); err != nil || st != "already" {
		t.Fatalf("re-add: %v %s", err, st)
	}
	rels, err := s.FriendList(a)
	if err != nil || len(rels) != 1 || rels[0].Status != "accepted" || rels[0].OtherID != b {
		t.Fatalf("list: %v %+v", err, rels)
	}

	// Remove supprime dans les deux sens.
	if ok, _ := s.FriendRemove(b, a); !ok {
		t.Fatal("remove")
	}
	rels, _ = s.FriendList(a)
	if len(rels) != 0 {
		t.Fatalf("après remove: %+v", rels)
	}

	// Accept ne marche que dans le sens entrant.
	_, _ = s.FriendAdd(a, b)
	if ok, _ := s.FriendAccept(a, b); ok {
		t.Fatal("accept dans son propre sens ne devrait pas marcher")
	}
	if ok, _ := s.FriendAccept(b, a); !ok {
		t.Fatal("accept entrant devrait marcher")
	}
}

// DeleteAccount : effacement complet (Play Store §2.1 / RGPD) —
// compte, jetons, amitiés, participations, games devenues orphelines.
func TestDeleteAccount(t *testing.T) {
	s := openTest(t)
	ida, err := s.CreateAccount("alice", "a@x.fr", "h")
	if err != nil {
		t.Fatal(err)
	}
	idb, err := s.CreateAccount("bob", "b@x.fr", "h")
	if err != nil {
		t.Fatal(err)
	}
	tokA := "5d41402abc4b2a76b9719d911017c591"
	tokB := "7d793037a0760186574b0282f2f435e7"
	if err := s.UpsertToken(tokA); err != nil {
		t.Fatal(err)
	}
	if err := s.LinkAccount(tokA, ida); err != nil {
		t.Fatal(err)
	}
	if err := s.UpsertToken(tokB); err != nil {
		t.Fatal(err)
	}
	if err := s.LinkAccount(tokB, idb); err != nil {
		t.Fatal(err)
	}
	if st, err := s.FriendAdd(ida, idb); err != nil || st != "pending" {
		t.Fatalf("friend add: %s %v", st, err)
	}
	if ok, err := s.FriendAccept(idb, ida); !ok || err != nil {
		t.Fatalf("friend accept: %v %v", ok, err)
	}
	rec := func(ps ...Participation) {
		t.Helper()
		now := time.Now()
		if err := s.RecordGame(GameRecord{StartedAt: now, EndedAt: now, Ranked: true,
			Scene: "salon", Seats: 2, Players: ps}); err != nil {
			t.Fatal(err)
		}
	}
	rec(Participation{Token: tokA, Pseudo: "alice", Placement: 1},
		Participation{Token: tokB, Pseudo: "bob", Placement: 2}) // A+B
	rec(Participation{Token: tokB, Pseudo: "bob", Placement: 1})   // B seul
	rec(Participation{Token: tokA, Pseudo: "alice", Placement: 1}) // A seul → orphelin

	if err := s.DeleteAccount(ida); err != nil {
		t.Fatal(err)
	}
	if a, _ := s.AccountByID(ida); a != nil {
		t.Fatalf("compte devrait être effacé: %v", a)
	}
	if id, _ := s.TokenAccount(tokA); id != 0 {
		t.Fatalf("jeton devrait être détaché: %d", id)
	}
	if fl, _ := s.FriendList(idb); len(fl) != 0 {
		t.Fatalf("amitié devrait être effacée: %+v", fl)
	}
	var n int
	if err := s.db.QueryRow(`SELECT count(*) FROM participations`).Scan(&n); err != nil || n != 2 {
		t.Fatalf("participations restantes devraient être celles de bob: %d %v", n, err)
	}
	if err := s.db.QueryRow(`SELECT count(*) FROM games`).Scan(&n); err != nil || n != 2 {
		t.Fatalf("la partie solo d'alice devrait être orpheline-supprimée: %d %v", n, err)
	}
	st, err := s.Stats(idb)
	if err != nil || st.Games != 2 {
		t.Fatalf("les stats de bob doivent survivre: %+v %v", st, err)
	}
	// Le compte de bob est intact.
	if a, _ := s.AccountByID(idb); a == nil || a.Pseudo != "bob" {
		t.Fatal("le compte de bob doit être intact")
	}
}
