# Protocole WebSocket — Doodo

Contrat de messages échangés entre le client Godot (`client/net.gd`) et le
serveur Go (`server/internal/`). Source de vérité côté serveur :
`server/internal/protocol/protocol.go`. Specs : `specs_techniques.md` §4.

- Transport : **WebSocket**, un canal par joueur/spectateur, chemin `/ws`.
- Encodage : **JSON**.
- Le serveur est **autoritaire** : le client n'envoie que des intentions et
  ne reçoit que ce que son rôle l'autorise à voir (ses dés, jamais ceux des
  autres hors reveal/mode dieu/règle « Dé public »).

## Enveloppes

**Client → serveur** : message unique, discriminé par `type` ; les champs
inutilisés sont omis.

```json
{ "type": "<commande>", "...": "..." }
```

**Serveur → client** :

```json
{ "type": "<message>", "data": { ... } }
```

---

## Client → serveur

Premier message obligatoire après connexion : `hello` — tout autre type
ferme la connexion.

| `type` | Champs | Effet |
|---|---|---|
| `hello` | `token`, `name` | Identifie/ré-identifie le client. `token` vide ou inconnu → jeton neuf. Jeton déjà lié à une conn **vivante** → ping de celle-ci : si elle répond → jeton neuf pour l'arrivant (collision, §5) ; si zombie → reprise de la session |
| `create` | — | Crée une salle privée, l'auteur devient hôte/créateur |
| `join` | `code` | Rejoint une salle en attente (joueur ou spectateur si pleine/en jeu) |
| `quick` | — | Matchmaking : file publique, bots après 60 s |
| `list_rooms` | — | Liste les salles publiques (`room_list`) |
| `launch` | — | Démarre la partie (hôte uniquement, salle en attente) |
| `add_bot` | — | Ajoute un bot à la table (hôte, salle en attente) |
| `remove_bot` | `bot` | Retire un bot |
| `kick` | `target` | Exclut un joueur (hôte, salle en attente) |
| `set_options` | `options` | Modifie les options de table (hôte, salle en attente ; validé serveur) |
| `set_scene` | `scene` | Choisit le décor 3D (hôte ; id inconnu → `salon`) |
| `god_dice` | `dice` | Mode dieu (§4.5, salles privées) : le créateur impose son tirage |
| `admin_dice` | `seat`, `dice` | Admin (§4.5) : impose le tirage du joueur au siège donné (y compris le sien) |
| `admin_kick` | `target` | Admin : expulse un membre (id membre) — en jeu comme en salle d'attente |
| `admin_resolve` | — | Admin : force la résolution de l'action en attente (vol Calzone auto, ou action auto sur le tour courant) |
| `admin_end` | — | Admin : clôt la salle (`room_closed` diffusé, partie annulée non enregistrée) |
| `action` | `action`, `quantity`, `value`, `seat` | Action de jeu : `bid` (`quantity`, `value`), `dudo`, `calza`, `steal` (`seat` = victime, règle Calzone) |
| `chat` | `text` | Chat : texte libre en salle d'attente ; **id prédéfini** en jeu |
| `emote` | `target`, `text` | Emote : `target` = siège cible (texte), `text` = id d'emote |
| `rematch` | — | Revanche après `game_over` (retour en salle d'attente) |
| `leave` | — | Quitte la salle (≠ déconnexion : pas de grace period) |
| `register` | `pseudo`, `email`, `password` | Inscription = conversion : lie le jeton au nouveau compte (les participations du jeton deviennent celles du compte) |
| `login` | `name` (pseudo ou email), `password` | Connexion : lie le jeton au compte (idempotent). `email` seul = rétrocompatible |
| `logout` | — | Délie le compte et révoque le jeton courant : la session continue en invité avec le jeton roté renvoyé dans `account.token` |
| `profile` | — | Demande les stats du compte (`profile` en réponse ; refus `guest` pour un invité) |
| `friend_add` | `target` = pseudo | Demande d'ami (acceptation requise ; notifie la cible si connectée) |
| `friend_accept` | `friend` = id compte | Accepte une demande entrante |
| `friend_remove` | `friend` = id compte | Retire un ami ou annule/refuse une demande |
| `friend_list` | — | Demande la liste (`friends` en réponse) |
| `friend_invite` | `friend` = id compte | Invite un ami en ligne dans sa salle (notice `friend_invite` chez lui) |

### `options` (objet `set_options`, présent dans `room_state`)

```json
{
  "game": {
    "dice_per_player": 5,         // 3-5
    "paco_joker": true,
    "calza_enabled": true,
    "palifico_enabled": true,
    "rules": ["salsa", "calzone"] // ids de règles perso (§1.5), omis si vide
  },
  "timer_seconds": 30,            // 0, 15, 30 ou 60
  "max_players": 6,               // 2-6
  "bot_replacement": true,        // bot remplace un déconnecté
  "spectators": true,
  "god_mode": false,              // inerte si la salle est publique (§4.5)
  "public": false,
  "scene": "salon"                // salon | cimetiere | foret
}
```

Règles perso connues (`rules`) : `de_public`, `double_paco` (requiert
`paco_joker`), `salsa`, `calzone` (requiert `calza_enabled`), `pacobye`.
Ids inconnus, incompatibles ou sans leur dépendance → rejetés à la
validation (`error`).

---

## Serveur → client

| `type` | `data` | Quand |
|---|---|---|
| `welcome` | `{token, name, account?}` | Après `hello` — **le client doit persister `token`** (il peut différer de celui envoyé : collision ou jeton neuf). `account` présent si le jeton est lié à un compte : `{id, pseudo, email, avatar, avatar_key?, admin?}` |
| `account` | `{id, pseudo, email, avatar, avatar_key?, admin?}` ou `{token?}` | Réponse à `register`/`login`/`logout` — logout déconnecte le compte ET **rotationne le jeton** : `token` est alors le nouveau bearer à persister ; `admin` (§4.5) si le compte porte le flag |
| `profile` | `{account, stats}` | Stats du compte : `{games, wins, podiums, dice_lost, calzas, elo, places}` — `places[i]` = nb de fois au placement i+1 |
| `friends` | `{friends, requests_in, requests_out}` | Liste d'amis — `friends[i]` = `{id, pseudo, presence, room?, avatar?, avatar_key?, games, wins, elo}` (`presence` : `offline`/`online`/`lobby`/`playing`, `room` = code de la salle) ; `requests_in`/`requests_out` = `{id, pseudo}`. Poussé à jour après chaque mutation |
| `room_state` | `View` | Snapshot **complet** de la salle, à chaque changement (jointure, options, manche, enchère…) |
| `events` | `{events: [Event]}` | Événements de partie (enchère, révélation, perte de dé, fin) — déclenchent animations/SFX |
| `room_list` | `{rooms: [RoomSummary]}` | Réponse à `list_rooms` |
| `notice` | `{kind, from?, text?, target?, from_seat?, code?, friend?}` | Annonces : `kicked`, `room_closed`, `chat`, `emote`, `info`, `friend_request`, `friend_accepted`, `friend_invite` (`code` = salle pour `friend_invite` ; `friend` = id compte pour `friend_request`/`friend_accepted`) |
| `error` | `{code, message}` | Action refusée/invalide |

### `View` (`room_state`) — champs notables

```json
{
  "code": "A6WE3R", "name": "Table de sly", "state": "waiting|playing|finished",
  "options": { "...": "voir ci-dessus" },
  "host": "<id membre>", "spectators": 0,
  "players": [{
    "seat": 0, "name": "sly", "bot": false, "connected": true,
    "dice_count": 5,
    "dice": [1,3,4,4,6],      // présent pour soi ; pour tous en vue privilégiée (mode dieu, admin §4.5)
    "pub_dice": [3],          // dés dévoilés à tous (règle « Dé public »)
    "account": 1,             // id compte si le joueur en a un
    "avatar": true,           // un avatar est enregistré pour ce compte
    "avatar_key": "9f…",      // capacité opaque → GET /avatars/{avatar_key}.png
    "games": 20, "wins": 9    // stats pour le badge de statut (calculé client)
  }],
  "round": 2, "turn": 1, "bid": {"quantity":4,"value":5}, "bidder": 1,
  "has_bid": true, "palifico": false,
  "over": false, "winner": -1, "ranking": [],
  "your_seat": 0,             // -1 pour les spectateurs
  "creator": true, "god": false,
  "you_bid": false,           // ton siège a enchéri cette manche (fenêtre god_dice, §4.5)
  "steal_pending": -1         // siège du calzeur devant choisir (Calzone), -1 sinon
}
```

### `Event` (dans `events`)

| `type` | Champs significatifs | Sens |
|---|---|---|
| `bid` | `player`, `bid` | Enchère posée |
| `round_start` | `player` | Nouvelle manche, joueur entamant |
| `palifico` | — | La manche qui commence est palifico |
| `reveal` | `player`, `bid`, `count`, `dice` (tous), `calza`, `bidder` | Révélation après dudo/calza — écran dédié côté client |
| `die_lost` | `player` | Dé perdu |
| `die_gained` | `player` | Dé regagné (calza réussi) ou volé (Calzone) |
| `steal_pending` | `player` | Calzone : le calzeur doit désigner sa victime (`action:steal`) |
| `eliminated` | `player` | Joueur éliminé (dont Pacobye au tirage) |
| `game_over` | `ranking` | Fin de partie, classement du 1er au dernier |

---

## Endpoints HTTP (même mux que `/ws`)

| Route | Effet |
|---|---|
| `POST /avatar` | Upload avatar — `Authorization: Bearer <jeton>`, corps = image (png/jpg/webp ≤ 1 Mio) → recadrée PNG 128×128, blob en base |
| `GET /avatars/{avatar_key}.png` | Avatar désigné par sa clé publique opaque (cache 1 h) — les ids séquentiels ne sont plus acceptés |
| `GET /join/{code}` | Page d'invitation : code, état de la salle, copie presse-papiers, téléchargement de l'app |
| `GET /doodo.apk` | APK depuis `DOODO_APK` (défaut `/var/lib/doodo/doodo.apk`), 404 si absent |
| `GET /healthz` | `ok` |

## Cycle de vie d'une connexion

1. WS ouvert → `hello` (token persisté si présent) → `welcome`.
2. `create`/`join`/`quick` → `room_state` (salle d'attente).
3. `launch` → `room_state` (`state:playing`) + `events`.
4. Déconnexion réseau : le joueur est marqué `connected:false`, grace
   period **60 s** ; reconnexion via `hello` + même token → reprise du
   siège (resync `room_state`). Option `bot_replacement` : un bot joue
   à sa place pendant l'absence.
5. `leave` : sortie volontaire immédiate.
