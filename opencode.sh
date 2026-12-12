#!/usr/bin/env bash
# cn-opencode — the OpenCode server on this Mac, published to the tailnet from a Docker sidecar.
#
#   ./opencode.sh              status, then this help
#   ./opencode.sh <instance>   bring up (or refresh) the stack as <instance>: installs the login
#                              agent that opens Docker Desktop at sign-in, starts the Tailscale
#                              sidecar + proxy and prints the Headscale login URL the first
#                              time. Result: https://<instance>.lab.gn.al, tailnet only.
#   ./opencode.sh --status     login agent, containers, tailnet node, OpenCode server, proxy, Consul
#   ./opencode.sh --pair       one-time pairing link + QR for the OpenCode phone app or a browser
#   ./opencode.sh --logs       follow the stack's logs (the login URL shows up here)
#   ./opencode.sh --update     pull the stack's images and recreate what changed
#   ./opencode.sh --down       stop the stack and remove the login agent; keeps the tailnet identity
set -euo pipefail
cd "$(dirname "$0")"

PROJECT=cn-opencode
LABEL=lab.gn.cn-opencode.docker
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
COMPOSE=(docker compose -p "$PROJECT")

usage() { sed -n '2,13p' "$0" | sed -e 's/^# \{0,1\}//'; }
say()   { printf '[cn-opencode] %s\n' "$*"; }
die()   { printf '[cn-opencode] %s\n' "$*" >&2; exit 1; }

# Config read from .env WITHOUT sourcing it (a sourced .env would export its empty values
# over the shell's environment). Compose reads .env by itself; the script needs these few.
INSTANCE="" LAB_DOMAIN=lab.gn.al INFRA_VPS_TAILNET_IP=100.64.0.1 OPENCODE_PORT=49374
cfg() { sed -n "s/^$1=//p" .env 2>/dev/null | tail -1; }
load_env() {
  [ -f .env ] || return 0
  INSTANCE=$(cfg INSTANCE)
  LAB_DOMAIN=$(cfg LAB_DOMAIN);                     LAB_DOMAIN=${LAB_DOMAIN:-lab.gn.al}
  INFRA_VPS_TAILNET_IP=$(cfg INFRA_VPS_TAILNET_IP); INFRA_VPS_TAILNET_IP=${INFRA_VPS_TAILNET_IP:-100.64.0.1}
  OPENCODE_PORT=$(cfg OPENCODE_PORT);               OPENCODE_PORT=${OPENCODE_PORT:-49374}
}

# env_set KEY VALUE — upsert a line in .env (values here are names and numbers, never '|').
env_set() {
  local key=$1 value=$2
  if grep -q "^${key}=" .env; then
    sed -i '' -e "s|^${key}=.*|${key}=${value}|" .env
  else
    printf '%s=%s\n' "$key" "$value" >> .env
  fi
}

ts_json() { "${COMPOSE[@]}" exec -T ts-opencode tailscale status --json 2>/dev/null || true; }

# ts_field <python expression over d> — one value out of `tailscale status --json`, or "".
ts_field() {
  local json; json=$(ts_json)
  [ -n "$json" ] || return 0
  printf '%s' "$json" | python3 -I -c "
import json, sys
d = json.load(sys.stdin)
try:
    v = $1
except Exception:
    v = ''
print(v if v is not None else '')
" 2>/dev/null || true
}

# ── OpenCode on the Mac ──────────────────────────────────────────────────────
# gear installs the binary into ~/bin, which a non-interactive ssh shell does not have on PATH.
opencode_bin() {
  if command -v opencode >/dev/null 2>&1; then
    command -v opencode
  elif [ -x "$HOME/bin/opencode" ]; then
    echo "$HOME/bin/opencode"
  fi
}

# URL of the running background server, or "" (the server is started by the first `opencode`).
server_url() {
  local oc; oc=$(opencode_bin)
  [ -n "$oc" ] || return 0
  "$oc" service status </dev/null 2>/dev/null | grep -oE 'https?://[^ ]+' | head -1 || true
}

# HTTP status of the web UI shell on the Mac's loopback ("000" = nothing listening).
server_code() { curl -s -m 3 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$OPENCODE_PORT/" 2>/dev/null || true; }

# ── login agent: Docker Desktop at sign-in ───────────────────────────────────
# The stack only exists while Docker Desktop runs, and Docker Desktop's own "start at
# sign-in" setting is off by default; setting AutoStart in its settings-store.json does not
# register the login item with macOS (seen on klaus, 2026-12-12). A RunAtLoad agent that
# opens the app does not depend on it. Opening an app that already runs is a no-op.
agent_install() {
  mkdir -p "$(dirname "$PLIST")"
  cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-g</string>
    <string>-a</string>
    <string>Docker</string>
  </array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  say "login agent: $LABEL opens Docker Desktop at sign-in"
}

agent_remove() {
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  rm -f "$PLIST"
  say "login agent removed"
}

agent_status() {
  if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then
    echo "  login agent: loaded (opens Docker Desktop at sign-in)"
  else
    echo "  login agent: not installed (run ./opencode.sh <instance>)"
  fi
}

wait_docker() {
  local i
  for i in $(seq 1 60); do
    docker info >/dev/null 2>&1 && return 0
    [ "$i" = 1 ] && say "waiting for Docker Desktop…"
    sleep 2
  done
  die "Docker Desktop did not come up — open it by hand (open -a Docker) and re-run"
}

# ── commands ─────────────────────────────────────────────────────────────────
status() {
  load_env
  if [ -z "${INSTANCE:-}" ]; then
    say "no instance configured yet — run ./opencode.sh <instance> (for example: ./opencode.sh klausoc)"
    return 0
  fi
  echo "cn-opencode instance '$INSTANCE' → https://$INSTANCE.$LAB_DOMAIN (tailnet only)"
  agent_status
  local ps; ps=$("${COMPOSE[@]}" ps --format '{{.Service}}={{.Status}}' 2>/dev/null | tr '\n' ' ' || true)
  echo "  containers : ${ps:-down}"
  local backend ip tags url
  backend=$(ts_field "d['BackendState']")
  if [ -z "$backend" ]; then
    echo "  tailnet    : sidecar not running"
  else
    ip=$(ts_field "d['Self']['TailscaleIPs'][0]")
    tags=$(ts_field "','.join(d['Self'].get('Tags') or [])")
    url=$(ts_field "d.get('AuthURL') or ''")
    echo "  tailnet    : $backend; node $(ts_field "d['Self']['HostName']") ip ${ip:-?} tags ${tags:-NONE}"
    if [ -n "$url" ]; then echo "               login needed → $url"; fi
    if [ "$backend" = Running ] && [ -z "$tags" ]; then
      echo "               WARNING: node is untagged; traefik-lab cannot reach it. On the VPS: headscale nodes tag -i <id> -t tag:svc"
    fi
  fi
  local code; code=$(server_code)
  if [ "$code" = 200 ]; then
    echo "  opencode   : server answering on 127.0.0.1:$OPENCODE_PORT"
  else
    echo "  opencode   : server NOT answering on 127.0.0.1:$OPENCODE_PORT (HTTP ${code:-000}) — start opencode on this Mac"
  fi
  local via; via=$("${COMPOSE[@]}" exec -T consul-register curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$OPENCODE_PORT/" 2>/dev/null || true)
  if [ "$via" = 200 ]; then
    echo "  proxy      : reaches the Mac's server from the sidecar namespace"
  else
    echo "  proxy      : does NOT reach the Mac's server (HTTP ${via:-000})"
  fi
  local consul
  consul=$("${COMPOSE[@]}" exec -T consul-register curl -fsS -m 8 "http://$INFRA_VPS_TAILNET_IP:8500/v1/health/checks/opencode-$INSTANCE" 2>/dev/null \
    | python3 -I -c 'import json,sys; c=json.load(sys.stdin); print(", ".join(x["Status"] for x in c) or "not registered")' 2>/dev/null || true)
  echo "  consul     : ${consul:-unreachable}"
}

up() {
  local name=$1
  [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || die "instance name must be a DNS label (lowercase letters, digits, '-'): $name"
  [ "$(uname -s)" = Darwin ] || die "this stack targets macOS + Docker Desktop (see README for Linux)"
  for cmd in docker python3 launchctl curl; do command -v "$cmd" >/dev/null || die "missing command: $cmd"; done
  [ -n "$(opencode_bin)" ] || die "opencode is not installed on this Mac (gear: opencode --version)"
  [ -f .env ] || { cp .env.example .env; say "created .env from .env.example"; }
  load_env

  if [ -n "${INSTANCE:-}" ] && [ "$INSTANCE" != "$name" ]; then
    say "WARNING: instance changes '$INSTANCE' → '$name'; the old tailnet node stays in Headscale until you delete it"
    say "         (ssh hs.gn.al 'docker exec cloudnet-headscale-1 headscale nodes list' / 'headscale nodes delete -i <id>')"
  fi
  env_set INSTANCE "$name"

  local url port
  url=$(server_url)
  port=${url##*:}; port=${port%%/*}
  if [[ "$port" =~ ^[0-9]+$ ]]; then
    env_set OPENCODE_PORT "$port"
  else
    say "the OpenCode server is not running on this Mac; keeping port $OPENCODE_PORT (the route appears once opencode starts)"
  fi
  load_env

  agent_install
  wait_docker
  say "docker compose up -d"
  "${COMPOSE[@]}" up -d

  say "waiting for the tailscale sidecar…"
  # Until the node is Running (a stored identity or a preauth key gets there by itself) or
  # the sidecar asks for a login; the AuthURL appears a few seconds after NeedsLogin.
  local backend="" login=""
  for _ in $(seq 1 45); do
    backend=$(ts_field "d['BackendState']")
    [ "$backend" = Running ] && break
    login=$(ts_field "d.get('AuthURL') or ''")
    [ -n "$login" ] && break
    sleep 1
  done
  if [ "$backend" != Running ]; then
    [ -n "$login" ] || login=$("${COMPOSE[@]}" logs --no-color ts-opencode 2>/dev/null | grep -oE 'https://[^ ]+/register/[A-Za-z0-9_-]+' | tail -1 || true)
    echo
    say "LOGIN NEEDED — open this URL (Google OIDC, the operator account) to register '$name' as tag:svc:"
    say "  ${login:-(not printed yet — run: ${COMPOSE[*]} logs -f ts-opencode)}"
    say "follow along with: ${COMPOSE[*]} logs -f ts-opencode"
    say "then re-run ./opencode.sh --status; the stack finishes starting on its own once the node is authenticated."
  fi
  echo
  status
  echo
  say "next: ./opencode.sh --pair  → scan the QR in the OpenCode app, or open the link on the phone (tailnet on)"
}

pair() {
  load_env
  [ -n "${INSTANCE:-}" ] || die "no instance configured — run ./opencode.sh <instance> first"
  local oc; oc=$(opencode_bin)
  [ -n "$oc" ] || die "opencode is not installed on this Mac"
  exec "$oc" pair --url "https://$INSTANCE.$LAB_DOMAIN" "$@"
}

logs() { "${COMPOSE[@]}" logs -f ts-opencode proxy consul-register; }

update() {
  load_env
  [ -n "${INSTANCE:-}" ] || die "no instance configured — run ./opencode.sh <instance> first"
  "${COMPOSE[@]}" pull
  "${COMPOSE[@]}" up -d
  echo
  status
}

down() {
  "${COMPOSE[@]}" down
  agent_remove
  say "stopped; the tailnet identity is kept. Forget it with: ${COMPOSE[*]} down -v (then delete the node on the VPS)"
}

case "${1:-}" in
  "")          status; echo; usage ;;
  --status)    status ;;
  --pair)      shift; pair "$@" ;;
  --logs)      logs ;;
  --update)    update ;;
  --down)      down ;;
  -h|--help)   usage ;;
  --*)         echo "unknown flag: $1" >&2; usage >&2; exit 2 ;;
  *)           up "$1" ;;
esac
