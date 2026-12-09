#!/bin/sh
# Installe Cockpia sur un serveur nu (Ubuntu ou Debian), en une commande :
#   curl -fsSL https://raw.githubusercontent.com/Schangiwalem/cockpia-releases/main/install.sh | sudo sh
# Il télécharge la dernière version de Cockpia (un paquet prêt, vérifié par sa somme de contrôle),
# installe Node.js (sa propre copie, vérifiée), PostgreSQL, ntfy et Caddy (HTTPS
# automatique), crée l'utilisateur « cockpia », installe le cockpit et le worker comme services,
# puis donne l'adresse et le code d'installation : le premier compte, la double authentification
# et la mise en route (l'IA, les e-mails, les serveurs, les sauvegardes) se font dans le navigateur.
# Il dit ce qu'il va faire avant d'agir, et peut être relancé : il met à jour sans rien perdre.
#
# Options (toutes facultatives quand on répond aux questions) :
#   --version <x.y.z>   une version précise (la dernière par défaut)
#   --package <fichier> un paquet déjà sur ce serveur (cockpia.tar.gz, vérifié si son .sha256 est à côté)
#   --from <dépôt>      pour le développement : depuis les sources (adresse Git ou dossier),
#                       construites sur le serveur ; --ref <branche> (main par défaut)
#   --domain <nom>      l'adresse de Cockpia (cockpia.exemple.fr) ; HTTPS automatique
#   --no-domain         sans domaine : Cockpia sur http://<adresse du serveur>
#   --http              le domaine en HTTP, sans certificat (un réseau local, une machine d'essai)
#   --email <e-mail> --name <nom>   le premier compte
#   --host-products yes|no          ce serveur héberge aussi vos produits (son propre agent)
#   --yes               aucune question (les options manquantes prennent leur valeur par défaut)
set -eu

FROM=''
REF='main'
WANT_VERSION=''
PACKAGE=''
RELEASES='Schangiwalem/cockpia-releases'
DOMAIN=''
NO_DOMAIN=0
HTTP_ONLY=0
EMAIL=''
NAME=''
HOST_PRODUCTS=''
YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --from) FROM="$2"; shift 2 ;;
    --ref) REF="$2"; shift 2 ;;
    --version) WANT_VERSION="$2"; shift 2 ;;
    --package) PACKAGE="$2"; shift 2 ;;
    --domain) DOMAIN="$2"; shift 2 ;;
    --no-domain) NO_DOMAIN=1; shift ;;
    --http) HTTP_ONLY=1; shift ;;
    --email) EMAIL="$2"; shift 2 ;;
    --name) NAME="$2"; shift 2 ;;
    --host-products) HOST_PRODUCTS="$2"; shift 2 ;;
    --yes) YES=1; shift ;;
    *) echo "Option inconnue : $1" >&2; exit 2 ;;
  esac
done

APP=/opt/cockpia/app
NODE_DIR=/opt/cockpia/node
DATA=/var/lib/cockpia
CONF=/etc/cockpia
PORT=3120
BOLD=$(printf '\033[1m'); DIM=$(printf '\033[2m'); RED=$(printf '\033[31m'); GREEN=$(printf '\033[32m'); OFF=$(printf '\033[0m')

say() { printf '\n%s→ %s%s\n' "$BOLD" "$1" "$OFF"; }
info() { printf '  %s\n' "$1"; }
fail() { printf '\n%sCockpia : %s%s\n' "$RED" "$1" "$OFF" >&2; exit 1; }

# Questions on the terminal even when the script comes through a pipe.
INTERACTIVE=0
if [ "$YES" = 0 ] && [ -e /dev/tty ] && (: </dev/tty) 2>/dev/null; then INTERACTIVE=1; fi
# ask VARIABLE "question" "défaut": the answer in VARIABLE, read in this shell, never in a
# subshell: under sudo-rs (Ubuntu 26.04), `curl … | sudo sh` stops a subshell that reads the
# terminal, and the question waits forever.
ask() {
  answer=''
  if [ "$INTERACTIVE" = 1 ]; then
    if [ -n "$3" ]; then printf '%s %s[%s]%s ' "$2" "$DIM" "$3" "$OFF" >/dev/tty; else printf '%s ' "$2" >/dev/tty; fi
    read -r answer </dev/tty || answer=''
  fi
  eval "$1=\${answer:-\$3}"
}
as_cockpia() { runuser -u cockpia -- env HOME="$DATA" PATH="$NODE_DIR/bin:/usr/local/bin:/usr/bin:/bin" GIT_SSH_COMMAND='ssh -o StrictHostKeyChecking=accept-new -o BatchMode=yes' "$@"; }
# Cockpia's command line (accounts, this server as one of its own), with its settings.
admin() {
  f=src/admin.ts; [ -f "$APP/apps/cockpit/src/admin.mjs" ] && f=src/admin.mjs
  runuser -u cockpia -- sh -c "cd '$APP/apps/cockpit' && exec '$NODE_DIR/bin/node' --env-file='$CONF/cockpia.env' $f \"\$@\"" admin "$@"
}
up() { [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/agent/install.sh" 2>/dev/null)" = 200 ]; }
random() { head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "$1"; }

# ---- The machine ---------------------------------------------------------------------------
[ "$(id -u)" = 0 ] || fail "lancez la commande avec sudo (ou connecté en root)."
[ "$(uname -s)" = Linux ] || fail "Linux seulement."
command -v systemctl >/dev/null 2>&1 || fail "systemd est nécessaire."
command -v apt-get >/dev/null 2>&1 || fail "Ubuntu ou Debian seulement (apt)."
case "$(uname -m)" in x86_64|amd64) ARCH=x64 ;; aarch64|arm64) ARCH=arm64 ;; *) fail "processeur non pris en charge : $(uname -m)." ;; esac
MEM_MB=$(awk '/MemTotal/ { print int($2 / 1024) }' /proc/meminfo)
FREE_GB=$(df -Pk / | awk 'NR == 2 { print int($4 / 1048576) }')
[ "$FREE_GB" -ge 5 ] || fail "il faut au moins 5 Go libres sur le disque ($FREE_GB Go aujourd'hui)."
. /etc/os-release
UPDATE=0
[ -f "$CONF/cockpia.env" ] && UPDATE=1

printf '\n%sCockpia%s · installation sur %s (%s, %s Mo de mémoire, %s Go libres)\n' "$BOLD" "$OFF" "$(uname -n)" "${PRETTY_NAME:-Linux}" "$MEM_MB" "$FREE_GB"
[ "$MEM_MB" -ge 1800 ] || info "${RED}Moins de 2 Go de mémoire : Cockpia tournera, mais l'IA et les constructions seront à l'étroit.${OFF}"
[ "$UPDATE" = 1 ] && info "Cockpia est déjà installé ici : mise à jour (les secrets, les comptes et les données restent)."

# ---- The questions -------------------------------------------------------------------------
# Where Cockpia comes from: a release (by default), or its sources for development (--from, or
# an installation already made from them).
if [ -z "$FROM" ] && [ -d "$APP/.git" ] && [ ! -L "$APP" ]; then FROM=$(git -C "$APP" remote get-url origin 2>/dev/null || true); fi
MODE=package
[ -n "$FROM" ] && MODE=sources

PUBLIC_IP=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I | awk '{ print $1 }')
if [ "$UPDATE" = 1 ]; then
  URL=$(sed -n 's/^COCKPIA_URL=//p' "$CONF/cockpia.env")
else
  if [ -z "$DOMAIN" ] && [ "$NO_DOMAIN" = 0 ]; then
    info "Avec un nom de domaine qui pointe vers ce serveur ($PUBLIC_IP), Cockpia est en HTTPS. Sans domaine, il répond sur http://$PUBLIC_IP."
    ask DOMAIN "Son adresse (cockpia.exemple.fr), ou Entrée pour aucune :" ""
  fi
  if [ -n "$DOMAIN" ]; then
    case "$DOMAIN" in *[!a-zA-Z0-9.-]*|.*|*..*) fail "adresse invalide : $DOMAIN" ;; esac
    URL="https://$DOMAIN"
    [ "$HTTP_ONLY" = 1 ] && URL="http://$DOMAIN"
    RESOLVED=$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR == 1 { print $1 }' || true)
    [ "$HTTP_ONLY" = 1 ] || [ "$RESOLVED" = "$PUBLIC_IP" ] || info "${RED}$DOMAIN pointe vers ${RESOLVED:-rien} et non vers $PUBLIC_IP : le HTTPS se mettra en place dès que ce sera le cas.${OFF}"
  else
    URL="http://$PUBLIC_IP"
  fi
fi
if [ -z "$HOST_PRODUCTS" ] && [ "$UPDATE" = 0 ]; then
  ask HOST_PRODUCTS "Ce serveur héberge-t-il aussi vos produits (tout sur un seul serveur) ? o/n" "o"
fi
case "$HOST_PRODUCTS" in o|O|oui|y|yes) HOST_PRODUCTS=yes ;; *) HOST_PRODUCTS=no ;; esac

say "Ce qui va être fait"
if [ "$MODE" = package ]; then info "Cockpia ${WANT_VERSION:-dans sa dernière version}, un paquet prêt et vérifié"; else info "Cockpia depuis ses sources ($FROM), construit ici avec pnpm"; fi
info "Node.js (sa propre copie, vérifiée) dans /opt/cockpia ; l'IA (Claude Code, Codex) s'installe ensuite depuis le navigateur"
case "$URL" in https://*) info "PostgreSQL (la base de Cockpia, sur ce serveur seulement) et Caddy (HTTPS automatique)" ;; *) info "PostgreSQL (la base de Cockpia, sur ce serveur seulement) et Caddy (en HTTP)" ;; esac
info "l'utilisateur système « cockpia », Cockpia dans $APP, ses données dans $DATA"
info "deux services : cockpia (le cockpit, sur $URL) et cockpia-worker (l'IA)"
info "le droit pour Cockpia d'installer, démarrer et arrêter MariaDB quand un produit en a besoin (quatre commandes exactes, /etc/sudoers.d/cockpia) ; rien d'autre n'est installé d'avance"
[ "$HOST_PRODUCTS" = yes ] && info "l'agent Cockpia, pour que ce serveur héberge aussi vos produits"
if [ "$INTERACTIVE" = 1 ]; then
  ask go "On y va ? o/n" "o"
  case "$go" in o|O|oui|y|yes) ;; *) fail "rien n'a été fait." ;; esac
fi

# ---- Packages ------------------------------------------------------------------------------
say "Paquets du système"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
# poppler-utils: the text of a PDF joined to a new product (pdftotext), for the AI; sudo: the four
# root commands Cockpia may run for the engines of the development databases (cockpia engine); jq:
# the safety hook of the AI's work reads each command with it.
apt-get install -y -qq git curl ca-certificates gnupg libatomic1 postgresql postgresql-contrib rsync debian-keyring debian-archive-keyring apt-transport-https poppler-utils sudo jq >/dev/null
if ! command -v caddy >/dev/null 2>&1; then
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt -o /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -qq
  apt-get install -y -qq caddy >/dev/null
fi
info "git, PostgreSQL $(pg_config --version 2>/dev/null | awk '{ print $2 }' || true), Caddy $(caddy version 2>/dev/null | awk '{ print $1 }')"

say "Node.js"
WANT=$(curl -fsSL https://nodejs.org/dist/index.json | tr '{' '\n' | sed -n 's/.*"version":"\(v26\.[0-9.]*\)".*/\1/p' | head -1)
[ -n "$WANT" ] || fail "impossible de connaître la dernière version de Node.js 26."
if [ "$("$NODE_DIR/bin/node" -v 2>/dev/null || true)" != "$WANT" ]; then
  TMP=$(mktemp -d)
  FILE="node-$WANT-linux-$ARCH.tar.gz"
  curl -fsSL "https://nodejs.org/dist/$WANT/$FILE" -o "$TMP/$FILE"
  curl -fsSL "https://nodejs.org/dist/$WANT/SHASUMS256.txt" -o "$TMP/SHASUMS256.txt"
  (cd "$TMP" && grep " $FILE\$" SHASUMS256.txt | sha256sum -c - >/dev/null) || fail "le téléchargement de Node.js ne correspond pas à sa somme de contrôle."
  rm -rf "$NODE_DIR" && mkdir -p "$NODE_DIR"
  tar -xzf "$TMP/$FILE" -C "$NODE_DIR" --strip-components=1
  rm -rf "$TMP"
fi
# No AI tool here (decision 0005): the first steps in the browser ask which one the user codes
# with, and Cockpia installs it in its own folder (~cockpia/ai/<tool>), at the version it pins.
info "Node.js $WANT"
# npm runs with this Node on its PATH.
npm_g() { PATH="$NODE_DIR/bin:$PATH" "$NODE_DIR/bin/npm" install -g --silent "$@" >/dev/null 2>&1; }

# ---- The user and the code -----------------------------------------------------------------
say "Le code de Cockpia"
id cockpia >/dev/null 2>&1 || useradd --system --home-dir "$DATA" --create-home --shell /bin/bash cockpia
mkdir -p "$DATA" /opt/cockpia "$CONF"
chown cockpia:cockpia "$DATA"
chmod 750 "$DATA"
get_code() {
  if [ -d "$FROM" ] && [ ! -d "$FROM/.git" ]; then
    # A plain folder: copied as it is (the node_modules, builds and local settings left out).
    rsync -a --delete --exclude node_modules --exclude dist --exclude .env.local "${FROM%/}/" "$APP/"
    chown -R cockpia:cockpia "$APP"
  elif [ -d "$APP/.git" ]; then
    # Already here: the branch (or tag) as it is now on the repository.
    as_cockpia git -C "$APP" fetch --quiet --tags --force origin
    as_cockpia git -C "$APP" checkout --quiet "$REF"
    if as_cockpia git -C "$APP" rev-parse --verify --quiet "origin/$REF" >/dev/null; then as_cockpia git -C "$APP" reset --quiet --hard "origin/$REF"; fi
  else
    find "$APP" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    as_cockpia git clone --quiet --branch "$REF" "$FROM" "$APP"
  fi
}
if [ "$MODE" = package ]; then
  # A release: downloaded, checked, unpacked next to the previous ones (to go back), then made the
  # current one.
  BASE="https://github.com/$RELEASES/releases/latest/download"
  [ -n "$WANT_VERSION" ] && BASE="https://github.com/$RELEASES/releases/download/cockpia-v$WANT_VERSION"
  TMP=$(mktemp -d)
  if [ -n "$PACKAGE" ]; then
    [ -f "$PACKAGE" ] || fail "paquet introuvable : $PACKAGE"
    cp "$PACKAGE" "$TMP/cockpia.tar.gz"
    [ -f "$PACKAGE.sha256" ] && cp "$PACKAGE.sha256" "$TMP/cockpia.tar.gz.sha256"
  else
    curl -fsSL "$BASE/cockpia.tar.gz" -o "$TMP/cockpia.tar.gz" || fail "Cockpia n'a pas pu être téléchargé ($BASE)."
    curl -fsSL "$BASE/cockpia.tar.gz.sha256" -o "$TMP/cockpia.tar.gz.sha256" || fail "la somme de contrôle de Cockpia n'a pas pu être téléchargée."
  fi
  if [ -f "$TMP/cockpia.tar.gz.sha256" ]; then
    (cd "$TMP" && sha256sum -c cockpia.tar.gz.sha256 >/dev/null 2>&1) || fail "le paquet de Cockpia ne correspond pas à sa somme de contrôle."
  else
    info "${RED}Pas de somme de contrôle à côté du paquet : il n'a pas été vérifié.${OFF}"
  fi
  TOP=$(tar -tzf "$TMP/cockpia.tar.gz" | head -1 | cut -d/ -f1)
  case "$TOP" in cockpia-[0-9]*) ;; *) fail "ce paquet n'est pas celui de Cockpia." ;; esac
  mkdir -p /opt/cockpia/releases
  rm -rf "/opt/cockpia/releases/$TOP"
  tar -xzf "$TMP/cockpia.tar.gz" -C /opt/cockpia/releases
  chown -R cockpia:cockpia "/opt/cockpia/releases/$TOP"
  rm -rf "$TMP"
  # An installation from the sources before: kept aside.
  if [ -d "$APP" ] && [ ! -L "$APP" ]; then mv "$APP" "/opt/cockpia/releases/sources-$(date +%Y%m%d-%H%M%S)"; fi
  ln -sfn "/opt/cockpia/releases/$TOP" "$APP"
  info "Cockpia $(cat "$APP/VERSION")"
else
[ -L "$APP" ] && rm -f "$APP"
mkdir -p "$APP" && chown cockpia:cockpia "$APP"
if ! get_code 2>"$DATA/.clone-error"; then
  case "$FROM" in
    git@*|ssh://*)
      # A private repository over SSH: a read-only key for this server, added once to the
      # repository (a "deploy key").
      [ -f "$DATA/.ssh/id_ed25519" ] || as_cockpia sh -c "mkdir -p ~/.ssh && chmod 700 ~/.ssh && ssh-keygen -q -t ed25519 -N '' -C 'cockpia@$(uname -n)' -f ~/.ssh/id_ed25519"
      info "Le dépôt est privé. Ajoutez cette clé, en lecture seule, aux clés de déploiement du dépôt :"
      printf '\n    %s\n\n' "$(cat "$DATA/.ssh/id_ed25519.pub")"
      [ "$INTERACTIVE" = 1 ] || fail "puis relancez la même commande."
      ask _ "Appuyez sur Entrée une fois la clé ajoutée." ""
      get_code || fail "le dépôt reste inaccessible : $(tail -1 "$DATA/.clone-error")"
      ;;
    *) fail "le code n'a pas pu être récupéré : $(tail -1 "$DATA/.clone-error")" ;;
  esac
fi
rm -f "$DATA/.clone-error"
info "$(as_cockpia git -C "$APP" log -1 --format='%h · %s' 2>/dev/null || echo 'copié depuis le dossier')"

say "Les dépendances et l'interface (quelques minutes)"
PNPM=$(sed -n 's/.*"packageManager": *"pnpm@\([0-9.]*\)".*/\1/p' "$APP/package.json")
npm_g "pnpm@${PNPM:-12}" || fail "pnpm n'a pas pu être installé."
as_cockpia sh -c "cd '$APP' && pnpm config set store-dir '$DATA/.pnpm-store' >/dev/null && pnpm install --frozen-lockfile --reporter=silent" || fail "l'installation des dépendances a échoué."
as_cockpia sh -c "cd '$APP' && pnpm --filter @cockpia/cockpit build" >"$DATA/build.log" 2>&1 || fail "la construction de l'interface a échoué : $(tail -3 "$DATA/build.log")"
info "prêt"
fi
# The programs: assembled in a release, the sources themselves otherwise.
SERVER=src/server.ts; [ -f "$APP/apps/cockpit/src/server.mjs" ] && SERVER=src/server.mjs
WORKER=src/main.ts; [ -f "$APP/apps/worker/src/main.mjs" ] && WORKER=src/main.mjs

# ---- The database and the settings ---------------------------------------------------------
say "La base de Cockpia et ses réglages"
systemctl enable --now postgresql >/dev/null 2>&1
# The products' development databases: Cockpia makes their database and role itself (a first
# install or an update).
grant_dev() { runuser -u postgres -- psql -qtA -c "SELECT 1 FROM pg_roles WHERE rolname = 'cockpia'" | grep -q 1 && runuser -u postgres -- psql -q -c "ALTER ROLE cockpia CREATEDB CREATEROLE" >/dev/null || true; }
grant_dev
if [ "$UPDATE" = 0 ]; then
  DB_PASS=$(random 32)
  runuser -u postgres -- psql -qtA -c "SELECT 1 FROM pg_roles WHERE rolname = 'cockpia'" | grep -q 1 || runuser -u postgres -- psql -q -c "CREATE ROLE cockpia LOGIN PASSWORD '$DB_PASS'"
  runuser -u postgres -- psql -q -c "ALTER ROLE cockpia PASSWORD '$DB_PASS'"
  runuser -u postgres -- psql -qtA -c "SELECT 1 FROM pg_database WHERE datname = 'cockpia'" | grep -q 1 || runuser -u postgres -- psql -q -c "CREATE DATABASE cockpia OWNER cockpia"
  grant_dev
  TZ_NAME=$(timedatectl show -p Timezone --value 2>/dev/null || echo Europe/Paris)
  umask 077
  cat > "$CONF/cockpia.env" <<ENV
# Cockpia's settings (made by the installer). Never shown, never given to the AI.
DATABASE_URL=postgres://cockpia:$DB_PASS@127.0.0.1:5432/cockpia
BETTER_AUTH_SECRET=$(random 48)
COCKPIA_WORKER_TOKEN=$(random 48)
COCKPIA_URL=$URL
HOST=127.0.0.1
PORT=$PORT
COCKPIA_DATA=$DATA
COCKPIA_REPOS=$DATA/repos
COCKPIA_PRODUCTS_DIR=$DATA/products
COCKPIA_TIMEZONE=${TZ_NAME:-Europe/Paris}
COCKPIA_CLAUDE_ENV=$CONF/claude.env
ENV
  # The worker's own: its token and where things are, never the database's nor the session's.
  { sed -n 's/^\(COCKPIA_WORKER_TOKEN=.*\)$/\1/p' "$CONF/cockpia.env"; echo "COCKPIA_COCKPIT_URL=http://127.0.0.1:$PORT"; echo "COCKPIA_PRODUCTS_DIR=$DATA/products"; echo "COCKPIA_TIMEZONE=${TZ_NAME:-Europe/Paris}"; } > "$CONF/worker.env"
  touch "$CONF/claude.env"
  umask 022
fi
# Read by root (systemd) and by Cockpia's own user, nobody else.
chown root:cockpia "$CONF" "$CONF"/*.env
chmod 750 "$CONF"
chmod 640 "$CONF"/*.env
# The first account is made from the first visit, with this code (until an account exists).
if ! grep -q '^COCKPIA_SETUP_CODE=' "$CONF/cockpia.env"; then
  SETUP=''
  while [ "${#SETUP}" -lt 12 ]; do SETUP="$SETUP$(head -c 256 /dev/urandom | tr -dc 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789')"; done
  printf 'COCKPIA_SETUP_CODE=%s-%s-%s\n' "$(echo "$SETUP" | cut -c1-4)" "$(echo "$SETUP" | cut -c5-8)" "$(echo "$SETUP" | cut -c9-12)" >> "$CONF/cockpia.env"
fi
grep -q '^COCKPIA_CLAUDE_ENV=' "$CONF/cockpia.env" || printf 'COCKPIA_CLAUDE_ENV=%s/claude.env\n' "$CONF" >> "$CONF/cockpia.env"
mkdir -p "$DATA/repos" "$DATA/products" && chown cockpia:cockpia "$DATA/repos" "$DATA/products"
info "base « cockpia », réglages dans $CONF (lisibles par root et Cockpia seulement)"

# ---- The services --------------------------------------------------------------------------
say "Les services"
cat > /etc/systemd/system/cockpia.service <<UNIT
[Unit]
Description=Cockpia (the cockpit)
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
User=cockpia
WorkingDirectory=$APP/apps/cockpit
EnvironmentFile=$CONF/cockpia.env
Environment=PATH=$NODE_DIR/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=$NODE_DIR/bin/node $SERVER
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT
cat > /etc/systemd/system/cockpia-worker.service <<UNIT
[Unit]
Description=Cockpia worker (the AI: Claude Code, Codex)
After=cockpia.service

[Service]
User=cockpia
WorkingDirectory=$APP/apps/worker
EnvironmentFile=$CONF/worker.env
EnvironmentFile=-$CONF/claude.env
Environment=HOME=$DATA
Environment=PATH=$NODE_DIR/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=$NODE_DIR/bin/node $WORKER
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNIT
install -m 755 "$APP/install/cockpia" /usr/local/bin/cockpia
# The engines of the development databases: the few root commands Cockpia may run (cockpia engine).
/usr/local/bin/cockpia engine setup
systemctl daemon-reload
systemctl enable cockpia cockpia-worker >/dev/null 2>&1
systemctl restart cockpia
for _ in $(seq 1 60); do up && break; sleep 1; done
up || fail "le cockpit ne démarre pas : journalctl -u cockpia -n 50"
systemctl restart cockpia-worker
info "cockpia et cockpia-worker démarrés"

# ---- ntfy: the alerts on the phone -----------------------------------------------------------
# A small push server next to Cockpia (decision of 2026-12-07): closed to everyone, Cockpia alone
# publishes; each person reads their own private topic from the ntfy app. Served by Caddy on its own
# port of the same address (same certificate, no DNS record). iPhones get instant notifications
# through ntfy.sh's wake-up relay (a message id only, never its content).
say "Les notifications sur téléphone (ntfy)"
NTFY_VERSION=2.38.3
NTFY_PORT=2586
NTFY_LOCAL=12586
NTFY_DIR=/opt/cockpia/ntfy
case "$ARCH" in x64) NTFY_ARCH=amd64 ;; *) NTFY_ARCH=$ARCH ;; esac
if [ "$("$NTFY_DIR/ntfy" --help 2>/dev/null | sed -n '/^VERSION:/{n;p}' | tr -d ' ')" != "$NTFY_VERSION" ]; then
  TMP=$(mktemp -d)
  FILE="ntfy_${NTFY_VERSION}_linux_${NTFY_ARCH}.tar.gz"
  curl -fsSL "https://github.com/binwiederhier/ntfy/releases/download/v$NTFY_VERSION/$FILE" -o "$TMP/$FILE"
  curl -fsSL "https://github.com/binwiederhier/ntfy/releases/download/v$NTFY_VERSION/checksums.txt" -o "$TMP/checksums.txt"
  (cd "$TMP" && grep " $FILE\$" checksums.txt | sha256sum -c - >/dev/null) || fail "le téléchargement de ntfy ne correspond pas à sa somme de contrôle."
  tar -xzf "$TMP/$FILE" -C "$TMP"
  mkdir -p "$NTFY_DIR" && install -m 755 "$TMP/ntfy_${NTFY_VERSION}_linux_${NTFY_ARCH}/ntfy" "$NTFY_DIR/ntfy"
  rm -rf "$TMP"
fi
NTFY_URL="$URL:$NTFY_PORT"
mkdir -p "$DATA/ntfy" && chown cockpia:cockpia "$DATA/ntfy"
cat > "$CONF/ntfy.yml" <<NTFY
# ntfy for Cockpia (written by its installer): closed by default, Cockpia alone publishes.
base-url: "$NTFY_URL"
listen-http: "127.0.0.1:$NTFY_LOCAL"
behind-proxy: true
cache-file: "$DATA/ntfy/cache.db"
auth-file: "$DATA/ntfy/auth.db"
auth-default-access: "deny-all"
enable-signup: false
enable-login: false
upstream-base-url: "https://ntfy.sh"
NTFY
chown root:cockpia "$CONF/ntfy.yml" && chmod 640 "$CONF/ntfy.yml"
cat > /etc/systemd/system/cockpia-ntfy.service <<UNIT
[Unit]
Description=Cockpia notifications (ntfy)
After=network-online.target

[Service]
User=cockpia
ExecStart=$NTFY_DIR/ntfy serve --config $CONF/ntfy.yml
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable cockpia-ntfy >/dev/null 2>&1
systemctl restart cockpia-ntfy
for v in "COCKPIA_NTFY_URL=$NTFY_URL" "COCKPIA_NTFY_LOCAL=http://127.0.0.1:$NTFY_LOCAL" "COCKPIA_NTFY_BIN=$NTFY_DIR/ntfy" "COCKPIA_NTFY_CONFIG=$CONF/ntfy.yml"; do
  sed -i "/^${v%%=*}=/d" "$CONF/cockpia.env" && printf '%s\n' "$v" >> "$CONF/cockpia.env"
done
systemctl restart cockpia
info "ntfy $NTFY_VERSION, sur $NTFY_URL"

# ---- Caddy: the address, in HTTPS ----------------------------------------------------------
say "L'adresse de Cockpia"
SITE=$(printf '%s' "$URL" | sed 's#^https://##; s#^http://.*#:80#')
NTFY_SITE=$(printf '%s' "$URL" | sed 's#^https://##; s#^http://.*##')
cat > /etc/caddy/cockpia-cockpit.caddy <<SITE
# Cockpia itself (written by its installer).
$SITE {
	reverse_proxy 127.0.0.1:$PORT
}

# Its notifications server (ntfy), on its own port of the same address.
$NTFY_SITE:$NTFY_PORT {
	reverse_proxy 127.0.0.1:$NTFY_LOCAL
}
SITE
MAIN=/etc/caddy/Caddyfile
# Caddy's own example page is replaced; any other configuration is kept and imports Cockpia's.
if [ ! -f "$MAIN" ] || grep -q '/usr/share/caddy' "$MAIN"; then
  printf '# Cockpia, and the products it deploys on this server.\nimport /etc/caddy/cockpia-cockpit.caddy\nimport /etc/caddy/cockpia/*.caddy\n' > "$MAIN"
  mkdir -p /etc/caddy/cockpia
elif ! grep -q 'cockpia-cockpit.caddy' "$MAIN"; then
  printf '\nimport /etc/caddy/cockpia-cockpit.caddy\n' >> "$MAIN"
fi
caddy validate --config "$MAIN" --adapter caddyfile >/dev/null 2>&1 || fail "la configuration de Caddy est refusée : caddy validate --config $MAIN"
systemctl enable caddy >/dev/null 2>&1
systemctl reload caddy 2>/dev/null || systemctl restart caddy
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then ufw allow 80/tcp >/dev/null && ufw allow 443/tcp >/dev/null && ufw allow "$NTFY_PORT/tcp" >/dev/null; fi
info "$URL"

# ---- The first account ---------------------------------------------------------------------
if [ -z "$(admin users 2>/dev/null)" ]; then
  say "Le premier compte"
  if [ -n "$EMAIL" ] && [ -n "$NAME" ] && [ "$INTERACTIVE" = 1 ]; then
    admin user add "$EMAIL" "$NAME" </dev/tty || info "${RED}Le compte n'a pas été créé : sudo cockpia admin user add <e-mail> <nom>${OFF}"
  else
    info "Il se crée à la première visite de $URL, avec le code d'installation affiché à la fin."
  fi
fi

# ---- Claude Code's credentials ----------------------------------------------------------------
# Claude Code itself is installed and plugged in from the first steps in the browser ("Mise en
# route"); `sudo cockpia claude` pastes a token on a server without a browser: the file exists,
# empty, readable by Cockpia only.
[ -f "$CONF/claude.env" ] || : > "$CONF/claude.env"
chown root:cockpia "$CONF/claude.env" && chmod 640 "$CONF/claude.env"

# ---- Everything on one server --------------------------------------------------------------
if [ "$HOST_PRODUCTS" = yes ] && [ ! -f /etc/cockpia-agent/config.json ]; then
  say "Ce serveur héberge aussi vos produits"
  CMD=$(admin server local 2>/dev/null | tail -1)
  case "$CMD" in
    curl\ *) sh -c "$CMD" >/dev/null && info "agent installé : il apparaît dans Serveurs dans la minute, prêt à être mis en conformité" || info "${RED}L'agent n'a pas pu être installé : ajoutez ce serveur depuis Serveurs.${OFF}" ;;
    *) info "Ce serveur est déjà enregistré dans Cockpia." ;;
  esac
fi

printf '\n%s✓ Cockpia est prêt : %s%s\n' "$GREEN" "$URL" "$OFF"
if [ -z "$(admin users 2>/dev/null)" ]; then
  info "Ouvrez-le pour créer le premier compte, avec le code d'installation : $BOLD$(sed -n 's/^COCKPIA_SETUP_CODE=//p' "$CONF/cockpia.env")$OFF"
  info "(sudo cockpia setup-code le réaffiche). Ensuite : la double authentification, puis la mise en route vous guide (l'IA, les e-mails, vos serveurs, les sauvegardes)."
else
  info "Connectez-vous : à la première connexion, Cockpia vous fait régler la double authentification."
fi
info "sudo cockpia status · sudo cockpia logs · sudo cockpia update"
