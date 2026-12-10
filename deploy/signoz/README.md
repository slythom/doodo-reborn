# SigNoz (observabilité, #51)

Stack self-hosted installée via Foundry (`foundryctl`) sur le VPS.

- `casting.yaml` : la source de vérité — patches JSON appliqués aux
  fichiers générés dans `~/signoz/pours/` (ne JAMAIS éditer pours/).
- Redéployer : `cd ~/signoz && foundryctl cast -f casting.yaml`.

## Carte

- UI : https://signoz.doodo.sylvainthomas.fr (Caddy → 127.0.0.1:3301)
- OTLP : 127.0.0.1:4317/4318 (loopback uniquement — rouvrir + auth si
  une source externe doit pousser)
- Logs doodo-server : receiver `filelog/doodo` tail
  `/var/log/doodo/app.log` (écrit par slog via `DOODO_LOG_FILE`,
  voir doodo-server.service), étiqueté `service.name = doodo-server`.
  Filtre UI : Logs → service.name = doodo-server.
- Le receiver `journald` est inutilisable : l'image signoz-otel-collector
  n'embarque pas le binaire `journalctl`.
- ClickHouse épinglé 25.12.5 : les builds ≥26.6 exigent AVX2 que le
  CPU du VPS n'a pas.
- Métriques hôte : receiver `hostmetrics` minimal (cpu/load/memory/
  filesystem, 30 s), étiqueté `host.name = dev4all-vps`. cpu/mem/load
  lisent /proc (vue hôte native) ; `filesystem` filtre sur le bind-mount
  `/hostfs` (= `/` de l'hôte) → `statfs` renvoie le disque racine du VPS
  via `system.filesystem.usage` (états free/used/reserved). Pas de
  `pid: host`/`HOST_*` : inutiles pour ces 4 scrapers.
- `resource/host` (processeur) injecte `host.name = dev4all-vps` dans
  le pipeline metrics — requis par la page Infrastructure de l'UI (le
  champ `resource` du receiver hostmetrics est ignoré, ce n'est pas un
  stanza input).
- Sonde dispo : receiver `httpcheck/doodo` ping `GET /healthz` toutes
  les 30 s. `httpcheck.status{http.status_class="2xx"}` vaut 1 quand le
  site répond — alerte à créer dans l'UI sur 2xx=0 ou 5xx>0.

- Alerting mail : secrets dans `~/signoz/.env` (chmod 600, NON
  versionné) monté via `env_file` sur `signoz-signoz-0`. DEUX familles
  de vars, toutes deux requises :
  - `SIGNOZ_EMAILING_SMTP_*` — mails système (invitations, reset).
    Attention : c'est bien `EMAILING_SMTP_*`, les versions plates
    (`EMAILING_FROM`…) font crasher au boot (« parse 'from' address »).
  - `SIGNOZ_ALERTMANAGER_SIGNOZ_GLOBAL_SMTP__{SMARTHOST,FROM,
    AUTH__USERNAME,AUTH__PASSWORD,REQUIRE__TLS}` — channel email des
    alertes (le `smarthost` du channel retombe sur ce global ; sans lui
    le bouton Test échoue en « establish connection to server »).
  Après édition du .env : recréer le container (`docker compose -f
  ~/signoz/pours/deployment/compose.yaml up -d --force-recreate
  signoz-signoz-0`) — un simple restart ne recharge pas env_file.
  Test : Settings → Notification Channels → bouton Test.
- Règle d'alerte : « Doodo Server HTTP Alert » (httpcheck 2xx < 1 ou
  absent → critical, canal email).

## Pièges casting

- `add` sur un chemin `list/-` AJOUTE à la liste ; `add` sur une clé
  existante la REMPLACE (un `add /environment` a déjà écrasé les vars
  du service → utiliser `/environment/-` par variable).
- Un nom de receiver avec `/` s'échappe en JSON Pointer : `filelog/doodo`
  → path `/receivers/filelog~1doodo`.
- Changer `ingester.yaml` ne recrée PAS le container (config montée) :
  `docker restart signoz-ingester-1` après le cast.
