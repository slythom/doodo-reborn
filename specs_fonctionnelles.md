# Specs fonctionnelles — Doodo (Perudo en ligne)

**Application mobile iOS/Android** permettant de jouer au **Perudo** (aussi appelé Dudo, Liar's Dice ou « menteur péruvien ») en temps réel, contre d'autres joueurs humains ou des bots.

**Beta (releases 0.x, Android only)** : jeu complet jouable en invité — salles privées/publiques, matchmaking, bots (niveau normal), spectateurs, chat prédéfini, SFX. *Le socle comptes est arrivé en avance (v0.11-v0.13) : inscription/connexion, persistance des parties, stats/ELO, badge, avatar — les détails v1 restants sont notés par section.*
**V1 (1.0.0) — lancement public** : = beta + ~~comptes joueurs, stats persistantes, conversion invité → compte, avatars, ELO~~ *(livrés en 0.x)* + pouvoirs admin/triche, historique détaillé, amis, badges/succès, OAuth, anglais, export iOS. **Toutes les features décrites dans ce document sont prévues pour la v1** — il n'y a pas de v2 planifiée.

*Les jalons beta/v1 sont du scope produit ; les releases suivent semver (beta → 0.x, v1 → 1.0.0 ; les évolutions post-lancement suivront en 1.x/2.0 selon l'ampleur). Les choix de stack et les specs techniques sont traités dans `specs_techniques.md`.*

---

## 1. Règles du jeu

### 1.1 Règles de base (toujours actives)

- 2 à 6 joueurs par partie, chacun commence avec N dés (5 par défaut, configurable 3-5).
- Les sièges autour de la table et le premier enchérisseur de la manche 1 sont **tirés au sort** au lancement ; les tours suivent le **sens horaire**.
- Chaque joueur lance ses dés sous son gobelet ; seul lui voit son tirage.
- Le joueur débutant la manche fait une **enchère** : « Il y a au moins **X** dés de valeur **V** sur la table ».
- À son tour, un joueur peut :
  - **Surenchérir** : produire une enchère légale (cf. §1.2).
  - **Dudo !** (« je doute ») : tous les dés sont révélés. Si l'enchère était **strictement surestimée** (moins de X dés de valeur V en comptant les Pacos si joker), l'enchérisseur perd un dé ; sinon c'est celui qui a dit Dudo qui perd un dé.
  - **Calza !** (« exact ! ») : réservé au **joueur dont c'est le tour**. Si l'enchère est **exactement juste** (exactement X dés de valeur V), le calzeur **regagne un dé** (sans dépasser son nombre de dés de départ) ; sinon il en perd un.
- Un joueur à 0 dé est éliminé. La partie se termine quand il ne reste qu'un joueur.

**Qui entame la manche suivante :**
- Dudo → le joueur qui a perdu le dé entame ; s'il a été éliminé, c'est le joueur suivant dans le sens horaire.
- Calza réussi (personne ne perd de dé) → le calzeur entame.
- Calza raté → le calzeur (qui a perdu un dé) entame ; éliminé → suivant horaire.

### 1.2 Enchères valides

Une enchère `(X', V')` est légale après `(X, V)` si et seulement si :

- `X' > X` (valeur libre), **ou**
- `X' = X` et `V' > V`,

avec les transitions Pacos (valeur 1) :

- Passer aux Pacos : nouvelle quantité = `ceil(X / 2)`.
- Quitter les Pacos pour une valeur normale : nouvelle quantité minimum = `2X + 1`.

La **première enchère d'une manche ne peut pas porter sur les Pacos** — sauf en manche Palifico, où le premier enchérisseur fixe librement la valeur (§1.3).

Les règles d'enchère liées aux Pacos (interdiction en ouverture, transitions `ceil(X/2)` / `2X+1`) sont **structurelles** : elles s'appliquent que l'option « Paco joker » soit active ou non — celle-ci ne modifie que le décompte. Avec joker désactivé, une enchère sur les Pacos reste possible mais ne compte que les vrais 1 (variante « hardcore »).

Il n'existe **pas de variante officielle** de la règle de surenchère ; les variantes éventuelles relèvent des règles personnalisées (§1.5).

### 1.3 Options configurables par table

Le créateur de la partie choisit avant le lancement. Les options sont **figées au lancement** (non modifiables en cours de partie).

| Option | Choix | Défaut |
|---|---|---|
| Nombre de dés de départ | 3 à 5 | 5 |
| Paco joker | oui / non | oui |
| Calza autorisé | oui / non | oui |
| Manche Palifico | oui / non | oui |
| Timer par action | 15 s / 30 s / 60 s / off | 30 s |
| Nombre max de joueurs | 2 à 6 | 6 |
| Remplacement par bot après déconnexion | oui / non | oui |
| Spectateurs & chat spectateurs | oui / non | oui |
| Scène / décor 3D | `salon` (défaut) + scènes ajoutées au fil des versions — choisie en salle d'attente, figée au lancement | `salon` |
| Règles personnalisées | toggles individuels (cf. §1.5) | toutes off |
| Mode dieu | oui / non — **salles privées uniquement** | non — rend la partie non classée |

*Mode dieu et règles personnalisées : jouables dès la beta ; l'effet « non classé » (`ranked_safe`) ne prend sens qu'en v1, quand les stats existent.*

**Manche Palifico** (si activée) : le passage d'un joueur à **exactement 1 dé** « arme » une manche Palifico, jouée à la manche suivante — même si le joueur a regagné des dés entre-temps. Pendant cette manche : les Pacos ne sont **pas** jokers (mais restent enchérissables comme valeur), et la valeur des dés ne peut pas changer (le **premier enchérisseur fixe la valeur**, seule la quantité augmente ensuite). Ne peut survenir qu'**une fois par joueur et par partie** ; si plusieurs joueurs déclenchent en même temps, une seule manche Palifico partagée a lieu ; si le joueur déclencheur est éliminé avant sa manche Palifico, elle n'a pas lieu.

### 1.4 Cas limites à gérer

- Calza quand le calzeur est déjà à son nombre max de dés : le regagner est impossible → le Calza réussi ne fait que valider l'enchère (aucun dé perdu par personne).
- Dudo / Calza hors de son tour : impossible (boutons désactivés côté client, rejet côté serveur).
- **Abandon ou expulsion en cours de partie** : le joueur est éliminé, ses dés retirés immédiatement du comptage ; **l'enchère debout reste valable** pour le décompte et le jeu continue au joueur suivant dans le sens horaire.
- **Expiration du timer** : action automatique = enchère minimale légale, calculée ainsi : si l'enchère debout est sur les Pacos `(X, Paco)` → `(2X+1, valeur 2)` ; sinon → `(X+1, V)` (même valeur, quantité +1). Jamais de Dudo/Calza automatique.
- **Tous les joueurs humains déconnectés** : la partie se met en pause le temps de la grâce de reconnexion (60 s, §4.3) puis les bots **finissent la partie en simulation instantanée** — game_over normal, enregistrée avec le vrai classement simulé (livré v0.13.1 ; avant : annulation sans stats).
- Égalité sur enchère exacte → Dudo perdant pour le douteur (règle standard).
- Fin de partie : classement des joueurs par ordre d'élimination (le dernier éliminé finit 2ᵉ, etc.).

### 1.5 Règles personnalisées (house rules)

- Le moteur de règles est **modulaire** : des variantes maison — définies pendant le dev — viennent s'ajouter aux options officielles et sont activables individuellement par le créateur de la table. Les variantes de la règle de surenchère, notamment, vivent ici et non dans les options officielles.
- Chaque règle perso déclare : un **nom**, une **description courte** (affichée dans les options de table), et ses **incompatibilités** (avec d'autres règles perso ou des options officielles — ex. une règle qui neutralise les Pacos est incompatible avec « Paco joker »).
- Une partie avec règles personnalisées reste éligible aux stats sauf si la règle casse l'équité (déclaré par règle : `ranked_safe: false` → partie non classée).
- Les règles implémentées (v0.8) :
  - « **Dé public** » — un dé de chaque joueur est révélé à toute la table en début de manche (visible sous le pseudo de chacun).
  - « **Double Paco** » — les Pacos comptent double au décompte. Requiert « Paco joker » : sans jokers, les pacos n'entrent pas au décompte et la règle serait inerte — la combinaison est refusée.
  - « **Salsa** » — n'importe quel joueur vivant peut enchérir ou douter hors de son tour ; après chaque action, l'obligation de parler retombe sur le successeur naturel du dernier acteur. Le Calza reste réservé au joueur de tour.
  - « **Calzone** » — sur un Calza réussi, le calzeur ne regagne pas un dé : il **vole un dé à l'adversaire de son choix** (écran de sélection ; pas de choix avant la fin du timer ou abandon = victime automatique, d'abord l'enchérisseur contesté). Inerte si le calzeur est déjà à son maximum de dés. Requiert « Calza ».
  - « **Pacobye** » — tirage 100 % Pacos : le joueur est éliminé d'office et la manche est relancée. Ne s'applique qu'avec **4 ou 5 dés en main** ; en dessous, la règle disparaît (un tirage de 2-3 pacos ne condamne plus).
- Le moteur de hooks (v0.7, `internal/rules` ; étendu v0.8) couvre sept points d'extension : **validation d'enchère** (`BidFilter`, `MinBidder`), **décompte** (`Weighter`), **perte/gain de dé et élimination** (`DieLoser`, `DieGainer`, `Survivor`, `DieStealer`), **conditions de manche** (`Rounder`, `InvalidRoller`), **éligibilité d'action** (`TurnFilter`) et **visibilité des dés** (`Revealer`). Une règle n'implémente que les hooks dont elle a besoin ; aucune règle active = jeu strictement inchangé.
- Le client affiche les règles actives en partie (pills sous le bandeau d'enchère) ; les dés publics apparaissent sous le pseudo de chaque joueur.

---

## 2. Comptes joueurs

### 2.1 Invité (sans compte) — dès la beta

- Un **pseudo** suffit pour jouer (validation : 2-20 caractères, alphanum + quelques symboles).
- **Unicité des pseudos** : un pseudo invité est refusé (avec suggestion alternative) s'il est déjà pris par un compte enregistré ou par un invité actuellement connecté.
- Un jeton invité est stocké en local pour permettre la reconnexion.
- En **beta**, un invité n'a **aucun cumul de stats visible** : seul l'écran de fin de partie (§4.4) affiche les statistiques de la partie jouée. Depuis **v0.11** ses parties sont quand même enregistrées côté serveur (indexées sur son jeton) mais restent **invisibles** — elles deviennent les siennes à la conversion en compte (§2.2).

### 2.2 Compte (optionnel) — livré v0.11 (OAuth restant v1)

- Inscription : pseudo unique + email + mot de passe — **livré** (hash argon2id, email validé au format seul, pas de vérification d'envoi) ; OAuth Google/Discord envisageable en v1.
- Avec un compte : pseudo réservé, statistiques persistées, avatar — **livré** (v0.13 : upload depuis la galerie, PNG 128×128 côté serveur).
- **Conversion invité → compte** : un invité peut convertir son pseudo en compte sans perdre ses stats, car celles-ci sont stockées **serveur, indexées sur le jeton** (invité ou compte) — **livré** : l'inscription fige aussi `account_id` sur les participations passées (elles survivent au logout). Si son pseudo est déjà réservé par un autre compte, le changement de pseudo est obligatoire, avec avertissement explicite. (Les testeurs de la beta repartent de zéro : rien n'était persisté avant v0.11.)

### 2.3 Stats & progression — partiellement livré (v0.12/v0.13)

- **Profil in-app** (modale « Compte », pas de page web) — **livré** : parties jouées, **distribution des places** (« #1 : X% · #2 : Y% · #3 : Z% · reste : W% »), calzas réussis, dés perdus, ELO.
- **Badge de statut** (livré v0.13) — palier affiché selon le win rate : <20 % « Noob », 20 « Pas ouf », 30 « OK », 40 « Bien ! », 50 « Archi propre », 60 « Chaud patate », 70 « ELITE », 80 « Gobelet d'or », ≥90 « Tricheur éhonté » ; « Nouveau » à 0 partie.
- **ELO** (livré v0.12) : base 1000, K=32, score = part de sièges battus `1 − (placement−1)/(n−1)` — parties **classées uniquement** ; pas de pondération par le niveau des adversaires pour l'instant (à raffiner v1 si besoin).
- Les parties **non classées** (mode dieu, ou règle perso `ranked_safe: false`) sont **exclues purement** des stats — pas de compartiment séparé. *(Elles sont enregistrées avec `ranked=0` : comptées dans les totaux affichés — parties, places, calzas — mais ignorées par l'ELO.)*
- **Amis** (livré v0.13.5) : ajout par pseudo ou tap sur un joueur en salle, demandes avec acceptation (entrantes/sortantes), liste avec présence (hors ligne / en ligne / en salle / en partie + code de salle), badge WR et ELO par ami. **Invitation directe** : bouton INVITER par ami en ligne quand on est en salle → notification in-app chez lui → REJOINDRE.
- **Avatar & badge visibles aux autres** (livré v0.13.6) : en salle d'attente, les joueurs-comptes affichent avatar + badge de statut à côté de leur pseudo ; en partie, l'avatar orne le badge-siège. `room_state` porte `account`/`avatar`/`games`/`wins` par joueur humain (enrichi dans `emit`, absent pour invités/bots) ; la liste d'amis expose `avatar` — images via `GET /avatars/{id}.png`, cache client.
- Reste v1 : historique détaillé des parties, badges/succès.

---

## 3. Rejoindre une partie

Trois points d'entrée, tous disponibles en v1 :

### 3.1 Salle privée (code)

- Un joueur **crée** une table : il choisit les options (§1.3), le système génère un **code à 6 caractères** tirés de `A-Z2-9` privé de `I/O/0/1` (anti-ambiguïté), insensible à la casse — ex. `X4KPD2` — et un lien partageable `https://<domaine>/join/XXXXXX` (livré v0.13.4 — voir niveau 2 ci-dessous).
- La table porte automatiquement le nom **« Table de \<pseudo du créateur\> »**.
- Les amis rejoignent via le code ou le lien : le lien ouvre une **page web** (code affiché, état de la salle, copie presse-papiers, téléchargement de l'APK pour qui n'a pas l'app) ; dans l'app on rejoint par le code. **Niveau 2 (restant)** : Android App Links — le lien ouvre directement l'app et rejoint la salle ; nécessite le build gradle (intent-filter https + `assetlinks.json`).
- **Invitation** : bouton « INVITER » en salle d'attente → feuille de partage Android (WhatsApp, SMS…) ou copie du lien ; les **amis en ligne** sont invitables directement in-app (modale AMIS, notification + bouton REJOINDRE chez l'invité — livré v0.13.5).
- Le créateur lance la partie quand il veut, dès **≥ 2 joueurs** — les bots comptant dans le total (minimum donc : 1 humain + 1 bot). La partie démarre avec les joueurs présents ; les places vides ne sont pas recomblées automatiquement (le créateur ajoute les bots manuellement).
- **Salle pleine** (nombre max atteint) : le visiteur reçoit « salle pleine » + bouton « Regarder en spectateur » si la partie est en cours ; sinon simple erreur.
- **Joueurs expulsés** : le code/lien ne fonctionne plus pour eux pour la durée de la table.

### 3.2 Lobby public

- Page à **deux onglets** :
  - « En attente » : tables publiques joignables en joueur (nom « Table de X », nb de joueurs, options principales, bouton « Rejoindre »).
  - « En cours » : parties publiques en jeu, joignables en **spectateur**.
- Filtrage (nb de joueurs, options de règles) — nice to have v1.
- Le créateur d'une salle peut la basculer publique/privée tant qu'elle n'a pas démarré.

### 3.3 Matchmaking automatique

- Bouton « Partie rapide » : file d'attente qui vise une table standard de **6 joueurs**, options standard (5 dés, paco joker, calza, palifico, timer 30 s, remplacement bot et spectateurs activés).
- **6 humains réunis → lancement immédiat.**
- **60 s sans atteindre 6 joueurs → les sièges vides sont remplis automatiquement par des bots** et la partie démarre (même à 1 humain + 5 bots). Pas de proposition ni de vote : le remplissage est automatique.

---

## 4. Déroulé d'une partie

### 4.1 Salle d'attente

- Liste des joueurs présents et options de la table (modifiables par le créateur uniquement, jusqu'au lancement).
- **Chat de salle en texte libre** (salles privées : entre amis, pas de modération en v1).
- Le créateur peut : ajouter/retirer des bots, expulser un joueur (ban pour la durée de la table), basculer publique/privée, **choisir la scène/décor 3D** (§1.3), lancer la partie. Tout joueur peut **inviter** : bouton « INVITER » → partage du lien `/join/CODE` (§3.1).
- **Départ du créateur en salle** : l'hosting est transféré au joueur humain le plus ancien ; s'il ne reste que des bots ou plus personne, la salle se ferme.

### 4.2 En jeu

**Ce que chaque joueur voit :**
- Ses propres dés (valeurs réelles) ; pour les autres : uniquement leur **nombre** de dés restants.
- L'enchère courante, l'historique des enchères de la manche.
- Indicateur du joueur dont c'est le tour (avec compte à rebours si timer).
- Boutons d'action contextualisés : Surenchérir (sélecteur quantité/valeur), Dudo, Calza.
- Animation de lancement de dés et de révélation (mobile-first, §7).
- **Pas d'avatars en beta** : les joueurs sont identifiés par leur pseudo (les avatars arrivent avec les comptes en v1).

**Révélation :** après un Dudo/Calza, tous les dés sont montrés brièvement, le comptage des dés correspondants (Pacos inclus si joker) est affiché, le perdant de la manche est animé (perte d'un dé). Le **timer est suspendu pendant toute la phase de résolution** (révélation → perte de dé → début de la manche suivante) et repart à zéro à chaque tour.

### 4.3 Fonctionnalités transverses

- **Chat** : texte libre en salle d'attente ; en partie et en matchmaking/public, messages **prédéfinis** (« Salut ! », « Bien joué ! », « Merci ! », « Oups… », « Wow ! », « GG ! », « Menteur ! ») + quelques emotes prédéfinies (tomate, caca, œuf lancés par tap sur l'adversaire). **Canal unique** : le chat spectateurs est visible des joueurs en cours de partie. La liste des SFX est arrêtée en dev (non spécifiée ici).
- **Mode spectateur** : rejoignable depuis l'onglet « En cours » du lobby (tables publiques) ou via le lien/code (tables privées aussi). Les spectateurs voient le nombre de dés de chaque joueur, pas les valeurs. Activable/désactivable par option de table (§1.3).
- **Reconnexion** : un joueur déconnecté a **60 s** pour revenir (même pseudo/jeton). Pendant ce temps : ses dés restent en jeu, le timer de son tour continue et son expiration déclenche l'enchère automatique (§1.4). Passé le délai : le joueur est éliminé, **ou** remplacé par un bot si l'option de table l'autorise (défaut oui). Un joueur remplacé par un bot **reprend le contrôle** s'il revient avant la fin de la partie ; un joueur éliminé revient en spectateur.
- **Timer de tour** : si activé, à expiration → enchère minimale automatique (formule §1.4).
- **Abandon volontaire** : bouton « Quitter » avec confirmation ; équivaut à une élimination (§1.4). Le départ du créateur en cours de partie est un abandon ordinaire — la table continue sans host.
- **Bruitages** : SFX sur les moments clés — lancer de dés, gobelet soulevé/posé, annonce « Dudo ! », annonce « Calza ! », révélation des dés, dé perdu, élimination, victoire, notification de son tour. Réglage volume/muet dans les paramètres ; sons **embarqués** dans l'app (jouables hors-ligne, pas de latence réseau). Couplage avec retour haptique léger sur les actions importantes (nice to have).

### 4.4 Fin de partie

- Écran de fin : classement, statistiques marquantes de la partie (nb de Calza réussis, dudos réussis). En beta, c'est le **seul** affichage de stats ; en v1, les invités n'ont toujours pas de profil (leurs stats ne deviennent visibles qu'après conversion).
- Boutons : « Revanche » (retour en salle d'attente avec les mêmes options et les joueurs encore présents ; les places libres peuvent être recomblées par des bots ou de nouveaux joueurs), « Retour au lobby », « Partager ».
- Mise à jour des stats persistées (v1) — comptes et jetons invités.

### 4.5 God mode

Deux déclinaisons distinctes :

**Pouvoirs admin** — **v1 uniquement**, attachés au compte admin, utilisables dans n'importe quelle partie, y compris en spectateur :
- Voir le contenu de tous les gobelets en temps réel.
- Fixer le prochain tirage de dés de n'importe quel joueur (y compris soi-même).
- Forcer la résolution d'une manche, expulser un joueur, terminer la partie.
- Panneau d'admin discret en surimpression ; **invisible pour les autres joueurs** ; chaque action admin est journalisée.

**Mode dieu (option de table)** — **dès la beta**, activable par le créateur d'une **salle privée** uniquement, aucune indication de son activation ou non — ni en jeu ni en salle d'attente — sauf pour le créateur lui-même (le toggle n'est affiché qu'à lui) :
- Le créateur de la partie voit les dés de tous les adversaires en temps réel.
- Le créateur de la partie **choisit** ses dés au lieu de les lancer, à chaque manche — tant que **lui-même** n'a pas enchéri dans la manche : un adversaire qui ouvre les enchères ne ferme pas la fenêtre (#62). Le choix remplace le lancer ; enchérir le fige (il ne doit pas pouvoir suivre sa propre enchère). S'il ne confirme pas, le tirage lancé est conservé.
- Passer la table en **publique** désactive le mode dieu : le toggle passe « off » et se verrouille tant que la table est publique ; repasser en **privée** le déverrouille (off — à réactiver à la main).
- Parties en mode dieu automatiquement **non classées** et exclues des stats ; indisponible via le matchmaking, et le lobby public ne révèle jamais qu'une table est en mode dieu.
- Pensé pour le fun entre amis et pour tester les règles personnalisées.

---

## 5. Bots

- Complètent les tables (choix du créateur : nombre de bots) et le matchmaking (remplissage automatique §3.3) et remplacent les joueurs déconnectés (option §1.3).
- **V1 : un seul niveau « normal »**, sans sélecteur de difficulté. L'interface interne prévoit le paramètre difficulté pour le brancher plus tard. Les niveaux envisagés :
  - **Facile** : enchères quasi-aléatoires plausibles, Dudo sur probabilité grossière.
  - **Normal** : raisonnement probabiliste (probabilité que l'enchère soit vraie compte tenu de ses propres dés), bluff léger, Calza quand l'enchère est très probablement exacte. *Affiné v0.13.2 (#56) : les relances ne copient plus l'enchère minimale — tirage pondéré parmi les enchères légales, biaisé vers les faces détenues (pacos jokers compris), passage aux pacos possible, sortie de paco sur face variée.*
  - **Difficile** : prend en compte l'historique des enchères des adversaires dans la manche.
- Les bots jouent avec une latence simulée (1-3 s) pour rester naturels.

---

## 6. Parcours utilisateurs

1. **Premier visiteur** : landing → pseudo → choix « Partie rapide » / « Créer une table » / « Voir le lobby » → partie.
2. **Joueur avec lien** : ouvre le lien → page d'invitation (code, état, téléchargement de l'APK) → ouvre l'app → pseudo (ou login) → rejoint la salle par le code (en **spectateur** si la partie est déjà en cours). *Niveau 2 : le lien ouvre directement l'app et rejoint la salle — App Links, restant.*
3. **Joueur compte (v1)** : login → accueil avec son profil/stats → rejoint ou crée une table → stats mises à jour en fin de partie.
4. **Spectateur** : lobby → onglet « En cours » → observe une partie.

---

## 7. UX & interface

- **Application native iOS/Android** (cible principale) : distribuée via Play Store / App Store, retour haptique sur les actions. Une version web navigateur pourra suivre (codebase partagée) mais n'est pas l'objectif de la v1.
- **Mobile-first** : jouable à une main ; actions principales en bas d'écran, pouce-friendly.
- **Rendu 3D, vue première personne** : le joueur est assis à la table et voit les autres joueurs (identifiés par leur pseudo) autour d'elle, leurs gobelets et le nombre de dés restants ; ses propres dés sont visibles sous son gobelet. Animations : lancer de dés, gobelet soulevé, révélation. Fluide sur smartphone milieu de gamme. HUD 2D (boutons d'action, chat) superposé à la scène.
- Orientation : **portrait verrouillé** en v1 (paysage réévalué ultérieurement) ; la caméra et le HUD sont pensés pour le portrait (table et adversaires devant/en haut, propres dés et actions en bas).
- Accessibilité de base : contrastes suffisants, tailles de tap-target ≥ 44 px, indication du tour autre que par la couleur seule.
- Langue : **français uniquement en beta** ; l'anglais arrive en v1 (structure i18n prête dès le départ).

---

## 8. Hors périmètre (v1)

*Rappel : tout le périmètre décrit dans ce document fait partie de la **v1** — c'est la **beta** qui se limite à la partie « invité » (pas de comptes, stats, avatars, admin, ELO, amis, badges ni anglais).*

- Monétisation, achats intégrés, cosmétiques payants.
- Tournois, brackets, parties multijoueurs > 6.
- Chat vocal, webcam, chat texte libre en partie (prédéfini uniquement).
- Version web navigateur du client (codebase partagée, chantier ultérieur).
- Notifications push.
- Mode paysage / tablette.
- Signalement de joueurs, modération, pénalité pour abandons répétés (un taux d'abandon pourra néanmoins entrer dans les stats v1).
- Anti-triche avancé (multi-comptes, collusion) — hors détection serveur basique.

---

## 9. Indicateurs de succès (beta)

- Une partie complète 4 joueurs jouable de bout en bout sans bug bloquant.
- Reconnexion fonctionnelle dans les cas courants (délai de grâce de 60 s respecté).
- Bots « normaux » jouant une partie crédible.
- Utilisable confortablement en 4G sur smartphone milieu de gamme (60 fps sur la scène 3D).
