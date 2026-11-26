#!/usr/bin/env bash
# proxyforge — one-line installer (v2, panel edition)
# Fresh Ubuntu VPS -> working stack: nginx edge on 443, 3x-ui panel behind it,
# optional Hysteria2, botguard, then verification. Idempotent where it matters.
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/manshuftboy/proxyforge/main/install.sh)
#   ./install.sh --dry-run      # print the plan and run read-only checks only
#   ./install.sh --help
#
#   env: PROXYFORGE_DIR (default /opt/proxyforge)  PROXYFORGE_REPO  PROXYFORGE_REF
#        plus any wizard answer: DOMAIN_MAIN, PANEL_ENABLED, HYSTERIA_ENABLED, ...
#
# exit: 0 ok · 1 user/abort · 2 config invalid · 3 a step failed · 4 precondition unmet
set -euo pipefail

REPO_URL=${PROXYFORGE_REPO:-https://github.com/manshuftboy/proxyforge.git}
REPO_REF=${PROXYFORGE_REF:-main}
PFDIR=${PROXYFORGE_DIR:-/opt/proxyforge}
DRY_RUN=0
CRED=/root/proxyforge-credentials.txt
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# ------------------------------------------------------------------ output ---
say()  { printf '%s\n' "$*"; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '  warn: %s\n' "$*" >&2; }
err()  { printf 'error: %s\n' "$*" >&2; }
die()  { local rc=$1; shift; err "$*"; exit "$rc"; }
run()  { printf '  + %s\n' "$*"; if [ "$DRY_RUN" = 1 ]; then return 0; fi; "$@"; }

usage() {
  sed -n '2,13p' "$0" 2>/dev/null | grep '^#' || cat <<'TXT'
proxyforge one-line installer (v2)
  --dry-run   plan + read-only checks, change nothing
  --help      this text
TXT
}

for arg in "$@"; do
  case $arg in
    --dry-run) DRY_RUN=1 ;;
    --help|-h) usage; exit 0 ;;
    *) die 1 "unknown argument: $arg (try --help)" ;;
  esac
done

[ "$(id -u)" = 0 ] || die 4 "run as root (sudo ./install.sh)"
if [ "$DRY_RUN" = 1 ]; then say "DRY RUN: nothing on this host will be changed."; fi

# ------------------------------------------------------- locate or fetch repo --
in_repo() { [ -f "$1/config/schema.yaml" ] && [ -f "$1/roles/edge/install.sh" ]; }

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)
ROOT=""
for cand in "$SCRIPT_DIR" "$PWD" "$PFDIR"; do
  if [ -n "$cand" ] && in_repo "$cand"; then ROOT=$cand; break; fi
done

if [ -z "$ROOT" ]; then
  step "fetching proxyforge into $PFDIR"
  if [ -d "$PFDIR/.git" ]; then
    run git -C "$PFDIR" fetch --depth 1 origin "$REPO_REF"
    run git -C "$PFDIR" checkout -q "$REPO_REF"
    run git -C "$PFDIR" reset --hard "origin/$REPO_REF"
  else
    command -v git >/dev/null 2>&1 || run apt-get install -y git
    run git clone --depth 1 --branch "$REPO_REF" "$REPO_URL" "$PFDIR"
  fi
  ROOT=$PFDIR
fi
[ -n "$ROOT" ] && in_repo "$ROOT" || die 4 "could not locate or clone the proxyforge repo"
cd "$ROOT"
say "repo: $ROOT"

# --------------------------------------------------------------- prechecks ---
step "preflight"
if [ -r /etc/os-release ]; then
  . /etc/os-release
  case ${ID:-}:${VERSION_ID:-} in
    ubuntu:22.04|ubuntu:24.04) say "  os: ${PRETTY_NAME:-ubuntu} ok" ;;
    *) die 4 "supported: Ubuntu 22.04 / 24.04 (found ${PRETTY_NAME:-unknown})" ;;
  esac
else
  die 4 "cannot read /etc/os-release"
fi

command -v systemctl >/dev/null 2>&1 || die 4 "systemd is required"

# port 443 must be free, or already ours
if command -v ss >/dev/null 2>&1; then
  owner=$(ss -Hltnp "sport = :443" 2>/dev/null | grep -oE 'users:\(\("[^"]+"' | head -1 | sed 's/.*"//' || true)
  if [ -n "$owner" ] && [ "$owner" != "nginx" ]; then
    die 4 "TCP/443 is held by '$owner'. Stop it first (proxyforge will not fight for the port)."
  fi
  if [ -n "$owner" ]; then say "  :443 already served by nginx (will be reconfigured)"; fi
else
  warn "ss not available; port check skipped"
fi

SSH_PORT=$(sshd -T 2>/dev/null | awk '/^port /{print $2; exit}' || true)
if [ -z "${SSH_PORT:-}" ] && command -v ss >/dev/null 2>&1; then
  SSH_PORT=$(ss -Hltnp "sport = :22" 2>/dev/null | wc -l | awk '{print ($1>0)?22:""}')
fi
SSH_PORT=${SSH_PORT:-22}
say "  ssh port: $SSH_PORT"

SERVER_IP=$(curl -fsSL --max-time 5 https://api.ipify.org 2>/dev/null || true)
[ -n "$SERVER_IP" ] || SERVER_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -oE 'src [0-9.]+' | awk '{print $2; exit}' || true)
say "  public ip: ${SERVER_IP:-<unknown>}"

# ------------------------------------------------------------------ wizard ---
step "wizard"
ask() {  # ask VAR "prompt" default
  local name=$1 prompt=$2 def=${3:-} ans envval
  envval=${!name:-}
  if [ -n "$envval" ]; then printf -v "$name" '%s' "$envval"; say "  $name = $envval"; return 0; fi
  if [ "$DRY_RUN" = 1 ]; then printf -v "$name" '%s' "$def"; say "  $name = ${def:-<empty>} (dry-run default)"; return 0; fi
  if [ -r /dev/tty ]; then
    printf '  %s%s: ' "$prompt" "${def:+ [$def]}" >/dev/tty
    IFS= read -r ans </dev/tty || true
  else
    ans=""
  fi
  printf -v "$name" '%s' "${ans:-$def}"
}

ask_bool() {  # ask_bool VAR "prompt" default
  local name=$1 prompt=$2 def=${3:-true} ans
  ask "$name" "$prompt (y/n)" "$def"
  case ${!name} in
    y|Y|yes|true|1)  printf -v "$name" '%s' true ;;
    n|N|no|false|0)  printf -v "$name" '%s' false ;;
    *) die 1 "$name must be y or n (got '${!name}')" ;;
  esac
}

ask DOMAIN_MAIN "main domain (apex is not used)" "example.com"
ask DOMAIN_PROXY "REALITY subdomain" "edge.$DOMAIN_MAIN"
ask_bool PANEL_ENABLED "install the 3x-ui panel (behind nginx)" "true"
ask DOMAIN_CDN "XHTTP/CDN subdomain (blank = none)" ""
ask_bool HYSTERIA_ENABLED "enable Hysteria2 on UDP/443" "false"
ask CERT_EMAIL "email for Certbot" "admin@$DOMAIN_MAIN"
ask DOMAIN_MASQ "cover site to impersonate" "cover.example.org"

[ -n "$DOMAIN_CDN" ] || DOMAIN_CDN="cdn.$DOMAIN_MAIN"
if [ "$DOMAIN_PROXY" = "$DOMAIN_MAIN" ]; then die 2 "domain.proxy must be a subdomain, not the apex"; fi
[ -n "$CERT_EMAIL" ] || die 2 "a Certbot email is required"

case $DOMAIN_MAIN in example.com|example.net|example.org)
  [ "$DRY_RUN" = 1 ] || die 2 "refusing to install with the placeholder domain $DOMAIN_MAIN" ;;
esac

# DNS must already point here, otherwise ACME will fail.
# NOTE: this runs AFTER the wizard (it needs $DOMAIN_PROXY) and before any package.
step "dns"
if command -v dig >/dev/null 2>&1 && [ -n "${SERVER_IP:-}" ] && [ "$DRY_RUN" = 0 ]; then
  got=$(dig +short A "$DOMAIN_PROXY" | head -1 || true)
  if [ "$got" != "$SERVER_IP" ]; then
    warn "$DOMAIN_PROXY -> '${got:-<no A record>}' but this host is $SERVER_IP"
    die 4 "fix DNS first (A record for $DOMAIN_PROXY must point to $SERVER_IP)"
  fi
  say "  dns: $DOMAIN_PROXY -> $SERVER_IP ok"
fi

step "plan"
cat <<PLAN
  1. apt: nginx libnginx-mod-stream certbot ufw sqlite3 python3 python3-yaml
          curl openssl dnsutils netcat-openbsd jq
  2. sysctl: BBR + buffers (/etc/sysctl.d/99-proxyforge.conf)
  3. ufw: allow $SSH_PORT/tcp, 443/tcp$( [ "$HYSTERIA_ENABLED" = true ] && echo ', 443/udp' )
  4. dns check, certbot for $DOMAIN_PROXY (80/tcp opened only for issuance)
  5. scripts/bootstrap.sh + wizard values -> config/config.yaml
  6. scripts/render.sh --check
  7. roles: $( [ "$PANEL_ENABLED" = true ] && echo 'panel' || echo 'xray' )$( [ "$HYSTERIA_ENABLED" = true ] && echo ', hysteria' ), botguard, edge
  8. scripts/status.sh + roles/verify/check.sh
  9. credentials -> $CRED (mode 600)
PLAN

if [ "$DRY_RUN" = 1 ]; then
  step "dry run complete"
  say "no packages installed, no files written, no services touched."
  exit 0
fi

# ------------------------------------------------------------- dependencies ---
step "packages"
export DEBIAN_FRONTEND=noninteractive
run apt-get update -qq
run apt-get install -y -qq nginx libnginx-mod-stream certbot ufw sqlite3 \
    python3 python3-yaml curl openssl dnsutils netcat-openbsd jq ca-certificates

# --------------------------------------------------------------------- BBR ---
step "kernel / bbr"
cat > /etc/sysctl.d/99-proxyforge.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
EOF
run sysctl --system >/dev/null
say "  bbr: $(sysctl -n net.ipv4.tcp_congestion_control)"

# --------------------------------------------------------------------- ufw ---
step "firewall"
run ufw --force reset >/dev/null 2>&1 || true
run ufw default deny incoming
run ufw default allow outgoing
run ufw allow "$SSH_PORT/tcp"
run ufw allow 443/tcp
if [ "$HYSTERIA_ENABLED" = true ]; then run ufw allow 443/udp; fi
run ufw --force enable

# ------------------------------------------------------------------ certbot ---
step "certificate"
run ufw allow 80/tcp
run certbot certonly --standalone --non-interactive --agree-tos \
    --email "$CERT_EMAIL" -d "$DOMAIN_PROXY"
run ufw delete allow 80/tcp
install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh <<'EOF'
#!/bin/sh
systemctl reload nginx 2>/dev/null || true
EOF
chmod 0755 /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh

# ----------------------------------------------------------------- bootstrap ---
step "config"
DOMAIN_MAIN=$DOMAIN_MAIN DOMAIN_PROXY=$DOMAIN_PROXY DOMAIN_CDN=$DOMAIN_CDN \
DOMAIN_MASQ=$DOMAIN_MASQ EDGE_ACME_EMAIL=$CERT_EMAIL PANEL_ENABLED=$PANEL_ENABLED \
HYSTERIA_PORT=443 HYSTERIA_HOP=false \
  run scripts/bootstrap.sh --force

# wizard values that bootstrap does not model, written with python (idempotent)
/usr/bin/python3 - "$ROOT/config/config.yaml" "$PANEL_ENABLED" "$HYSTERIA_ENABLED" "$DOMAIN_PROXY" <<'PY'
import re, sys
cfg_p, panel_on, hy_on, domain_proxy = sys.argv[1:5]
want = {
    "panel.enabled": panel_on,
    "panel.bind": "127.0.0.1",
    "panel.subBind": "127.0.0.1",
    "tls.certFile": f"/etc/letsencrypt/live/{domain_proxy}/fullchain.pem",
    "tls.keyFile": f"/etc/letsencrypt/live/{domain_proxy}/privkey.pem",
    "hysteria.listenPort": "443",
    "verify.requireCleanIp": "true",
}
lines, seen = [], set()
for raw in open(cfg_p, encoding="utf-8"):
    m = re.match(r"^([a-z][A-Za-z0-9_.]*):(.*)$", raw)
    if m and m.group(1) in want:
        k = m.group(1)
        lines.append(f"{k}: {want[k]}\n")
        seen.add(k)
    else:
        lines.append(raw)
missing = [k for k in want if k not in seen]
if missing:
    lines.append("\n")
    for k in missing:
        lines.append(f"{k}: {want[k]}\n")
open(cfg_p, "w", encoding="utf-8").writelines(lines)
print("  config: panel.enabled=%s hysteria=%s" % (panel_on, hy_on))
PY

run scripts/render.sh --check
# Roles consume build/<domain.proxy>; --check alone writes nothing, so render
# the real files here before any role runs --check or --apply.
run scripts/render.sh --out "build/$DOMAIN_PROXY"
[ "$DRY_RUN" = 1 ] || [ -f "build/$DOMAIN_PROXY/nginx-site-masquerade.conf" ] \
  || die 3 "render produced no files under build/$DOMAIN_PROXY"

# --------------------------------------------------------------------- roles ---
step "roles (check)"
ROLES=""
if [ "$PANEL_ENABLED" = true ]; then ROLES="panel"; else ROLES="xray"; fi
if [ "$HYSTERIA_ENABLED" = true ]; then ROLES="$ROLES hysteria"; fi
ROLES="$ROLES botguard edge"
if [ "$PANEL_ENABLED" = false ]; then ROLES="$ROLES subscription"; fi

for r in $ROLES; do
  run "roles/$r/install.sh" --check
done

step "roles (apply)"
for r in $ROLES; do
  say "  -> $r"
  run "roles/$r/install.sh" --apply
done

# ------------------------------------------------------------------- verify ---
step "verify"
scripts/status.sh || warn "status.sh reported a non-OK state"
roles/verify/check.sh --probe-host "$DOMAIN_PROXY" --scan-ports "$SSH_PORT" || warn "verify found problems (see above)"

# -------------------------------------------------------------- credentials ---
step "credentials"
PANEL_USER=$(awk -F': *' '$1=="panel.username"{print $2; exit}' config/config.yaml)
PANEL_BASE=$(awk -F': *' '$1=="panel.webBasePath"{print $2; exit}' config/config.yaml)
SUB_PATH=$(awk -F': *' '$1=="panel.subPath"{print $2; exit}' config/config.yaml)
PANEL_PASS=$(cat config/keys/panel.password 2>/dev/null || true)
PANEL_URL="https://$DOMAIN_PROXY$PANEL_BASE/"
SUB_URL="https://$DOMAIN_PROXY$SUB_PATH/"

{
  echo "# proxyforge credentials — generated $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "panel_url:  $PANEL_URL"
  echo "panel_user: ${PANEL_USER:-admin}"
  echo "panel_pass: ${PANEL_PASS:-<see 3x-ui settings>}"
  echo "sub_url:    $SUB_URL"
  echo "ssh_port:   $SSH_PORT"
} > "$CRED"
chmod 600 "$CRED"

printf '\n'
printf '  ┌──────────────────────────────────────────────────────────┐\n'
printf '  │ proxyforge is up                                         │\n'
printf '  ├──────────────────────────────────────────────────────────┤\n'
printf '  │ panel : %-48s │\n' "$PANEL_URL"
printf '  │ user  : %-48s │\n' "${PANEL_USER:-admin}"
printf '  │ pass  : %-48s │\n' "${PANEL_PASS:-<in 3x-ui>}"
printf '  │ sub   : %-48s │\n' "$SUB_URL"
printf '  ├──────────────────────────────────────────────────────────┤\n'
printf '  │ saved : %-48s │\n' "$CRED"
printf '  └──────────────────────────────────────────────────────────┘\n'
say ""
say "next: scripts/status.sh · roles/verify/check.sh --probe-host $DOMAIN_PROXY"
