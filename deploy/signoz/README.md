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
