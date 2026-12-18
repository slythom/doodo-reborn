// Comptes joueurs v1 (specs §2.2) : register / login / logout sur le
// canal WS — le jeton reste l'identité, le compte s'y rattache.
//
// Mots de passe : argon2id (encodage type PHC). Validation des entrées :
// pseudo 2-20 car. alphanum+symboles courants, email format minimal,
// mdp ≥ 8 — pas de vérification d'email (pas de SMTP en v1 socle).
package hub

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"fmt"
	"log/slog"
	"regexp"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/argon2"

	"doodo/internal/protocol"
	"doodo/internal/store"
)

var (
	pseudoRE = regexp.MustCompile(`^[\p{L}\p{N} _\-.]{2,20}$`)
	emailRE  = regexp.MustCompile(`^[^@\s]+@[^@\s]+\.[^@\s]+$`)
)

// authAttempts limite les tentatives register/login (5/min par session).
type authAttempts struct {
	mu    sync.Mutex
	times []time.Time
}

func (a *authAttempts) allow() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	cut := time.Now().Add(-time.Minute)
	keep := a.times[:0]
	for _, t := range a.times {
		if t.After(cut) {
			keep = append(keep, t)
		}
	}
	a.times = keep
	if len(a.times) >= 5 {
		return false
	}
	a.times = append(a.times, time.Now())
	return true
}

var attempts sync.Map // ip -> *authAttempts — clé IP : une session est
// recréée à chaque connexion, la clôner contournait le throttle (audit #6).

var sweepOnce sync.Once

func throttle(ip string) bool {
	sweepOnce.Do(func() { go sweepAttempts() })
	v, _ := attempts.LoadOrStore(ip, &authAttempts{})
	// Pas de GC opportuniste ici : idle() est vrai pour une entrée neuve
	// (times vide) — la supprimer avant allow() faisait perdre l'état à
	// CHAQUE appel et le throttle ne bloquait rien du tout. La purge est
	// assurée par sweepAttempts.
	return v.(*authAttempts).allow()
}

// sweepAttempts purge les entrées inactives : sans balayage, des clés à
// usage unique (botnet, XFF forgé) s'accumuleraient indéfiniment
// (audit 2026-12-11 bis #1).
func sweepAttempts() {
	for {
		time.Sleep(2 * time.Minute)
		attempts.Range(func(k, v any) bool {
			if v.(*authAttempts).idle() {
				attempts.CompareAndDelete(k, v)
			}
			return true
		})
	}
}

func (a *authAttempts) idle() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	if len(a.times) == 0 {
		return true
	}
	return time.Since(a.times[len(a.times)-1]) > 2*time.Minute
}

// ---- dispatch ----

// register : inscription (pseudo + email + mdp). Si le jeton porte déjà
// des participations en invité, elles deviennent celles du compte —
// c'est la conversion invité → compte (§2.2).
func (h *Hub) register(c *conn, s *session, m protocol.ClientMsg) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	h.mu.Lock()
	linked := s.accountID != 0
	h.mu.Unlock()
	if linked {
		h.sendErr(c, "already_account", "session déjà liée à un compte")
		return
	}
	if !throttle(c.ip) {
		h.sendErr(c, "throttled", "trop de tentatives — réessaie dans une minute")
		return
	}
	pseudo, email := strings.TrimSpace(m.Name), strings.TrimSpace(m.Email)
	if !pseudoRE.MatchString(pseudo) {
		h.sendErr(c, "bad_pseudo", "pseudo invalide (2-20 car., lettres/chiffres/_-.)")
		return
	}
	if !emailRE.MatchString(email) {
		h.sendErr(c, "bad_email", "email invalide")
		return
	}
	if len(m.Pass) < 8 {
		h.sendErr(c, "bad_pass", "mot de passe trop court (8 car. min)")
		return
	}
	id, err := h.store.CreateAccount(pseudo, email, hashPass(m.Pass))
	switch {
	case err == store.ErrPseudoTaken:
		h.sendErr(c, "pseudo_taken", "pseudo déjà réservé — suggestion: "+suggestName(pseudo))
		return
	case err == store.ErrEmailTaken:
		h.sendErr(c, "email_taken", "email déjà utilisé")
		return
	case err != nil:
		slog.Error("register", "err", err)
		h.sendErr(c, "store_err", "inscription impossible")
		return
	}
	if err := h.store.LinkAccount(s.tokenString(), id); err != nil {
		slog.Error("link account", "err", err)
	}
	if err := h.store.ClaimParticipations(s.tokenString(), id); err != nil {
		slog.Error("claim participations", "err", err)
	}
	h.mu.Lock()
	s.accountID = id
	s.resetMetaLocked() // le compte change : ne pas recycler stats/avatar du précédent
	s.name = pseudo
	if s.member != nil {
		s.member.Name = pseudo
	}
	h.mu.Unlock()
	slog.Info("compte créé", "pseudo", pseudo)
	h.deliver(c, protocol.Envelope{Type: "account", Data: protocol.AccountInfo{ID: id, Pseudo: pseudo, Email: email}})
}

// login : rattache le jeton au compte existant — les participations
// passées du jeton RESTENT au jeton, seules les futures sont rattachées
// (elles le sont par token de toute façon — donc tout suit).
func (h *Hub) login(c *conn, s *session, m protocol.ClientMsg) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	if !throttle(c.ip) {
		h.sendErr(c, "throttled", "trop de tentatives — réessaie dans une minute")
		return
	}
	// Identifiant = pseudo ou email : `name` (nouveau champ, #63) prime ;
	// `email` seul = anciens clients. Le lookup suit la présence de « @ ».
	ident := strings.TrimSpace(m.Name)
	if ident == "" {
		ident = strings.TrimSpace(m.Email)
	}
	var a *store.Account
	var err error
	if strings.Contains(ident, "@") {
		a, err = h.store.AccountByEmail(ident)
	} else {
		a, err = h.store.AccountByPseudo(ident)
	}
	// Oracle temporel (audit) : comparer un hash factice quand le compte
	// est inconnu — sinon le coût argon2 absent révèle « compte existe ? ».
	hash := dummyPassHash
	if err == nil && a != nil {
		hash = a.PassHash
	}
	if err != nil || a == nil || !checkPass(hash, m.Pass) {
		h.sendErr(c, "bad_credentials", "pseudo ou mot de passe incorrect")
		return
	}
	if err := h.store.LinkAccount(s.tokenString(), a.ID); err != nil {
		slog.Error("link account", "err", err)
	}
	if err := h.store.ClaimParticipations(s.tokenString(), a.ID); err != nil {
		slog.Error("claim participations", "err", err)
	}
	h.mu.Lock()
	s.accountID = a.ID
	s.resetMetaLocked() // un autre compte peut s'être connecté sur cette session
	s.name = a.Pseudo
	s.admin = a.Admin
	if s.member != nil {
		s.member.Name = a.Pseudo
		s.member.Admin = a.Admin
	}
	h.mu.Unlock()
	slog.Info("login", "pseudo", a.Pseudo)
	h.deliver(c, protocol.Envelope{Type: "account", Data: protocol.AccountInfo{ID: a.ID, Pseudo: a.Pseudo, Email: a.Email, Avatar: a.HasAvatar, AvatarKey: a.AvatarKey, Admin: a.Admin}})
}

// logout : détache le compte puis ROTATIONNE le jeton — l'ancien bearer
// cesse d'exister, même chez un attaquant qui l'aurait copié avant la
// déconnexion (audit bas). La session courante continue en invité avec le
// jeton neuf renvoyé dans account.token ; les autres appareils éventuels
// gardent leur propre jeton (déconnexion locale, pas globale).
func (h *Hub) logout(c *conn, s *session) {
	h.mu.Lock()
	oldToken := s.tokenString()
	linked := s.accountID != 0
	h.mu.Unlock()
	if !linked {
		h.deliver(c, protocol.Envelope{Type: "account", Data: protocol.AccountInfo{}})
		return
	}
	newTok := newToken()
	if h.store != nil {
		if err := h.store.RotateToken(oldToken, newTok); err != nil {
			slog.Error("rotate token", "err", err)
			h.sendErr(c, "store_err", "déconnexion impossible")
			return
		}
	}

	// Bascule mémoire hub : sessions/conns sont indexées sur le bearer.
	// Le basculement est volontairement atomique sous h.mu pour que les
	// dispatches concurrents voient soit l'ancien soit le nouveau token.
	h.mu.Lock()
	if h.sessions[oldToken] == s {
		delete(h.sessions, oldToken)
		h.sessions[newTok] = s
	}
	if existing := h.conns[oldToken]; existing != nil {
		delete(h.conns, oldToken)
		h.conns[newTok] = existing
	}
	s.setToken(newTok)
	s.accountID = 0
	s.resetMetaLocked()
	s.admin = false
	if s.member != nil {
		s.member.Admin = false
	}
	rm, member := s.room, s.member
	h.mu.Unlock()

	// Les rooms keyent leurs membres par jeton interne (jamais exposé) :
	// elle suivent la rotation pour préserver reconnexion, host et siège.
	if rm != nil && member != nil {
		rm.RotateMemberID(oldToken, newTok)
	}
	h.deliver(c, protocol.Envelope{Type: "account", Data: protocol.AccountInfo{Token: newTok}})
}

// deleteAccount : suppression définitive (Play Store §2.1 — la version
// web est le formulaire GET/POST /delete-account). Le mot de passe est
// exigé comme sur le web : un jeton volé ne suffit pas à détruire un
// compte.
func (h *Hub) deleteAccount(c *conn, s *session, m protocol.ClientMsg) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	h.mu.Lock()
	aid := s.accountID
	h.mu.Unlock()
	if aid == 0 {
		h.sendErr(c, "no_account", "aucun compte lié à cette session")
		return
	}
	if !throttle(c.ip) {
		h.sendErr(c, "throttled", "trop de tentatives — réessaie dans une minute")
		return
	}
	a, err := h.store.AccountByID(aid)
	// Oracle temporel identique au login : hash factice si miss.
	hash := dummyPassHash
	if err == nil && a != nil {
		hash = a.PassHash
	}
	if err != nil || a == nil || !checkPass(hash, m.Pass) {
		h.sendErr(c, "bad_credentials", "mot de passe incorrect")
		return
	}
	if err := h.store.DeleteAccount(aid); err != nil {
		slog.Error("delete account", "err", err)
		h.sendErr(c, "store_err", "suppression impossible")
		return
	}
	h.detachAccount(aid)
	slog.Info("compte supprimé", "account", aid)
}

// detachAccount : après une suppression (WS ou web), toutes les sessions
// encore liées — le demandeur comme ses autres appareils — redeviennent
// invitées, avec push `account` vide (même sémantique que logout). Les
// jetons ont été supprimés en base : hello en mintera un nouveau.
func (h *Hub) detachAccount(aid int64) {
	h.mu.Lock()
	var targets []*conn
	for _, sess := range h.sessions {
		if sess.accountID != aid {
			continue
		}
		sess.accountID = 0
		sess.resetMetaLocked()
		sess.admin = false
		if sess.member != nil {
			sess.member.Admin = false
		}
		if c := h.conns[sess.tokenString()]; c != nil {
			targets = append(targets, c)
		}
	}
	h.mu.Unlock()
	for _, c := range targets {
		h.deliver(c, protocol.Envelope{Type: "account", Data: protocol.AccountInfo{}})
	}
}

// set_avatar : choix dans le catalogue d'avatars prédéfinis (§2.5 /
// UGC Play Store — plus aucun upload, Text = id du catalogue, '' pour
// retirer). Propagé aux autres sessions du compte : un device qui
// change l'avatar met à jour l'affichage partout.
func (h *Hub) setAvatar(c *conn, s *session, m protocol.ClientMsg) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	h.mu.Lock()
	aid := s.accountID
	h.mu.Unlock()
	if aid == 0 {
		h.sendErr(c, "no_account", "avatar réservé aux comptes")
		return
	}
	id := strings.TrimSpace(m.Text)
	if id != "" && !protocol.Avatars[id] {
		h.sendErr(c, "bad_avatar", "avatar inconnu du catalogue")
		return
	}
	if err := h.store.SetAvatar(aid, id); err != nil {
		slog.Error("set avatar", "err", err)
		h.sendErr(c, "store_err", "enregistrement impossible")
		return
	}
	// Badge de salle : invalide le cache meta de toutes les sessions du
	// compte, puis pousse l'account rafraîchi sur chacune.
	a, err := h.store.AccountByID(aid)
	if err != nil {
		slog.Error("account after set avatar", "err", err)
		return
	}
	info := protocol.AccountInfo{ID: a.ID, Pseudo: a.Pseudo, Email: a.Email, Avatar: a.HasAvatar, AvatarKey: a.AvatarKey, Admin: a.Admin}
	h.mu.Lock()
	var targets []*conn
	for _, sess := range h.sessions {
		if sess.accountID == aid {
			sess.metaAt = time.Time{}
			if tc := h.conns[sess.tokenString()]; tc != nil {
				targets = append(targets, tc)
			}
		}
	}
	h.mu.Unlock()
	for _, tc := range targets {
		h.deliver(tc, protocol.Envelope{Type: "account", Data: info})
	}
	slog.Info("avatar", "account", aid, "id", id)
}

// profile : compte + stats agrégées (écran profil du client, §2.4).
func (h *Hub) profile(c *conn, s *session) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	h.mu.Lock()
	aid := s.accountID
	h.mu.Unlock()
	if aid == 0 {
		h.sendErr(c, "guest", "profil réservé aux comptes")
		return
	}
	a, err := h.store.AccountByID(aid)
	if err != nil {
		h.sendErr(c, "no_account", "compte introuvable")
		return
	}
	st, err := h.store.Stats(aid)
	if err != nil {
		slog.Error("stats", "err", err)
		h.sendErr(c, "store_err", "stats indisponibles")
		return
	}
	h.deliver(c, protocol.Envelope{Type: "profile", Data: protocol.ProfileInfo{
		Account: protocol.AccountInfo{ID: a.ID, Pseudo: a.Pseudo, Email: a.Email, Avatar: a.HasAvatar, AvatarKey: a.AvatarKey, Admin: a.Admin},
		Stats: protocol.StatsInfo{
			Games: st.Games, Wins: st.Wins, Podiums: st.Podiums,
			DiceLost: st.DiceLost, Calzas: st.Calzas, Elo: st.Elo,
			Places: st.Places,
		},
	}})
}

// ---- argon2id (format PHC : $argon2id$v=19$m=..,t=..,p=..$salt$hash) ----

const (
	argonTime    = 2
	argonMemory  = 64 * 1024 // 64 Mio
	argonThreads = 2
	argonKeyLen  = 32
	argonSaltLen = 16
)

// dummyPassHash : hash argon2id valide comparé quand le compte cherché
// n'existe pas — uniformise le temps de login (audit : oracle d'énumération).
var dummyPassHash = hashPass("!timing-oracle-dummy!")

func hashPass(pass string) string {
	salt := make([]byte, argonSaltLen)
	_, _ = rand.Read(salt)
	key := argon2.IDKey([]byte(pass), salt, argonTime, argonMemory, argonThreads, argonKeyLen)
	return fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=%d$%s$%s",
		argon2.Version, argonMemory, argonTime, argonThreads,
		base64.RawStdEncoding.EncodeToString(salt),
		base64.RawStdEncoding.EncodeToString(key))
}

func checkPass(encoded, pass string) bool {
	parts := strings.Split(encoded, "$")
	if len(parts) != 6 || parts[1] != "argon2id" {
		return false
	}
	var mem, tm, th uint32
	if _, err := fmt.Sscanf(parts[3], "m=%d,t=%d,p=%d", &mem, &tm, &th); err != nil {
		return false
	}
	salt, err := base64.RawStdEncoding.DecodeString(parts[4])
	if err != nil {
		return false
	}
	want, err := base64.RawStdEncoding.DecodeString(parts[5])
	if err != nil {
		return false
	}
	got := argon2.IDKey([]byte(pass), salt, tm, mem, uint8(th), uint32(len(want)))
	return subtle.ConstantTimeCompare(got, want) == 1
}
