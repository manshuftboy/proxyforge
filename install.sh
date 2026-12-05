#!/usr/bin/env bash
# proxyforge — one-line installer (v4.0.0)
# Fresh Ubuntu VPS -> working stack: nginx edge on 443, 3x-ui panel behind it,
# Hysteria2, botguard, then verification. Three questions, no other prompts.
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/manshuftboy/proxyforge/main/install.sh)
#   ./install.sh --dry-run      # print the plan and run read-only checks only
#   ./install.sh --help
#
#   env: PROXYFORGE_DIR (default /opt/proxyforge)  PROXYFORGE_REPO  PROXYFORGE_REF
#        SUBS  MASQ_SITE  PANEL_VERSION   (pre-answer the three questions)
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

# -------------------------------------------------------------- wizard ---
# Questions (each separate; all auto-lowercased). Generated values are never asked.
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

# sanitize remark string: strip leading/trailing whitespace, newlines, limit to 64 chars
sanitize_remark() {
  local val=$1 def=$2
  val=$(printf '%s' "$val" | tr -d '\r\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  if [ -z "$val" ]; then val="$def"; fi
  printf '%.64s' "$val"
}

# lowercase all domain answers automatically
lcase() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

resolve_panel_ver() {  # -> vX.Y.Z ; "" -> v3.8.0 ; latest -> real GitHub tag
  local v tag
  v=$(printf '%s' "${1:-}" | tr -d '[:space:]')
  case $v in
    "")  printf 'v3.8.0'; return 0 ;;
    latest|LATEST|Latest)
      if [ "$DRY_RUN" = 1 ]; then printf 'latest'; return 0; fi
      tag=$(curl -fsSL --max-time 10 https://api.github.com/repos/MHSanaei/3x-ui/releases/latest 2>/dev/null \
            | grep -m1 '"tag_name"' | cut -d'"' -f4 || true)
      [ -n "$tag" ] || die 4 "could not resolve the latest 3x-ui release; pass a version such as 3.8.0"
      printf '%s' "$tag"; return 0 ;;
  esac
  while :; do case $v in [vV]*) v=${v#?} ;; *) break ;; esac; done
  printf '%s' "$v" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' \
    || die 2 "invalid 3x-ui version '$1' (use 3.8.0, v3.8.0 or latest)"
  printf 'v%s' "$v"
}

ask DOMAIN_PROXY "domain.proxy (REALITY subdomain, e.g. edge.example.com)" "edge.example.com"
DOMAIN_PROXY=$(lcase "$DOMAIN_PROXY")
ask DOMAIN_PANEL "domain.panel (3x-ui panel subdomain, e.g. panel.example.com)" "panel.example.com"
DOMAIN_PANEL=$(lcase "$DOMAIN_PANEL")
ask DOMAIN_CDN "domain.cdn (XHTTP/CDN subdomain, optional, e.g. cdn.example.com)" "cdn.example.com"
DOMAIN_CDN=$(lcase "$DOMAIN_CDN")
# domain.assets defaults to assets.<root_domain> so a single Enter enables it
DOMAIN_MAIN=$(printf '%s' "$DOMAIN_PROXY" | sed 's/^[^.]*\.//')
ask DOMAIN_ASSETS "domain.assets (XHTTP+REALITY subdomain, optional, e.g. assets.$DOMAIN_MAIN)" "assets.$DOMAIN_MAIN"
DOMAIN_ASSETS=$(lcase "$DOMAIN_ASSETS")
ask DOMAIN_SUB "domain.sub (subscription subdomain, optional, defaults to domain.panel)" ""
DOMAIN_SUB=$(lcase "$DOMAIN_SUB")
ask MASQ_SITE "cover site (local = bundled site, or a domain to impersonate)" "local"
ask PANEL_VERSION "3x-ui version (3.8.0 | latest)" "3.8.0"

# Inbound remarks (custom display names in 3x-ui panel & client links)
ask REMARK_REALITY "REALITY TCP inbound remark" "proxyforge-reality"
REMARK_REALITY=$(sanitize_remark "$REMARK_REALITY" "proxyforge-reality")
ask REMARK_XHTTP "XHTTP inbound remark" "proxyforge-xhttp"
REMARK_XHTTP=$(sanitize_remark "$REMARK_XHTTP" "proxyforge-xhttp")
ask REMARK_XHTTP_REALITY "REALITY XHTTP inbound remark" "proxyforge-xhttp-reality"
REMARK_XHTTP_REALITY=$(sanitize_remark "$REMARK_XHTTP_REALITY" "proxyforge-xhttp-reality")

PANEL_TAG=$(resolve_panel_ver "$PANEL_VERSION")

DOMAIN_MAIN=$(printf '%s' "$DOMAIN_PROXY" | sed 's/^[^.]*\.//')
[ -n "$DOMAIN_SUB" ] || DOMAIN_SUB=$DOMAIN_PANEL

[ -n "$DOMAIN_PROXY" ] || die 2 "domain.proxy is required"
[ "$DOMAIN_PROXY" = "$DOMAIN_MAIN" ] && die 2 "domain.proxy must be a subdomain, not the apex"
[ "$DOMAIN_PANEL" = "$DOMAIN_PROXY" ] && die 2 "domain.panel must differ from domain.proxy"

case $DOMAIN_MAIN in example.com|example.net|example.org)
  [ "$DRY_RUN" = 1 ] || die 2 "refusing to install with the placeholder domain $DOMAIN_MAIN" ;;
esac

rand_hex() {  # rand_hex BYTES
  if command -v openssl >/dev/null 2>&1; then openssl rand -hex "$1"
  else head -c "$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; fi
}

# generated, never asked
PANEL_ENABLED=true
HYSTERIA_ENABLED=false
CERT_EMAIL="admin@$DOMAIN_MAIN"
PANEL_USER="pf$(rand_hex 3)"
INITIAL_CLIENT="client-$(rand_hex 3)"
SUB_AUTH=$(printf 'sub-%s' "$(rand_hex 8)")
if [ "${MASQ_SITE:-local}" = local ] || [ -z "${MASQ_SITE:-}" ]; then
  REALITY_MODE=selfsteal
  DOMAIN_MASQ=$DOMAIN_PROXY
else
  REALITY_MODE=remote
  DOMAIN_MASQ=$MASQ_SITE
fi

# DNS must already point here, otherwise ACME will fail.
# NOTE: this runs AFTER the wizard (it needs $DOMAIN_PROXY) and before any package.
step "dns"
if command -v dig >/dev/null 2>&1 && [ -n "${SERVER_IP:-}" ] && [ "$DRY_RUN" = 0 ]; then
  # domain.proxy (REALITY) — MUST point here
  got=$(dig +short A "$DOMAIN_PROXY" | head -1 || true)
  if [ "$got" != "$SERVER_IP" ]; then
    warn "$DOMAIN_PROXY -> '${got:-<no A record>}' but this host is $SERVER_IP"
    die 4 "fix DNS first (A record for $DOMAIN_PROXY must point to $SERVER_IP)"
  fi
  say "  dns: $DOMAIN_PROXY -> $SERVER_IP ok"

  # panel.domain (if different) — MUST point here
  if [ -n "$DOMAIN_PANEL" ] && [ "$DOMAIN_PANEL" != "$DOMAIN_PROXY" ]; then
    got=$(dig +short A "$DOMAIN_PANEL" | head -1 || true)
    if [ "$got" != "$SERVER_IP" ]; then
      warn "$DOMAIN_PANEL -> '${got:-<no A record>}' but this host is $SERVER_IP"
      die 4 "fix DNS first (A record for $DOMAIN_PANEL must point to $SERVER_IP)"
    fi
    say "  dns: $DOMAIN_PANEL -> $SERVER_IP ok"
  fi

  # domain.cdn — if set, check; if behind CDN (non-server IP) warn but don't fail
  if [ -n "$DOMAIN_CDN" ]; then
    got=$(dig +short A "$DOMAIN_CDN" | head -1 || true)
    if [ -n "$got" ] && [ "$got" != "$SERVER_IP" ]; then
      warn "domain.cdn ($DOMAIN_CDN) -> '$got' differs from server IP ($SERVER_IP); likely behind CDN. XHTTP will use Origin-terminated TLS with a cert issued for this name."
    else
      say "  dns: $DOMAIN_CDN -> ${got:-$SERVER_IP} ok"
    fi
  fi

  # domain.assets — optional, if set must resolve to this server
  if [ -n "$DOMAIN_ASSETS" ]; then
    got=$(dig +short A "$DOMAIN_ASSETS" | head -1 || true)
    if [ "$got" != "$SERVER_IP" ]; then
      warn "$DOMAIN_ASSETS -> '${got:-<no A record>}' but this host is $SERVER_IP"
      die 4 "fix DNS first (A record for $DOMAIN_ASSETS must point to $SERVER_IP)"
    fi
    say "  dns: $DOMAIN_ASSETS -> $SERVER_IP ok"
  fi
fi

step "plan"
cat <<PLAN
  1. apt: nginx libnginx-mod-stream certbot ufw sqlite3 python3 python3-yaml
          curl openssl dnsutils netcat-openbsd jq
  2. sysctl: BBR + buffers (/etc/sysctl.d/99-proxyforge.conf)
  3. ufw: allow $SSH_PORT/tcp, 80/tcp, 443/tcp$( [ "$HYSTERIA_ENABLED" = true ] && echo ', 443/udp' )
  4. dns check; certs issued by edge role via webroot (port 80 kept open for ACME)
  5. scripts/bootstrap.sh + wizard values -> config/config.yaml
  6. scripts/render.sh --check
  7. roles: panel (3x-ui $PANEL_TAG)$( [ "$HYSTERIA_ENABLED" = true ] && echo ', hysteria' ), botguard, edge
  8. scripts/status.sh + roles/verify/check.sh
  9. credentials -> $CRED (mode 600)

  reality  : $DOMAIN_PROXY   panel: $DOMAIN_PANEL   sub: $DOMAIN_SUB
  assets   : $DOMAIN_ASSETS
  cover    : $DOMAIN_MASQ ($REALITY_MODE)   panel user: $PANEL_USER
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

# Optionally upgrade nginx on Ubuntu 22.04 (nginx 1.18) to nginx.org's 1.24+
# for ssl_reject_handshake support and better DPI resistance.
# Controlled by NGINX_UPGRADE env: auto (default, upgrade if version < 1.19.4), yes, no
NGINX_UPGRADE=${NGINX_UPGRADE:-auto}
if [ -f /etc/os-release ]; then
  . /etc/os-release
  if [ "${ID}" = "ubuntu" ] && [ "${VERSION_ID}" = "22.04" ] && [ "$DRY_RUN" = 0 ]; then
    # Pre-add nginx.org repo so apt install pulls the newer version
    if [ "$NGINX_UPGRADE" = "auto" ] || [ "$NGINX_UPGRADE" = "yes" ]; then
      say "Ubuntu 22.04 detected: adding nginx.org repository for nginx 1.24+ (ssl_reject_handshake support)"
      run apt-get install -y -qq curl gnupg2 ca-certificates lsb-release
      run curl -fsSL https://nginx.org/keys/nginx_signing.key | gpg --dearmor -o /usr/share/keyrings/nginx-archive-keyring.gpg
      echo "deb [signed-by=/usr/share/keyrings/nginx-archive-keyring.gpg] http://nginx.org/packages/ubuntu $(lsb_release -cs) nginx" \
        > /etc/apt/sources.list.d/nginx.list
      run apt-get update -qq
    fi
  fi
fi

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
run ufw allow 80/tcp
run ufw allow 443/tcp
if [ "$HYSTERIA_ENABLED" = true ]; then run ufw allow 443/udp; fi
# Defense in depth: panel ports (2053 HTTP, 2096 sub) bind to 127.0.0.1 but block externally
run ufw deny 2053/tcp >/dev/null 2>&1 || true
run ufw deny 2096/tcp >/dev/null 2>&1 || true
run ufw --force enable

# ----------------------------------------------------------------- bootstrap ---
step "config"
# every bootstrap prompt is pre-answered: stdin is /dev/null, so nothing can block
DOMAIN_MAIN="$DOMAIN_MAIN" DOMAIN_PROXY="$DOMAIN_PROXY" DOMAIN_CDN="$DOMAIN_CDN" DOMAIN_ASSETS="$DOMAIN_ASSETS" \
DOMAIN_MASQ="$DOMAIN_MASQ" EDGE_ACME_EMAIL="$CERT_EMAIL" \
EDGE_LISTEN_PORT=443 PORT_REALITY=9443 PORT_MASQ=8443 PORT_XHTTP=9444 PORT_XHTTP_REALITY=9446 \
REALITY_DEST_MODE="$REALITY_MODE" REALITY_FP=chrome \
HYSTERIA_OBFS=salamander HYSTERIA_HOP=false HYSTERIA_PORT=443 \
HYSTERIA_SNIGUARD=disable HYSTERIA_MASQ="https://$DOMAIN_MASQ/" \
HYSTERIA_GEOIP="/usr/local/x-ui/bin/geoip.dat" \
BOTGUARD_RATE=10r/s BOTGUARD_BURST=20 BOTGUARD_CIDRS="" \
SUB_TITLE=proxyforge SUB_BASEURL="https://$DOMAIN_SUB/" \
SUB_CLIENTS="$INITIAL_CLIENT" SUB_AUTH="$SUB_AUTH" \
PANEL_ENABLED=true PANEL_PORT=2053 PANEL_SUBPORT=2096 PANEL_USER="$PANEL_USER" \
KEYS_DIR=config/keys \
HYSTERIA_ENABLED="$HYSTERIA_ENABLED" \
DOMAIN_PANEL="$DOMAIN_PANEL" PANEL_DOMAIN="$DOMAIN_PANEL" \
REMARK_REALITY="$REMARK_REALITY" \
REMARK_XHTTP="$REMARK_XHTTP" \
REMARK_XHTTP_REALITY="$REMARK_XHTTP_REALITY" \
  run scripts/bootstrap.sh --force </dev/null

# wizard values that bootstrap does not model, written with python (idempotent)
/usr/bin/python3 - "$ROOT/config/config.yaml" "$PANEL_ENABLED" "$HYSTERIA_ENABLED" "$DOMAIN_PROXY" "$DOMAIN_PANEL" "$REMARK_REALITY" "$REMARK_XHTTP" "$REMARK_XHTTP_REALITY" <<'PY'
import re, sys
cfg_p, panel_on, hy_on, domain_proxy, domain_panel, rem_real, rem_xhttp, rem_xr = sys.argv[1:9]
want = {
    "panel.enabled": panel_on,
    "panel.bind": "127.0.0.1",
    "panel.subBind": "127.0.0.1",
    "domain.panel": domain_panel,
    "panel.domain": domain_panel,
    "panel.remarkReality": rem_real,
    "panel.remarkXhttp": rem_xhttp,
    "panel.remarkXhttpReality": rem_xr,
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
ROLES="panel botguard edge"
[ "$HYSTERIA_ENABLED" = true ] && ROLES="panel hysteria botguard edge"

for r in $ROLES; do
  run env PANEL_VERSION="$PANEL_TAG" PANEL_DOMAIN="$DOMAIN_PANEL" "roles/$r/install.sh" --check
done

step "roles (apply)"
for r in $ROLES; do
  say "  -> $r"
  run env PANEL_VERSION="$PANEL_TAG" PANEL_DOMAIN="$DOMAIN_PANEL" "roles/$r/install.sh" --apply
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
PANEL_URL="https://$DOMAIN_PANEL$PANEL_BASE/"
SUB_URL="https://$DOMAIN_SUB$SUB_PATH/"

{
  echo "# proxyforge credentials — generated $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "panel_url:  $PANEL_URL"
  echo "panel_ver:  $PANEL_TAG"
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
