// Package store implémente la persistance v1 (specs_techniques §6) :
// SQLite embarqué (modernc.org/sqlite, pur Go — le binaire reste statique)
// pour les comptes, les jetons et l'historique des parties.
//
// Modèle d'identité (§2) : le jeton est l'identité — invité ou compte.
// Les participations des invités sont enregistrées indexées sur leur
// jeton, invisibles jusqu'à la conversion invité → compte : lier
// auth_tokens.account_id rattache rétroactivement tout l'historique.
package store

import (
	crand "crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

// hashToken : ce qui est persisté à la place du jeton en clair — une
// lecture de la base (backup, fuite du .db) ne donne pas les credentials
// de session (audit #16). sha256 suffit : 128 bits d'entropie côté jeton,
// inutile d'argon2 ici.
func hashToken(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

var (
	ErrPseudoTaken = errors.New("store: pseudo déjà réservé par un compte")
	ErrEmailTaken  = errors.New("store: email déjà utilisé par un compte")
	ErrNoAccount   = errors.New("store: aucun compte pour cet identifiant")
)

// Account est un compte joueur (§2.2).
type Account struct {
	ID        int64
	Pseudo    string
	Email     string
	PassHash  string
	Admin     bool
	HasAvatar bool
	AvatarKey string // clé publique opaque de l'URL d'avatar — jamais l'id séquentiel
	CreatedAt time.Time
}

// Participation = la ligne d'UN joueur humain dans une partie (placement
// et faits marquants). Une ligne par joueur par partie.
type Participation struct {
	Token     string
	AccountID int64 // 0 = invité au moment de l'enregistrement
	Pseudo    string
	Placement int // 1 = vainqueur
	DiceLost  int
	Calzas    int // calzas réussis
}

// GameRecord est l'enregistrement d'une partie terminée.
type GameRecord struct {
	StartedAt time.Time
	EndedAt   time.Time
	Ranked    bool // false = partie non classée (mode dieu, règle ranked_safe:false)
	Scene     string
	Seats     int // sièges en jeu (humains + bots) — base du score ELO
	Players   []Participation
}

// Stats : agrégats d'un compte (écran profil, §2.4).
type Stats struct {
	Games    int
	Wins     int
	Podiums  int // placement ≤ 3
	DiceLost int
	Calzas   int
	Elo      int   // 1000 + Σ 32·(score−0.5), score = 1−(placement−1)/(n−1)
	Places   []int // Places[i] = nb de fois placement i+1 (6 sièges max)
}

type Store struct {
	db *sql.DB
}

// Open ouvre (ou crée) la base et applique les migrations.
func Open(path string) (*Store, error) {
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=busy_timeout(5000)&_pragma=journal_mode(WAL)&_pragma=foreign_keys(1)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1) // SQLite = un seul écrivain à la fois
	s := &Store{db: db}
	if err := s.migrate(); err != nil {
		_ = db.Close()
		return nil, err
	}
	return s, nil
}

func (s *Store) Close() error { return s.db.Close() }

// DB expose le handle brut (requêtes ad hoc, tests, debug).
func (s *Store) DB() *sql.DB { return s.db }

// migrate : schéma versionné via PRAGMA user_version.
func (s *Store) migrate() error {
	var v int
	if err := s.db.QueryRow("PRAGMA user_version").Scan(&v); err != nil {
		return err
	}
	if v < 1 {
		if _, err := s.db.Exec(`
			CREATE TABLE accounts (
				id         INTEGER PRIMARY KEY,
				pseudo     TEXT NOT NULL UNIQUE COLLATE NOCASE,
				email      TEXT NOT NULL UNIQUE COLLATE NOCASE,
				pass_hash  TEXT NOT NULL,
				admin      INTEGER NOT NULL DEFAULT 0,
				created_at INTEGER NOT NULL
			);
			CREATE TABLE auth_tokens (
				token      TEXT PRIMARY KEY,
				account_id INTEGER REFERENCES accounts(id),
				created_at INTEGER NOT NULL,
				last_seen  INTEGER NOT NULL
			);
			CREATE TABLE games (
				id         INTEGER PRIMARY KEY,
				started_at INTEGER NOT NULL,
				ended_at   INTEGER NOT NULL,
				ranked     INTEGER NOT NULL,
				scene      TEXT NOT NULL DEFAULT '',
				opts_hash  TEXT NOT NULL DEFAULT ''
			);
			CREATE TABLE participations (
				game_id    INTEGER NOT NULL REFERENCES games(id),
				token      TEXT NOT NULL,
				account_id INTEGER,
				pseudo     TEXT NOT NULL,
				placement  INTEGER NOT NULL,
				dice_lost  INTEGER NOT NULL DEFAULT 0,
				calzas     INTEGER NOT NULL DEFAULT 0,
				PRIMARY KEY (game_id, token)
			);
			CREATE INDEX idx_part_token   ON participations(token);
			CREATE INDEX idx_part_account ON participations(account_id);
			PRAGMA user_version = 1;
		`); err != nil {
			return fmt.Errorf("migration v1: %w", err)
		}
	}
	if v < 2 {
		// v2 : games.players = nb de sièges (humains + bots) — base du
		// score ELO ; 0 pour les parties enregistrées avant la v2.
		if _, err := s.db.Exec(`
			ALTER TABLE games ADD COLUMN players INTEGER NOT NULL DEFAULT 0;
			PRAGMA user_version = 2;
		`); err != nil {
			return fmt.Errorf("migration v2: %w", err)
		}
	}
	if v < 3 {
		// v3 : avatar PNG 128×128 en blob — l'upload normalise toujours
		// vers PNG, le stockage reste dans le fichier unique (backup
		// trivial, pas de répertoire à gérer).
		if _, err := s.db.Exec(`
			ALTER TABLE accounts ADD COLUMN avatar BLOB;
			PRAGMA user_version = 3;
		`); err != nil {
			return fmt.Errorf("migration v3: %w", err)
		}
	}
	if v < 4 {
		// v4 : amis (§2.3) — une ligne par paire non ordonnée
		// (a_id < b_id), requested_by = le demandeur. Une demande
		// croisée (les deux se demandent) devient 'accepted' au
		// second friend_add.
		if _, err := s.db.Exec(`
			CREATE TABLE friends (
				a_id         INTEGER NOT NULL REFERENCES accounts(id),
				b_id         INTEGER NOT NULL REFERENCES accounts(id),
				requested_by INTEGER NOT NULL,
				status       TEXT NOT NULL CHECK (status IN ('pending','accepted')),
				created_at   INTEGER NOT NULL,
				PRIMARY KEY (a_id, b_id)
			);
			PRAGMA user_version = 4;
		`); err != nil {
			return fmt.Errorf("migration v4: %w", err)
		}
	}
	if v < 5 {
		// v5 : clé publique opaque des avatars — l'URL ne doit pas
		// permettre d'énumérer les comptes par id séquentiel (audit bas).
		if _, err := s.db.Exec(`
			ALTER TABLE accounts ADD COLUMN avatar_key TEXT NOT NULL DEFAULT '';
			PRAGMA user_version = 5;
		`); err != nil {
			return fmt.Errorf("migration v5: %w", err)
		}
	}
	if v < 6 {
		// v6 : signalements de chat (politique UGC du Play Store) — le
		// message cité est stocké avec les deux pseudos pour revue
		// manuelle ; pas de FK, le signalement survit aux comptes.
		if _, err := s.db.Exec(`
			CREATE TABLE reports (
				id         INTEGER PRIMARY KEY,
				reporter   TEXT NOT NULL,
				reported   TEXT NOT NULL,
				text       TEXT NOT NULL,
				room       TEXT NOT NULL DEFAULT '',
				created_at INTEGER NOT NULL
			);
			PRAGMA user_version = 6;
		`); err != nil {
			return fmt.Errorf("migration v6: %w", err)
		}
	}
	if err := s.migrateTokenHashes(); err != nil {
		return err
	}
	if err := s.migrateAvatarKeys(); err != nil {
		return err
	}
	// L'index unique n'est créé qu'APRÈS attribution des clés : dans une
	// base v4 avec plusieurs comptes, la colonne ajoutée vaut '' partout
	// et l'index échouerait avant la migration des lignes.
	_, err := s.db.Exec(`CREATE UNIQUE INDEX IF NOT EXISTS idx_accounts_avatar_key ON accounts(avatar_key)`)
	return err
}

// newAvatarKey : identifiant public non devinable pour l'URL d'avatar —
// 128 bits crypto/rand. L'id compte reste interne/fonctionnel, mais ne
// doit plus servir de capacité de téléchargement.
func newAvatarKey() (string, error) {
	var b [16]byte
	if _, err := crand.Read(b[:]); err != nil {
		return "", err
	}
	return hex.EncodeToString(b[:]), nil
}

// migrateAvatarKeys attribue une clé aux comptes historiques. Idempotent :
// seuls les champs vides sont remplis — les clés sont stables pour garder
// un cache client/CDN cohérent entre deux uploads.
func (s *Store) migrateAvatarKeys() error {
	rows, err := s.db.Query(`SELECT id FROM accounts WHERE avatar_key = ''`)
	if err != nil {
		return fmt.Errorf("migration avatar-key: %w", err)
	}
	var ids []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return err
		}
		ids = append(ids, id)
	}
	if err := rows.Close(); err != nil {
		return err
	}
	for _, id := range ids {
		key, err := newAvatarKey()
		if err != nil {
			return err
		}
		if _, err := s.db.Exec(`UPDATE accounts SET avatar_key = ? WHERE id = ?`, key, id); err != nil {
			return fmt.Errorf("migration avatar-key: %w", err)
		}
	}
	return nil
}

// migrateTokenHashes hache les jetons historiques persistés en clair
// (audit #16) : clair = 32 hex, hash sha256 = 64 hex — le critère
// length(token) < 64 rend la migration idempotente.
func (s *Store) migrateTokenHashes() error {
	for _, table := range []string{"auth_tokens", "participations"} {
		rows, err := s.db.Query(`SELECT DISTINCT token FROM ` + table + ` WHERE length(token) < 64`)
		if err != nil {
			return fmt.Errorf("migration token-hash (%s): %w", table, err)
		}
		var toks []string
		for rows.Next() {
			var t string
			if err := rows.Scan(&t); err != nil {
				rows.Close()
				return err
			}
			toks = append(toks, t)
		}
		if err := rows.Close(); err != nil {
			return err
		}
		for _, t := range toks {
			if _, err := s.db.Exec(`UPDATE `+table+` SET token = ? WHERE token = ?`, hashToken(t), t); err != nil {
				return fmt.Errorf("migration token-hash (%s): %w", table, err)
			}
		}
	}
	return nil
}

// ---- Jetons ----

// UpsertToken enregistre le jeton (hello) et rafraîchit son last_seen —
// seul son hash sha256 est persisté (audit #16).
func (s *Store) UpsertToken(token string) error {
	token = hashToken(token)
	now := time.Now().Unix()
	_, err := s.db.Exec(
		`INSERT INTO auth_tokens (token, account_id, created_at, last_seen)
		 VALUES (?, NULL, ?, ?)
		 ON CONFLICT(token) DO UPDATE SET last_seen = excluded.last_seen`,
		token, now, now)
	return err
}

// TokenExists : le jeton a déjà été émis (persisté via UpsertToken) —
// sert à n'adopter dans hello que des jetons connus, jamais inventés.
func (s *Store) TokenExists(token string) bool {
	var n int
	return s.db.QueryRow(`SELECT 1 FROM auth_tokens WHERE token = ?`, hashToken(token)).Scan(&n) == nil
}

// TokenAccount retourne l'account_id lié au jeton (0 = invité).
func (s *Store) TokenAccount(token string) (int64, error) {
	var id sql.NullInt64
	err := s.db.QueryRow(`SELECT account_id FROM auth_tokens WHERE token = ?`, hashToken(token)).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	if !id.Valid {
		return 0, nil
	}
	return id.Int64, nil
}

// LinkAccount rattache (ou détache, accountID=0) le jeton à un compte —
// la conversion invité → compte revient à un simple UPDATE : les
// participations passées restent indexées sur le même token.
func (s *Store) LinkAccount(token string, accountID int64) error {
	if err := s.UpsertToken(token); err != nil {
		return err
	}
	var acc any
	if accountID != 0 {
		acc = accountID
	}
	_, err := s.db.Exec(`UPDATE auth_tokens SET account_id = ? WHERE token = ?`, acc, hashToken(token))
	return err
}

// RotateToken remplace un jeton par un jeton neuf invité, atomiquement.
// Utilisé au logout : l'ancien bearer cesse d'exister même si un attaquant
// l'a copié avant la déconnexion (audit bas — rotation des credentials).
// Les participations historiques ne sont pas réécrites : celles du compte
// ont déjà été figées par ClaimParticipations ; les lignes invité restent
// des faits de l'ancien jeton.
func (s *Store) RotateToken(oldToken, newToken string) error {
	oldHash, newHash := hashToken(oldToken), hashToken(newToken)
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	now := time.Now().Unix()
	// INSERT strict : une collision (théoriquement impossible à 128 bits)
	// doit faire échouer la rotation, jamais détacher le jeton d'un autre.
	if _, err := tx.Exec(
		`INSERT INTO auth_tokens (token, account_id, created_at, last_seen)
		 VALUES (?, NULL, ?, ?)`,
		newHash, now, now); err != nil {
		return err
	}
	if _, err := tx.Exec(`DELETE FROM auth_tokens WHERE token = ?`, oldHash); err != nil {
		return err
	}
	return tx.Commit()
}

// ---- Comptes ----

// CreateAccount inscrit un compte (§2.2). pseudo/email : unicité
// insensible à la casse ; violations mappées en ErrPseudoTaken /
// ErrEmailTaken.
func (s *Store) CreateAccount(pseudo, email, passHash string) (int64, error) {
	avatarKey, err := newAvatarKey()
	if err != nil {
		return 0, err
	}
	res, err := s.db.Exec(
		`INSERT INTO accounts (pseudo, email, pass_hash, avatar_key, created_at) VALUES (?, ?, ?, ?, ?)`,
		pseudo, email, passHash, avatarKey, time.Now().Unix())
	if err != nil {
		if isUniqueViolation(err, "pseudo") {
			return 0, ErrPseudoTaken
		}
		if isUniqueViolation(err, "email") {
			return 0, ErrEmailTaken
		}
		return 0, err
	}
	return res.LastInsertId()
}

// AccountByEmail charge un compte pour le login.
func (s *Store) AccountByEmail(email string) (*Account, error) {
	a := &Account{}
	var admin, created int64
	err := s.db.QueryRow(
		`SELECT id, pseudo, email, pass_hash, admin, avatar IS NOT NULL, avatar_key, created_at FROM accounts WHERE email = ?`,
		email).Scan(&a.ID, &a.Pseudo, &a.Email, &a.PassHash, &admin, &a.HasAvatar, &a.AvatarKey, &created)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNoAccount
	}
	if err != nil {
		return nil, err
	}
	a.Admin, a.CreatedAt = admin != 0, time.Unix(created, 0)
	return a, nil
}

// AccountByID charge un compte par id (welcome, profil).
func (s *Store) AccountByID(id int64) (*Account, error) {
	a := &Account{ID: id}
	var admin, created int64
	err := s.db.QueryRow(
		`SELECT pseudo, email, pass_hash, admin, avatar IS NOT NULL, avatar_key, created_at FROM accounts WHERE id = ?`,
		id).Scan(&a.Pseudo, &a.Email, &a.PassHash, &admin, &a.HasAvatar, &a.AvatarKey, &created)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNoAccount
	}
	if err != nil {
		return nil, err
	}
	a.Admin, a.CreatedAt = admin != 0, time.Unix(created, 0)
	return a, nil
}

// SetAdmin bascule le flag admin du compte (§4.5 — panneau de pouvoirs
// côté client : voir tous les dés, fixer les tirages, expulser, forcer).
func (s *Store) SetAdmin(accountID int64, admin bool) error {
	_, err := s.db.Exec(`UPDATE accounts SET admin = ? WHERE id = ?`, admin, accountID)
	return err
}

// SetAvatar remplace l'avatar du compte (PNG 128×128 normalisé par le
// handler HTTP — le store se contente de persister le blob).
func (s *Store) SetAvatar(accountID int64, png []byte) error {
	_, err := s.db.Exec(`UPDATE accounts SET avatar = ? WHERE id = ?`, png, accountID)
	return err
}

// AvatarByKey retourne le blob PNG désigné par la clé publique d'avatar
// (nil = pas d'avatar). L'id séquentiel n'est plus accepté : il rendait
// tous les avatars énumérables (audit bas).
func (s *Store) AvatarByKey(key string) ([]byte, error) {
	var b []byte
	err := s.db.QueryRow(`SELECT avatar FROM accounts WHERE avatar_key = ?`, key).Scan(&b)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNoAccount
	}
	if err != nil {
		return nil, err
	}
	return b, nil
}

// PseudoTakenByOther : le pseudo est-il réservé par un AUTRE compte
// que accountID ? (§2.1 — refus du pseudo invité avec suggestion.)
func (s *Store) PseudoTakenByOther(pseudo string, accountID int64) (bool, error) {
	var id int64
	err := s.db.QueryRow(`SELECT id FROM accounts WHERE pseudo = ?`, pseudo).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return id != accountID, nil
}

// AccountByPseudo : compte par pseudo exact (NOCASE) — nil si absent.
func (s *Store) AccountByPseudo(pseudo string) (*Account, error) {
	a := &Account{}
	var admin, created int64
	err := s.db.QueryRow(
		`SELECT id, pseudo, email, pass_hash, admin, avatar IS NOT NULL, avatar_key, created_at FROM accounts WHERE pseudo = ?`,
		pseudo).
		Scan(&a.ID, &a.Pseudo, &a.Email, &a.PassHash, &admin, &a.HasAvatar, &a.AvatarKey, &created)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	a.Admin, a.CreatedAt = admin != 0, time.Unix(created, 0)
	return a, nil
}

// DeleteAccount : effacement complet d'un compte (Play Store §2.1 /
// droit à l'effacement RGPD) — compte, jetons de session, amitiés,
// participations, et les parties devenues sans participant.
func (s *Store) DeleteAccount(id int64) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	for _, q := range []struct {
		sql  string
		args []any
	}{
		{`DELETE FROM friends WHERE a_id = ? OR b_id = ?`, []any{id, id}},
		{`DELETE FROM participations WHERE account_id = ?`, []any{id}},
		{`DELETE FROM auth_tokens WHERE account_id = ?`, []any{id}},
		{`DELETE FROM accounts WHERE id = ?`, []any{id}},
		{`DELETE FROM games WHERE NOT EXISTS (SELECT 1 FROM participations p WHERE p.game_id = games.id)`, nil},
	} {
		if _, err := tx.Exec(q.sql, q.args...); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// AddReport enregistre un signalement de chat (politique UGC du Play
// Store : les joueurs doivent pouvoir dénoncer un contenu choquant).
// Revue manuelle via la table reports — pas de workflow automatisé.
func (s *Store) AddReport(reporter, reported, text, roomCode string) error {
	_, err := s.db.Exec(
		`INSERT INTO reports (reporter, reported, text, room, created_at) VALUES (?, ?, ?, ?, ?)`,
		reporter, reported, text, roomCode, time.Now().Unix())
	return err
}

// ---- Amis (§2.3) ----

// Friendship : une ligne friends vue d'un compte — Other = l'autre bout.
type Friendship struct {
	OtherID  int64
	Status   string // "pending" | "accepted"
	Incoming bool   // pending ET la demande vient de l'autre
}

func friendPair(a, b int64) (int64, int64) {
	if a < b {
		return a, b
	}
	return b, a
}

// FriendAdd envoie une demande. Retourne "accepted" si la demande
// inverse existait déjà (demande croisée → amis direct), "pending"
// si créée (ou déjà en attente dans le même sens), "already" si amis.
func (s *Store) FriendAdd(accountID, otherID int64) (string, error) {
	a, b := friendPair(accountID, otherID)
	var reqBy int64
	var st string
	err := s.db.QueryRow(
		`SELECT requested_by, status FROM friends WHERE a_id = ? AND b_id = ?`,
		a, b).Scan(&reqBy, &st)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return "", err
	}
	switch {
	case errors.Is(err, sql.ErrNoRows):
		_, err = s.db.Exec(
			`INSERT INTO friends (a_id, b_id, requested_by, status, created_at)
			 VALUES (?, ?, ?, 'pending', ?)`,
			a, b, accountID, time.Now().Unix())
		if err != nil {
			return "", err
		}
		return "pending", nil
	case st == "accepted":
		return "already", nil
	case reqBy != accountID:
		// Demande croisée → amis.
		if _, err := s.db.Exec(
			`UPDATE friends SET status = 'accepted' WHERE a_id = ? AND b_id = ?`,
			a, b); err != nil {
			return "", err
		}
		return "accepted", nil
	default:
		return "pending", nil // ma demande déjà en attente
	}
}

// FriendAccept accepte une demande entrante. Erreur si absente ou
// envoyée par nous-mêmes.
func (s *Store) FriendAccept(accountID, otherID int64) (bool, error) {
	a, b := friendPair(accountID, otherID)
	res, err := s.db.Exec(
		`UPDATE friends SET status = 'accepted'
		 WHERE a_id = ? AND b_id = ? AND status = 'pending' AND requested_by != ?`,
		a, b, accountID)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n > 0, nil
}

// FriendRemove supprime la paire — refus de demande ou suppression
// d'ami (même opération). Retourne false si la paire n'existait pas.
func (s *Store) FriendRemove(accountID, otherID int64) (bool, error) {
	a, b := friendPair(accountID, otherID)
	res, err := s.db.Exec(`DELETE FROM friends WHERE a_id = ? AND b_id = ?`, a, b)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	return n > 0, nil
}

// FriendList liste toutes les relations d'un compte (amis + demandes
// dans les deux sens).
func (s *Store) FriendList(accountID int64) ([]Friendship, error) {
	rows, err := s.db.Query(
		`SELECT CASE WHEN a_id = ? THEN b_id ELSE a_id END,
		        status, requested_by != ?
		 FROM friends WHERE a_id = ? OR b_id = ?`,
		accountID, accountID, accountID, accountID)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var out []Friendship
	for rows.Next() {
		var f Friendship
		if err := rows.Scan(&f.OtherID, &f.Status, &f.Incoming); err != nil {
			return nil, err
		}
		out = append(out, f)
	}
	return out, rows.Err()
}

// ---- Parties ----

// RecordGame enregistre une partie terminée + ses participations en une
// transaction. L'account_id de chaque joueur est résolu au moment de
// l'écriture depuis auth_tokens (un invité connecté entre-temps reste
// indexé sur son token — la rétroattribution suit).
func (s *Store) RecordGame(g GameRecord) error {
	// Résolution des account_id AVANT la transaction : MaxOpenConns(1)
	// interdit toute requête concurrente pendant une tx ouverte.
	players := make([]Participation, len(g.Players))
	copy(players, g.Players)
	for i, p := range players {
		if p.AccountID == 0 {
			if id, err := s.TokenAccount(p.Token); err == nil {
				players[i].AccountID = id
			}
		}
	}
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	ranked := 0
	if g.Ranked {
		ranked = 1
	}
	res, err := tx.Exec(
		`INSERT INTO games (started_at, ended_at, ranked, scene, players) VALUES (?, ?, ?, ?, ?)`,
		g.StartedAt.Unix(), g.EndedAt.Unix(), ranked, g.Scene, g.Seats)
	if err != nil {
		return err
	}
	gid, err := res.LastInsertId()
	if err != nil {
		return err
	}
	stmt, err := tx.Prepare(
		`INSERT INTO participations (game_id, token, account_id, pseudo, placement, dice_lost, calzas)
		 VALUES (?, ?, ?, ?, ?, ?, ?)`)
	if err != nil {
		return err
	}
	defer func() { _ = stmt.Close() }()
	for _, p := range players {
		var acc any
		if p.AccountID != 0 {
			acc = p.AccountID
		}
		if _, err := stmt.Exec(gid, hashToken(p.Token), acc, p.Pseudo, p.Placement, p.DiceLost, p.Calzas); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// ClaimParticipations fige la rétroattribution : les participations
// d'invité du jeton passent au compte — sans ça elles redeviendraient
// orphelines au logout (le lien token→compte disparaît).
func (s *Store) ClaimParticipations(token string, accountID int64) error {
	_, err := s.db.Exec(
		`UPDATE participations SET account_id = ? WHERE token = ? AND account_id IS NULL`,
		accountID, hashToken(token))
	return err
}

// Stats agrège l'historique d'un compte : les participations sont
// attribuées soit par account_id figé (claim), soit par le lien
// actuel token→compte (invité pas encore converti n'a pas de stats —
// cette fonction n'est appelée que pour un compte).
func (s *Store) Stats(accountID int64) (Stats, error) {
	var st Stats
	err := s.db.QueryRow(`
		SELECT COUNT(*),
		       COALESCE(SUM(CASE WHEN p.placement = 1 THEN 1 ELSE 0 END), 0),
		       COALESCE(SUM(CASE WHEN p.placement <= 3 THEN 1 ELSE 0 END), 0),
		       COALESCE(SUM(p.dice_lost), 0),
		       COALESCE(SUM(p.calzas), 0)
		FROM participations p
		WHERE p.account_id = ?
		   OR p.token IN (SELECT token FROM auth_tokens WHERE account_id = ?)`,
		accountID, accountID).
		Scan(&st.Games, &st.Wins, &st.Podiums, &st.DiceLost, &st.Calzas)
	if err != nil {
		return st, err
	}
	// Distribution des placements (profil : #1/#2/#3/reste).
	st.Places = make([]int, 6)
	pr, err := s.db.Query(`
		SELECT p.placement, COUNT(*)
		FROM participations p
		WHERE p.account_id = ?
		   OR p.token IN (SELECT token FROM auth_tokens WHERE account_id = ?)
		GROUP BY p.placement`,
		accountID, accountID)
	if err != nil {
		return st, err
	}
	defer func() { _ = pr.Close() }()
	for pr.Next() {
		var place, n int
		if err := pr.Scan(&place, &n); err != nil {
			return st, err
		}
		if place >= 1 && place <= len(st.Places) {
			st.Places[place-1] = n
		}
	}
	if err := pr.Err(); err != nil {
		return st, err
	}
	// ELO : K=32, score = part de sièges battus — 1ʳᵉ/6 = 1.0, 6ᵉ/6 = 0.
	// Seules les parties classées comptent. n<2 = ignoré (donnée v1).
	rows, err := s.db.Query(`
		SELECT p.placement, g.players
		FROM participations p JOIN games g ON g.id = p.game_id
		WHERE g.ranked = 1 AND g.players >= 2
		  AND (p.account_id = ?
		   OR p.token IN (SELECT token FROM auth_tokens WHERE account_id = ?))`,
		accountID, accountID)
	if err != nil {
		return st, err
	}
	defer func() { _ = rows.Close() }()
	elo := 1000.0
	for rows.Next() {
		var place, n int
		if err := rows.Scan(&place, &n); err != nil {
			return st, err
		}
		score := 1.0 - float64(place-1)/float64(n-1)
		elo += 32 * (score - 0.5)
	}
	if err := rows.Err(); err != nil {
		return st, err
	}
	st.Elo = int(elo + 0.5)
	return st, nil
}

// MiniStats : version légère de Stats pour l'affichage en jeu
// (badge + avatar dans PlayerView) — une seule requête agrégée +
// le flag avatar, pas de distribution des placements ni d'ELO.
func (s *Store) MiniStats(accountID int64) (games, wins int, hasAvatar bool, avatarKey string, err error) {
	err = s.db.QueryRow(`
		SELECT COUNT(*),
		       COALESCE(SUM(CASE WHEN p.placement = 1 THEN 1 ELSE 0 END), 0)
		FROM participations p
		WHERE p.account_id = ?
		   OR p.token IN (SELECT token FROM auth_tokens WHERE account_id = ?)`,
		accountID, accountID).Scan(&games, &wins)
	if err != nil {
		return 0, 0, false, "", err
	}
	err = s.db.QueryRow(`SELECT avatar IS NOT NULL, avatar_key FROM accounts WHERE id = ?`,
		accountID).Scan(&hasAvatar, &avatarKey)
	return games, wins, hasAvatar, avatarKey, err
}

// isUniqueViolation détecte une contrainte UNIQUE sqlite sur un index
// dont le nom contient le terme donné.
func isUniqueViolation(err error, col string) bool {
	return strings.Contains(err.Error(), "UNIQUE") && strings.Contains(err.Error(), col)
}
