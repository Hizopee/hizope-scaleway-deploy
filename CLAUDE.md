# hizope-scaleway-deploy
Infrastructure (Docker Compose + Caddy) des VPS Scaleway : `gaia-vps/` (Gaia) et `shared-vps/` (CMicrolocks, LoveList, Lazulitteraire, site hizope). Bases PostgreSQL managées séparées par appli.

## Commandes
- Valider un compose : `docker compose -f shared-vps/docker-compose.prod.yml config` (idem `gaia-vps/`) ; local : `docker-compose.local.yml`
- Docs d'exploitation : `README.md`, `shared-vps/*.md` (migration, intégration, admin Gaia, Lazulitteraire).

## Conventions
- Prod : toute modif (Caddyfile, compose, variables) est sensible → audit-securite avant, ops en lecture seule sur les serveurs.
- Secrets uniquement dans les `.env` des VPS (voir `.env.example`), jamais dans git. Rechargement Caddy : suivre la doc du dépôt.

## Git
- Branche `main` = production (déploiement auto). Travail en branche `feat/…` / `fix/…` puis PR vers `main`, fusionnée par la session architecte ; promotion en prod seulement après audit-securite + accord de Joyce.
- Commits et PR en français, courts. Une PR = une tâche.
- Ne jamais lire ni committer de secret (`.env*`, clés, mots de passe).
