# Specs techniques — Doodo

Complète `specs_fonctionnelles.md` (règles/produit) et `specs_artistiques.md` (DA/pipeline assets).

*État : décisions de stack actées ; quelques choix fins marqués « À trancher » avec recommandation.*

---

## 1. Stack retenue

| Couche | Choix | Pourquoi |
|---|---|---|
| Client | **Godot 4.7** (GDScript), renderer **Mobile** | Gratuit/MIT, 3D suffisante pour la DA low-poly, exports iOS/Android/Web |
| Assets | **Blender** piloté en script (`--python` / MCP) → `.glb` | Gratuit, pipeline versionné (`assets/*.py`) |
| Backend | **Go** (stdlib + `coder/websocket`) | Un binaire, goroutines par room, idéal temps réel |
| Transport | **WebSocket over TLS** (`wss://`) | Jeu au tour par tour — pas besoin d'UDP |
| Hébergement | **VPS Linux** unique | Caddy pour TLS, systemd pour le service |
| Persistance | **SQLite** (`modernc.org/sqlite`, pur Go → binaire toujours statique) — livré v0.11 | Comptes + historique des parties |

---

## 2. Architecture générale

**Serveur autoritaire.** L'état de chaque partie (dés, enchères, règles, timers) vit uniquement sur le serveur. Les clients sont des **renderer + input** : ils envoient des intentions, le serveur diffuse l'état résultant. Conséquences :

- **Anti-triche naturelle** : les dés adverses ne quittent jamais le serveur ; un client ne connaît que ses propres dés.
- **Mode dieu / spectateurs** : simples variations du payload d'état par rôle (admin voit tout, spectateur voit les comptes, joueur voit ses dés).
- **Reconnexion** : le jeton invité (UUID stocké localement) ré-identifie le joueur dans le handshake WS ; le serveur réinjecte l'état courant.
- **Bots** : tournent côté serveur comme des joueurs internes — même interface que les clients distants, latence simulée 1-3 s.

**Modèle de synchro** : le serveur pousse un **snapshot d'état complet** de la room à chaque changement (petit payload : ≤6 joueurs, ~30 dés, une enchère) plutôt qu'un diff — plus simple, aucune perte de cohérence, bande passante anecdotique.

---

## 3. Structure du repo (monorepo)

```
doodo-reborn/
├── client/            # projet Godot (jeu)
│   ├── scenes/        # main, lobby, room, game3d, hud
│   ├── scripts/       # net/, ui/, game3d/, characters/
│   └── assets/        # .glb générés, textures, sfx
├── assets_src/        # générateurs Blender versionnés (ex. make_mii.py)
├── server/            # module Go
│   ├── cmd/doodo-server/
│   └── internal/
│       ├── game/      # moteur Perudo pur (règles §1), zéro dépendance réseau
│       ├── rules/     # house rules modulaires (§1.5)
│       ├── room/      # cycle de vie d'une table (lobby→partie→fin)
│       ├── hub/       # connexions WS, routage messages
│       ├── matchmaking/
│       ├── bot/       # IA normal (v1)
│       └── store/     # (v1) SQLite, comptes, stats
├── shared/            # contrats messages (protocol.md) partagés client/serveur
└── specs_*.md
```

*Acté : **monorepo** (contrats partagés, refactors atomiques, un seul historique).*

---

## 4. Protocole réseau

- **WebSocket**, un canal par joueur/spectateur. Payload **JSON** *(acté)* : lisible, debuggable ; binaire seulement si un problème de perf apparaît (peu probable à cette échelle).
- **Client → serveur (commandes)** : `hello` (pseudo+jeton), `create_room` (options : dés, paco, timer… + `scene` = id du décor, validé serveur, fallback `salon`), `join` (code/file), `ready/launch`… en partie : `bid` (X,V), `dudo`, `calza`, `chat` (id message/emote), `leave`, `tap_emote` (cible, type — ex. tomate).
- **Serveur → client (états/événements)** : `room_state` (snapshot), `round_started` (tes dés), `bid_made`, `reveal` (dés de tous + résultat), `dice_lost`, `player_eliminated`, `game_over` (classement), `emote` (auteur, cible, type), `error` (code, message).
- **Règles du protocole** : toute action est validée serveur (tour, légalité d'enchère §1.2) ; le client affiche seulement ce que son rôle autorise.
- Schémas formalisés dans `shared/protocol.md` (contrat de messages, tenu à jour à la main).

*Acté — corrigé (v0.11+) : **tout passe par le WS**, auth comprise* — `register`/`login`/`logout`/`profile` sont des messages WS sur la session existante (le jeton reste la seule identité — lié au compte ou non). HTTP uniquement pour ce qui n'est pas du jeu : `POST /avatar` + `GET /avatars/{avatar_key}.png` (upload/distribution d'avatars), `GET /join/{code}` (page d'invitation), `GET /doodo.apk`, `GET /healthz`.

---

## 5. Serveur — détails

- **Concurrence** : modèle acteur — **une goroutine par room** possède l'état de la partie (aucune serrure dans le moteur) ; une goroutine lecteur + une écrivain par connexion WS ; le hub ne fait que router.
- **Moteur `internal/game`** : machine à états pure — `Apply(action) → (events, error)`. Entrées : actions joueurs ; sorties : événements + nouvel état. **Très testable** : les règles §1 (enchères, Dudo, Calza, Palifico, auto-enchère, cas limites §1.4) sont couvertes en table-driven tests sans aucune couche réseau.
- **House rules `internal/rules`** : chaque règle = interface de hooks (validation d'enchère, décompte, perte de dé, conditions de manche) + métadonnées `nom/description/incompatibilités/ranked_safe` (§1.5).
- **Timer/auto-enchère** : `time.Timer` par tour dans la room ; expiration → action auto (formule §1.4) injectée dans la même machine à états.
- **Déconnexion** : joueur marqué `disconnected` (badge diffusé) + deadline 60 s ; pendant ce délai, remplacement bot ou élimination selon l'option de table ; le jeton invité ré-identifie le joueur au retour → reprise du siège si la partie n'est pas finie.
- **Matchmaking** : file in-memory ; à 60 s → remplissage bots automatique (§3.3).
- **Persistance** *(livrée v0.11)* : `internal/store` + SQLite (`DOODO_DB`, défaut `./doodo.db`, prod `/var/lib/doodo/doodo.db`, `off` = sans stockage). Schéma : `accounts` (pseudo UNIQUE NOCASE, email UNIQUE, argon2id, avatar blob — migration v3), `auth_tokens` (jetons invités **et** comptes), `games` (+ `players` = nb de sièges, migration v2), `participations` (token, account_id nullable, placement, dice_lost, calzas). Migrations par `PRAGMA user_version` (pas d'ORM). **Claim** : `register`/`login` fige `account_id` sur les participations du jeton (survie au logout) ; `Stats` regroupe account_id + lien courant token→compte.
- **Enregistrement** : au `game_over`, 1 `games` + 1 `participations` par humain ; non classées marquées `ranked=0` (comptées dans les totaux du profil, ignorées par l'ELO). **Partie abandonnée** (0 humain connecté) : après la grâce 60 s, les bots **simulent la fin en mémoire** jusqu'à `game_over` — enregistrée avec le classement simulé (v0.13.1 ; garde-fou 10k itérations → annulation si bloquée).
- **Collision de jetons** *(résolu, v0.9.1)* : au `hello`, si le jeton a une conn enregistrée → ping WS (2 s) ; conn vivante → jeton neuf pour le nouvel arrivant (identité distincte — collision entre devices ou instances partageant `session.cfg`) ; zombie (pas de réponse) → reprise normale de la session, la zombie est refermée après l'enregistrement de la nouvelle. `onClose` ne supprime `conns[token]` que si l'entrée pointe encore sur cette conn (reprise par un client reconnecté protégée). *Dev : tester plusieurs instances locales via `DOODO_PROFILE=<id>` (fichier session séparé).*

---

## 6. Client Godot — détails

- **Scènes** : `Main` (routeur d'écrans) → `Lobby`, `RoomView` (salle d'attente), `Game3D` (table+personnages) + `HUD` (CanvasLayer). Navigation par état serveur, pas par logique locale.
- **`net/`** : `WsClient` (WebSocketPeer, reconnexion + jeton), `GameState` (dernier snapshot, signaux émis vers l'UI/3D).
- **`game3d/`** : scène de table state-driven — les positions/visibilité de gobelets, dés, mains se déduisent du snapshot ; les événements (`bid_made`, `reveal`…) déclenchent les animations.
- **Renderer Mobile**, portrait verrouillé, assets `.glb` générés (cf. specs_artistiques).
- **Exports** : preset Android (SDK requis) — la **beta est Android-only** ; iOS via Xcode — **nécessite un Mac** (à provisionner avant v1 : machine ou CI macos, TestFlight/App Store l'exigent).
- **APIs Android natives sans plugin** (v0.13+) : `JavaClassWrapper` pour la feuille de partage `ACTION_SEND` (invitation §3.1) et `DisplayServer.file_dialog_show` (SAF) pour le picker d'avatar ; `Net.http_base()` dérive l'URL HTTP de l'URL WS pour les endpoints `/avatar`, `/avatars`, `/join`, `/doodo.apk`.
- **Absorber le proto** *(fait, v0.9.2)* : `prototype/` est devenu `client/` (Miis, table, interactions déjà validées).

*Acté : révélation Dudo/Calza en **écran 2D dédié** (overlay au-dessus de la scène 3D ; cf. specs_artistiques §7 — charte UI : dés alignés, comptage animé).*

- **Décors 3D** : `view.scene` (id en `room_state`, choisi par le créateur en salle d'attente, figé au lancement) dispatche sur un **builder de décor** — même approche que la table actuelle : primitives + matériaux en code GDScript, ou `.glb` généré si le décor l'exige. Id inconnu (vieux client) → `salon`.

*⚠️ État actuel vs cible : `client/` et `shared/` existent (v0.9.2), mais le client reste monolithique — `menu.gd` + `main.gd` (UI 2D et scène 3D construites en code), autoload `net.gd` (WsClient et GameState fusionnés), Miis procéduraux, pas de `.glb` chargé. Les scènes `Lobby`/`RoomView`/`Game3D` et la séparation `net/WsClient`+`GameState` restent l'architecture visée, à absorber au fil des évolutions.*

*Évolution prévue de `net.gd` (quand les premiers tests client ou la reconnexion+resync arriveront — pas bloquant pour la feature « scènes ») : garder `Net` en autoload/façade mince (`Net.view`, signaux inchangés) qui délègue en interne à deux `RefCounted` — `WsClient` (socket, JSON, reconnexion, session) et `GameState` (`apply(packet) → signaux`, tient `view`). But : `GameState` testable headless sans socket (`state.apply(fake_dict)`) ; zéro impact sur les appels existants. Aucun enjeu de performance : la séparation est un gain de testabilité, pas de vitesse.*

---

## 7. Déploiement & exploitation

- **Un seul binaire Go** (`doodo-server`) servi par **Caddy** (TLS auto, reverse-proxy WS) sur le VPS ; **systemd** pour le service. *Acté : **pas de Docker** en v1 (binaire unique = rien à conteneuriser ; à ajouter seulement si infra gérée ou Postgres plus tard).*
- État en mémoire → le serveur tolère le redémarrage (parties perdues = retour lobby côté client ; acceptable en v1, à documenter).
- Logs structurés (`slog`) ; métriques basiques plus tard si besoin.
- Pas de scaling horizontal en v1 (un process suffit largement à l'échelle visée).

---

## 8. Qualité / tests

- **Priorité #1 : `internal/game`** — le moteur de règles est le code le plus testable et le plus critique (enchères, Palifico, cas limites §1.4, house rules). Table-driven tests exhaustifs.
- **`internal/room`** : tests de cycle de vie (join/leave/launch/abandon) avec fake WS — dont la simulation de fin de partie abandonnée et le comptage des calzas. **`internal/hub`** : flow auth (register/login/name_taken/logout), persistance end-to-end d'une vraie partie, avatar upload/serve, page `/join`. **`internal/store`** : agrégats + ELO + claim. **`internal/bot`** : variété des enchères (#56).
- **Client** : pas de framework de test Godot requis en proto ; smoke test headless (`--quit-after`) déjà utilisé — à garder comme CI minimale.
- **CI** : GitHub Actions — `go test`, `go vet`, `golangci-lint`, import headless du projet Godot.

---

## 9. Ordre de construction suggéré

1. `internal/game` moteur + tests (jouable en CLI de debug)
2. `hub` + `room` + WS (partie jouable via client brut/JSON)
3. `client/` Godot : lobby minimal + Game3D branché sur snapshots (base proto existante)
4. Matchmaking + bots normal
5. Polish : spectateurs, reconnexion, SFX, emotes animées → **beta (0.x)**
6. Lancement public (v1) : comptes/stats/admin, ELO/amis/badges, i18n anglais, export iOS
