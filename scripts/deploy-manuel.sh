#!/usr/bin/env bash
# =====================================================================================
#  À LANCER SUR LE VPS shared-vps (62.210.78.72), en root, PAS sur le PC Windows.
#
#      ssh root@62.210.78.72
#      cd ~/hizope-scaleway-deploy && git pull
#      ./scripts/deploy-manuel.sh <cible> [options]
#
#  Déploiement manuel de secours, quand GitHub Actions est bloqué (minutes épuisées,
#  limite de dépenses, quota d'artefacts...). Refait à la main ce que font les workflows
#  .github/workflows/deploy*.yml de chaque dépôt. Mode d'emploi : scripts/README.md.
# =====================================================================================
#
# Usage :
#   ./scripts/deploy-manuel.sh liste                       # cibles disponibles
#   ./scripts/deploy-manuel.sh <cible>                     # mode auto (voir ci-dessous)
#   ./scripts/deploy-manuel.sh <cible> --image             # cas (a) : tirer l'étiquette ghcr.io telle quelle
#   ./scripts/deploy-manuel.sh <cible> --build             # cas (b) : construire l'image SUR LE VPS
#   ./scripts/deploy-manuel.sh <cible> --ref <sha|branche> # autre commit que la tête de la branche
#   ./scripts/deploy-manuel.sh <cible> --retour            # retour à l'image d'avant le dernier déploiement manuel
#   ./scripts/deploy-manuel.sh <cible> --verifier          # état + journaux, ne change rien
#   ajouter --oui pour ne pas avoir à confirmer.
#
# Mode auto (par défaut) : lit le commit de tête de la branche sur GitHub. Si l'image de ce
# commit existe déjà sur ghcr.io (Actions a construit l'image mais pas déployé), elle est
# tirée (cas a). Sinon elle est construite sur le VPS depuis le code de ce commit (cas b).
# Les sites statiques (Vite) sont toujours construits sur le VPS dans un conteneur node jetable.
#
# Jeton : un jeton GitHub "classic" de Joyce avec les droits `repo` (lecture du code) et
# `read:packages` (images ghcr.io). Demandé au lancement, jamais écrit sur le disque.
# Il peut aussi être fourni par la variable GH_TOKEN, ou gardé dans /root/.config/deploy-manuel/gh-token
# (root, droits 600 : voir scripts/README.md).
set -Eeuo pipefail

INFRA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHARED="$INFRA_DIR/shared-vps"
COMPOSE=(docker compose -f "$SHARED/docker-compose.prod.yml")
WORK="/root/deploy-manuel"                # sources, sauvegardes, journal
LOCK_COMMUN="/var/lock/shared-vps-deploy.lock"
LOCK_LOVELIST="/var/lock/lovelist-deploy.lock"
FICHIER_JETON="/root/.config/deploy-manuel/gh-token"

rouge() { printf '\033[31m%s\033[0m\n' "$*"; }
vert()  { printf '\033[32m%s\033[0m\n' "$*"; }
info()  { printf '\033[36m==> %s\033[0m\n' "$*"; }
stop()  { rouge "❌ $*"; exit 1; }

# -------------------------------------------------------------------------------------
# Cibles. Champs : type | dépôt | branche | services compose | image | étiquette compose |
#                  préfixe étiquette commit | base à sauvegarder | migrations | dossier site | variables de build
#   type     : image (API Docker) ou site (Vite statique servi par Caddy)
#   migrations : "demarrage" (appliquées par l'API au lancement), "lovelist:<VAR_ENV>"
#                (image de migrations EF à lancer avant), ou "-"
# -------------------------------------------------------------------------------------
cible() {
  case "$1" in
    cmicrolocks-api)     echo "image|CMicrolocks-backend|main|cmicrolocks-api|ghcr.io/hizopee/cmicrolocks-api|main||Microlocks|demarrage|-|-" ;;
    cmicrolocks-int-api) echo "image|CMicrolocks-backend|integration|cmicrolocks-int-api|ghcr.io/hizopee/cmicrolocks-api|integration|integration-|Microlocks_Integration|demarrage|-|-" ;;
    lovelist-api)        echo "image|LoveList-backend|main|lovelist-api|ghcr.io/hizopee/lovelist-api|main||LoveListDb|lovelist:LOVELIST_DB_CONNECTION|-|-" ;;
    lovelist-int-api)    echo "image|LoveList-backend|integration|lovelist-int-api|ghcr.io/hizopee/lovelist-api|integration||LoveListDb_Integration|lovelist:LOVELIST_INT_DB_CONNECTION|-|-" ;;
    gaia-api)            echo "image|Gaia-backend|main|gaia-api|ghcr.io/hizopee/gaia-api|main||GaiaDb|demarrage|-|-" ;;
    pilotage-api)        echo "image|Hizope-pilotage-api|main|hizope-pilotage-api|ghcr.io/hizopee/hizope-pilotage-api|main||-|-|-|-" ;;
    lazulitteraire)      echo "image|Lazulitteraire|main|lazulitteraire-api lazulitteraire-web|ghcr.io/hizopee/lazulitteraire-api ghcr.io/hizopee/lazulitteraire-web|main||revision|demarrage|-|-" ;;
    cmicrolocks-admin)     echo "site|CMicrolocks-admin|main|-|-|-|-|-|-|admin-website|VITE_API_BASE_URL=/api" ;;
    cmicrolocks-admin-int) echo "site|CMicrolocks-admin|integration|-|-|-|-|-|-|admin-int-website|VITE_API_BASE_URL=/api" ;;
    cmicrolocks-web)       echo "site|CMicrolocks-client-web|main|-|-|-|-|-|-|cmicrolocks-website|VITE_GOOGLE_CLIENT_ID" ;;
    cmicrolocks-web-int)   echo "site|CMicrolocks-client-web|integration|-|-|-|-|-|-|cmicrolocks-int-website|VITE_GOOGLE_CLIENT_ID" ;;
    lovelist-web)          echo "site|LoveList-client|main|-|-|-|-|-|-|lovelist-website|VITE_API_URL=https://api.lovelist.shop" ;;
    lovelist-web-int)      echo "site|LoveList-client|integration|-|-|-|-|-|-|lovelist-int-website|VITE_API_URL=https://api-int.lovelist.shop" ;;
    pilotage-web)          echo "site|Hizope-pilotage-web|main|-|-|-|-|-|-|hizope-pilotage-website|-" ;;
    *) return 1 ;;
  esac
}
CIBLES="cmicrolocks-api cmicrolocks-int-api lovelist-api lovelist-int-api gaia-api pilotage-api lazulitteraire
cmicrolocks-admin cmicrolocks-admin-int cmicrolocks-web cmicrolocks-web-int lovelist-web lovelist-web-int pilotage-web"

# Lazulitteraire : une image par sous-dossier du dépôt.
contexte_build() { case "$1" in *lazulitteraire-api) echo api ;; *lazulitteraire-web) echo web ;; *) echo . ;; esac; }

# ------------------------------------ arguments --------------------------------------
NOM="${1:-}"; shift || true
MODE=auto; REF=""; OUI=0
while [ $# -gt 0 ]; do
  case "$1" in
    --image) MODE=image ;; --build) MODE=build ;; --retour) MODE=retour ;; --verifier) MODE=verifier ;;
    --ref) REF="${2:?--ref demande un commit ou une branche}"; shift ;;
    --oui) OUI=1 ;;
    *) stop "Option inconnue : $1 (voir l'en-tête du script)" ;;
  esac; shift
done
if [ -z "$NOM" ] || [ "$NOM" = liste ] || [ "$NOM" = -h ] || [ "$NOM" = --help ]; then
  echo "Cibles :"; echo "$CIBLES" | tr ' ' '\n' | sed 's/^/  /'; echo "Options : --image --build --ref <x> --retour --verifier --oui"; exit 0
fi
LIGNE="$(cible "$NOM")" || stop "Cible inconnue : $NOM. ./scripts/deploy-manuel.sh liste"
IFS='|' read -r TYPE DEPOT BRANCHE SERVICES IMAGES ETIQ PREFIXE BASE MIGR SITE VARS <<<"$LIGNE"
read -r -a SVC <<<"$SERVICES"; read -r -a IMG <<<"$IMAGES"

# --------------------------------- garde-fous ----------------------------------------
[ "$(id -u)" = 0 ] || stop "À lancer en root sur le VPS."
[ -f "$SHARED/docker-compose.prod.yml" ] && [ -f "$SHARED/.env" ] \
  || stop "Pas sur le VPS (shared-vps/.env introuvable). Ce script s'exécute sur 62.210.78.72, pas sur le PC."
command -v docker >/dev/null && command -v flock >/dev/null || stop "docker et flock sont requis."
mkdir -p "$WORK/src" "$WORK/sauvegardes" "$WORK/sites-precedents"
JOURNAL="$WORK/journal.log"
note() { echo "$(date -u +%FT%TZ) $NOM $*" >>"$JOURNAL"; }

confirmer() {
  [ "$OUI" = 1 ] && return 0
  read -r -p "$1 [o/N] " r; [[ "$r" =~ ^[oOyY]$ ]] || stop "Annulé."
}

# Verrou commun avec les workflows (même fichier) : jamais deux déploiements en même temps.
# Le fichier est créé s'il manque. Attente 15 min maximum.
verrouiller() {
  exec 8>>"$LOCK_COMMUN"
  info "Attente du verrou $LOCK_COMMUN (un déploiement GitHub tourne peut-être)..."
  flock -w 900 8 || stop "Verrou toujours pris après 15 min."
  if [[ "$DEPOT" == LoveList-* ]]; then exec 7>>"$LOCK_LOVELIST"; flock -w 900 7 || stop "Verrou LoveList pris."; fi
}

JETON_OK=0
jeton() {
  [ "$JETON_OK" = 1 ] && return 0
  # Jeton gardé sur le VPS (fichier root, droits 600), pour lancer le script sans le saisir.
  if [ -z "${GH_TOKEN:-}" ] && [ -f "$FICHIER_JETON" ]; then
    [ "$(stat -c '%a %U' "$FICHIER_JETON")" = "600 root" ] || stop "$FICHIER_JETON doit appartenir à root avec les droits 600 (chmod 600)."
    GH_TOKEN="$(tr -d '[:space:]' <"$FICHIER_JETON")"
  fi
  if [ -z "${GH_TOKEN:-}" ]; then
    read -r -s -p "Jeton GitHub (repo + read:packages), invisible à la saisie : " GH_TOKEN; echo
  fi
  [ -n "$GH_TOKEN" ] || stop "Jeton vide."
  JETON_OK=1
}
git_auth() {   # git avec le jeton en en-tête HTTP, jamais dans l'URL ni dans .git/config
  local b64; b64="$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)"
  git -c "http.https://github.com/.extraheader=AUTHORIZATION: basic $b64" "$@"
}
ghcr_login()  { echo "$GH_TOKEN" | docker login ghcr.io -u Hizopee --password-stdin >/dev/null; }
ghcr_logout() { docker logout ghcr.io >/dev/null 2>&1 || true; }

# Récupère le code au commit voulu dans $WORK/src/<dépôt>@<branche>. Affiche le SHA.
SRC=""; SHA=""
recuperer_code() {
  jeton
  SRC="$WORK/src/$DEPOT@$BRANCHE"
  if [ ! -d "$SRC/.git" ]; then
    git_auth clone -q --no-tags "https://github.com/Hizopee/$DEPOT.git" "$SRC"
  fi
  git_auth -C "$SRC" fetch -q origin "+refs/heads/$BRANCHE:refs/remotes/origin/$BRANCHE"
  local cible_ref="origin/$BRANCHE"
  if [ -n "$REF" ]; then
    git_auth -C "$SRC" fetch -q origin "$REF" 2>/dev/null || true
    cible_ref="$REF"; git -C "$SRC" rev-parse -q --verify "$REF^{commit}" >/dev/null || cible_ref="origin/$REF"
  fi
  git -C "$SRC" checkout -q -f --detach "$cible_ref"
  git -C "$SRC" clean -qfdx
  SHA="$(git -C "$SRC" rev-parse HEAD)"
  info "Code $DEPOT @ ${SHA:0:12} : $(git -C "$SRC" log -1 --format=%s)"
}

# ------------------------------------ vérification -----------------------------------
verifier() {
  if [ "$TYPE" = site ]; then
    ls -la "$SHARED/$SITE" | head -5
    vert "Site $SITE : $(find "$SHARED/$SITE" -type f | wc -l) fichiers, index.html du $(date -r "$SHARED/$SITE/index.html" '+%F %T' 2>/dev/null || echo '???')"
    return
  fi
  info "Attente du démarrage (40 s)..."; sleep 40
  "${COMPOSE[@]}" ps "${SVC[@]}"
  local ko=0 s id etat
  for s in "${SVC[@]}"; do
    id="$("${COMPOSE[@]}" ps -q "$s")"
    etat="$(docker inspect -f '{{.State.Status}} redémarrages={{.RestartCount}}' "$id" 2>/dev/null || echo absent)"
    echo "--- $s : $etat"
    "${COMPOSE[@]}" logs --since 3m --tail 40 "$s" || true
    [[ "$etat" == "running redémarrages=0" ]] || ko=1
    if grep -qiE 'unhandled exception|fatal|migration.*fail' <<<"$("${COMPOSE[@]}" logs --since 3m "$s" 2>&1)"; then ko=1; fi
  done
  if [ "$ko" = 0 ]; then vert "✅ ${SVC[*]} en marche, pas d'erreur au démarrage."
  else rouge "⚠️  Problème probable. Lire les journaux ci-dessus. Retour arrière : $0 $NOM --retour"; return 1; fi
}

# --------------------------------- sauvegarde DB -------------------------------------
sauvegarder_base() {
  [ "$BASE" = - ] && return 0
  local f; f="$WORK/sauvegardes/$BASE-$(date -u +%Y%m%d-%H%M%S).dump"
  info "Sauvegarde de la base $BASE -> $f"
  "${COMPOSE[@]}" exec -T postgres pg_dump -U postgres -Fc -d "$BASE" >"$f" || { rm -f "$f"; stop "Sauvegarde de $BASE ratée : déploiement arrêté."; }
  [ -s "$f" ] || stop "Sauvegarde vide."
  vert "Sauvegarde OK ($(du -h "$f" | cut -f1))."
  note "sauvegarde $f"
  # On garde les 5 dernières sauvegardes manuelles de chaque base (disque du VPS limité).
  ls -1t "$WORK/sauvegardes/$BASE-"*.dump 2>/dev/null | tail -n +6 | xargs -r rm -f
  echo "  Restauration si besoin (ÉCRASE la base, avec l'API arrêtée) :"
  echo "  docker compose -f $SHARED/docker-compose.prod.yml exec -T postgres pg_restore -U postgres --clean --if-exists -d $BASE < $f"
}

# ------------------------------- déploiement image -----------------------------------
deployer_image() {
  local i s img ancien
  # Garde-fou des workflows : le compose du VPS doit référencer l'image ghcr.io.
  for img in "${IMG[@]}"; do
    grep -qx "$img:$ETIQ" <<<"$("${COMPOSE[@]}" config --images)" \
      || stop "docker-compose.prod.yml du VPS ne connaît pas $img:$ETIQ : git pull dans $INFRA_DIR"
  done

  local mode="$MODE"
  if [ "$mode" = image ]; then
    jeton
    [ -n "$REF" ] && SHA="$REF"     # --image --ref <sha> : tire l'image de ce commit
  else
    recuperer_code
    if [ "$mode" = auto ]; then
      ghcr_login
      mode=image
      for img in "${IMG[@]}"; do
        docker manifest inspect "$img:$PREFIXE$SHA" >/dev/null 2>&1 || mode=build
      done
      [ "$mode" = image ] && vert "Image du commit ${SHA:0:12} déjà sur ghcr.io : cas (a), pas de compilation." \
                          || info "Pas d'image ghcr.io pour ${SHA:0:12} : cas (b), construction sur le VPS."
    fi
  fi

  # Image en service = point de retour arrière.
  for i in "${!SVC[@]}"; do
    s="${SVC[$i]}"; img="${IMG[$i]}"
    ancien="$(docker inspect -f '{{.Image}}' "$("${COMPOSE[@]}" ps -q "$s")" 2>/dev/null || true)"
    if [ -n "$ancien" ]; then
      docker tag "$ancien" "$img:retour-$s"; note "retour $s = $ancien"
      echo "Image actuelle de $s : ${ancien:7:12} (gardée sous $img:retour-$s)"
    fi
  done

  local qui="${SHA:+commit ${SHA:0:12}}"; qui="${qui:-étiquette :$ETIQ de ghcr.io}"
  confirmer "Déployer $NOM ($qui) en mode $mode ?"

  verrouiller
  if [ "$mode" = image ]; then
    ghcr_login
    for img in "${IMG[@]}"; do
      if [ -n "$SHA" ]; then docker pull -q "$img:$PREFIXE$SHA" && docker tag "$img:$PREFIXE$SHA" "$img:$ETIQ"
      else docker pull -q "$img:$ETIQ"; fi
    done
  else
    info "Construction sur le VPS (long : plusieurs minutes, mémoire et disque sollicités)."
    df -h / | tail -1
    docker builder prune -af >/dev/null 2>&1 || true
    for img in "${IMG[@]}"; do
      docker build -t "$img:$ETIQ" -t "$img:$PREFIXE$SHA" "$SRC/$(contexte_build "$img")"
    done
  fi

  sauvegarder_base

  if [[ "$MIGR" == lovelist:* ]]; then
    local var="${MIGR#lovelist:}" mig="ghcr.io/hizopee/lovelist-migrations" conn ref
    if [ "$mode" = image ]; then ref="$mig:${SHA:-$ETIQ}"; docker pull -q "$ref"
    else ref="$mig:$SHA"; docker build -q --target migrations -t "$ref" "$SRC"; fi
    # Lecture directe de la ligne du .env (jamais de "source" : valeurs avec espaces).
    conn="$(grep "^$var=" "$SHARED/.env" | cut -d'=' -f2-)"
    info "Migrations EF LoveList ($ref)"
    docker run --rm --network shared-vps_default "$ref" --connection "$conn"
  fi

  "${COMPOSE[@]}" up -d --no-build "${SVC[@]}"
  ghcr_logout
  note "deploye mode=$mode sha=${SHA:-$ETIQ}"
  df -h / | tail -1
  verifier
}

# -------------------------------- déploiement site -----------------------------------
deployer_site() {
  [ "$MODE" = image ] && stop "--image n'a pas de sens pour un site statique (aucune image)."
  recuperer_code
  local envs=() v
  if [ "$VARS" != - ]; then
    for v in $VARS; do
      if [[ "$v" == *=* ]]; then envs+=(-e "$v")
      elif [ -n "${!v:-}" ]; then envs+=(-e "$v=${!v}")
      else rouge "⚠️  $v non fournie (variable GitHub du dépôt). export $v=... avant de relancer, sinon la fonction liée sera absente."; confirmer "Continuer sans $v ?"
      fi
    done
  fi
  confirmer "Construire et publier $NOM (commit ${SHA:0:12}) dans shared-vps/$SITE ?"
  verrouiller
  info "Build Vite dans un conteneur node:22 jetable"
  docker run --rm -e CI=true -v "$SRC":/src -w /src "${envs[@]}" node:22 sh -c "npm ci --no-audit --no-fund && npm test --if-present && npm run build"
  [ -f "$SRC/dist/index.html" ] || stop "dist/index.html absent : build raté, site en ligne inchangé."
  # Copie du site en ligne = point de retour arrière.
  rm -rf "$WORK/sites-precedents/$SITE"
  [ -d "$SHARED/$SITE" ] && cp -a "$SHARED/$SITE" "$WORK/sites-precedents/$SITE"
  mkdir -p "$SHARED/$SITE"
  rsync -a --delete "$SRC/dist/" "$SHARED/$SITE/"
  note "site publie sha=$SHA"
  # Caddy relit le disque (bind mount) : pas de redémarrage nécessaire.
  verifier
}

# ----------------------------------- retour arrière ----------------------------------
retour() {
  if [ "$TYPE" = site ]; then
    [ -d "$WORK/sites-precedents/$SITE" ] || stop "Aucune copie précédente de $SITE."
    confirmer "Remettre la version précédente de $SITE ?"
    verrouiller
    rsync -a --delete "$WORK/sites-precedents/$SITE/" "$SHARED/$SITE/"
  else
    local i
    for i in "${!SVC[@]}"; do
      docker image inspect "${IMG[$i]}:retour-${SVC[$i]}" >/dev/null 2>&1 || stop "Pas d'image de retour pour ${SVC[$i]}."
    done
    rouge "Attention : le retour ne défait PAS les migrations de base. Sauvegardes : $WORK/sauvegardes"
    confirmer "Remettre l'image précédente de ${SVC[*]} ?"
    verrouiller
    for i in "${!SVC[@]}"; do docker tag "${IMG[$i]}:retour-${SVC[$i]}" "${IMG[$i]}:$ETIQ"; done
    "${COMPOSE[@]}" up -d --no-build "${SVC[@]}"
  fi
  note "retour arriere"
  verifier
}

case "$MODE" in
  verifier) verifier ;;
  retour)   retour ;;
  *)        if [ "$TYPE" = site ]; then deployer_site; else deployer_image; fi ;;
esac
