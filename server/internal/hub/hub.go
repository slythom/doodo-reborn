// Package hub gère les connexions WebSocket, le routage des commandes vers
// les rooms, le lobby et le matchmaking (specs_techniques §5, specs §3-4).
//
// Modèle : une goroutine lecteur + une goroutine écrivain par connexion ;
// chaque room possède son état sous son propre mutex. Les rooms émettent des
// protocol.Envelope adressés à des member IDs (token invité pour les humains).
package hub

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"regexp"
	"runtime/debug"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"

	"github.com/coder/websocket"

	"doodo/internal/game"
	"doodo/internal/protocol"
	"doodo/internal/room"
	"doodo/internal/store"
)

const (
	writeTimeout = 10 * time.Second
	sendBuffer   = 32
	// §3.1 : code salle — A-Z2-9 privé de I/O/0/1, insensible à la casse.
	codeAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	codeLen      = 6

	matchmakeSize    = 6                // cible joueurs
	matchmakeTimeout = 60 * time.Second // remplissage bots auto (§3.3)
	sessionIdleTTL   = 30 * time.Minute // GC janitor : sans conn ni salle
	metaTTL          = 30 * time.Second // fraîcheur du badge compte en jeu
)

// session identifie un client authentifié par son jeton invité.
type session struct {
	token     atomic.Value // string — mutable au logout (rotation), jamais nil après newSession
	name      string
	room      *room.Room
	member    *room.Member
	accountID int64     // 0 = invité (§2.1) — compte lié au jeton sinon
	admin     bool      // compte admin (§4.5) — copié sur Member.Admin
	atime     time.Time // dernier signal de vie — GC des sessions orphelines
	// Cache du badge de statut (§2.3) : évite un MiniStats SQLite par
	// joueur et par broadcast dans emit (audit #5).
	metaGames, metaWins int
	metaAvatar          bool
	metaAvatarKey       string
	metaAt              time.Time
}

func newSession(token string) *session {
	s := &session{}
	s.setToken(token)
	return s
}

func (s *session) tokenString() string {
	if v := s.token.Load(); v != nil {
		return v.(string)
	}
	return ""
}

func (s *session) setToken(token string) {
	s.token.Store(token)
}

// resetMetaLocked invalide les métadonnées compte cachées pour les vues —
// appelée sous h.mu quand l'accountID change (login/register/logout). Sans
// ça, le TTL de 30 s recyclerait stats/avatar_key du compte précédent.
func (s *session) resetMetaLocked() {
	s.metaGames, s.metaWins = 0, 0
	s.metaAvatar, s.metaAvatarKey = false, ""
	s.metaAt = time.Time{}
}

// conn est une connexion WS active, adressable par le token de sa session.
type conn struct {
	ws   *websocket.Conn
	send chan []byte
	done chan struct{}
	ip   string // IP cliente (X-Forwarded-For via Caddy, sinon RemoteAddr)
}

type Hub struct {
	mu       sync.Mutex
	rooms    map[string]*room.Room // code -> room
	sessions map[string]*session   // token -> session
	conns    map[string]*conn      // token -> conn
	queue    []*session            // file matchmaking
	queueTmr *time.Timer
	store    *store.Store // persistance v1 (nil = sans DB, tests)
}

func New(s *store.Store) *Hub {
	h := &Hub{
		rooms:    map[string]*room.Room{},
		sessions: map[string]*session{},
		conns:    map[string]*conn{},
		store:    s,
	}
	go h.janitor()
	return h
}

// janitor balaie périodiquement les sessions orphelines : ni connexion
// vivante ni salle — la map grossirait sinon à chaque hello (audit #12).
// Le jeton reste en auth_tokens : un client qui revient est ré-adopté.
func (h *Hub) janitor() {
	ticker := time.NewTicker(10 * time.Minute)
	defer ticker.Stop()
	for range ticker.C {
		cut := time.Now().Add(-sessionIdleTTL)
		h.mu.Lock()
		for tok, s := range h.sessions {
			if h.conns[tok] == nil && s.room == nil && s.atime.Before(cut) {
				delete(h.sessions, tok)
			}
		}
		h.mu.Unlock()
	}
}

// ---- HTTP ----

func (h *Hub) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /ws", h.serveWS)
	// Plus de POST /avatar ni GET /avatars/{key} : migration v7 — les
	// avatars sont un catalogue prédéfini embarqué dans le client (UGC
	// Play Store : zéro image uploadée à modérer).
	mux.HandleFunc("GET /join/{code}", h.joinPage)
	mux.HandleFunc("GET /privacy", h.privacyPage)
	mux.HandleFunc("GET /delete-account", h.deleteAccountPage)
	mux.HandleFunc("POST /delete-account", h.deleteAccountPost)
	mux.HandleFunc("GET /doodo.apk", h.apkServe)
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})
	return mux
}

func (h *Hub) serveWS(w http.ResponseWriter, r *http.Request) {
	ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{
		// Les clients natifs (Godot) n'envoient pas d'en-tête Origin et
		// passent toujours ; seules les origines de notre domaine sont
		// admises pour les clients navigateur (audit #10).
		OriginPatterns: []string{"doodo.sylvainthomas.fr", "*.sylvainthomas.fr", "localhost", "127.0.0.1"},
	})
	if err != nil {
		slog.Warn("ws accept", "err", err)
		return
	}
	c := &conn{ws: ws, send: make(chan []byte, sendBuffer), done: make(chan struct{}), ip: clientIP(r)}
	go h.writePump(c)
	go h.pingPump(c)
	h.readPump(r.Context(), c)
}

// ---- Pumps ----

func (h *Hub) writePump(c *conn) {
	for {
		select {
		case buf := <-c.send:
			ctx, cancel := context.WithTimeout(context.Background(), writeTimeout)
			err := c.ws.Write(ctx, websocket.MessageText, buf)
			cancel()
			if err != nil {
				return
			}
		case <-c.done:
			return
		}
	}
}

// pingPump garde la socket vivante par un ping WS toutes les 25 s (#29) :
// les NAT mobiles/4G coupent les connexions idle (~60-120 s) sinon. Un
// ping en échec ferme la conn pour réveiller readPump au plus vite.
func (h *Hub) pingPump(c *conn) {
	t := time.NewTicker(25 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-t.C:
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			err := c.ws.Ping(ctx)
			cancel()
			if err != nil {
				slog.Warn("keep-alive ping échoué — conn fermée", "err", err)
				_ = c.ws.Close(websocket.StatusInternalError, "ping timeout")
				return
			}
			slog.Debug("keep-alive ping ok")
		case <-c.done:
			return
		}
	}
}

func (h *Hub) readPump(ctx context.Context, c *conn) {
	var sess *session
	defer func() {
		// Un panic dans hello/dispatch ne doit jamais emporter le process :
		// la connexion meurt, les autres survivent (audit #3/#6).
		if p := recover(); p != nil {
			slog.Error("panic dans readPump", "panic", p, "stack", string(debug.Stack()))
			h.onClose(c, sess)
		}
		_ = c.ws.Close(websocket.StatusNormalClosure, "bye")
		close(c.done)
	}()
	// Premier message obligatoire : hello (token + pseudo).
	for {
		_, data, err := c.ws.Read(ctx)
		if err != nil {
			h.onClose(c, sess)
			return
		}
		var msg protocol.ClientMsg
		if err := json.Unmarshal(data, &msg); err != nil {
			h.sendErr(c, "bad_json", "message JSON invalide")
			continue
		}
		if sess == nil {
			if msg.Type != "hello" {
				h.sendErr(c, "hello_first", "premier message attendu: hello")
				continue
			}
			sess = h.hello(c, msg)
			continue
		}
		h.dispatch(c, sess, msg)
	}
}

// ---- Dispatch ----

func (h *Hub) dispatch(c *conn, s *session, m protocol.ClientMsg) {
	h.mu.Lock()
	s.atime = time.Now()
	h.mu.Unlock()
	switch m.Type {
	case "create":
		h.createRoom(c, s, m)
	case "join":
		h.joinRoom(c, s, m)
	case "quick":
		h.quickMatch(c, s)
	case "launch":
		h.roomCall(c, s, func(r *room.Room) error { return r.Launch(s.tokenString()) })
	case "add_bot":
		h.roomCall(c, s, func(r *room.Room) error {
			_, err := r.AddBot(s.tokenString())
			return err
		})
	case "remove_bot":
		h.roomCall(c, s, func(r *room.Room) error { return r.RemoveBot(s.tokenString(), m.Target) })
	case "kick":
		h.roomCall(c, s, func(r *room.Room) error { return r.Kick(s.tokenString(), m.Target) })
	case "set_scene":
		h.roomCall(c, s, func(r *room.Room) error { return r.SetScene(s.tokenString(), m.Scene) })
	case "set_options":
		h.roomCall(c, s, func(r *room.Room) error { return r.SetOptions(s.tokenString(), m.Options) })
	case "god_dice":
		h.roomCall(c, s, func(r *room.Room) error { return r.GodDice(s.tokenString(), m.Dice) })
	// Pouvoirs admin (§4.5) — chaque action est journalisée. refreshAdmin
	// relit le flag en DB : une démotion par la CLI prend effet sans
	// attendre la reconnexion (audit #14).
	case "admin_dice":
		if h.refreshAdmin(s) {
			slog.Info("admin", "action", "dice", "seat", m.Seat, "dice", m.Dice, "by", s.name)
		}
		h.roomCall(c, s, func(r *room.Room) error { return r.AdminDice(s.tokenString(), m.Seat, m.Dice) })
	case "admin_kick":
		if h.refreshAdmin(s) {
			slog.Info("admin", "action", "kick", "target", m.Target, "by", s.name)
		}
		h.roomCall(c, s, func(r *room.Room) error { return r.AdminKick(s.tokenString(), m.Target) })
	case "admin_resolve":
		if h.refreshAdmin(s) {
			slog.Info("admin", "action", "resolve", "by", s.name)
		}
		h.roomCall(c, s, func(r *room.Room) error { return r.AdminResolve(s.tokenString()) })
	case "admin_end":
		if h.refreshAdmin(s) {
			slog.Info("admin", "action", "end", "by", s.name)
		}
		h.mu.Lock()
		r := s.room
		h.mu.Unlock()
		if r != nil && r.AdminEnd(s.tokenString()) {
			h.destroyRoom(r)
		}
	case "rematch":
		h.roomCall(c, s, func(r *room.Room) error { return r.Rematch(s.tokenString()) })
	case "action":
		h.gameAction(c, s, m)
	case "chat":
		if s.room != nil {
			s.room.Chat(s.tokenString(), m.Text)
		}
	case "emote":
		if s.room != nil {
			s.room.Emote(s.tokenString(), m.Target, m.Text)
		}
	case "report":
		h.report(c, s, m)
	case "list_rooms":
		h.listRooms(c)
	case "register":
		h.register(c, s, m)
	case "login":
		h.login(c, s, m)
	case "logout":
		h.logout(c, s)
	case "delete_account":
		h.deleteAccount(c, s, m)
	case "profile":
		h.profile(c, s)
	case "set_avatar":
		h.setAvatar(c, s, m)
	case "friend_add":
		h.friendAdd(c, s, m)
	case "friend_accept":
		h.friendAccept(c, s, m)
	case "friend_remove":
		h.friendRemove(c, s, m)
	case "friend_list":
		h.friendList(c, s)
	case "friend_invite":
		h.friendInvite(c, s, m)
	case "leave":
		h.leave(s)
	case "hello":
		// Idempotent : re-welcome + resync room_state (retour au menu,
		// snapshot perdu côté client…). Le token de session est conservé.
		if s.room != nil && s.member != nil {
			s.room.Reconnected(s.member)
		}
		h.deliver(c, protocol.Envelope{Type: "welcome", Data: h.welcomeFor(s)})
	default:
		h.sendErr(c, "unknown_type", "type de message inconnu: "+m.Type)
	}
}

func (h *Hub) gameAction(c *conn, s *session, m protocol.ClientMsg) {
	var a game.Action
	switch m.Action {
	case "bid":
		a = game.Action{Type: game.ActionBid, Bid: game.Bid{Quantity: m.Quantity, Value: m.Value}}
	case "dudo":
		a = game.Action{Type: game.ActionDudo}
	case "calza":
		a = game.Action{Type: game.ActionCalza}
	case "steal":
		a = game.Action{Type: game.ActionSteal, Target: m.Seat}
	default:
		h.sendErr(c, "bad_action", "action inconnue: "+m.Action)
		return
	}
	h.roomCall(c, s, func(r *room.Room) error { return r.Act(s.tokenString(), a) })
}

// ---- Sessions / rooms ----

func (h *Hub) hello(c *conn, m protocol.ClientMsg) *session {
	token := m.Token
	// Un jeton n'est adopté que s'il a été émis par le serveur et qu'il
	// est encore connu — sinon le client pourrait choisir n'importe quel
	// identifiant : collision avec un bot:N, bannissement contourné
	// (r.kicked est clé par id), oracle sur les tokens existants.
	if !tokenRe.MatchString(token) {
		token = ""
	}
	if token != "" {
		h.mu.Lock()
		_, known := h.sessions[token]
		h.mu.Unlock()
		if !known && (h.store == nil || !h.store.TokenExists(token)) {
			token = ""
		}
	}
	name := cleanName(m.Name)
	if name == "" {
		name = "invité"
	}
	// Durcissement des collisions de jetons (§5) : un jeton déjà associé
	// à une conn vivante n'est pas volé — le nouvel arrivant (autre
	// device, instance partageant la session.cfg) reçoit un jeton neuf.
	// Une conn zombie (socket morte pas encore détectée, ping sans
	// réponse) cède la place : c'est le cas normal de la reconnexion.
	var zombie *conn
	if token != "" {
		h.mu.Lock()
		old := h.conns[token]
		h.mu.Unlock()
		if old != nil && old != c {
			if h.connAlive(old) {
				token = newToken()
			} else {
				zombie = old
			}
		}
	}
	if token == "" {
		token = newToken()
	}

	h.mu.Lock()
	// La conn zombie a pu être remplacée pendant le ping : si le jeton
	// est désormais occupé par une AUTRE conn, on ne la vole pas non plus.
	if zombie != nil {
		if cur := h.conns[token]; cur != nil && cur != zombie {
			zombie = nil
			token = newToken()
		}
	}
	s := h.sessions[token]
	if s == nil {
		s = newSession(token)
		h.sessions[token] = s
	}
	h.mu.Unlock()

	// Persistance : le jeton entre en base (idempotent) et le compte lié
	// est chargé — un invité converti retrouve son compte à chaque hello.
	var accountID int64
	var admin bool
	if h.store != nil {
		if err := h.store.UpsertToken(token); err != nil {
			slog.Error("store UpsertToken", "err", err)
		}
		if id, err := h.store.TokenAccount(token); err == nil {
			accountID = id
		}
	}
	// §2.1 : un pseudo réservé par un AUTRE compte est refusé, avec une
	// suggestion alternative — le client redemande un hello.
	if h.store != nil {
		if taken, err := h.store.PseudoTakenByOther(name, accountID); err == nil && taken {
			h.deliver(c, protocol.Envelope{Type: "error", Data: protocol.Error{
				Code:    "name_taken",
				Message: "pseudo réservé par un compte — suggestion: " + suggestName(name),
			}})
			return nil
		}
		// Jeton lié à un compte : le pseudo du compte prime sur le nom
		// du hello — sinon n'importe quelle session pourrait jouer sous
		// un autre nom alors que le compte réserve le sien.
		if accountID != 0 {
			if a, err := h.store.AccountByID(accountID); err == nil {
				name = a.Pseudo
				admin = a.Admin
			}
		}
	}

	h.mu.Lock()
	s.name = name
	s.accountID = accountID
	s.admin = admin
	s.atime = time.Now()
	if s.member != nil {
		s.member.Name = name
		s.member.Admin = admin
	}
	h.conns[token] = c
	h.mu.Unlock()

	// Prise de relais : la conn zombie est refermée APRÈS l'enregistrement
	// de la nouvelle — la garde de onClose ignore alors sa fermeture.
	if zombie != nil {
		_ = zombie.ws.Close(websocket.StatusPolicyViolation, "session reprise")
	}
	// Reconnexion : si le membre existe encore dans une room, on le réintègre.
	h.mu.Lock()
	rm, mm := s.room, s.member
	h.mu.Unlock()
	if rm != nil && mm != nil {
		rm.Reconnected(mm)
	}
	h.deliver(c, protocol.Envelope{Type: "welcome", Data: h.welcomeFor(s)})
	slog.Info("hello", "name", name, "rejoin", rm != nil)
	return s
}

// welcomeFor construit le Welcome de la session — avec l'AccountInfo
// quand le jeton est lié à un compte (§2.2).
func (h *Hub) welcomeFor(s *session) protocol.Welcome {
	h.mu.Lock()
	aid := s.accountID
	h.mu.Unlock()
	w := protocol.Welcome{Token: s.tokenString(), Name: s.name, Proto: protocol.ProtoVersion}
	if aid != 0 && h.store != nil {
		if a, err := h.store.AccountByID(aid); err == nil {
			w.Account = &protocol.AccountInfo{ID: a.ID, Pseudo: a.Pseudo, Email: a.Email, Avatar: a.HasAvatar, AvatarKey: a.AvatarKey, Admin: a.Admin}
		}
	}
	return w
}

// connAlive sonde la conn par un ping WS (2 s max) : réponse = conn
// vivante ; échec ou timeout = socket zombie (morte sans que readPump
// l'ait encore détecté — la détection TCP seule prend du temps).
func (h *Hub) connAlive(c *conn) bool {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	return c.ws.Ping(ctx) == nil
}

func (h *Hub) createRoom(c *conn, s *session, m protocol.ClientMsg) {
	h.leave(s) // une session ne vit que dans une salle à la fois
	opts := protocol.Options{
		Game:           game.DefaultOptions(),
		TimerSeconds:   30,
		MaxPlayers:     6,
		BotReplacement: true,
		Spectators:     true,
		Public:         m.Public,
	}
	if m.Options != nil {
		opts = *m.Options
		opts.Public = m.Public
	}
	if opts.Public {
		opts.GodMode = false // le mode dieu exige une salle privée (§4.5)
	}
	code := h.newCode()
	member := &room.Member{ID: s.tokenString(), Name: s.name, Admin: s.admin}
	r := room.New(code, member, opts, nil, h.emit, func(d time.Duration, f func()) interface{ Stop() bool } {
		return time.AfterFunc(d, f)
	})
	r.OnEnd = h.persistGame
	h.mu.Lock()
	h.rooms[code] = r
	h.mu.Unlock()
	if !h.joinSession(s, r, member) {
		// Course avec le matchmaking : la session est ailleurs — la salle
		// fraîche est vide de fait, on la détruit plutôt que laisser un
		// créateur fantôme.
		h.destroyRoom(r)
		return
	}
	slog.Info("room créée", "code", code, "par", s.name)
}

func (h *Hub) joinRoom(c *conn, s *session, m protocol.ClientMsg) {
	h.mu.Lock()
	r := h.rooms[m.Code]
	h.mu.Unlock()
	if r == nil {
		h.sendErr(c, "no_room", "code inconnu: "+m.Code)
		return
	}
	if s.room == r {
		return // déjà dedans
	}
	h.leave(s)
	member := &room.Member{ID: s.tokenString(), Name: s.name, Admin: s.admin}
	if err := r.Join(member); err != nil {
		h.sendErr(c, "join_failed", err.Error())
		return
	}
	if !h.joinSession(s, r, member) {
		// Course avec le matchmaking : déjà dans une autre salle — on
		// retire proprement le membre plutôt que laisser un fantôme.
		if r.Leave(s.tokenString()) {
			h.destroyRoom(r)
		}
	}
}

// joinSession attache la session à la room — compare-and-swap : si la
// session a rejoint une AUTRE salle entre-temps (course avec le drain de
// la file matchmaking, audit bis #2), on refuse plutôt qu'écraser son
// appartenance, sinon le membre de l'ancienne salle devient un fantôme
// connecté à jamais (humanCount ne descend plus, salle immortelle).
func (h *Hub) joinSession(s *session, r *room.Room, member *room.Member) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if s.room != nil && s.room != r {
		return false
	}
	s.room = r
	s.member = member
	return true
}

// leave = abandon volontaire / départ de la salle. Retire aussi la session
// de la file matchmaking : créer/rejoindre une salle (ou « leave » nu)
// annule l'attente — sinon la session était matchée en fantôme depuis la
// file alors qu'elle joue ailleurs (audit bis #2).
func (h *Hub) leave(s *session) {
	h.mu.Lock()
	h.dequeueLocked(s)
	r := s.room
	h.mu.Unlock()
	if r == nil {
		return
	}
	if r.Leave(s.tokenString()) {
		h.destroyRoom(r)
	}
	h.mu.Lock()
	s.room = nil
	s.member = nil
	h.mu.Unlock()
}

// onClose : la connexion tombe — grace period côté room (≠ leave volontaire).
// Garde : si conns[token] pointe désormais sur une AUTRE conn (reprise de
// session par un client reconnecté), cette fermeture n'y touche pas (§5).
func (h *Hub) onClose(c *conn, s *session) {
	if s == nil {
		return
	}
	h.mu.Lock()
	if h.conns[s.tokenString()] != c {
		h.mu.Unlock()
		return
	}
	delete(h.conns, s.tokenString())
	h.dequeueLocked(s) // un déconnecté ne doit pas être matché (audit bis #2)
	r := s.room
	h.mu.Unlock()
	if r != nil {
		r.Disconnected(s.tokenString())
	}
}

func (h *Hub) destroyRoom(r *room.Room) {
	r.Close() // fige timers/bots — sinon la salle fantôme continue d'émettre
	h.mu.Lock()
	for code, rr := range h.rooms {
		if rr == r {
			delete(h.rooms, code)
		}
	}
	// détache les sessions pointant sur cette room
	for _, s := range h.sessions {
		if s.room == r {
			s.room = nil
			s.member = nil
		}
	}
	h.mu.Unlock()
}

// listRooms répond à la demande de lobby public (§3.2) : tables publiques
// joignables (« En attente ») ou observables (« En cours », si l'option
// spectateurs est active). Tri par code pour un ordre stable.
func (h *Hub) listRooms(c *conn) {
	h.mu.Lock()
	rooms := make([]*room.Room, 0, len(h.rooms))
	for _, r := range h.rooms {
		rooms = append(rooms, r)
	}
	h.mu.Unlock()
	var list []protocol.RoomSummary
	for _, r := range rooms {
		sum := r.Summary()
		if !sum.Options.Public {
			continue
		}
		if sum.State == "lobby" || (sum.State == "playing" && sum.Options.Spectators) {
			list = append(list, sum)
		}
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Code < list[j].Code })
	slog.Info("room list", "rooms", list)
	h.deliver(c, protocol.Envelope{Type: "room_list", Data: protocol.RoomList{Rooms: list}})
	slog.Info("delivered room list", "rooms", list)
}

// report enregistre un signalement de chat (politique UGC du Play
// Store). Le message cité est tronqué, la cible doit être un membre de
// la salle du plaignant, et le throttle IP est partagé avec l'auth —
// un plaignant qui spamme épuise aussi son quota de login.
func (h *Hub) report(c *conn, s *session, m protocol.ClientMsg) {
	if !throttle(c.ip) {
		h.sendErr(c, "throttled", "trop de tentatives, réessaie plus tard")
		return
	}
	r := s.room
	if r == nil {
		h.sendErr(c, "no_room", "aucune salle")
		return
	}
	target := strings.TrimSpace(m.Target)
	if target == "" || !r.HasName(target) {
		h.sendErr(c, "bad_target", "joueur introuvable à cette table")
		return
	}
	text := strings.TrimSpace(m.Text)
	if text == "" {
		h.sendErr(c, "empty", "rien à signaler")
		return
	}
	if len(text) > 300 {
		text = text[:300]
	}
	if err := h.store.AddReport(s.name, target, text, r.Code); err != nil {
		slog.Error("report", "err", err)
		h.sendErr(c, "internal", "signalement impossible")
		return
	}
	slog.Info("report", "from", s.name, "target", target, "room", r.Code, "ip", c.ip)
	h.deliver(c, protocol.Envelope{Type: "notice", Data: protocol.Notice{
		Kind: "info", Text: "signalement envoyé",
	}})
}

// ---- Matchmaking (§3.3) ----

func (h *Hub) quickMatch(c *conn, s *session) {
	var queued []queuedPlayer
	h.mu.Lock()
	if s.room != nil {
		h.mu.Unlock()
		h.sendErr(c, "already_in_room", "déjà dans une salle")
		return
	}
	for _, q := range h.queue {
		if q == s {
			h.mu.Unlock()
			return // déjà en file
		}
	}
	h.queue = append(h.queue, s)
	if len(h.queue) == 1 {
		h.queueTmr = time.AfterFunc(matchmakeTimeout, h.matchmakeTimeout)
	}
	if len(h.queue) >= matchmakeSize {
		queued = h.drainQueueLocked()
	}
	h.mu.Unlock()
	h.matchmake(queued)
}

// matchmakeTimeout : 60 s sans 6 joueurs → remplissage automatique par bots.
func (h *Hub) matchmakeTimeout() {
	h.mu.Lock()
	queued := h.drainQueueLocked()
	h.mu.Unlock()
	h.matchmake(queued)
}

// queuedPlayer : snapshot d'une session en file — les champs session sont
// copiés sous verrou car name/admin peuvent changer (hello/login).
type queuedPlayer struct {
	sess  *session
	token string
	name  string
	admin bool
}

// dequeueLocked retire une session de la file matchmaking — appelée sous
// h.mu. File vidée → timer stoppé (il sera réarmé à la prochaine entrée).
func (h *Hub) dequeueLocked(s *session) {
	for i, q := range h.queue {
		if q == s {
			h.queue = append(h.queue[:i], h.queue[i+1:]...)
			break
		}
	}
	if len(h.queue) == 0 && h.queueTmr != nil {
		h.queueTmr.Stop()
		h.queueTmr = nil
	}
}

// drainQueueLocked vide la file et stoppe son timer — appelée sous h.mu.
// La construction de la salle se fait ensuite SANS le verrou : room.New
// émet des vues qui reprennent h.mu via emit — tenir le verrou ici était
// un deadlock garanti (audit #4).
func (h *Hub) drainQueueLocked() []queuedPlayer {
	if h.queueTmr != nil {
		h.queueTmr.Stop()
		h.queueTmr = nil
	}
	queued := make([]queuedPlayer, 0, len(h.queue))
	for _, s := range h.queue {
		queued = append(queued, queuedPlayer{sess: s, token: s.tokenString(), name: s.name, admin: s.admin})
	}
	h.queue = h.queue[:0]
	return queued
}

// matchmake construit la salle sans tenir h.mu — émissions, joins et
// lancement reprennent le verrou ponctuellement via emit/joinSession.
func (h *Hub) matchmake(queued []queuedPlayer) {
	if len(queued) == 0 {
		return
	}
	opts := protocol.Options{ // options standard (§3.3)
		Game:           game.DefaultOptions(),
		TimerSeconds:   30,
		MaxPlayers:     6,
		BotReplacement: true,
		Spectators:     true,
		Public:         true,
	}
	// Filtre les entrées devenues invalides depuis la mise en file —
	// déconnectées (un fantôme compte comme humain connecté à jamais :
	// humanCount ne descend plus, la salle devient immortelle) ou déjà
	// dans une salle. La TÊTE de file est filtrée comme les autres :
	// elle ne l'était pas avant (audit bis #2).
	var avail []queuedPlayer
	for _, q := range queued {
		h.mu.Lock()
		ok := q.sess.room == nil && h.conns[q.token] != nil
		h.mu.Unlock()
		if ok {
			avail = append(avail, q)
		}
	}
	if len(avail) == 0 {
		return
	}
	first := avail[0]
	member := &room.Member{ID: first.token, Name: first.name, Admin: first.admin}
	r := room.New(h.newCode(), member, opts, nil, h.emit,
		func(d time.Duration, f func()) interface{ Stop() bool } { return time.AfterFunc(d, f) })
	r.OnEnd = h.persistGame
	h.mu.Lock()
	h.rooms[r.Code] = r
	h.mu.Unlock()
	if !h.joinSession(first.sess, r, member) {
		h.destroyRoom(r) // la tête a rejoint une autre salle entre-temps
		return
	}

	for _, q := range avail[1:] {
		m := &room.Member{ID: q.token, Name: q.name, Admin: q.admin}
		if err := r.Join(m); err != nil {
			continue
		}
		if !h.joinSession(q.sess, r, m) {
			// Rejoint une autre salle entre le filtre et ici : on retire
			// le membre plutôt que laisser un fantôme dans la partie.
			r.Leave(q.token)
		}
	}
	// Remplissage bots jusqu'à 6.
	for len(r.Members()) < matchmakeSize {
		if _, err := r.AddBot(first.token); err != nil {
			break
		}
	}
	_ = r.Launch(first.token)
	slog.Info("matchmaking : partie lancée", "code", r.Code)
}

// ---- Émission ----

// emit est injectée dans chaque room : to = member IDs, vide = broadcast
// à tous les membres de la room. Deux phases pour ne jamais faire de
// requête SQLite ni de marshal sous h.mu (audit #5 : un MiniStats lent
// sous le verrou gelait tous les broadcasts — sérialisation DoS).
func (h *Hub) emit(to []string, env protocol.Envelope) {
	// Phase sous verrou : sessions → comptes, conns cibles — que du lookup.
	var stale []*session
	h.mu.Lock()
	if h.store != nil && env.Type == "room_state" {
		if v, ok := env.Data.(*protocol.View); ok {
			for i := range v.Players {
				p := &v.Players[i]
				if p.Bot {
					continue
				}
				s := h.sessions[p.MemberID]
				if s == nil || s.accountID == 0 {
					continue
				}
				p.Account = s.accountID
				if time.Since(s.metaAt) < metaTTL {
					p.Avatar, p.AvatarKey, p.Games, p.Wins = s.metaAvatar, s.metaAvatarKey, s.metaGames, s.metaWins
				} else {
					stale = append(stale, s)
				}
			}
		}
	}
	targets := make([]*conn, 0, len(to))
	for _, id := range to {
		if c := h.conns[id]; c != nil {
			targets = append(targets, c)
		}
	}
	h.mu.Unlock()

	// Phase hors verrous hub : stats des comptes au cache périmé — mis à
	// jour dans la session puis recopiés dans la vue (mutation sûre : la
	// vue est propre au destinataire).
	if v, ok := env.Data.(*protocol.View); ok && len(stale) > 0 {
		done := map[int64]bool{}
		for _, s := range stale {
			h.mu.Lock()
			aid := s.accountID
			h.mu.Unlock()
			if aid == 0 || done[aid] {
				continue
			}
			done[aid] = true
			g, w, av, key, err := h.store.MiniStats(aid)
			if err != nil {
				continue
			}
			h.mu.Lock()
			s.metaGames, s.metaWins, s.metaAvatar, s.metaAvatarKey, s.metaAt = g, w, av, key, time.Now()
			h.mu.Unlock()
			for i := range v.Players {
				if v.Players[i].Account == aid {
					v.Players[i].Avatar, v.Players[i].AvatarKey, v.Players[i].Games, v.Players[i].Wins = av, key, g, w
				}
			}
		}
	}
	buf, err := json.Marshal(env)
	if err != nil {
		slog.Error("marshal", "err", err)
		return
	}
	for _, c := range targets {
		select {
		case c.send <- buf:
		default: // client lent : on drop (le snapshot suivant rattrapera)
		}
	}
}

func (h *Hub) deliver(c *conn, env protocol.Envelope) {
	buf, err := json.Marshal(env)
	if err != nil {
		return
	}
	select {
	case c.send <- buf:
	default:
	}
}

func (h *Hub) sendErr(c *conn, code, message string) {
	h.deliver(c, protocol.Envelope{Type: "error", Data: protocol.Error{Code: code, Message: message}})
}

func (h *Hub) roomCall(c *conn, s *session, f func(*room.Room) error) {
	h.mu.Lock()
	r := s.room
	h.mu.Unlock()
	if r == nil {
		h.sendErr(c, "no_room", "pas dans une salle")
		return
	}
	if err := f(r); err != nil {
		h.sendErr(c, "rejected", err.Error())
	}
}

// refreshAdmin relit le flag admin du compte lié et le propage à la
// session et au membre — retourne le flag frais (audit #14 : la démotion
// n'attend plus une reconnexion).
func (h *Hub) refreshAdmin(s *session) bool {
	if h.store == nil {
		h.mu.Lock()
		adm := s.admin
		h.mu.Unlock()
		return adm
	}
	h.mu.Lock()
	aid := s.accountID
	h.mu.Unlock()
	if aid == 0 {
		return false
	}
	a, err := h.store.AccountByID(aid)
	if err != nil || a == nil {
		return false
	}
	h.mu.Lock()
	s.admin = a.Admin
	if s.member != nil {
		s.member.Admin = a.Admin
	}
	h.mu.Unlock()
	return a.Admin
}

// persistGame traduit l'EndRecord de la room en écriture SQLite — async :
// le hook est appelé sous room.mu, l'écriture ne doit pas le retenir.
func (h *Hub) persistGame(rec room.EndRecord) {
	if h.store == nil {
		return
	}
	go func() {
		g := store.GameRecord{
			StartedAt: rec.StartedAt,
			EndedAt:   rec.EndedAt,
			Ranked:    rec.Ranked,
			Scene:     rec.Scene,
			Seats:     rec.Seats,
		}
		for _, p := range rec.Players {
			g.Players = append(g.Players, store.Participation{
				Token: p.Token, Pseudo: p.Pseudo, Placement: p.Placement,
				DiceLost: p.DiceLost, Calzas: p.Calzas,
			})
		}
		if err := h.store.RecordGame(g); err != nil {
			slog.Error("persistGame", "err", err)
		}
		// Invalide le cache de badge des participants — la prochaine vue
		// reflétera immédiatement les nouvelles stats.
		h.mu.Lock()
		for _, p := range rec.Players {
			if s := h.sessions[p.Token]; s != nil {
				s.metaAt = time.Time{}
			}
		}
		h.mu.Unlock()
	}()
}

// ---- Utilitaires ----

// clientIP : l'IP réelle du client pour le throttle auth (audit #6).
// X-Forwarded-For n'est honoré que si le pair direct est loopback (le
// reverse proxy local) : sinon un client qui joint le port directement
// pourrait forger l'en-tête à volonté. Et même derrière Caddy, c'est le
// DERNIER saut qui compte — le proxy ajoute l'IP du client à droite
// (httputil.ReverseProxy), tout ce qui précède est fourni par le client
// et forgeable (audit 2026-12-11 bis #1 : leftmost = bypass du throttle).
func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	if host != "127.0.0.1" && host != "::1" {
		return host
	}
	if xff := r.Header.Get("X-Forwarded-For"); xff != "" {
		parts := strings.Split(xff, ",")
		if ip := strings.TrimSpace(parts[len(parts)-1]); ip != "" {
			return ip
		}
	}
	return host
}

// suggestName propose un pseudo de rechange (§2.1) : base + 2 chiffres.
func suggestName(base string) string {
	var b [1]byte
	_, _ = rand.Read(b[:])
	return fmt.Sprintf("%s%d", base, 10+int(b[0])%90)
}

func newToken() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

// tokenRe : le format exact produit par newToken — 32 hexadécimaux.
var tokenRe = regexp.MustCompile(`^[a-f0-9]{32}$`)

// cleanName assainit un pseudo client : caractères de contrôle retirés
// (injection dans les logs, json struct loggué avec %+v) et 32 runes max.
func cleanName(s string) string {
	rs := []rune(strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, s))
	if len(rs) > 32 {
		rs = rs[:32]
	}
	return string(rs)
}

func (h *Hub) newCode() string {
	for {
		b := make([]byte, codeLen)
		_, _ = rand.Read(b)
		code := make([]byte, codeLen)
		for i := range code {
			code[i] = codeAlphabet[int(b[i])%len(codeAlphabet)]
		}
		s := string(code)
		h.mu.Lock()
		_, taken := h.rooms[s]
		h.mu.Unlock()
		if !taken {
			return s
		}
	}
}
