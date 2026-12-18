// Package protocol définit les contrats de messages échangés entre le client
// Godot et le serveur (specs_techniques §4). JSON, enveloppe {type, data}.
package protocol

import (
	"fmt"

	"doodo/internal/game"
)

// ---- Client -> serveur ----

// ClientMsg est l'enveloppe unique des commandes entrantes.
type ClientMsg struct {
	Type string `json:"type"`
	// hello
	Token string `json:"token,omitempty"` // jeton invité (vide = nouveau)
	Name  string `json:"name,omitempty"`
	// create
	Public  bool     `json:"public,omitempty"`
	Options *Options `json:"options,omitempty"`
	// join / spectate
	Code string `json:"code,omitempty"`
	// action
	Action   string `json:"action,omitempty"` // "bid" | "dudo" | "calza"
	Quantity int    `json:"quantity,omitempty"`
	Value    int    `json:"value,omitempty"`
	// chat / cible (kick, emote)
	Text   string `json:"text,omitempty"`
	Target string `json:"target,omitempty"`
	// room admin
	Bot bool `json:"bot,omitempty"` // add_bot / remove_bot
	// set_scene
	Scene string `json:"scene,omitempty"`
	// god_dice (mode dieu §4.5 : le créateur impose son tirage)
	Dice []int `json:"dice,omitempty"`
	// steal (règle Calzone §1.5 : siège de la victime désignée)
	Seat int `json:"seat,omitempty"`
	// comptes v1 (§2.2) : register / login
	Email string `json:"email,omitempty"`
	Pass  string `json:"pass,omitempty"`
	// amis (§2.3) : friend_add → Target = pseudo ; accept/remove/invite → Friend = id compte
	Friend int64 `json:"friend,omitempty"`
}

// ---- Options de table (specs §1.3) ----

type Options struct {
	Game           game.Options `json:"game"`
	TimerSeconds   int          `json:"timer_seconds"` // 0 = off
	MaxPlayers     int          `json:"max_players"`
	BotReplacement bool         `json:"bot_replacement"`
	Spectators     bool         `json:"spectators"`
	GodMode        bool         `json:"god_mode"` // inerte tant que la salle est publique (§4.5)
	Public         bool         `json:"public"`
	Scene          string       `json:"scene"` // décor 3D, choisi en salle d'attente, figé au lancement
}

// Validate vérifie la cohérence des options de table (specs §1.3) — appelée
// quand l'hôte les modifie en salle d'attente ; à la création, le hub pose
// déjà les défauts.
func (o Options) Validate() error {
	if err := o.Game.Validate(); err != nil {
		return err
	}
	switch o.TimerSeconds {
	case 0, 15, 30, 60:
	default:
		return fmt.Errorf("protocol: timer %d s hors de {0, 15, 30, 60}", o.TimerSeconds)
	}
	if o.MaxPlayers < 2 || o.MaxPlayers > 6 {
		return fmt.Errorf("protocol: %d joueurs max hors de [2,6]", o.MaxPlayers)
	}
	// god_mode + public est toléré à la mémoire : le mode dieu est inerte
	// tant que la table est publique — il reprend au retour en privé (§4.5).
	return nil
}

// DefaultScene est le décor utilisé quand la valeur demandée est absente ou
// inconnue (vieux client, id retiré). specs_artistiques §3.
const DefaultScene = "salon"

// KnownScenes : ids de décor acceptés par le serveur. Le client garde les
// builders 3D ; le serveur n'a besoin que de la liste des ids valides.
var KnownScenes = map[string]bool{DefaultScene: true, "cimetiere": true, "foret": true}

// NormalizeScene retombe sur DefaultScene pour toute valeur absente ou inconnue.
func NormalizeScene(s string) string {
	if !KnownScenes[s] {
		return DefaultScene
	}
	return s
}

// ---- Serveur -> client : enveloppe ----

type Envelope struct {
	Type string `json:"type"`
	Data any    `json:"data,omitempty"`
}

// ProtoVersion : version du protocole — incrémenter à chaque rupture de
// compatibilité. Le client le compare au sien dans welcome et prévient
// d'un build obsolète pendant la bêta (#33).
const ProtoVersion = 2

type Welcome struct {
	Token   string       `json:"token"`
	Name    string       `json:"name"`
	Proto   int          `json:"proto"`
	Account *AccountInfo `json:"account,omitempty"` // non nil = session liée à un compte
}

// AccountInfo est l'identité compte exposée au client (§2.2).
type AccountInfo struct {
	ID        int64  `json:"id,omitempty"`
	Pseudo    string `json:"pseudo"`
	Email     string `json:"email"`
	Avatar    bool   `json:"avatar,omitempty"`
	AvatarKey string `json:"avatar_key,omitempty"` // id du catalogue Avatars — le PNG vit dans les assets du client
	Admin     bool   `json:"admin,omitempty"`      // pouvoirs §4.5 — panneau admin côté client
	Token     string `json:"token,omitempty"`      // rotation au logout uniquement — à persister comme welcome.token
}

// Avatars : catalogue d'avatars prédéfinis (§2.5 / UGC Play Store —
// plus aucun upload : le client choisit un id, le PNG vit dans ses
// assets embarqués). Miroir de client/ui.gd AVATARS.
var Avatars = map[string]bool{
	"knight": true, "mage": true, "barbarian": true,
	"rogue": true, "rogue_hooded": true, "ranger": true,
	"skel_minion": true, "skel_mage": true, "skel_rogue": true, "skel_warrior": true,
	"paco": true,
}

// StatsInfo : agrégats du profil (§2.4) — parties classées et autres.
type StatsInfo struct {
	Games    int   `json:"games"`
	Wins     int   `json:"wins"`
	Podiums  int   `json:"podiums"`
	DiceLost int   `json:"dice_lost"`
	Calzas   int   `json:"calzas"`
	Elo      int   `json:"elo"`
	Places   []int `json:"places"` // places[i] = nb de fois placement i+1
}

// ProfileInfo : réponse au message "profile" — compte + stats.
type ProfileInfo struct {
	Account AccountInfo `json:"account"`
	Stats   StatsInfo   `json:"stats"`
}

type Error struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

type Notice struct {
	Kind     string `json:"kind"`                // "kicked" | "room_closed" | "chat" | "emote" | "info" | "friend_request" | "friend_invite"
	From     string `json:"from,omitempty"`      // pseudo émetteur (chat/emote/ami)
	Text     string `json:"text,omitempty"`      // message ou type d'emote
	Target   string `json:"target,omitempty"`    // siège cible (emote)
	FromSeat *int   `json:"from_seat,omitempty"` // siège émetteur (emote ; -1 = spectateur)
	Code     string `json:"code,omitempty"`      // salle (friend_invite)
	Friend   int64  `json:"friend,omitempty"`    // id du compte émetteur (friend_request/accepted)
}

// ---- Amis (§2.3) ----

// FriendInfo : ligne de la liste d'amis — présence calculée à l'émission,
// stats compactes (le client dérive le badge de wins/games).
type FriendInfo struct {
	ID        int64  `json:"id"`
	Pseudo    string `json:"pseudo"`
	Presence  string `json:"presence"` // "offline" | "online" | "lobby" | "playing"
	Room      string `json:"room,omitempty"`
	Avatar    bool   `json:"avatar,omitempty"`
	AvatarKey string `json:"avatar_key,omitempty"` // id du catalogue Avatars
	Games     int    `json:"games"`
	Wins      int    `json:"wins"`
	Elo       int    `json:"elo"`
}

// FriendRef : demande d'ami en attente (entrante ou sortante).
type FriendRef struct {
	ID     int64  `json:"id"`
	Pseudo string `json:"pseudo"`
}

// FriendsList : réponse à friend_list — et push après chaque mutation.
type FriendsList struct {
	Friends     []FriendInfo `json:"friends"`
	RequestsIn  []FriendRef  `json:"requests_in"`
	RequestsOut []FriendRef  `json:"requests_out"`
}

// ---- État de la salle (snapshot, specs §4 : complet à chaque changement) ----

type PlayerView struct {
	ID        string `json:"id"`   // id membre public opaque (jamais le jeton de session) — cibles kick/remove_bot
	MemberID  string `json:"-"`    // id interne (jeton) — enrichissement compte côté hub, non sérialisé
	Seat      int    `json:"seat"` // -1 tant que la partie n'a pas commencé
	Name      string `json:"name"`
	Bot       bool   `json:"bot"`
	Connected bool   `json:"connected"`
	DiceCount int    `json:"dice_count"`
	Dice      []int  `json:"dice,omitempty"`     // valeurs : soi-même, ou tous en god mode
	PubDice   []int  `json:"pub_dice,omitempty"` // dés dévoilés à tous (règle perso, §1.5)
	// Compte lié (§2.2/§2.3) — rempli par le hub via Room.Meta pour les
	// joueurs humains ; absent (0/false) pour invités et bots.
	Account   int64  `json:"account,omitempty"`
	Avatar    bool   `json:"avatar,omitempty"`
	AvatarKey string `json:"avatar_key,omitempty"` // id du catalogue Avatars
	Games     int    `json:"games,omitempty"`      // badge de statut calculé côté client
	Wins      int    `json:"wins,omitempty"`
}

type View struct {
	Code       string       `json:"code"`
	Name       string       `json:"name"` // « Table de <pseudo> »
	State      string       `json:"state"`
	Options    Options      `json:"options"`
	Host       string       `json:"host"` // id membre public de l'hôte
	You        string       `json:"you"`  // ton propre id membre public — compare à host/players[].id
	Players    []PlayerView `json:"players"`
	Spectators int          `json:"spectators"`
	// En jeu
	Round        int      `json:"round"`
	Turn         int      `json:"turn"` // siège du joueur de tour, -1 si n/a
	Bid          game.Bid `json:"bid"`
	Bidder       int      `json:"bidder"` // siège de l'enchérisseur, -1 si n/a
	HasBid       bool     `json:"has_bid"`
	Palifico     bool     `json:"palifico"`
	Over         bool     `json:"over"`
	Winner       int      `json:"winner"` // siège du vainqueur, -1 si n/a
	Ranking      []int    `json:"ranking,omitempty"`
	YourSeat     int      `json:"your_seat"`         // -1 pour les spectateurs
	Creator      bool     `json:"creator,omitempty"` // tu es le créateur de la table
	God          bool     `json:"god,omitempty"`     // tu es le créateur en mode dieu (§4.5)
	YouBid       bool     `json:"you_bid,omitempty"` // ton siège a enchéri cette manche (#62)
	StealPending int      `json:"steal_pending"`     // calzeur devant choisir sa victime, -1 sinon (§1.5)
	// Millisecondes restantes au joueur de tour / choisissant sa victime.
	// Durée résiduelle (pas timestamp) : insensible au décalage d'horloge.
	TurnRemainingMs int64 `json:"turn_remaining_ms,omitempty"`
}

type Events struct {
	Events []game.Event `json:"events"`
}

// RoomSummary : ligne du lobby public (§3.2) — état + options principales.
type RoomSummary struct {
	Code       string  `json:"code"`
	Name       string  `json:"name"`
	State      string  `json:"state"`
	Players    int     `json:"players"`
	MaxPlayers int     `json:"max_players"`
	Spectators int     `json:"spectators"`
	Options    Options `json:"options"`
}

type RoomList struct {
	Rooms []RoomSummary `json:"rooms"`
}
