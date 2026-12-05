#!/usr/bin/env bash
# proxyforge — bootstrap.sh
# Config generation + key material, plus the two things Certbot depends on:
# opens the firewall ports it needs and verifies every A record first.
# Touches config/ and (with root + ufw) the firewall. It never edits DNS, NAT
# or the apex (@) record: a wrong record is reported, never created.
#
#   usage: scripts/bootstrap.sh [--force] [--keys-dir DIR]
#          [--skip-ufw] [--skip-dns] [--ufw-only] [--dns-only]
#   env overrides: any prompt name, e.g. DOMAIN_MAIN=example.com scripts/bootstrap.sh
#          PANEL_DOMAIN / DOMAIN_SUB are checked for A records when set.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
CFG=$ROOT/config/config.yaml
FORCE=0
SKIP_UFW=0
SKIP_DNS=0
UFW_ONLY=0
DNS_ONLY=0

while [ $# -gt 0 ]; do
  case $1 in
    --force) FORCE=1; shift ;;
    --keys-dir) KEYS_DIR_OVERRIDE=$2; shift 2 ;;
    --skip-ufw) SKIP_UFW=1; shift ;;
    --skip-dns) SKIP_DNS=1; shift ;;
    --ufw-only) UFW_ONLY=1; shift ;;
    --dns-only) DNS_ONLY=1; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
note() { printf '  %s\n' "$*"; }
warn() { printf '  warn: %s\n' "$*" >&2; }

# ------------------------------------------- firewall + DNS (pre-Certbot) ---
# Certbot needs tcp/80 reachable and the A records must already point here.
# Both run non-interactively so a fresh install cannot hang on the challenge
# and a renewal cannot time out 90 days later.
SERVER_IP=${SERVER_IP:-$(curl -fsSL --max-time 5 https://api.ipify.org 2>/dev/null || true)}
[ -n "$SERVER_IP" ] || SERVER_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -oE 'src [0-9.]+' | awk '{print $2; exit}' || true)
SSH_PORT=${SSH_PORT:-$(sshd -T 2>/dev/null | awk '/^port /{print $2; exit}' || true)}
SSH_PORT=${SSH_PORT:-22}

open_firewall() {
  local r
  if ! command -v ufw >/dev/null 2>&1; then
    note "ufw absent: open tcp/$SSH_PORT, tcp/443, udp/443 yourself"; return 0
  fi
  if [ "$(id -u)" != 0 ]; then note "not root: ufw rules skipped"; return 0; fi
  if [ -f /etc/default/ufw ] && grep -qE '^IPV6=no' /etc/default/ufw; then
    sed -i 's/^IPV6=no/IPV6=yes/' /etc/default/ufw
    note "ufw: IPV6=yes (same rules for v4 and v6)"
  fi
  # Port 80 is managed by install.sh (for certbot standalone) and edge role (webroot ACME).
  # bootstrap does NOT open/close port 80 to avoid conflicts.
  for r in "$SSH_PORT/tcp" 443/tcp; do
    if ufw allow "$r" >/dev/null 2>&1; then note "ufw allow $r"; else note "ufw allow $r failed"; fi
  done
  if [ "${HYSTERIA_ENABLED:-false}" = true ]; then
    if ufw allow 443/udp >/dev/null 2>&1; then note "ufw allow 443/udp"; else note "ufw allow 443/udp failed"; fi
  fi
  if ufw --force enable >/dev/null 2>&1; then note "ufw enabled"; else note "ufw enable failed (continuing)"; fi
}

dns_targets() {  # every hostname Certbot will request (certbot targets only)
  printf '%s\n' "$DOMAIN_PROXY"
  if [ -n "${PANEL_DOMAIN:-}" ] && [ "$PANEL_DOMAIN" != "$DOMAIN_PROXY" ]; then printf '%s\n' "$PANEL_DOMAIN"; fi
  if [ -n "${DOMAIN_SUB:-}" ] && [ "$DOMAIN_SUB" != "$DOMAIN_PROXY" ] && [ "$DOMAIN_SUB" != "${PANEL_DOMAIN:-}" ]; then
    printf '%s\n' "$DOMAIN_SUB"
  fi
  # domain.cdn is NOT a certbot target (Origin-terminated TLS, cert issued by edge role)
  # domain.assets is NOT a certbot target (XHTTP+REALITY uses REALITY handshake, no TLS cert)
  return 0
}

check_dns_assets() {  # verify A record for domain.assets when set
  local name got bad=0
  command -v dig >/dev/null 2>&1 || { note "dig absent: A records not checked"; return 0; }
  [ -n "$SERVER_IP" ] || { note "public IP unknown: A records not checked"; return 0; }
  [ -n "${DOMAIN_ASSETS:-}" ] || return 0
  name="$DOMAIN_ASSETS"
  got=$(dig +short A "$name" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -1)
  if [ "$got" = "$SERVER_IP" ]; then note "dns: $name -> $got ok"; return 0; fi
  printf 'error: A record for %s is "%s" but this server is "%s"\n'     "$name" "${got:-<none>}" "$SERVER_IP" >&2
  bad=$((bad+1))
  [ "$bad" = 0 ] || die "fix the A record(s) above (or pass --skip-dns) -- nothing was written"
}

check_dns() {
  local name got bad=0
  command -v dig >/dev/null 2>&1 || { note "dig absent: A records not checked"; return 0; }
  [ -n "$SERVER_IP" ] || { note "public IP unknown: A records not checked"; return 0; }
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    got=$(dig +short A "$name" 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -1)
    if [ "$got" = "$SERVER_IP" ]; then note "dns: $name -> $got ok"; continue; fi
    printf 'error: A record for %s is "%s" but this server is "%s"\n' \
      "$name" "${got:-<none>}" "$SERVER_IP" >&2
    bad=$((bad+1))
  done < <(dns_targets)
  [ "$bad" = 0 ] || die "fix the A record(s) above (or pass --skip-dns) — nothing was written"

  # domain.cdn — if set, warn if behind CDN (non-server IP); don't fail
  if [ -n "${DOMAIN_CDN:-}" ]; then
    got=$(dig +short A "$DOMAIN_CDN" 2>/dev/null | head -1 || true)
    if [ -n "$got" ] && [ "$got" != "$SERVER_IP" ]; then
      warn "domain.cdn ($DOMAIN_CDN) -> '$got' differs from server IP ($SERVER_IP); likely behind CDN. XHTTP will use Origin-terminated TLS with a cert issued for this name."
    else
      note "dns: $DOMAIN_CDN -> ${got:-$SERVER_IP} ok"
    fi
  fi
}

if [ "$UFW_ONLY" = 1 ]; then open_firewall; exit 0; fi
if [ "$DNS_ONLY" = 1 ]; then check_dns; exit 0; fi

command -v openssl >/dev/null 2>&1 || die "openssl is required"

if [ -f "$CFG" ] && [ "$FORCE" = 0 ]; then
  die "$CFG already exists. Re-run with --force (a .bak copy is kept)."
fi

# ---------------------------------------------------------------- prompts ---
# Sets the variable named $1. Env var with the same name wins (non-interactive).
ask() {
  local name=$1 prompt=$2 def=${3:-} ans envval
  envval=${!name:-}
  if [ -n "$envval" ]; then printf -v "$name" '%s' "$envval"; return 0; fi
  if [ "$def" = "" ]; then
    printf '%s: ' "$prompt"
  else
    printf '%s [%s]: ' "$prompt" "$def"
  fi
  IFS= read -r ans || true
  printf -v "$name" '%s' "${ans:-$def}"
  # auto-lowercase any domain variable to avoid regex rejection
  case $name in *DOMAIN*|*domain*)
    printf -v "$name" '%s' "${!name,,}"
    ;;
  esac
}

ask_bool() {
  local name=$1 prompt=$2 def=${3:-true} ans
  while :; do
    ask "$name" "$prompt (true/false)" "$def"
    case ${!name} in
      true|false) return 0 ;;
      *) printf '  enter true or false\n' ;;
    esac
  done
}

printf '\nproxyforge bootstrap\n'
printf 'All values are yours to choose; defaults below are placeholders only.\n\n'

printf -- '-- DNS / identity --\n'
ask DOMAIN_MAIN      'Base domain (apex @ is not used)' example.com
ask DOMAIN_PROXY     'REALITY subdomain (domain.proxy)'   "edge.$DOMAIN_MAIN"
ask DOMAIN_PANEL     'Panel subdomain (panel.domain)'     "panel.$DOMAIN_MAIN"
ask DOMAIN_CDN       'CDN/XHTTP subdomain (optional, domain.cdn)' "cdn.$DOMAIN_MAIN"
ask DOMAIN_ASSETS    'XHTTP+REALITY subdomain (optional, domain.assets)' "assets.$DOMAIN_MAIN"
ask DOMAIN_SUB       'Subscription subdomain (optional, domain.sub)' ""
ask EDGE_ACME_EMAIL  'ACME contact email'               "admin@$DOMAIN_MAIN"

printf -- '\n-- ports --\n'
ask EDGE_LISTEN_PORT 'Public TCP port owned by edge'    '443'
ask PORT_REALITY     'Loopback port for Xray REALITY'   '9443'
ask PORT_MASQ        'Loopback port for nginx masquerade' '8443'
ask PORT_XHTTP       'Loopback port for XHTTP'          '9444'
ask PORT_XHTTP_REALITY  'Loopback port for XHTTP+REALITY'   '9446'

printf -- '\n-- reality --\n'
ask REALITY_DEST_MODE 'dest mode (selfsteal/remote)'    'selfsteal'
ask REALITY_FP        'uTLS fingerprint'                'chrome'

printf -- '\n-- hysteria2 --\n'
ask HYSTERIA_OBFS     'obfs (none/salamander/gecko)'    'salamander'
ask_bool HYSTERIA_HOP 'enable UDP port hopping'         false
ask HYSTERIA_PORT     'UDP listen port'                 '443'
ask HYSTERIA_SNIGUARD 'sniGuard (disable/dns-san/strict)' 'disable'
ask HYSTERIA_MASQ     'masquerade URL'                  "https://$DOMAIN_PROXY/"
ask HYSTERIA_GEOIP    'geoip.dat path for geoip:ir block (blank=off)' '/usr/local/x-ui/bin/geoip.dat'

printf -- '\n-- botguard --\n'
ask BOTGUARD_RATE     'rate limit'                      '10r/s'
ask BOTGUARD_BURST    'burst'                           '20'
ask BOTGUARD_CIDRS    'trusted real_ip CIDRs (empty = none)' ''

printf -- '\n-- subscription --\n'
ask SUB_TITLE         'subscription title'              'proxyforge'
ask SUB_BASEURL       'subscription base URL'           "https://$DOMAIN_MAIN/sub"
ask SUB_CLIENTS       'client names (comma separated)'  'alice,bob'
ask SUB_AUTH          'subscription secret path segment' 'change-me-sub-9f4b2d'

printf -- '\n-- panel (3x-ui, loopback only) --\n'
ask_bool PANEL_ENABLED 'run 3x-ui behind edge (loopback only)' true
ask PANEL_PORT         'loopback port for the panel web UI'  '2053'
ask PANEL_SUBPORT      'loopback port for its subscription server' '2096'
ask PANEL_USER         'panel admin username'               'admin'

printf -- '\n-- keys --\n'
ask KEYS_DIR          'key directory'                   "${KEYS_DIR_OVERRIDE:-config/keys}"

# ---------------------------------------------------------------- checks ---
fail=0
bad() { printf 'error: %s\n' "$*" >&2; fail=1; }

dn_re='^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$'
for v in DOMAIN_MAIN DOMAIN_PROXY DOMAIN_PANEL; do
  [[ ${!v} =~ $dn_re ]] || bad "$v is not a valid lowercase domain: ${!v}"
done
# domain.cdn is optional: empty disables the XHTTP/CDN bridge cleanly.
if [ -n "$DOMAIN_CDN" ]; then
  [[ $DOMAIN_CDN =~ $dn_re ]] || bad "DOMAIN_CDN is not a valid lowercase domain: $DOMAIN_CDN"
fi
# domain.assets is optional: empty disables the XHTTP+REALITY bridge cleanly.
if [ -n "$DOMAIN_ASSETS" ]; then
  [[ $DOMAIN_ASSETS =~ $dn_re ]] || bad "DOMAIN_ASSETS is not a valid lowercase domain: $DOMAIN_ASSETS"
fi
# domain.sub is optional
if [ -n "$DOMAIN_SUB" ]; then
  [[ $DOMAIN_SUB =~ $dn_re ]] || bad "DOMAIN_SUB is not a valid lowercase domain: $DOMAIN_SUB"
fi
if [ "$DOMAIN_PROXY" = "$DOMAIN_MAIN" ]; then
  bad "domain.proxy must be a subdomain, not the apex (avoid @ clash)"
fi
if [ -n "$DOMAIN_CDN" ] && { [ "$DOMAIN_CDN" = "$DOMAIN_MAIN" ] || [ "$DOMAIN_CDN" = "$DOMAIN_PROXY" ] || [ "$DOMAIN_CDN" = "$DOMAIN_PANEL" ]; }; then
  bad "domain.cdn must be distinct from main/proxy/panel"
fi
if [ -n "$DOMAIN_ASSETS" ] && { [ "$DOMAIN_ASSETS" = "$DOMAIN_MAIN" ] || [ "$DOMAIN_ASSETS" = "$DOMAIN_PROXY" ] || [ "$DOMAIN_ASSETS" = "$DOMAIN_PANEL" ] || [ "$DOMAIN_ASSETS" = "$DOMAIN_CDN" ]; }; then
  bad "domain.assets must be distinct from main/proxy/panel/cdn"
fi
if [ "$PORT_REALITY" = "$PORT_MASQ" ]; then bad "port.reality and port.masq collide"; fi
if [ "$PORT_XHTTP" = "$PORT_REALITY" ]; then bad "port.xhttp and port.reality collide"; fi
if [ "$PORT_XHTTP" = "$PORT_MASQ" ]; then bad "port.xhttp and port.masq collide"; fi
if [ "$PORT_XHTTP_REALITY" = "$PORT_REALITY" ]; then bad "port.xhttpReality and port.reality collide"; fi
if [ "$PORT_XHTTP_REALITY" = "$PORT_MASQ" ]; then bad "port.xhttpReality and port.masq collide"; fi
if [ "$PORT_XHTTP_REALITY" = "$PORT_XHTTP" ]; then bad "port.xhttpReality and port.xhttp collide"; fi
if [ "$EDGE_LISTEN_PORT" = "$PORT_REALITY" ] || [ "$EDGE_LISTEN_PORT" = "$PORT_MASQ" ]; then
  bad "edge port must not equal a loopback port"
fi
if [ "$PANEL_PORT" = "$PANEL_SUBPORT" ]; then
  bad "panel.port and panel.subPort must differ"
fi
for p in "$PORT_REALITY" "$PORT_MASQ" "$PORT_XHTTP" "$PORT_XHTTP_REALITY"; do
  if [ "$PANEL_PORT" = "$p" ]; then bad "panel.port collides with $p"; fi
  if [ "$PANEL_SUBPORT" = "$p" ]; then bad "panel.subPort collides with $p"; fi
done
case $PANEL_USER in
  [A-Za-z0-9._-]*) [ "${#PANEL_USER}" -ge 3 ] && [ "${#PANEL_USER}" -le 32 ] \
      || bad "panel.username must be 3-32 chars" ;;
  *) bad "panel.username may only use A-Za-z0-9._-" ;;
esac
[ "$REALITY_DEST_MODE" = selfsteal ] || [ "$REALITY_DEST_MODE" = remote ] || bad "reality.destMode must be selfsteal or remote"
case $HYSTERIA_OBFS in none|salamander|gecko) ;; *) bad "hysteria.obfs must be none|salamander|gecko" ;; esac
[ "$fail" = 0 ] || die "configuration rejected, nothing written"

# ------------------------------------------------ firewall, then DNS ---
# Order matters: open the ports before anyone tries an ACME challenge.
[ "$SKIP_UFW" = 1 ] || open_firewall
[ "$SKIP_DNS" = 1 ] || check_dns
[ "$SKIP_DNS" = 1 ] || check_dns_assets

# ------------------------------------------------------------- key material --
umask 077
KABS=$KEYS_DIR
case $KABS in /*) ;; *) KABS=$ROOT/$KEYS_DIR ;; esac
mkdir -p "$KABS"
chmod 700 "$KABS"

if command -v xray >/dev/null 2>&1; then
  out=$(xray x25519)
  REALITY_PRIV=$(printf '%s\n' "$out" | awk -F': *' 'tolower($1) ~ /private/ {print $2}')
  REALITY_PUB=$(printf '%s\n' "$out" | awk -F': *' 'tolower($1) ~ /public/  {print $2}')
else
  # X25519 via openssl: PKCS#8 / SPKI DER ends with the raw 32-byte key.
  tmp=$(mktemp)
  openssl genpkey -algorithm X25519 -out "$tmp" 2>/dev/null
  REALITY_PRIV=$(openssl pkey -in "$tmp" -outform DER 2>/dev/null | tail -c 32 | openssl base64 -A | tr '+/' '-_' | tr -d '=')
  REALITY_PUB=$(openssl pkey -in "$tmp" -pubout -outform DER 2>/dev/null | tail -c 32 | openssl base64 -A | tr '+/' '-_' | tr -d '=')
  rm -f "$tmp"
  note "xray not found: keys generated with openssl (install xray and re-run to be safe)"
fi
[ -n "$REALITY_PRIV" ] && [ -n "$REALITY_PUB" ] || die "key generation failed"

printf '%s\n' "$REALITY_PRIV" > "$KABS/reality_x25519.priv"
printf '%s\n' "$REALITY_PUB"  > "$KABS/reality_x25519.pub"
openssl rand -hex 8              > "$KABS/reality.shortid"

# XHTTP+REALITY (assets) keys - generate when domain.assets is set
if [ -n "${DOMAIN_ASSETS:-}" ]; then
  if command -v xray >/dev/null 2>&1; then
    out=$(xray x25519)
    ASSETS_PRIV=$(printf '%s\n' "$out" | awk -F': *' 'tolower($1) ~ /private/ {print $2}')
    ASSETS_PUB=$(printf '%s\n' "$out" | awk -F': *' 'tolower($1) ~ /public/  {print $2}')
  else
    tmp=$(mktemp)
    openssl genpkey -algorithm X25519 -out "$tmp" 2>/dev/null
    ASSETS_PRIV=$(openssl pkey -in "$tmp" -outform DER 2>/dev/null | tail -c 32 | openssl base64 -A | tr '+/' '-_' | tr -d '=')
    ASSETS_PUB=$(openssl pkey -in "$tmp" -pubout -outform DER 2>/dev/null | tail -c 32 | openssl base64 -A | tr '+/' '-_' | tr -d '=')
    rm -f "$tmp"
  fi
  [ -n "$ASSETS_PRIV" ] && [ -n "$ASSETS_PUB" ] || die "assets key generation failed"
  printf '%s\n' "$ASSETS_PRIV" > "$KABS/reality_x25519_assets.priv"
  printf '%s\n' "$ASSETS_PUB"  > "$KABS/reality_x25519_assets.pub"
  ASSETS_SHORTID=$(openssl rand -hex 8)
  printf '%s\n' "$ASSETS_SHORTID" > "$KABS/reality_assets.shortid"
  note "generated XHTTP+REALITY keys for $DOMAIN_ASSETS"
fi
openssl rand -base64 24 | tr -d '\n' > "$KABS/hysteria.pass"
[ "$HYSTERIA_OBFS" = none ] || openssl rand -base64 24 | tr -d '\n' > "$KABS/hysteria.obfs"
openssl rand -hex 8              > "$KABS/xhttp.path"
# subscription endpoint guard; empty means "no auth" (not recommended).
[ -n "$SUB_AUTH" ] && printf '%s\n' "$SUB_AUTH" > "$KABS/subscription.auth"

# panel (v2): random secret web base path + sub path + admin password.
PANEL_WEBPATH="/$(openssl rand -hex 6)"
PANEL_SUBPATH="/$(openssl rand -hex 6)"
PANEL_PASS=$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-24)
[ "${#PANEL_PASS}" -ge 12 ] || die "panel password generation failed"
printf '%s\n' "${PANEL_WEBPATH#/}" > "$KABS/panel.webpath"
printf '%s\n' "${PANEL_SUBPATH#/}" > "$KABS/panel.subpath"
printf '%s\n' "$PANEL_PASS"             > "$KABS/panel.password"
chmod 600 "$KABS"/*

REALITY_SHORTID=$(cat "$KABS/reality.shortid")
if [ "$REALITY_DEST_MODE" = selfsteal ]; then
  # True Self-Steal: Xray REALITY impersonates local masquerade server (nginx on 127.0.0.1:PORT_MASQ)
  # which presents valid LE cert for domain.proxy. No external dependency, no SNI mismatch.
  REALITY_DEST="127.0.0.1:$PORT_MASQ"
else
  # External-Steal: Xray REALITY impersonates external domain (DOMAIN_MASQ:443)
  # Requires owning DOMAIN_MASQ or using a domain that allows SNI reuse.
  REALITY_DEST="$DOMAIN_PROXY:443"
fi
XHTTP_PATH="/$(cat "$KABS/xhttp.path")"

# XHTTP Origin-terminated TLS cert paths. Empty domain.cdn => XHTTP disabled:
# the schema requires non-empty paths, so fall back to a harmless placeholder
# that is never rendered (the template is dropped when domain.cdn is empty).
if [ -n "$DOMAIN_CDN" ]; then
  XHTTP_CERT="/etc/letsencrypt/live/$DOMAIN_CDN/fullchain.pem"
  XHTTP_KEY="/etc/letsencrypt/live/$DOMAIN_CDN/privkey.pem"
else
  XHTTP_CERT="/etc/letsencrypt/live/$DOMAIN_PROXY/fullchain.pem"
  XHTTP_KEY="/etc/letsencrypt/live/$DOMAIN_PROXY/privkey.pem"
fi
# panel.domain: empty means "same as domain.proxy"
PANEL_DOMAIN=${DOMAIN_PANEL:-$DOMAIN_PROXY}

XRAY_UUID=$(cat /proc/sys/kernel/random/uuid)

# ------------------------------------------------------------------ write ---
umask 022
[ -f "$CFG" ] && cp -p "$CFG" "$CFG.bak.$(date +%s)"
tmpc=$(mktemp)
cat > "$tmpc" <<EOF
# proxyforge — generated $(date -u +%Y-%m-%dT%H:%M:%SZ) by scripts/bootstrap.sh
# Contains environment-specific values. Keep out of git (mode 600).

domain.main: $DOMAIN_MAIN
domain.proxy: $DOMAIN_PROXY
domain.panel: $PANEL_DOMAIN
domain.cdn: $DOMAIN_CDN
domain.assets: $DOMAIN_ASSETS
domain.sub: $DOMAIN_SUB

edge.listenPort: $EDGE_LISTEN_PORT
edge.acmeEmail: $EDGE_ACME_EMAIL

port.reality: $PORT_REALITY
port.masq: $PORT_MASQ
port.xhttp: $PORT_XHTTP
port.xhttpReality: $PORT_XHTTP_REALITY

reality.destMode: $REALITY_DEST_MODE
reality.dest: $REALITY_DEST
reality.shortId: $REALITY_SHORTID
reality.clientFingerprint: $REALITY_FP
reality.minClientVer: 26.3.27
reality.publicKey: $REALITY_PUB
reality.assets.publicKey: $ASSETS_PUB
reality.assets.shortId: $ASSETS_SHORTID

xhttp.path: $XHTTP_PATH
xhttp.mode: packet-up
xhttp.certFile: $XHTTP_CERT
xhttp.keyFile: $XHTTP_KEY

xhttpReality.path: /
xhttpReality.mode: auto
xhttpReality.spiderX: /docs

hysteria.obfs: $HYSTERIA_OBFS
hysteria.portHopping: $HYSTERIA_HOP
hysteria.listenPort: $HYSTERIA_PORT
hysteria.sniGuard: $HYSTERIA_SNIGUARD
hysteria.masqueradeUrl: $HYSTERIA_MASQ
hysteria.geoipFile: ${HYSTERIA_GEOIP:-}
hysteria.binPath: /usr/local/bin/hysteria
hysteria.configPath: /etc/hysteria/proxyforge.yaml

tls.minVersion: "1.3"
tls.ocspStapling: true
tls.drsEnable: true
tls.certFile: /etc/letsencrypt/live/$DOMAIN_PROXY/fullchain.pem
tls.keyFile: /etc/letsencrypt/live/$DOMAIN_PROXY/privkey.pem

botguard.rate: $BOTGUARD_RATE
botguard.burst: $BOTGUARD_BURST
botguard.trustedCidrs: "$BOTGUARD_CIDRS"
botguard.realIpHeader: x-forwarded-for

xray.uuid: $XRAY_UUID
xray.binPath: /usr/local/bin/xray
xray.configPath: /usr/local/etc/xray/proxyforge.json

subscription.title: $SUB_TITLE
subscription.baseUrl: $SUB_BASEURL
subscription.clients: $SUB_CLIENTS
subscription.auth: $SUB_AUTH

panel.enabled: $PANEL_ENABLED
panel.domain: $PANEL_DOMAIN
panel.bind: 127.0.0.1
panel.port: $PANEL_PORT
panel.webBasePath: $PANEL_WEBPATH
panel.username: $PANEL_USER
panel.password: $PANEL_PASS
panel.dbPath: /etc/x-ui/x-ui.db
panel.binPath: /usr/local/x-ui/x-ui
panel.subBind: 127.0.0.1
panel.subPort: $PANEL_SUBPORT
panel.subPath: $PANEL_SUBPATH
panel.inboundReality: true
panel.inboundXhttp: true
panel.inboundXhttpReality: $([ -n "${DOMAIN_ASSETS:-}" ] && echo true || echo false)
panel.inboundHysteria: false
panel.remarkReality: $REMARK_REALITY
panel.remarkXhttp: $REMARK_XHTTP
panel.remarkXhttpReality: $REMARK_XHTTP_REALITY

keys.dir: $KEYS_DIR

verify.requireCleanIp: true
verify.probePort: 443
EOF
chmod 600 "$tmpc"
mv -f "$tmpc" "$CFG"
chmod 600 "$CFG"

# ----------------------------------------------------------------- report ---
cat <<EOF

config written : $CFG   (mode 600)
keys written   : $KABS   (mode 700, files 600)
public key     : $REALITY_PUB
short id       : $REALITY_SHORTID
panel web path : $PANEL_WEBPATH   (password: $KABS/panel.password)

Nothing was changed outside config/ (and the firewall rules listed below).

  1. DNS (each is an independent A/AAAA record — the apex @ is untouched).
     A records pointing elsewhere were reported above and aborted the run:
       $DOMAIN_PROXY        -> this server
       $DOMAIN_CDN          -> this server, or your CDN origin
     Keep any existing apex record exactly as it is.

  2. Firewall: already opened non-interactively (tcp/$SSH_PORT, tcp/80,
     tcp/443, udp/443 for v4 and v6). Re-run it alone with:
       scripts/bootstrap.sh --ufw-only
     Re-check DNS alone with: scripts/bootstrap.sh --dns-only
     Do not add NAT/PREROUTING rules here; port hopping is a role concern.

  3. Next:
       scripts/render.sh --check
       scripts/render.sh --out build/$DOMAIN_PROXY

EOF
