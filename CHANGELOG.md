# Changelog

Toutes les modifications notables de Doodo, par version.
Format inspiré de [Keep a Changelog](https://keepachangelog.com/fr/1.1.0/).

## [v0.13.15] — 2026-12-13

### Ajouté
- **Avatars prédéfinis (UGC Play Store)** : catalogue de 11 portraits
  KayKit embarqués (`assets/avatars/`, rendus par `tools/render_avatars.gd`),
  grille de choix dans la modale Compte — **l'upload d'images libres
  est supprimé** (`POST /avatar` et `GET /avatars/{key}` retirés,
  blobs effacés, migration v7). `avatar_key` devient l'id du
  catalogue, whitelisté côté serveur ; plus rien à modérer.
- **Signalement de chat (UGC Play Store)** : bouton ⚑ sur chaque
  message du chat de salle d'attente → confirmation → le message cité
  et les deux pseudos sont enregistrés en base (table `reports`,
  migration v6, throttle IP partagé) pour revue manuelle.
- **Suppression de compte (Play Store §2.1 / RGPD)** : bouton dans la
  modale Compte (mot de passe exigé) + formulaire web public
  `GET/POST /delete-account` ; effacement transactionnel du compte,
  jetons, amitiés, participations et parties orphelines ; toutes les
  sessions live repassent invitées.
- **Politique de confidentialité** : page `GET /privacy` (thème Doodo,
  RGPD, contact `doodo@sylvainthomas.fr`), liée au formulaire de
  suppression.
- **Keystore release dédié** : l'APK n'est plus signé avec le debug
  keystore public mais avec une clé RSA 2048 propre au projet (hors
  repo, credentials par variables d'environnement).

### Sécurité
- **Audit bas — avatars non énumérables** : les images ne sont plus
  servies par id séquentiel `/avatars/{id}.png` mais par une clé
  publique opaque 128 bits `/avatars/{avatar_key}.png`, stockée en base
  (migration v5) et propagée dans `account`, `friends` et `room_state`.
  Protocole v2 — les anciens clients doivent être mis à jour.
- **Audit bas — rotation au logout** : se déconnecter révoque le bearer
  courant en base et le remplace par un jeton invité neuf, renvoyé dans
  `account.token` et persisté par le client ; la salle courante suit la
  rotation (siège, host et reconnexion conservés). Les caches de
  stats/avatar sont aussi invalidés quand la session change de compte.
- **Audit bas — grâces de déconnexion** : chaque reconnexion invalide
  le timer de grâce précédent ; les timers empilés ne peuvent plus
  remplacer/éliminer un joueur avant la fin réelle de ses 60 s.
- `go mod tidy` : dépendances directes correctement déclarées.

## [v0.13.14] — 2026-12-09

### Modifié
- **Mode dieu : fenêtre de choix rallongée (#62)** — `god_dice` n'est
  plus figé à la première enchère de la manche mais à l'enchère **du
  créateur** : un adversaire qui ouvre ne ferme plus la fenêtre.
  Nouveau champ `you_bid` dans `View`, `Game.Bids` par siège,
  `ErrAlreadyBid` dédié ; la barre dieu gate sur `you_bid`.
- **« Tes dés » plus lisible** : 20px blanc gras (était 16px orange).

## [v0.13.13] — 2026-12-09

### Modifié
- **Login par pseudo ou email (#63)** : le champ `name` de `login`
  accepte les deux — le lookup suit la présence de « @ ». `email` seul
  reste accepté (rétrocompatibilité). Le formulaire le reflète :
  « Pseudo (ou email pour se connecter) », l'email ne sert plus qu'à
  l'inscription.

## [v0.13.12] — 2026-12-09

### Ajouté
- **Plaque joueur sur l'accueil (#59)** : avatar + pseudo + chevron en
  tête de carte — l'accès compte n'est plus un lien texte en bas
  d'écran. Invité : « Compte — réserve ton pseudo et garde tes stats »
  en appel ambre.

### Modifié
- **Modale compte repensée** : plus large (560), en-tête avatar +
  identité + badge de niveau en pill colorée ; stats en 4 tuiles
  (ELO / PARTIES / CALZAS / DÉS PERDUS, gros chiffre + légende) ;
  répartition des places en barre empilée #1 or / #2 argent /
  #3 bronze / reste + légende en %.

### Corrigé
- **`_fetch_avatar` ne rendait pas le TextureRect visible** — les
  avatars tardifs restaient invisibles.

## [v0.13.11] — 2026-12-09

### Ajouté
- **Historique des enchères de la manche (#60)** : sous la pill
  d'enchère courante, une pastille liste les 5 dernières enchères —
  pastille couleur siège + pseudo + quantité + face (`●Sly 3×⚂`),
  remise à zéro à chaque manche. Alimentée par les events `bid` déjà
  diffusés ; un spectateur arrivant en cours de manche ne voit que la
  suite.

## [v0.13.10] — 2026-12-07

### Ajouté
- **Confirmation avant expulsion admin (#61)** : le ✕ du panneau ouvre
  « Expulser « X » de la table ? » (ANNULER / EXPULSER), même gabarit
  que TERMINER.

### Corrigé
- **Admin : plus de barre de tirage perso** — `view.god` ne vaut plus
  que « créateur en mode dieu » (l'admin voyait la barre dieu, dont le
  confirm aurait été refusé). Il voit toujours tous les gobelets.
- **`admin_dice` refuse son propre siège** (`ErrSelfDice`) — ses propres
  dés passent par le mode dieu ; le panneau ne sert qu'aux autres
  joueurs, à tout moment de la manche. Bouton DÉS masqué sur sa ligne.
- **Joueur expulsé hors de la vue admin** — il reste visible comme
  éliminé pour les autres membres (§1.4).

## [v0.13.9] — 2026-12-07

### Ajouté
- **Badge de notification sur AMIS (#58)** : pastille rouge comptant les
  demandes d'ami entrantes sur les boutons AMIS (salle d'attente +
  modale compte). Le client conserve le dernier message `friends`
  (`Net.friends_data`) et demande `friend_list` au `welcome` quand le
  jeton est lié à un compte — une demande reçue hors ligne reste donc
  signalée, popup ignorée ou non.

## [v0.13.8] — 2026-12-07

### Ajouté
- **Feedback des actions silencieuses (#57)** : nouveau toast haut-centre
  (`UI.toast`) — vert « ok », rouge « err », neutre « info », compatible
  reduce_anim. Confirmations : demande d'ami envoyée, ami ajouté /
  supprimé / refusé / annulé, invitation envoyée ; tirage imposé (dieu et
  admin), expulsion / résolution / fin admin. Les erreurs serveur
  apparaissent désormais en toast rouge partout (auparavant visibles
  seulement sur l'accueil).
- **Popup de demande d'ami** : la notice `friend_request` ouvre une
  modale « X veut être ton ami ! » avec ACCEPTER / REFUSER (la notice
  porte désormais `friend` = id du compte émetteur).

### Corrigé
- `DieIcon` : la texture du paco n'était chargée qu'à la construction —
  cycler vers la face 1 (pickers dieu/admin) dessinait une face blanche
  avec erreur `rp_texture null`. Chargement paresseux dans `_draw`.

## [v0.13.7] — 2026-12-07

### Ajouté
- **Pouvoirs admin (§4.5)** : le flag `admin` du compte est propagé à la
  session (`account.admin` dans `welcome`/`account`) — l'admin voit les
  dés de tous les joueurs en temps réel (membre ou spectateur, comme la
  vue dieu). Quatre actions WS journalisées : `admin_dice` (impose le
  tirage d'un joueur à tout moment de la manche — contrairement à
  `god_dice`, pas de borne « avant enchère »), `admin_kick`
  (expulse un membre — en jeu = élimination §1.4, en salle = bannissement),
  `admin_resolve` (force la résolution : vol Calzone auto ou action auto
  du joueur de tour, comme l'expiration du timer), `admin_end` (clôt la
  salle : partie annulée non enregistrée, notice `room_closed` diffusée).
  Côté client : bouton ★ discret dans le HUD (visible si `account.admin`)
  → panneau listant les joueurs (choix de tirage via icônes de dés
  cyclables, expulsion ✕), RÉSOUDRE, TERMINER avec confirmation.
- `store.SetAdmin` pour (dé)promouvoir un compte — flag posé en base,
  actif à la reconnexion.

## [v0.13.6] — 2026-12-07

### Ajouté
- **Avatar & badge visibles en jeu** : en salle d'attente, les joueurs
  avec compte affichent leur avatar et leur badge de statut à côté du
  pseudo ; en partie, l'avatar orne le badge-siège 3D ; la liste d'amis
  montre aussi les avatars. `PlayerView` expose `account`/`avatar`/
  `games`/`wins` — images via `GET /avatars/{id}.png` avec cache client.

## [v0.13.5] — 2026-12-06

### Ajouté
- **Amis (§2.3)** : bouton AMIS dans le compte et la salle d'attente —
  ajout par pseudo ou tap sur un joueur en salle, demandes entrantes/
  sortantes (acceptation requise), liste avec présence (hors ligne /
  en ligne / en salle / en partie + code), badge WR et ELO. Bouton
  INVITER par ami en ligne quand on est en salle → notification in-app
  « X t'invite à sa table » → REJOINDRE.

## [v0.13.4] — 2026-12-06

### Ajouté
- **Invitation par lien** : bouton INVITER en salle d'attente → feuille
  de partage Android (WhatsApp, SMS…) ou copie presse-papiers. Le lien
  `https://…/join/CODE` ouvre une page web : code de la salle + état,
  bouton « copier le code » et téléchargement de l'APK (`/doodo.apk`
  servi depuis `DOODO_APK`, défaut `/var/lib/doodo/doodo.apk`).
  Niveau 2 (ouverture directe dans l'app via App Links) : voir ROADMAP.

## [v0.13.3] — 2026-12-06

### Corrigé
- **Calzas jamais comptés** : le compteur attendait une perte de dé
  après le reveal alors qu'un calza réussi émet EvDieGained/EvStealPending
  — le succès est désormais détecté sur le reveal (enchère exacte).
  Les calzas passés sont irrécupérables (événements non stockés).

### Modifié
- **Profil : distribution des places** au lieu du win rate —
  « #1 : X% · #2 : Y% · #3 : Z% · reste : W% » (stats.places ajouté
  au message `profile` ; le badge de statut est conservé, calculé
  sur le WR en interne).

## [v0.13.2] — 2026-12-03

### Corrigé
- **Enchères bots naturelles (#56)** : les relances n'étaient jamais
  qu'une copie de l'enchère minimale — les bots misent désormais au
  hasard pondéré parmi les enchères légales (faces détenues préférées,
  pacos possibles, sortie de paco sur face variée).

## [v0.13.1] — 2026-12-04

### Corrigé
- **Lobby scrollable** : la carte d'attente déborde (options, bots,
  chat) — elle défile désormais au lieu de couper le bas.
- **Pseudo du compte** : un jeton lié joue sous le pseudo du compte,
  pas sous le nom du hello (chat affichait « Joueur »).
- **Parties abandonnées comptées** : quand plus aucun humain n'est
  connecté, les bots finissent la partie en simulation instantanée —
  game_over normal + enregistrement, au lieu d'une annulation.

## [v0.13.0] — 2026-12-04

### Ajouté
- **Badge de statut (§2.5)** sur le profil, selon le win rate : NOOB /
  PAS OUF / OK / BIEN ! / ARCHI PROPRE / CHAUD PATATE / ELITE /
  GOBELET D'OR / TRICHEUR ÉHONTÉ.
- **Avatar** : upload depuis la galerie (sélecteur natif Android),
  normalisé PNG 128×128 côté serveur (`POST /avatar` auth Bearer,
  `GET /avatars/{id}.png` public, blob en base — migration v3).

## [v0.12.0] — 2026-12-03

### Ajouté
- **Écran profil & stats (§2.4)** : la modale Compte affiche les stats
  du compte — parties, victoires, podiums, calzas, dés perdus, ELO
  (score 1−(placement−1)/(n−1), K=32, parties classées uniquement).
- **Rétroattribution durable** : les participations d'invité sont figées
  sur le compte à l'inscription/connexion (elles survivaient au logout).

## [v0.11.0] — 2026-11-29

### Ajouté
- **Socle comptes & persistance (v1, §2)** : SQLite embarqué côté serveur
  (`internal/store`) — comptes, jetons invités, historique des parties.
- **Inscription / connexion / déconnexion** sur l'écran d'accueil
  (lien « Compte ») : pseudo + email + mot de passe (argon2id), pas de
  vérification d'email pour l'instant.
- **Conversion invité → compte** : s'inscrire rattache le jeton au
  compte — les parties jouées en invité (persistées dès cette version)
  deviennent celles du compte.
- **Unicité des pseudos** (§2.1) : un pseudo réservé par un compte est
  refusé avec suggestion alternative (pré-remplie dans le champ pseudo).
- **Historique des parties** enregistré à chaque fin de partie
  (participation par humain : placement, dés perdus, calzas réussis) —
  parties non classées exclues des stats à venir (mode dieu, règles
  `ranked_safe:false`). Invisible pour l'instant : le profil arrive à
  l'étape suivante.

## [v0.10.18] — 2026-11-22

### Ajouté
- **Impacts d'objets en vue subjective** : quand un adversaire vous jette
  un objet, le projectile part de sa main et arrive vers votre caméra.
  Au premier objet reçu de la manche, une grosse éclaboussure opaque
  (couleur de l'objet) se plaque sur l'écran avec coulures qui s'étirent,
  masquant vos dés quelques secondes avant de s'évacuer — avec son
  d'impact (`impact.mp3`). Les jets suivants de la manche n'affichent
  que le projectile ; une nouvelle manche réarme l'effet. Respecte
  « Réduire les animations » et le mute.

## [v0.10.17] — 2026-11-22

### Modifié
- **#53** — les bots ajoutés s'affichent en ligne avec retour à la
  ligne automatique (au lieu d'une pile verticale), espacés pour que la
  croix de suppression reste facile à taper.
- **#54** — taille des labels des options de table légèrement augmentée.
- Colonnes latérales (chat/mute à gauche, objets à lancer à droite)
  descendues juste au-dessus de votre main — elles ne masquent plus les
  joueurs.

### Corrigé
- **#55** — à 6 joueurs, les adversaires aux extrémités de l'arc et
  leurs badges étaient coupés : caméra reculée dans toutes les scènes
  (salon compris).

## [v0.10.16] — 2026-11-22

### Modifié
- Nouveaux messages prédéfinis du chat en partie (whitelist serveur
  synchronisée).
- Chat du lobby : messages agrandis (15 → 20) pour la lisibilité mobile,
  panneau 💬 en jeu élargi pour les libellés longs.

## [v0.10.15] — 2026-11-22

### Corrigé
- Lag au premier impact d'objet lancé : les shaders des effets
  (particules, splat, gouttes, volutes) sont préchauffés une frame sous
  la table à l'ouverture de la scène au lieu d'être compilés au moment
  de l'impact.

## [v0.10.14] — 2026-11-22

### Ajouté
- **Backend production** : le serveur tourne sur un VPS dédié
  (`doodo.sylvainthomas.fr`) derrière Caddy — TLS automatique,
  service systemd durci. Fini les tunnels éphémères.
- Le client pointe désormais sur ce serveur par défaut : plus rien
  à saisir dans le champ « Serveur » (qui reste un override ; taper
  `localhost:8080` garde `ws://` pour le dev local).

### Corrigé
- Chargement du sprite perroquet en lazy-load : la CI (clone frais)
  repasse au vert — sans changement visible en jeu.

## [v0.10.13] — 2026-11-21

### Modifié
- Audit godot-master : casts `as` + test null dans kaykit, typage du
  dispatch réseau, nommage `_scene_registry` — aucun changement visible.

## [v0.10.12] — 2026-11-21

### Modifié
- Refactoring interne : les scrims des modales passent par un helper
  commun (`UI.open_modal`) et les sons de verdict partagent
  `_reveal_sfx` — aucun changement visible.

## [v0.10.11] — 2026-11-21

### Ajouté
- **#47** — son « win-dice » quand on regagne un dé (calza réussi),
  réservé au joueur concerné et synchronisé sur la fin du compteur vert.
- **#50** — la face 1 (paco/joker) affiche un perroquet pixel-art en
  couleurs à la place du pip (main, sélecteur de faces, enchères,
  révélation, mode dieu).

## [v0.10.10] — 2026-11-21

### Ajouté
- **#48** — tick haptique (15 ms) à chaque pas du stepper de quantité
  (muet aux bornes min/max).
- **#49** — lien « Comment jouer ? » sur l'accueil : modale avec les
  règles de base du Perudo, indépendantes des options de table.

## [v0.10.9] — 2026-11-21

### Ajouté
- **#25** — vibration courte au début de son tour (Android, permission
  `VIBRATE` activée dans l'export).
- **#27** — badge grisé + barre « hors-ligne » sur le compteur de dés
  d'un joueur déconnecté, pendant la fenêtre de reconnexion.
- **#28** — confirmation avant de quitter une partie en cours
  (Rester / Quitter, tap sur le fond = annuler).
- **#35** — bouton « ? » en jeu : rappel des règles de base et des
  options/règles perso actives sur la table.
- **#44** — option « Réduire les animations » : coupe pops, punchs,
  clignotements, shake et animations d'accueil (persistée).

## [v0.10.8] — 2026-11-21

### Ajouté
- **#26** — reconnexion immédiate au retour au premier plan : la socket
  morte pendant la suspension Android est repartie de zéro, ou sondée
  par un `hello` (idempotent + resync serveur).
- **#29** — keep-alive WebSocket : ping serveur toutes les 25 s contre
  les NAT 4G qui coupent les connexions inactives (logs détaillés via
  `DOODO_LOG_LEVEL=debug`).
- **#32** — bots humanisés : délai de réaction variable (0,8–3 s) et
  hésitation supplémentaire avant un dudo/calza.
- **#33** — handshake de version : le serveur envoie sa version de
  protocole dans `welcome` ; le client avertit si elle diffère
  (« mets à jour l'APK »).
- **#34** — options de table persistées : les derniers réglages de
  l'hôte (dés, timer, paco, calza, mode dieu, décor…) sont réappliqués
  à la salle suivante.

## [v0.10.7] — 2026-11-21

### Ajouté
- **#45** — révélation : la mention « X perd/regagne un dé » est agrandie
  (30 px), colorée (rouge/vert) et clignote façon néon jusqu'à la
  fermeture.

### Corrigé
- **#46** — révélation : `de-perdu.mp3` joue désormais au moment où le
  compteur vert se termine, au lieu d'arriver dès l'événement reçu
  (toujours réservé au joueur qui perd le dé).

## [v0.10.6] — 2026-11-20

### Ajouté
- **#36** — effet CRT (scanlines + vignette) partout, menu et partie,
  désactivable dans les options (activé par défaut).
- **#38** — attract mode sur l'accueil : dés flottants en fond et
  flicker néon sur le titre.
- **#39** — bulles de chat au-dessus du Mii de l'émetteur (~2,5 s),
  en plus du toast existant.
- **#40** — safe-area Android : le HUD évite l'encoche et la barre
  gestuelle.
- **#41** — jauge de timer pulsante en rouge sous les 5 s restantes.
- **#42** — micro-shake d'écran à la révélation d'un dudo/calza et
  quand tu perds un dé.

### Corrigé
- **#41** — la jauge repartait pleine à chaque interaction locale
  (stepper, faces) : la deadline était recalée d'après le
  `turn_remaining_ms` périmé du dernier snapshot. Elle n'est recalée
  qu'à l'arrivée d'un nouveau snapshot.

## [v0.10.5] — 2026-11-20

### Modifié
- **#15** — enchère : le stepper de quantité propose par défaut la
  quantité de l'enchère en cours (« 8 » après un 8×5) au lieu de
  repartir à 1. La face choisie reste inchangée ; nouvelle manche
  sans enchère → retour à 1.

### Corrigé
- **#24** — jauge de tour : largeur fixe (180 px, comme en début de
  partie). Elle se rétrécissait après la première manche : sa borne
  droite était calculée d'après la largeur de la main, mesurée pendant
  le rafraîchissement des dés.

## [v0.10.4] — 2026-11-20

### Ajouté
- **#22** — jauge de tour : barre horizontale au-dessus du panneau
  d'action, à gauche de tes dés, qui se vide de droite à gauche pendant
  le temps imparti à ton action (enchère ou choix de victime Calzone).
  Remplissage bleu clair, visible seulement pendant ton tour ; le
  serveur envoie la durée résiduelle (`turn_remaining_ms`), recalée à
  chaque snapshot — insensible au décalage d'horloge.

## [v0.10.3] — 2026-11-20

### Corrigé
- **#21** — à 2 adversaires, ils étaient placés aux extrémités de
  l'arc (215°/325°) et sortaient du champ. L'arc est maintenant
  proportionnel (~30° par siège, centré) ; il n'atteint sa pleine
  largeur qu'à partir de 5 adversaires.

## [v0.10.2] — 2026-11-20

### Modifié
- **Mode dieu (#20)** : les dés révélés des adversaires ne sont plus
  affichés en permanence au-dessus des Miis. Un tap sur le badge d'un
  siège ouvre une modale nom + dés ; un tap n'importe où la ferme.
  Un liseré ambre sur le compteur indique les sièges « révélables ».
- **Thème (#18)** : le thème sombre est activé par défaut — et réellement
  appliqué dès le premier lancement.
- **Stepper (#19)** : boutons quantité encore plus grands (76 px) et
  retour tactile turquoise.

### Corrigé
- La main du joueur passait sous le panneau d'action (invisible) :
  elle se recale maintenant au-dessus de sa hauteur réelle.
- **APK Android signé** : l'export release sans keystore produisait un
  package refusé par Android (« package non valide »).

## [v0.10.1] — 2026-11-19

Première passe de retours beta sur mobile.

### Corrigé
- **#13** — taps doublés sur mobile : chaque toucher générait aussi un
  événement souris émulé. Les switches (dont mode dieu), les dés du mode
  dieu, Calzone et les émotes basculaient/de déclenchaient deux fois.
- **#14** — contrôles d'enchère trop petits : stepper et faces de dés
  agrandis en vraies cibles tactiles.
- **#11** — écran d'accueil trop petit : cartes en largeur adaptative,
  champs et boutons densifiés.
- **#16** — « INSERT DÉ » plus visible (ambre, plus grand, accentué).
- **#12** — curseur triangle jaune flottant : ne suit plus que les vrais
  widgets et se masque quand le focus disparaît.
- **#17** — badges « i » des règles perso : d'ovales à ronds.
- **Hotfix** — crash au lancement de l'APK (scène principale absente).

## [v0.10.0] — 2026-11-19

**Beta mobile jouable.**

### Ajouté
- Export **Android APK** (arm64, signé debug) avec preset versionné.
- Champ **Serveur** configurable à l'accueil (accepte `hote.fr`,
  normalisé en `wss://…/ws`), version affichée à l'écran.
- `deploy/` : doc tunnel Cloudflare (rapide + nommé), Caddyfile,
  unit systemd — le serveur accepte `DOODO_ADDR`.

### Corrigé
- UI à l'échelle sur mobile (`canvas_items` + `expand`).

## [v0.9.7] — 2026-11-18

- **#10** — CI : actions migrées en runtime Node 24.

## [v0.9.6] — 2026-11-18

- **#5** — salle d'attente : l'hôte peut retirer un bot (croix).

## [v0.9.5] — 2026-11-18

- **#8** — popups des listes déroulantes : fond de survol thémé
  (lisible en sombre).

## [v0.9.4] — 2026-11-18

- **#7** — règles perso : badge « i » par option + modale de description.

## [v0.9.3] — 2026-11-18

- **#9** — direction « rétro arcade » : pixel font, bordures chunky,
  scanlines, palette néon — avec thème clair/sombre.

## [v0.9.2] — 2026-11-17

- Structure du dépôt : `prototype/` → `client/`, `shared/` comme
  contrat de messages.

## [v0.9.1] — 2026-11-17

- Durcissement des collisions de session : ping WebSocket + garde
  à la fermeture.

## [v0.9.0] — 2026-11-17

- CI GitHub Actions : `go test`/`vet`/`golangci-lint` + import Godot
  headless.

## [v0.8.0] — 2026-11-17

- **Règles perso (§1.5)** : Dé public, Double Paco, Salsa, Calzone,
  Pacobye — sélectionnables en options de table.

## [v0.7.0] — 2026-11-17

- Moteur de règles perso côté serveur : hooks de partie + métadonnées
  + activation par options.

## [v0.6.0] — 2026-11-16

- Effets sonores des événements de jeu + réglage volume/mute persisté.

## [v0.5.0] — 2026-11-16

- **Chat** : texte libre en salle d'attente, messages prédéfinis en jeu.

## [v0.4.0] — 2026-11-16

- **Lobby public** + liste des tables ; matchmaking rapide.
- Mode dieu rendu secret pour les non-créateurs et inerte en salle
  publique (§4.5).

## [v0.3.0] — 2026-11-15

- **Mode dieu (§4.5)** : en salle privée, le créateur choisit son
  tirage avant la première enchère et voit les dés de tous.

## [v0.2.0] — 2026-11-15

- **Options de table** configurables dans la salle d'attente
  (dés, minuteur, paco…).

## [v0.1.0] — 2026-11-15

- **Premier prototype jouable** : parties Perudo en ligne, personnages
  3D (Mii / KayKit), salons et forêt, lancers d'objets (tomates, œufs
  pourris, caca), bots, serveur Go/WebSocket autoritaire.
