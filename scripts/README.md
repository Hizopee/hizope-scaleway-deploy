# Déploiement manuel (quand GitHub Actions est bloqué)

> **Où lancer quoi ?**
> - `deploy-manuel.sh` : **sur le VPS** shared-vps (`ssh root@62.210.78.72`), jamais sur le PC.
> - `build-mobile-local.ps1` : **sur le PC Windows** (PowerShell), pour les applis Flutter.

À utiliser quand les quotas GitHub (minutes, limite de dépenses, artefacts) empêchent les
workflows `deploy*.yml` de tourner. Les règles habituelles restent valables : audit avant
toute mise en prod et accord de Joyce.

## Avant la première fois
1. Créer un jeton GitHub **classic** (https://github.com/settings/tokens), droits `repo` +
   `read:packages`, expiration courte. Ne jamais le coller dans une conversation.
2. Sur le VPS : `cd ~/hizope-scaleway-deploy && git pull` (pour avoir ce dossier `scripts/`).

## Sur le VPS
```bash
cd ~/hizope-scaleway-deploy
./scripts/deploy-manuel.sh liste                 # les cibles
./scripts/deploy-manuel.sh cmicrolocks-api       # mode auto
```
Le jeton est demandé (saisie invisible), sauf s'il est gardé sur le VPS :
```bash
install -d -m 700 /root/.config/deploy-manuel
( umask 077; read -rs -p "Jeton : " T; echo; printf '%s' "$T" > /root/.config/deploy-manuel/gh-token )
ls -l /root/.config/deploy-manuel/gh-token     # -rw------- root
```
Le script refuse le fichier s'il n'est pas en 600 / root. Pour le retirer : `shred -u /root/.config/deploy-manuel/gh-token`.

| Cas | Commande | Ce qui se passe |
|---|---|---|
| Auto (conseillé) | `<cible>` | Lit le dernier commit de la branche. Si son image existe déjà sur ghcr.io (Actions a construit mais pas déployé) → elle est tirée. Sinon → construite sur le VPS. |
| (a) image déjà poussée | `<cible> --image` | `pull` de l'étiquette `:main`/`:integration` puis `up -d --no-build`, comme le workflow. |
| (b) pas d'image | `<cible> --build` | Code récupéré au bon commit dans `/root/deploy-manuel/src`, image construite sur le VPS (long, gourmand en mémoire/disque). |
| Autre commit | `--ref <sha ou branche>` | |
| Retour arrière | `<cible> --retour` | Remet l'image (ou le site) d'avant le dernier déploiement manuel. Ne défait pas les migrations. |
| Contrôle seul | `<cible> --verifier` | État du conteneur + journaux, ne change rien. |

À chaque déploiement d'API, le script :
1. prend le **verrou commun** `/var/lock/shared-vps-deploy.lock` (le même que les workflows ; créé s'il manque) et, pour LoveList, `/var/lock/lovelist-deploy.lock` ;
2. garde l'image en service sous l'étiquette `retour-<service>` ;
3. **sauvegarde la base** (`pg_dump`) dans `/root/deploy-manuel/sauvegardes/` (5 dernières gardées) et affiche la commande de restauration ;
4. lance les migrations EF pour LoveList (les autres API les appliquent au démarrage) ;
5. `up -d --no-build`, puis **vérifie** : `ps`, redémarrages, 40 dernières lignes de journaux.

Journal des actions : `/root/deploy-manuel/journal.log`.

Cibles : `cmicrolocks-api`, `cmicrolocks-int-api`, `lovelist-api`, `lovelist-int-api`, `gaia-api`,
`pilotage-api`, `lazulitteraire` (api + web), et les sites statiques `cmicrolocks-admin(-int)`,
`cmicrolocks-web(-int)`, `lovelist-web(-int)`, `pilotage-web` (toujours construits sur le VPS
dans un conteneur `node:22` jetable ; tests lancés avant le build).

Site cliente CMicrolocks : exporter avant `VITE_GOOGLE_CLIENT_ID=...` (variable GitHub du dépôt), sinon la connexion Google sera absente.

> Un prochain workflow GitHub qui fait `docker image prune -af` efface les images `retour-*`.
> Le retour arrière est donc à faire juste après le déploiement manuel.

## Sur le PC Windows (applis Flutter)
```powershell
cd C:\Users\sharo\OneDrive\Documents\DEV\hizope-scaleway-deploy\scripts
.\build-mobile-local.ps1 -App gaia -Dossier <dossier du projet> -BuildName 1.0.3 -BuildNumber 42
```
`-App` : `gaia`, `lovelist` ou `cmicrolocks`. `-BuildNumber` doit dépasser le dernier code
envoyé sur Google Play. Il faut `android\key.properties` + le keystore d'upload (et
`google-services.json` pour CMicrolocks) dans le projet. L'AAB est à déposer à la main dans
la Play Console (piste Test interne). Si PowerShell refuse le script :
`powershell -ExecutionPolicy Bypass -File .\build-mobile-local.ps1 ...`
