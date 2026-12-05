#!/bin/sh
# Installs the Cockpia agent 0.3.1 (from https://raw.githubusercontent.com/Schangiwalem/cockpia-agent-releases/agent-v0.3.1/agent-v0.3.1).
# It accepts only the key of that Cockpia, on its own port; it runs a closed list of actions
# (examine the server, measure it, apply a rule of the server profile when you click), never an
# arbitrary command. To remove it: systemctl disable --now cockpia-agent; rm -rf /opt/cockpia-agent
# /etc/cockpia-agent /etc/systemd/system/cockpia-agent.service
set -eu

AGENT_BASE='https://raw.githubusercontent.com/Schangiwalem/cockpia-agent-releases/agent-v0.3.1/agent-v0.3.1'
AGENT_SHA256='2060e006ab0a127422d09f617e5fd1121c2bceb68c47dc52da6091b9a1ee5971'
NODE_VERSION='24.21.0'
KEY=''
TOKEN=''
PORT=7575
while [ $# -gt 0 ]; do
  case "$1" in
    --cockpia-key) KEY="$2"; shift 2 ;;
    --token) TOKEN="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

fail() { echo "Cockpia: $1" >&2; exit 1; }
# Not root: the same script again, through sudo (which asks for your password).
if [ "$(id -u)" != 0 ]; then
  command -v sudo >/dev/null 2>&1 || fail "administrator rights are needed, and sudo is not installed. Log in as root (su -), then paste the same command again."
  echo "Administrator rights are needed: sudo may ask for your password."
  curl -fsSL "$AGENT_BASE/install.sh" | sudo sh -s -- --cockpia-key "$KEY" --token "$TOKEN" --port "$PORT"
  exit $?
fi
[ -n "$KEY" ] && [ -n "$TOKEN" ] || fail "the command must give --cockpia-key and --token (copy it from Cockpia)."
case "$KEY" in ssh-ed25519\ *) ;; *) fail "the Cockpia key is not an ed25519 key." ;; esac
case "$TOKEN" in ckpa_*) ;; *) fail "the token is not a Cockpia token." ;; esac
case "$PORT" in ''|*[!0-9]*) fail "the port must be a number." ;; esac
[ "$(uname -s)" = Linux ] || fail "Linux only."
command -v systemctl >/dev/null 2>&1 || fail "systemd is needed."
case "$(uname -m)" in
  x86_64|amd64) ARCH=x64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  *) fail "processor not supported: $(uname -m)." ;;
esac

DIR=/opt/cockpia-agent
CONF=/etc/cockpia-agent
echo "The Cockpia agent will be installed:"
echo "  - Node.js $NODE_VERSION and the agent in $DIR (nothing else is changed on the system)"
echo "  - its configuration in $CONF (the Cockpia key, the token's fingerprint)"
echo "  - a service, cockpia-agent, listening on port $PORT"
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
  echo "  - the firewall (ufw) opened on port $PORT"
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$DIR" "$CONF"
chmod 700 "$CONF"

if [ ! -x "$DIR/node/bin/node" ] || [ "$("$DIR/node/bin/node" -v 2>/dev/null)" != "v$NODE_VERSION" ]; then
  FILE="node-v$NODE_VERSION-linux-$ARCH.tar.gz"
  echo "Downloading Node.js $NODE_VERSION…"
  curl -fsSL "https://nodejs.org/dist/v$NODE_VERSION/$FILE" -o "$TMP/$FILE"
  curl -fsSL "https://nodejs.org/dist/v$NODE_VERSION/SHASUMS256.txt" -o "$TMP/SHASUMS256.txt"
  (cd "$TMP" && grep " $FILE\$" SHASUMS256.txt | sha256sum -c - >/dev/null) || fail "the Node.js download does not match its checksum."
  rm -rf "$DIR/node"
  mkdir -p "$DIR/node"
  tar -xzf "$TMP/$FILE" -C "$DIR/node" --strip-components=1
fi

echo "Downloading the agent…"
curl -fsSL "$AGENT_BASE/cockpia-agent.cjs" -o "$TMP/cockpia-agent.cjs"
echo "$AGENT_SHA256  $TMP/cockpia-agent.cjs" | sha256sum -c - >/dev/null || fail "the agent download does not match its checksum."
install -m 644 "$TMP/cockpia-agent.cjs" "$DIR/cockpia-agent.cjs"

HASH=$(printf '%s' "$TOKEN" | sha256sum | cut -d' ' -f1)
EXPIRES=$(date -u -d '+15 minutes' +%Y-%m-%dT%H:%M:%SZ)
umask 077
cat > "$CONF/config.json" <<CONFIG
{
  "cockpiaKey": "$KEY",
  "port": $PORT,
  "hostKeyPath": "$CONF/host_key",
  "logPath": "/var/log/cockpia-agent.log",
  "enrollHash": "$HASH",
  "enrollExpiresAt": "$EXPIRES"
}
CONFIG
umask 022

cat > /etc/systemd/system/cockpia-agent.service <<UNIT
[Unit]
Description=Cockpia agent
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$DIR/node/bin/node $DIR/cockpia-agent.cjs $CONF/config.json
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT

if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
  ufw allow "$PORT/tcp" comment 'Cockpia agent' >/dev/null
fi

systemctl daemon-reload
systemctl enable cockpia-agent >/dev/null 2>&1
systemctl restart cockpia-agent
sleep 1
systemctl is-active --quiet cockpia-agent || fail "the service did not start: journalctl -u cockpia-agent"
echo "Installed. Back to Cockpia: the server appears within a minute."
