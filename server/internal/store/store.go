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
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"

	_ "modernc.org/sqlite"
)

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
	Players   []Participation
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
	return nil
}

// ---- Jetons ----

// UpsertToken enregistre le jeton (hello) et rafraîchit son last_seen.
func (s *Store) UpsertToken(token string) error {
	now := time.Now().Unix()
	_, err := s.db.Exec(
		`INSERT INTO auth_tokens (token, account_id, created_at, last_seen)
		 VALUES (?, NULL, ?, ?)
		 ON CONFLICT(token) DO UPDATE SET last_seen = excluded.last_seen`,
		token, now, now)
	return err
}

// TokenAccount retourne l'account_id lié au jeton (0 = invité).
func (s *Store) TokenAccount(token string) (int64, error) {
	var id sql.NullInt64
	err := s.db.QueryRow(`SELECT account_id FROM auth_tokens WHERE token = ?`, token).Scan(&id)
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
	_, err := s.db.Exec(`UPDATE auth_tokens SET account_id = ? WHERE token = ?`, acc, token)
	return err
}

// ---- Comptes ----

// CreateAccount inscrit un compte (§2.2). pseudo/email : unicité
// insensible à la casse ; violations mappées en ErrPseudoTaken /
// ErrEmailTaken.
func (s *Store) CreateAccount(pseudo, email, passHash string) (int64, error) {
	res, err := s.db.Exec(
		`INSERT INTO accounts (pseudo, email, pass_hash, created_at) VALUES (?, ?, ?, ?)`,
		pseudo, email, passHash, time.Now().Unix())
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
		`SELECT id, pseudo, email, pass_hash, admin, created_at FROM accounts WHERE email = ?`,
		email).Scan(&a.ID, &a.Pseudo, &a.Email, &a.PassHash, &admin, &created)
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
		`SELECT pseudo, email, pass_hash, admin, created_at FROM accounts WHERE id = ?`,
		id).Scan(&a.Pseudo, &a.Email, &a.PassHash, &admin, &created)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrNoAccount
	}
	if err != nil {
		return nil, err
	}
	a.Admin, a.CreatedAt = admin != 0, time.Unix(created, 0)
	return a, nil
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
		`INSERT INTO games (started_at, ended_at, ranked, scene) VALUES (?, ?, ?, ?)`,
		g.StartedAt.Unix(), g.EndedAt.Unix(), ranked, g.Scene)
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
	defer stmt.Close()
	for _, p := range players {
		var acc any
		if p.AccountID != 0 {
			acc = p.AccountID
		}
		if _, err := stmt.Exec(gid, p.Token, acc, p.Pseudo, p.Placement, p.DiceLost, p.Calzas); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// isUniqueViolation détecte une contrainte UNIQUE sqlite sur un index
// dont le nom contient le terme donné.
func isUniqueViolation(err error, col string) bool {
	return strings.Contains(err.Error(), "UNIQUE") && strings.Contains(err.Error(), col)
}
