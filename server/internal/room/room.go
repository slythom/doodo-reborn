// Package room gère le cycle de vie d'une table : salle d'attente, partie,
// reconnexions, bots, spectateurs et timer par action (specs §3-4).
//
// Toutes les méthodes publiques sont sérialisées par un mutex ; la room émet
// des protocol.Envelope via la fonction Emit injectée (nil to = broadcast à
// tous les membres connectés). Le temps est injecté via TimerFunc pour
// permettre des tests déterministes.
package room

import (
	crand "crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"math/rand/v2"
	"sync"
	"time"

	"doodo/internal/bot"
	"doodo/internal/game"
	"doodo/internal/protocol"
)

var (
	ErrNotHost        = errors.New("room: action réservée à l'hôte")
	ErrNotEnough      = errors.New("room: il faut au moins 2 participants (bots compris)")
	ErrAlreadyStarted = errors.New("room: la partie a déjà commencé")
	ErrNotStarted     = errors.New("room: la partie n'a pas commencé")
	ErrFull           = errors.New("room: salle pleine")
	ErrKicked         = errors.New("room: vous avez été expulsé de cette table")
	ErrNoSpectators   = errors.New("room: spectateurs désactivés sur cette table")
	ErrNoSuchPlayer   = errors.New("room: joueur introuvable")
	ErrNoSuchTarget   = errors.New("room: cible introuvable")
	ErrPlayersOnly    = errors.New("room: action réservée aux joueurs")
	ErrCannotKickSelf = errors.New("room: l'hôte ne peut pas s'expulser")
	ErrSelfDice       = errors.New("room: pour tes propres dés, active le mode dieu (salle privée)")
	ErrBadOptions     = errors.New("room: options manquantes")
	ErrTooManyPresent = errors.New("room: plus de joueurs présents que le maximum demandé")
	ErrTooLate        = errors.New("room: tirage lancé — une enchère est déjà posée")
	ErrAlreadyBid     = errors.New("room: tirage figé — tu as déjà enchéri cette manche")
	ErrNotAdmin       = errors.New("room: action réservée à un compte admin")
)

const (
	DisconnectGrace = 60 * time.Second // §4.2 : délai de reconnexion — réutilisé
	// comme grâce avant simulation quand plus aucun humain n'est connecté
	resolutionGrace = 4 * time.Second // marge du timer pendant la phase de révélation
)

type EmitFunc func(to []string, env protocol.Envelope)
type TimerFunc func(d time.Duration, f func()) interface{ Stop() bool }

type Member struct {
	ID            string
	PubID         string // identifiant opaque diffusé dans PlayerView.ID — le jeton (ID) ne doit jamais fuiter
	Name          string
	Bot           bool
	Connected     bool
	Spectator     bool // a rejoint en spectateur ou a été éliminé
	ReplacedByBot bool // humain déconnecté remplacé par un bot (reprend la main au retour)
	Admin         bool // compte admin (§4.5) : voit tous les dés + pouvoirs
	graceGen      int  // génération du délai de grâce — invalide les timers de déconnexion obsolètes
}

type Room struct {
	Code    string
	Name    string // « Table de <pseudo du créateur> »
	Opts    protocol.Options
	State   string // protocol State* — "lobby" | "playing" | "finished" | "cancelled"
	Host    string // member ID, "" si l'hôte est parti en cours de partie
	Creator string

	mu         sync.Mutex
	players    []*Member          // ordre d'arrivée en salle (ou sièges en partie)
	seats      []*Member          // index = index dans game.Players
	spectators map[string]*Member // spectateurs déclarés (option + en cours)
	kicked     map[string]bool    // bannis pour la durée de la table
	game       *game.Game
	botAI      *bot.Normal
	ranking    []int

	emit     EmitFunc
	rng      *rand.Rand
	newTimer TimerFunc

	timer      interface{ Stop() bool }
	timerGen   int
	abandonTmr interface{ Stop() bool }
	closed     bool // Close() appelée — timers stoppés, émissions ignorées
	botSeq     int
	// Échéance du timer de tour armé (humain uniquement) — exposée en
	// durée résiduelle dans la vue pour la jauge client (#22).
	turnDeadline time.Time

	// Persistance v1 (§2.3) : stats accumulées par siège pendant la
	// partie, versées dans un EndRecord à game_over via OnEnd.
	startedAt time.Time
	diceLost  map[int]int
	calzas    map[int]int
	OnEnd     func(EndRecord)
}

// Participation = le bilan d'UN joueur humain dans la partie.
type Participation struct {
	Token     string
	Pseudo    string
	Placement int // 1 = vainqueur
	DiceLost  int
	Calzas    int // calzas réussis
}

// EndRecord est l'enregistrement d'une partie terminée, remis à OnEnd.
type EndRecord struct {
	StartedAt time.Time
	EndedAt   time.Time
	Ranked    bool // false = non classée (mode dieu, règle ranked_safe:false)
	Scene     string
	Seats     int // sièges en jeu (humains + bots) — base du score ELO
	Players   []Participation
}

func New(code string, creator *Member, opts protocol.Options, rng *rand.Rand, emit EmitFunc, tf TimerFunc) *Room {
	if opts.MaxPlayers < 2 || opts.MaxPlayers > 6 {
		opts.MaxPlayers = 6
	}
	if opts.Game.DicePerPlayer == 0 {
		opts.Game = game.DefaultOptions()
	}
	opts.Scene = protocol.NormalizeScene(opts.Scene)
	if rng == nil {
		// ChaCha8 seedé par crypto/rand : les dés ne doivent pas être
		// prédictibles (audit #9 — un PRNG classique est inversible par
		// observation des tirages).
		var seed [32]byte
		_, _ = crand.Read(seed[:])
		rng = rand.New(rand.NewChaCha8(seed))
	}
	creator.Connected = true
	if creator.PubID == "" {
		creator.PubID = pubID()
	}
	r := &Room{
		Code:       code,
		Name:       "Table de " + creator.Name,
		Opts:       opts,
		State:      "lobby",
		Host:       creator.ID,
		Creator:    creator.ID,
		spectators: map[string]*Member{},
		kicked:     map[string]bool{},
		emit:       emit,
		rng:        rng,
		newTimer:   tf,
		botAI:      bot.NewNormal(rng),
	}
	r.players = append(r.players, creator)
	r.sendViewLocked(creator) // snapshot initial pour le créateur
	return r
}

// ---- Salle d'attente ----

// Join ajoute un joueur (lobby) ou un spectateur (partie en cours).
func (r *Room) Join(m *Member) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.kicked[m.ID] {
		return ErrKicked
	}
	if m.PubID == "" {
		m.PubID = pubID()
	}
	if r.State == "playing" {
		if !r.Opts.Spectators {
			return ErrNoSpectators
		}
		m.Spectator = true
		m.Connected = true
		r.spectators[m.ID] = m
		r.sendViewLocked(m)
		r.broadcastLocked()
		return nil
	}
	if r.State != "lobby" {
		return ErrAlreadyStarted
	}
	if len(r.players) >= r.Opts.MaxPlayers {
		return ErrFull
	}
	m.Connected = true
	r.players = append(r.players, m)
	r.broadcastLocked()
	return nil
}

func (r *Room) AddBot(byID string) (*Member, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if byID != r.Host {
		return nil, ErrNotHost
	}
	if r.State != "lobby" {
		return nil, ErrAlreadyStarted
	}
	if len(r.players) >= r.Opts.MaxPlayers {
		return nil, ErrFull
	}
	r.botSeq++
	botID := fmt.Sprintf("bot:%d", r.botSeq)
	m := &Member{ID: botID, PubID: botID, Name: fmt.Sprintf("Bot %d", r.botSeq), Bot: true, Connected: true}
	r.players = append(r.players, m)
	r.broadcastLocked()
	return m, nil
}

func (r *Room) RemoveBot(byID, botID string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if byID != r.Host {
		return ErrNotHost
	}
	m := r.memberByWireLocked(botID)
	if m == nil || !m.Bot {
		return ErrNoSuchTarget
	}
	for i, p := range r.players {
		if p == m {
			r.players = append(r.players[:i], r.players[i+1:]...)
			break
		}
	}
	r.broadcastLocked()
	return nil
}

// Kick expulse un joueur de la salle — banni pour la durée de la table
// (§3.1). Salle d'attente uniquement : en partie, retirer le membre
// casserait l'indexation des sièges — voir AdminKick (abandon) pour ce cas.
// targetID est l'id membre PUBLIC (PlayerView.id), jamais un jeton.
func (r *Room) Kick(byID, targetID string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if byID != r.Host {
		return ErrNotHost
	}
	if r.State != "lobby" {
		return ErrAlreadyStarted
	}
	m := r.memberByWireLocked(targetID)
	if m == nil {
		return ErrNoSuchTarget
	}
	if m.ID == byID {
		return ErrCannotKickSelf
	}
	r.kicked[m.ID] = true
	r.emitLocked([]string{m.ID}, protocol.Envelope{Type: "notice", Data: protocol.Notice{Kind: "kicked"}})
	r.removeLocked(m)
	r.broadcastLocked()
	return nil
}

// SetScene choisit le décor 3D de la table — hôte uniquement, en salle
// d'attente ; figée au lancement (§1.3). Id inconnu → salon (fallback).
func (r *Room) SetScene(byID, scene string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if byID != r.Host {
		return ErrNotHost
	}
	if r.State != "lobby" {
		return ErrAlreadyStarted
	}
	r.Opts.Scene = protocol.NormalizeScene(scene)
	r.broadcastLocked()
	return nil
}

// SetOptions remplace les options de la table — hôte uniquement, en salle
// d'attente ; figées au lancement (§1.3/§4.1). Le décor est ignoré ici : il
// garde son message dédié (set_scene) pour ne pas être écrasé.
func (r *Room) SetOptions(byID string, opts *protocol.Options) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if byID != r.Host {
		return ErrNotHost
	}
	if r.State != "lobby" {
		return ErrAlreadyStarted
	}
	if opts == nil {
		return ErrBadOptions
	}
	o := *opts
	o.Scene = r.Opts.Scene
	// La visibilité est figée à la création (audit #15) : sinon l'hôte
	// pouvait publier puis repasser en privé pour activer le mode dieu
	// sur une table listée publique.
	o.Public = r.Opts.Public
	if err := o.Validate(); err != nil {
		return err
	}
	if o.MaxPlayers < len(r.players) {
		return ErrTooManyPresent
	}
	r.Opts = o
	slog.Info("options modifiées", "room", r.Code, "opts", o)
	r.broadcastLocked()
	return nil
}

// Launch démarre la partie (hôte uniquement, ≥ 2 participants, bots compris).
// Les sièges et le premier enchérisseur sont tirés au sort par le moteur.
func (r *Room) Launch(byID string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if byID != r.Host {
		return ErrNotHost
	}
	if r.State != "lobby" {
		return ErrAlreadyStarted
	}
	if len(r.players) < 2 {
		return ErrNotEnough
	}
	r.seats = append([]*Member(nil), r.players...)
	r.rng.Shuffle(len(r.seats), func(i, j int) { r.seats[i], r.seats[j] = r.seats[j], r.seats[i] })
	ids := make([]string, len(r.seats))
	for i, m := range r.seats {
		ids[i] = m.ID
	}
	g, err := game.New(r.Opts.Game, ids, r.rng)
	if err != nil {
		return err
	}
	r.game = g
	r.State = "playing"
	r.startedAt = time.Now()
	r.diceLost = map[int]int{}
	r.calzas = map[int]int{}
	r.armTurnLocked(0)
	r.broadcastLocked() // après l'armement : la vue porte la deadline (#22)
	return nil
}

// Rematch ramène la table en salle d'attente avec les mêmes options (§4.4).
// Réservé aux joueurs — les spectateurs regardent, ils ne décident pas.
func (r *Room) Rematch(id string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.State != "finished" {
		return nil
	}
	m := r.memberLocked(id)
	if m == nil {
		return ErrNoSuchPlayer
	}
	if _, spec := r.spectators[m.ID]; spec {
		return ErrPlayersOnly
	}
	r.game = nil
	r.seats = nil
	r.State = "lobby"
	for _, p := range r.players {
		p.ReplacedByBot = false
	}
	r.broadcastLocked()
	return nil
}

// ---- En jeu ----

// Act fait jouer le membre id (qui doit être le joueur de tour).
func (r *Room) Act(id string, a game.Action) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.State != "playing" {
		return ErrNotStarted
	}
	seat := r.seatOfLocked(id)
	if seat < 0 {
		return ErrNoSuchPlayer
	}
	evs, err := r.game.Apply(seat, a)
	if err != nil {
		return err
	}
	r.afterGameEventsLocked(evs)
	return nil
}

// afterGameEventsLocked diffuse les événements + snapshots, gère la fin de
// partie et réarme le timer de tour (suspendu pendant la résolution).
func (r *Room) afterGameEventsLocked(evs []game.Event) {
	reveal := false
	for _, e := range evs {
		if e.Type == game.EvReveal {
			reveal = true
			if e.Calza && e.Count == e.Bid.Quantity {
				r.calzas[e.Player]++ // calza réussi : l'enchère était exacte (§1.4)
			}
		}
		if e.Type == game.EvDieLost {
			r.diceLost[e.Player]++
		}
		if e.Type != game.EvBid {
			pname := ""
			if e.Player >= 0 && e.Player < len(r.seats) && r.seats[e.Player] != nil {
				pname = r.seats[e.Player].Name
			}
			slog.Info("game event", "room", r.Code, "type", e.Type, "player", pname, "bid", e.Bid, "count", e.Count)
		}
		if e.Type == game.EvEliminated {
			if m := r.seats[e.Player]; m != nil && !m.Bot {
				m.Spectator = true // les éliminés continuent de regarder
			}
		}
		if e.Type == game.EvGameOver {
			r.ranking = e.Ranking
		}
	}
	r.emitLocked(nil, protocol.Envelope{Type: "events", Data: protocol.Events{Events: evs}})
	if r.game.Over {
		r.State = "finished"
		r.stopTimerLocked()
		if r.OnEnd != nil {
			r.OnEnd(r.endRecordLocked())
		}
		r.broadcastLocked()
		return
	}
	// Armement AVANT le broadcast : la vue inclut la deadline du timer
	// de tour (jauge client, #22).
	if r.game.PendingSteal >= 0 {
		r.armStealLocked(0) // vol en attente : le voleur choisit sa victime
	} else if reveal {
		r.armTurnLocked(resolutionGrace)
	} else {
		r.armTurnLocked(0)
	}
	r.broadcastLocked()
}

// endRecordLocked construit l'enregistrement de la partie terminée —
// une participation par joueur HUMAIN (bots et spectateurs exclus, §2.3).
// Classée = ni mode dieu ni règle ranked_safe:false.
func (r *Room) endRecordLocked() EndRecord {
	rec := EndRecord{
		StartedAt: r.startedAt,
		EndedAt:   time.Now(),
		Ranked:    !r.Opts.GodMode && r.game.Rules().RankedSafe(),
		Scene:     r.Opts.Scene,
		Seats:     len(r.ranking),
	}
	place := map[int]int{}
	for i, seat := range r.ranking {
		place[seat] = i + 1
	}
	for seat, m := range r.seats {
		if m == nil || m.Bot {
			continue
		}
		rec.Players = append(rec.Players, Participation{
			Token:     m.ID,
			Pseudo:    m.Name,
			Placement: place[seat],
			DiceLost:  r.diceLost[seat],
			Calzas:    r.calzas[seat],
		})
	}
	return rec
}

// ---- Présence ----

// Disconnected marque le membre hors-ligne : en salle il est retiré ; en
// partie, délai de grâce de 60 s puis bot ou élimination selon l'option (§4.2).
// Si plus aucun humain n'est connecté, la partie se met en pause (§1.4).
func (r *Room) Disconnected(id string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	m := r.memberLocked(id)
	if m == nil || m.Bot {
		return
	}
	m.Connected = false
	if r.State == "lobby" {
		r.removeLocked(m)
		r.transferHostLocked()
		r.broadcastLocked()
		return
	}
	if r.State == "playing" {
		r.broadcastLocked()
		// Génération propre au membre : reconnecter puis redéconnecter
		// invalide le timer précédent. Sinon le premier des timers empilés
		// expirait en premier et raccourcissait la grâce de 60 s (audit bas).
		m.graceGen++
		gen := m.graceGen
		r.newTimer(DisconnectGrace, func() { r.graceExpired(id, gen) })
	}
	r.checkHumansLocked()
}

// Reconnected réintègre le membre : reprise de main si un bot avait pris le
// relais, spectateur si éliminé entre-temps (§4.2).
func (r *Room) Reconnected(m *Member) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if m.Connected {
		// Déjà connecté (hello idempotent de resync, double socket…) :
		// vue rafraîchie, RIEN d'autre — réarmer les timers ici permettait
		// à n'importe quel membre (spectateur compris) de réinitialiser la
		// deadline du tour en rejouant hello en boucle (audit bis #3).
		r.sendViewLocked(m)
		return
	}
	m.Connected = true
	m.graceGen++ // toute grâce encore en vol devient obsolète
	handedBack := m.ReplacedByBot
	m.ReplacedByBot = false
	r.checkHumansLocked()
	r.sendViewLocked(m)
	r.broadcastLocked()
	if !handedBack || r.State != "playing" || r.game == nil {
		// Pas de reprise de main : les timers ne sont pas touchés — le
		// budget du tour a continué de filer pendant l'absence et la
		// reconnexion ne doit pas le rallonger.
		return
	}
	// Reprise bot → humain : le timer armé est un timer de bot (latence
	// simulée, action déjà décidée) — sans réarmement, le botAct en vol
	// devient un no-op (ReplacedByBot levé) et le tour n'expire plus. Le
	// réarmement ne concerne que le siège du revenant : un spectateur ou
	// un joueur hors-tour n'a aucune raison de toucher aux timers.
	seat := r.seatOfLocked(m.ID)
	if seat < 0 {
		return
	}
	if r.game.PendingSteal == seat {
		r.armStealLocked(0)
	} else if r.game.PendingSteal < 0 && r.game.Turn == seat {
		r.armTurnLocked(0)
	}
}

func (r *Room) graceExpired(id string, gen int) {
	r.mu.Lock()
	defer r.mu.Unlock()
	m := r.memberLocked(id)
	if m == nil || m.Connected || m.Bot || gen != m.graceGen || r.closed {
		return
	}
	seat := r.seatOfLocked(id)
	if r.State != "playing" || seat < 0 || !r.game.Players[seat].Alive {
		return
	}
	if r.Opts.BotReplacement {
		m.ReplacedByBot = true
		r.broadcastLocked()
		if r.game.Turn == seat {
			r.armTurnLocked(0) // le bot prend la main
		}
		return
	}
	evs := r.game.Abandon(seat)
	r.afterGameEventsLocked(evs)
}

// Leave = abandon volontaire en partie (§4.2) ou départ de la salle.
// Retourne true si la room doit être fermée (plus aucun humain).
func (r *Room) Leave(id string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	m := r.memberLocked(id)
	if m == nil {
		return r.humanCountLocked() == 0
	}
	if r.State == "lobby" {
		r.removeLocked(m)
		r.transferHostLocked()
		r.broadcastLocked()
		return len(r.players) == 0 || r.onlyBotsLocked()
	}
	if r.State == "playing" {
		seat := r.seatOfLocked(id)
		m.Connected = false
		if id == r.Host {
			r.Host = "" // §4.2 : la table continue sans host
		}
		if seat >= 0 && r.game.Players[seat].Alive {
			evs := r.game.Abandon(seat)
			r.afterGameEventsLocked(evs)
		} else {
			if seat < 0 {
				r.removeLocked(m) // spectateur : simple départ
			}
			// éliminé : reste dans le roster (déconnecté) pour la vue/classement
			r.broadcastLocked()
		}
		r.checkHumansLocked()
		return r.humanCountLocked() == 0
	}
	if r.State == "finished" {
		r.removeLocked(m)
		r.transferHostLocked()
		r.broadcastLocked()
		return r.humanCountLocked() == 0
	}
	return false
}

// validEmotes est la whitelist des interactions visuelles (§4.3).
var validEmotes = map[string]bool{"tomato": true, "poop": true, "egg": true}

// Emote diffuse une interaction visuelle vers le siège cible (§4.3).
// Le serveur ne fait que valider et relayer — l'anim est côté client.
func (r *Room) Emote(id, targetSeat, kind string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	m := r.memberLocked(id)
	if m == nil || !validEmotes[kind] {
		return
	}
	fromSeat := r.seatOfLocked(id) // -1 si spectateur
	r.emitLocked(nil, protocol.Envelope{Type: "notice", Data: protocol.Notice{
		Kind: "emote", From: m.Name, Text: kind, Target: targetSeat, FromSeat: &fromSeat,
	}})
}

// validChatMsgs est la whitelist des messages prédéfinis en partie (§4.3) —
// les ids sont relégués tels quels, le client les traduit à l'affichage.
var validChatMsgs = map[string]bool{
	"oblige": true, "moment": true, "hein": true, "redit": true, "pelloche": true, "cafe": true,
}

// Chat relaie un message au canal unique (joueurs + spectateurs, §4.3) —
// texte libre en salle d'attente, ids prédéfinis uniquement en partie.
func (r *Room) Chat(id, text string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	m := r.memberLocked(id)
	if m == nil || text == "" {
		return
	}
	if r.State == "playing" {
		if !validChatMsgs[text] {
			return
		}
	} else if len(text) > 200 {
		text = text[:200]
	}
	r.emitLocked(nil, protocol.Envelope{Type: "notice", Data: protocol.Notice{Kind: "chat", From: m.Name, Text: text}})
}

// GodDice impose le tirage du créateur en mode dieu (§4.5) — valable tant
// que LE CRÉATEUR n'a pas enchéri dans la manche (#62) : un adversaire qui
// ouvre la manche ne ferme plus la fenêtre ; enchérir la fige (le choix
// remplace le lancer, il ne doit pas pouvoir suivre sa propre enchère).
func (r *Room) GodDice(id string, dice []int) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.IsGodModeCreator(id) {
		return ErrNotHost
	}
	if r.State != "playing" || r.game == nil {
		return ErrNotStarted
	}
	seat := r.seatOfLocked(id)
	if seat < 0 || !r.game.Players[seat].Alive {
		return ErrNoSuchPlayer
	}
	if r.game.Bids[seat] {
		return ErrAlreadyBid
	}
	if err := r.game.SetDice(seat, dice); err != nil {
		return err
	}
	slog.Info("tirage dieu imposé", "room", r.Code, "seat", seat)
	r.broadcastLocked()
	return nil
}

// ---- Pouvoirs admin (§4.5) — réservés à Member.Admin, utilisables
// aussi en spectateur. Chaque action est journalisée côté hub (slog).

func (r *Room) isAdminLocked(id string) bool {
	m := r.memberLocked(id)
	return m != nil && m.Admin
}

// AdminDice impose le tirage d'UN joueur quelconque (siège visé) à tout
// moment de la manche — contrairement à GodDice, pas de borne HasBid :
// l'admin est un outil de debug/modération, pas un joueur avantagé (§4.5).
func (r *Room) AdminDice(byID string, seat int, dice []int) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.isAdminLocked(byID) {
		return ErrNotAdmin
	}
	if r.State != "playing" || r.game == nil {
		return ErrNotStarted
	}
	if seat < 0 || seat >= len(r.game.Players) || !r.game.Players[seat].Alive {
		return ErrNoSuchPlayer
	}
	// Ses propres dés : réservés au mode dieu (option de table §4.5) —
	// le panneau admin ne sert qu'aux autres joueurs.
	if r.seatOfLocked(byID) == seat {
		return ErrSelfDice
	}
	if err := r.game.SetDice(seat, dice); err != nil {
		return err
	}
	r.broadcastLocked()
	return nil
}

// AdminKick expulse un joueur — en salle il est banni et retiré ; en
// partie il est éliminé (§1.4 : l'enchère debout reste valable, le jeu
// continue au joueur suivant). Le banni ne peut pas revenir (§3.1).
func (r *Room) AdminKick(byID, targetID string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.isAdminLocked(byID) {
		return ErrNotAdmin
	}
	m := r.memberByWireLocked(targetID)
	if m == nil {
		return ErrNoSuchTarget
	}
	if m.ID == byID {
		return ErrCannotKickSelf
	}
	r.kicked[m.ID] = true
	r.emitLocked([]string{m.ID}, protocol.Envelope{Type: "notice", Data: protocol.Notice{Kind: "kicked"}})
	if r.State == "playing" {
		seat := r.seatOfLocked(m.ID)
		m.Connected = false
		if seat >= 0 && r.game.Players[seat].Alive {
			evs := r.game.Abandon(seat)
			r.afterGameEventsLocked(evs)
		} else {
			r.broadcastLocked()
		}
		r.checkHumansLocked()
		return nil
	}
	r.removeLocked(m)
	r.transferHostLocked()
	r.broadcastLocked()
	return nil
}

// AdminResolve force la résolution de la manche en cours — même effet
// que l'expiration du timer : auto-action du joueur de tour, ou choix
// automatique de victime si un vol (Calzone) est en attente.
func (r *Room) AdminResolve(byID string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.isAdminLocked(byID) {
		return ErrNotAdmin
	}
	if r.State != "playing" || r.game == nil || r.game.Over {
		return ErrNotStarted
	}
	var evs []game.Event
	var err error
	if r.game.PendingSteal >= 0 {
		evs, err = r.game.Apply(r.game.PendingSteal, game.Action{Type: game.ActionSteal, Target: -1})
	} else {
		evs, err = r.game.AutoAction(r.game.Turn)
	}
	if err != nil {
		return err
	}
	r.afterGameEventsLocked(evs)
	return nil
}

// AdminEnd annule la partie en cours : la salle ferme pour tout le
// monde (notice room_closed → retour accueil) et rien n'est enregistré
// — parties annulées exclues des stats. Retourne true si la salle doit
// être détruite côté hub (même convention que Leave).
func (r *Room) AdminEnd(byID string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.isAdminLocked(byID) || r.State == "cancelled" {
		return false
	}
	r.stopTimerLocked()
	r.State = "cancelled"
	r.emitLocked(nil, protocol.Envelope{Type: "notice", Data: protocol.Notice{Kind: "room_closed"}})
	return true
}

// Summary retourne la fiche publique de la salle pour le lobby (§3.2) —
// aucune donnée secrète : ni les dés, ni les spectateurs nominativement.
func (r *Room) Summary() protocol.RoomSummary {
	r.mu.Lock()
	defer r.mu.Unlock()
	opts := r.Opts
	opts.GodMode = false // jamais exposé dans la fiche publique (§4.5)
	return protocol.RoomSummary{
		Code:       r.Code,
		Name:       r.Name,
		State:      r.State,
		Players:    len(r.players),
		MaxPlayers: r.Opts.MaxPlayers,
		Spectators: len(r.spectators),
		Options:    opts,
	}
}

// Members retourne les membres joueurs (hors spectateurs) — pour le
// matchmaking qui compte les sièges.
func (r *Room) Members() []*Member {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]*Member(nil), r.players...)
}

// HasName indique si le pseudo est porté par un membre actuel de la
// salle (joueur ou spectateur) — validation des signalements de chat :
// on ne peut dénoncer que quelqu'un présent à la table.
func (r *Room) HasName(name string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	for _, m := range r.players {
		if m.Name == name {
			return true
		}
	}
	for _, m := range r.spectators {
		if m.Name == name {
			return true
		}
	}
	return false
}

// IsGodModeCreator indique si le mode dieu est actif pour ce membre —
// inerte tant que la salle est publique (§4.5 : salles privées uniquement).
func (r *Room) IsGodModeCreator(id string) bool {
	return r.Opts.GodMode && id == r.Creator && !r.Opts.Public
}

// ---- Internes ----

func (r *Room) memberLocked(id string) *Member {
	for _, m := range r.players {
		if m.ID == id {
			return m
		}
	}
	return r.spectators[id]
}

// RotateMemberID remplace l'identifiant interne d'un membre (rotation du
// jeton au logout). L'id public ne change pas : rien n'est visible côté
// clients, seules les clés internes de routage/pouvoirs suivent. Les sièges
// sont des pointeurs, ils n'ont donc pas à être réécrits.
func (r *Room) RotateMemberID(oldID, newID string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if oldID == "" || newID == "" || oldID == newID || r.memberLocked(newID) != nil {
		return false
	}
	m := r.memberLocked(oldID)
	if m == nil {
		return false
	}
	m.ID = newID
	if r.Host == oldID {
		r.Host = newID
	}
	if r.Creator == oldID {
		r.Creator = newID
	}
	if _, ok := r.spectators[oldID]; ok {
		delete(r.spectators, oldID)
		r.spectators[newID] = m
	}
	if r.kicked[oldID] {
		delete(r.kicked, oldID)
		r.kicked[newID] = true
	}
	return true
}

// memberByWireLocked résout un id reçu du client (PlayerView.id) : d'abord
// l'id public opaque, puis — compat tests/clients plus anciens — l'id
// interne. L'id interne n'est plus jamais diffusé, donc cette seconde
// branche n'offre aucun oracle : il faut déjà connaître le jeton.
func (r *Room) memberByWireLocked(w string) *Member {
	for _, m := range r.players {
		if m.PubID == w || m.ID == w {
			return m
		}
	}
	for _, m := range r.spectators {
		if m.PubID == w || m.ID == w {
			return m
		}
	}
	return nil
}

// pubIDOfLocked traduit un id interne (Host/Creator) en id public pour la
// vue — "" si le membre est inconnu.
func (r *Room) pubIDOfLocked(id string) string {
	if m := r.memberLocked(id); m != nil {
		return m.PubID
	}
	return ""
}

// pubID génère l'identifiant public opaque d'un membre — jamais le jeton
// de session (credential porteur) : il ne doit pas fuiter dans les vues.
func pubID() string {
	var b [8]byte
	if _, err := crand.Read(b[:]); err != nil {
		return fmt.Sprintf("m%d", time.Now().UnixNano())
	}
	return "m" + hex.EncodeToString(b[:])
}

func (r *Room) seatOfLocked(id string) int {
	for i, m := range r.seats {
		if m.ID == id {
			return i
		}
	}
	return -1
}

func (r *Room) removeLocked(m *Member) {
	for i, p := range r.players {
		if p == m {
			r.players = append(r.players[:i], r.players[i+1:]...)
			return
		}
	}
	delete(r.spectators, m.ID)
}

func (r *Room) transferHostLocked() {
	if r.memberLocked(r.Host) != nil {
		return
	}
	r.Host = ""
	for _, m := range r.players { // plus ancien humain (§4.1)
		if !m.Bot {
			r.Host = m.ID
			return
		}
	}
}

func (r *Room) onlyBotsLocked() bool {
	for _, m := range r.players {
		if !m.Bot {
			return false
		}
	}
	return true
}

func (r *Room) humanCountLocked() int {
	n := 0
	for _, m := range r.players {
		if !m.Bot && m.Connected {
			n++
		}
	}
	for _, m := range r.spectators {
		if !m.Bot && m.Connected {
			n++
		}
	}
	return n
}

// checkHumansLocked : plus aucun humain connecté → la grâce de
// reconnexion s'écoule (§4.2), puis le reste de la partie est simulé
// d'un coup (bots seuls) : elle atteint game_over, compte au classement
// et la salle peut fermer. Un humain de retour annule le tout.
func (r *Room) checkHumansLocked() {
	if r.State != "playing" {
		return
	}
	if r.humanCountLocked() == 0 {
		if r.abandonTmr == nil {
			r.abandonTmr = r.newTimer(DisconnectGrace, func() {
				r.mu.Lock()
				defer r.mu.Unlock()
				if r.humanCountLocked() == 0 && r.State == "playing" {
					r.simulateEndLocked()
				}
			})
		}
	} else if r.abandonTmr != nil {
		r.abandonTmr.Stop()
		r.abandonTmr = nil
	}
}

// simulateEndLocked résout le reste de la partie en mémoire, sans timers :
// le botAI joue chaque siège restant (humains partis compris) jusqu'au
// game_over → OnEnd enregistre la partie normalement. Garde-fou : si le
// moteur se bloque, la partie est annulée plutôt que boucler.
func (r *Room) simulateEndLocked() {
	r.stopTimerLocked()
	for i := 0; i < 10000 && r.game != nil && !r.game.Over; i++ {
		seat := r.game.Turn
		var act game.Action
		if r.game.PendingSteal >= 0 {
			seat = r.game.PendingSteal // vol en attente : choix auto
			act = game.Action{Type: game.ActionSteal, Target: -1}
		} else {
			act = r.botAI.Decide(r.game, seat)
		}
		evs, err := r.game.Apply(seat, act)
		if err != nil {
			break
		}
		r.afterGameEventsLocked(evs) // stats sièges + game_over → OnEnd
	}
	if r.game != nil && !r.game.Over {
		r.State = "cancelled"
	}
}

// armTurnLocked (re)programme l'action du joueur de tour : latence simulée
// pour un bot, timer auto-enchère pour un humain (§1.4).
func (r *Room) armTurnLocked(extra time.Duration) {
	r.stopTimerLocked()
	if r.State != "playing" || r.game == nil || r.game.Over {
		return
	}
	r.timerGen++
	gen, seat := r.timerGen, r.game.Turn
	m := r.seats[seat]
	if m == nil {
		return
	}
	if m.Bot || m.ReplacedByBot {
		// Décision calculée à l'armement (#32) : le délai la reflète — un
		// bot qui « réfléchit » avant un dudo/calza est plus crédible. Pas
		// de dérive possible : tout Apply ré-arme et invalide gen.
		act := r.botAI.Decide(r.game, seat)
		delay := time.Duration(800+r.rng.IntN(2200)) * time.Millisecond // 0,8-3 s (§5)
		if act.Type != game.ActionBid {
			delay += time.Duration(800+r.rng.IntN(1400)) * time.Millisecond // hésitation
		}
		r.timer = r.newTimer(delay, func() { r.botAct(gen, seat, act) })
		return
	}
	if r.Opts.TimerSeconds > 0 {
		d := time.Duration(r.Opts.TimerSeconds)*time.Second + extra
		r.turnDeadline = time.Now().Add(d)
		r.timer = r.newTimer(d, func() { r.timeout(gen, seat) })
	}
}

func (r *Room) stopTimerLocked() {
	r.timerGen++
	if r.timer != nil {
		r.timer.Stop()
		r.timer = nil
	}
	r.turnDeadline = time.Time{}
}

// armStealLocked programme le choix de victime d'un vol de dé (règle
// Calzone, §1.5) : délai court pour un bot, timer de table (15 s par
// défaut si l'option timer est off) pour un humain — expiration = victime
// automatique.
func (r *Room) armStealLocked(extra time.Duration) {
	r.stopTimerLocked()
	if r.State != "playing" || r.game == nil || r.game.Over || r.game.PendingSteal < 0 {
		return
	}
	r.timerGen++
	gen, seat := r.timerGen, r.game.PendingSteal
	m := r.seats[seat]
	if m == nil {
		return
	}
	if m.Bot || m.ReplacedByBot {
		delay := time.Duration(600+r.rng.IntN(900)) * time.Millisecond // choix de victime variable (#32)
		r.timer = r.newTimer(delay, func() { r.stealTimeout(gen, seat) })
		return
	}
	d := 15 * time.Second
	if r.Opts.TimerSeconds > 0 {
		d = time.Duration(r.Opts.TimerSeconds)*time.Second + extra
	}
	r.turnDeadline = time.Now().Add(d)
	r.timer = r.newTimer(d, func() { r.stealTimeout(gen, seat) })
}

func (r *Room) stealTimeout(gen, seat int) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if gen != r.timerGen || r.State != "playing" || r.game.PendingSteal != seat {
		return
	}
	evs, err := r.game.Apply(seat, game.Action{Type: game.ActionSteal, Target: -1})
	if err != nil {
		return
	}
	r.afterGameEventsLocked(evs)
}

func (r *Room) botAct(gen, seat int, act game.Action) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if gen != r.timerGen || r.State != "playing" || r.game.Turn != seat {
		return
	}
	m := r.seats[seat]
	if m == nil || (!m.Bot && !m.ReplacedByBot) {
		return
	}
	evs, err := r.game.Apply(seat, act)
	if err != nil { // ne devrait pas arriver — repli sur l'auto-action
		evs, _ = r.game.AutoAction(seat)
	}
	r.afterGameEventsLocked(evs)
}

func (r *Room) timeout(gen, seat int) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if gen != r.timerGen || r.State != "playing" || r.game.Turn != seat {
		return
	}
	evs, err := r.game.AutoAction(seat)
	if err != nil {
		return
	}
	r.afterGameEventsLocked(evs)
}

// ---- Diffusion ----

func (r *Room) emitLocked(to []string, env protocol.Envelope) {
	if r.emit == nil || r.closed {
		return
	}
	if to == nil { // broadcast : tous les membres connectés (joueurs + spectateurs)
		for _, m := range r.players {
			if !m.Bot && m.Connected {
				to = append(to, m.ID)
			}
		}
		for _, m := range r.spectators {
			if m.Connected {
				to = append(to, m.ID)
			}
		}
	}
	r.emit(to, env)
}

// Close fige la room quand elle sort de la map du hub : timers stoppés,
// timerGen bumpé (les callbacks en vol deviennent des no-ops) et toute
// émission future ignorée — sinon bots et timers de grâce continuaient de
// simuler des salles fantômes hors registre (audit #13).
func (r *Room) Close() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.closed = true
	r.stopTimerLocked()
	if r.abandonTmr != nil {
		r.abandonTmr.Stop()
		r.abandonTmr = nil
	}
}

// broadcastLocked envoie un snapshot personnalisé à chaque membre connecté.
func (r *Room) broadcastLocked() {
	for _, m := range r.players {
		if !m.Bot && m.Connected {
			r.sendViewLocked(m)
		}
	}
	for _, m := range r.spectators {
		if m.Connected {
			r.sendViewLocked(m)
		}
	}
}

func (r *Room) sendViewLocked(m *Member) {
	r.emitLocked([]string{m.ID}, protocol.Envelope{Type: "room_state", Data: r.viewForLocked(m)})
}

// viewForLocked construit le snapshot pour un destinataire : il ne voit que
// ses propres dés — sauf le créateur en mode dieu, qui voit tout (§4.5).
func (r *Room) viewForLocked(m *Member) *protocol.View {
	v := &protocol.View{
		Code:       r.Code,
		Name:       r.Name,
		State:      r.State,
		Options:    r.Opts,
		Host:       r.pubIDOfLocked(r.Host),
		You:        m.PubID,
		Spectators: len(r.spectators),
		YourSeat:   -1,
		Players:    []protocol.PlayerView{}, // jamais null en JSON
	}
	if r.game != nil {
		v.Round, v.Turn = r.game.Round, r.game.Turn
		v.HasBid, v.Bid, v.Bidder = r.game.HasBid, r.game.Current, r.game.Bidder
		v.Palifico = r.game.Palifico
		v.Over, v.Winner = r.game.Over, r.game.Winner
		v.StealPending = r.game.PendingSteal
	} else {
		v.StealPending = -1
	}
	// §4.5 : mode dieu (créateur, salle privée) OU pouvoirs admin — les
	// deux voient tous les gobelets. Admin marche aussi en spectateur.
	// v.God reste réservé au créateur dieu : il arme la barre de tirage
	// perso côté client — l'admin ne doit pas en disposer (ses dés se
	// gèrent via le mode dieu, pas le panneau).
	godSeeAll := r.IsGodModeCreator(m.ID) || m.Admin
	v.God = r.IsGodModeCreator(m.ID)
	v.Creator = m.ID == r.Creator
	// Le statut du mode dieu n'est révélé qu'à son bénéficiaire (§4.5) —
	// les autres membres le voient toujours « off » dans leur vue.
	if m.ID != r.Creator {
		v.Options.GodMode = false
	}
	for _, p := range r.players {
		// Un membre expulsé par l'admin disparaît de SA liste : pour les
		// autres il reste visible comme éliminé/déconnecté (§1.4).
		if m.Admin && r.kicked[p.ID] {
			continue
		}
		pv := protocol.PlayerView{ID: p.PubID, MemberID: p.ID, Seat: -1, Name: p.Name, Bot: p.Bot, Connected: p.Connected}
		if r.seats != nil {
			seat := r.seatOfLocked(p.ID)
			pv.Seat = seat
			gp := r.game.Players[seat]
			pv.DiceCount = gp.DiceCount
			if p.ID == m.ID || godSeeAll {
				pv.Dice = gp.Dice
			}
			// Dés dévoilés à toute la table par les règles perso (§1.5,
			// ex. « Dé public ») — nil-sûr sans règle active.
			pv.PubDice = r.game.Rules().PublicDice(r.game, seat)
			if p.ID == m.ID {
				v.YourSeat = seat
				v.YouBid = r.game.Bids[seat] // fenêtre god_dice (#62)
			}
		}
		v.Players = append(v.Players, pv)
	}
	if r.game != nil && r.game.Over {
		v.Ranking = r.ranking
	}
	// Jauge de tour côté client (#22) : durée résiduelle, pas timestamp —
	// aucun problème de décalage d'horloge entre serveur et mobile.
	if !r.turnDeadline.IsZero() {
		if rem := time.Until(r.turnDeadline).Milliseconds(); rem > 0 {
			v.TurnRemainingMs = rem
		}
	}
	return v
}
