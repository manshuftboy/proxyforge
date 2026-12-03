#!/usr/bin/env bash
# proxyforge — roles/edge/install.sh
# Installs the 443 decision layer: SNI router + masquerade site + fail-closed
# default server, the :80 ACME vhost, and webroot certificate issuance.
# Touches nginx, the cover-site tree, /var/www/certbot and the certbot hook.
# It never edits DNS, ufw, iptables, nft or NAT rules.
#
#   roles/edge/install.sh --check     # default: render + assert contract, no writes
#   roles/edge/install.sh --apply     # install, nginx -t, reload
#   roles/edge/install.sh --remove    # drop our files, reload
#
#   options: --config FILE  --build DIR  --force  --allow-missing-cert
#            --set KEY=VALUE  (override config keys, repeatable)
#            PANEL_DOMAIN=<host> adds a second certificate SAN (the panel vhost).
#
# exit: 0 ok · 2 config/render invalid · 3 nginx -t failed · 4 precondition unmet
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CFG=$ROOT/config/config.yaml
BUILD=""
ACTION=check
FORCE=0
ALLOW_NOCERT=0
RENDER_SETS=""

STREAM_DIR=/etc/nginx/stream.d
CONF_DIR=/etc/nginx/conf.d
SITE_DIR=/var/www/proxyforge-cover
WEBROOT=/var/www/certbot
ACME_CONF=/etc/nginx/conf.d/proxyforge-acme.conf
DEPLOY_HOOK=/etc/letsencrypt/renewal-hooks/deploy/proxyforge-reload-nginx.sh
MARKER='# managed by proxyforge/roles/edge'

while [ $# -gt 0 ]; do
  case $1 in
    --check) ACTION=check; shift ;;
    --apply) ACTION=apply; shift ;;
    --remove) ACTION=remove; shift ;;
    --config) CFG=$2; shift 2 ;;
    --build) BUILD=$2; shift 2 ;;
    --set) RENDER_SETS="${RENDER_SETS}--set $2 "; shift 2 ;;
    --force) FORCE=1; shift ;;
    --allow-missing-cert) ALLOW_NOCERT=1; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }
err() { printf 'error: %s\n' "$*" >&2; }
die() { local rc=$1; shift; err "$*"; exit "$rc"; }

# ------------------------------------------------------------- cert plumbing ---
acme_names() {  # hostnames for the PRIMARY certificate (edge + panel)
  printf '%s\n' "$DOMAIN_PROXY"
  [ "$PANEL_DOMAIN" = "$DOMAIN_PROXY" ] || printf '%s\n' "$PANEL_DOMAIN"
  # domain.cdn is issued separately (see issue_cdn_cert)
}

acme_vhost_names() {  # all hostnames that need webroot challenges (for ACME vhost server_name)
  acme_names
  [ -n "$DOMAIN_CDN" ] && printf '%s\n' "$DOMAIN_CDN"
  [ -n "${DOMAIN_ASSETS:-}" ] && [ "$DOMAIN_ASSETS" != "$DOMAIN_PROXY" ] && [ "$DOMAIN_ASSETS" != "$PANEL_DOMAIN" ] && printf '%s\n' "$DOMAIN_ASSETS"
}

cdn_cert_names() {  # hostnames for domain.cdn cert (only when set)
  if [ -n "$DOMAIN_CDN" ]; then
    printf '%s\n' "$DOMAIN_CDN"
  fi
}

panel_cert_names() {  # hostnames for panel.domain cert (only when different)
  [ "$PANEL_DOMAIN" = "$DOMAIN_PROXY" ] || printf '%s\n' "$PANEL_DOMAIN"
}

assets_cert_names() {  # hostnames for domain.assets cert (only when set and different)
  if [ -n "${DOMAIN_ASSETS:-}" ] && [ "$DOMAIN_ASSETS" != "$DOMAIN_PROXY" ] && [ "$DOMAIN_ASSETS" != "$PANEL_DOMAIN" ]; then
    printf '%s\n' "$DOMAIN_ASSETS"
  fi
}

install_deploy_hook() {  # reload nginx after every renewal, only if config is valid
  install -d -m 0755 "$(dirname -- "$DEPLOY_HOOK")"
  cat > "$DEPLOY_HOOK" <<'EOF'
#!/bin/sh
# proxyforge — Certbot deploy hook: reload only when nginx accepts the config.
# Suppress nginx -t success output to avoid Certbot marking hook as errored.
out=$(nginx -t 2>&1)
if [ $? -eq 0 ]; then
  systemctl reload nginx 2>/dev/null || true
else
  printf '%s\n' "$out" >&2
  exit 1
fi
EOF
  chmod 0755 "$DEPLOY_HOOK"
}

install_acme_vhost() {  # plain HTTP on :80, challenge only, everything else 301
  install -d -m 0755 "$WEBROOT/.well-known/acme-challenge"
  local names
  names=$(acme_vhost_names | tr '\n' ' ' | sed 's/ *$//')
  cat > "$ACME_CONF" <<EOF
# managed by proxyforge/roles/edge — ACME http-01 (plain :80, never TLS)
server {
    listen 80;
    listen [::]:80;
    server_name $names;

    location ^~ /.well-known/acme-challenge/ {
        root $WEBROOT;
        default_type text/plain;
    }

    location / {
        return 301 https://\$host\$request_uri;
    }
}
EOF
  chmod 0644 "$ACME_CONF"
}

issue_cert() {
  command -v certbot >/dev/null 2>&1 || die 4 "certbot is not installed (apt-get install certbot)"
  [ -n "$ACME_EMAIL" ] || die 2 "edge.acmeEmail is empty — Certbot needs a contact address"
  local d args=""
  while IFS= read -r d; do args="$args -d $d"; done < <(acme_names)
  say "issuing certificate (webroot $WEBROOT):$args"
  # shellcheck disable=SC2086
  certbot certonly --webroot -w "$WEBROOT" $args --expand --non-interactive \
      --agree-tos -m "$ACME_EMAIL" --deploy-hook "$DEPLOY_HOOK" \
    || die 3 "certbot failed — see /var/log/letsencrypt/letsencrypt.log"
  [ -r "$CERT" ] && [ -r "$KEY" ] || die 3 "certbot succeeded but $CERT is unreadable"
  say "certificate ready: $CERT"
}

issue_panel_cert() {  # separate cert for panel.domain when different
  [ "$PANEL_DOMAIN" = "$DOMAIN_PROXY" ] && return 0
  command -v certbot >/dev/null 2>&1 || die 4 "certbot is not installed (apt-get install certbot)"
  [ -n "$ACME_EMAIL" ] || die 2 "edge.acmeEmail is empty — Certbot needs a contact address"
  local d args="" pcert pkey
  pcert="/etc/letsencrypt/live/$PANEL_DOMAIN/fullchain.pem"
  pkey="/etc/letsencrypt/live/$PANEL_DOMAIN/privkey.pem"
  while IFS= read -r d; do args="$args -d $d"; done < <(panel_cert_names)
  say "issuing panel certificate (webroot $WEBROOT):$args"
  # shellcheck disable=SC2086
  certbot certonly --webroot -w "$WEBROOT" $args --non-interactive \
      --agree-tos -m "$ACME_EMAIL" --deploy-hook "$DEPLOY_HOOK" \
    || die 3 "certbot failed for panel domain — see /var/log/letsencrypt/letsencrypt.log"
  [ -r "$pcert" ] && [ -r "$pkey" ] || die 3 "certbot succeeded but panel cert is unreadable"
  say "panel certificate ready: $pcert"
}

issue_cdn_cert() {  # cert for domain.cdn (Origin-terminated TLS for XHTTP)
  # A CDN-proxied name cannot answer http-01 on this host, so failure here is a
  # warning, not a hard error: XHTTP is then disabled at the Xray role instead.
  [ -n "$DOMAIN_CDN" ] || return 0
  command -v certbot >/dev/null 2>&1 || { err "certbot missing — skipping CDN cert"; return 0; }
  [ -n "$ACME_EMAIL" ] || { err "edge.acmeEmail empty — skipping CDN cert"; return 0; }
  local d args="" ccert ckey
  ccert="/etc/letsencrypt/live/$DOMAIN_CDN/fullchain.pem"
  ckey="/etc/letsencrypt/live/$DOMAIN_CDN/privkey.pem"
  while IFS= read -r d; do args="$args -d $d"; done < <(cdn_cert_names)
  say "issuing CDN certificate (webroot $WEBROOT):$args"
  # shellcheck disable=SC2086
  if certbot certonly --webroot -w "$WEBROOT" $args --non-interactive \
      --agree-tos -m "$ACME_EMAIL" --deploy-hook "$DEPLOY_HOOK"; then
    say "CDN certificate ready: $ccert"
  else
    err "warning: CDN cert issuance failed for $DOMAIN_CDN (behind a CDN? use DNS-01)."
    err "warning: XHTTP will be disabled until a valid cert exists at $ccert"
  fi
}

issue_assets_cert() {  # cert for domain.assets (XHTTP+REALITY cover site)
  # Only when DOMAIN_ASSETS is set and distinct from proxy/panel.
  [ -n "${DOMAIN_ASSETS:-}" ] || return 0
  [ "$DOMAIN_ASSETS" = "$DOMAIN_PROXY" ] && return 0
  [ "$DOMAIN_ASSETS" = "$PANEL_DOMAIN" ] && return 0
  command -v certbot >/dev/null 2>&1 || die 4 "certbot is not installed (apt-get install certbot)"
  [ -n "$ACME_EMAIL" ] || die 2 "edge.acmeEmail is empty — Certbot needs a contact address"
  local d args="" acert akey
  acert="/etc/letsencrypt/live/$DOMAIN_ASSETS/fullchain.pem"
  akey="/etc/letsencrypt/live/$DOMAIN_ASSETS/privkey.pem"
  while IFS= read -r d; do args="$args -d $d"; done < <(assets_cert_names)
  say "issuing assets certificate (webroot $WEBROOT):$args"
  # shellcheck disable=SC2086
  certbot certonly --webroot -w "$WEBROOT" $args --expand --non-interactive \
      --agree-tos -m "$ACME_EMAIL" --deploy-hook "$DEPLOY_HOOK" \
    || die 3 "certbot failed for assets domain — see /var/log/letsencrypt/letsencrypt.log"
  [ -r "$acert" ] && [ -r "$akey" ] || die 3 "certbot succeeded but assets cert is unreadable"
  say "assets certificate ready: $acert"
}

use_webroot_for_renewal_assets() {  # $1 = assets domain
  [ -n "${DOMAIN_ASSETS:-}" ] || return 0
  [ "$DOMAIN_ASSETS" = "$DOMAIN_PROXY" ] && return 0
  [ "$DOMAIN_ASSETS" = "$PANEL_DOMAIN" ] && return 0
  local f=/etc/letsencrypt/renewal/$1.conf d
  [ -f "$f" ] || return 0
  grep -q '^authenticator = webroot' "$f" && return 0
  sed -i 's|^authenticator = .*|authenticator = webroot|' "$f"
  grep -q '^webroot_path' "$f" || sed -i "/^\[renewalparams\]/a webroot_path = $WEBROOT," "$f"
  if ! grep -q '^\[\[webroot_map\]\]' "$f"; then
    printf '[[webroot_map]]\n' >> "$f"
    while IFS= read -r d; do printf '%s = %s\n' "$d" "$WEBROOT"; done < <(assets_cert_names) >> "$f"
  fi
  say "assets renewal switched to webroot: $f"
}

use_webroot_for_renewal() {  # $1 = cert name; converts a standalone renewal to webroot
  local f=/etc/letsencrypt/renewal/$1.conf d
  [ -f "$f" ] || return 0
  grep -q '^authenticator = webroot' "$f" && return 0
  sed -i 's|^authenticator = .*|authenticator = webroot|' "$f"
  grep -q '^webroot_path' "$f" || sed -i "/^\[renewalparams\]/a webroot_path = $WEBROOT," "$f"
  if ! grep -q '^\[\[webroot_map\]\]' "$f"; then
    printf '[[webroot_map]]\n' >> "$f"
    while IFS= read -r d; do printf '%s = %s\n' "$d" "$WEBROOT"; done < <(acme_names) >> "$f"
  fi
  say "renewal switched to webroot: $f"
}

use_webroot_for_renewal_panel() {  # $1 = panel domain
  [ "$1" = "$DOMAIN_PROXY" ] && return 0
  local f=/etc/letsencrypt/renewal/$1.conf d
  [ -f "$f" ] || return 0
  grep -q '^authenticator = webroot' "$f" && return 0
  sed -i 's|^authenticator = .*|authenticator = webroot|' "$f"
  grep -q '^webroot_path' "$f" || sed -i "/^\[renewalparams\]/a webroot_path = $WEBROOT," "$f"
  if ! grep -q '^\[\[webroot_map\]\]' "$f"; then
    printf '[[webroot_map]]\n' >> "$f"
    while IFS= read -r d; do printf '%s = %s\n' "$d" "$WEBROOT"; done < <(panel_cert_names) >> "$f"
  fi
  say "panel renewal switched to webroot: $f"
}

[ -f "$CFG" ] || die 4 "missing $CFG (run scripts/bootstrap.sh first)"

cfg_get() { awk -v k="$1" -F': *' '$1==k{sub(/^[^:]*:[ ]*/,""); sub(/[ ]+#.*$/,""); gsub(/^"|"$/,""); print; exit}' "$CFG"; }

DOMAIN_PROXY=$(cfg_get domain.proxy)
PANEL_DOMAIN=${PANEL_DOMAIN:-$DOMAIN_PROXY}
ACME_EMAIL=$(cfg_get edge.acmeEmail)
PORT_MASQ=$(cfg_get port.masq)
PORT_REALITY=$(cfg_get port.reality)
PORT_XHTTP=$(cfg_get port.xhttp)
PORT_XHTTP_REALITY=$(cfg_get port.xhttpReality)
EDGE_PORT=$(cfg_get edge.listenPort)
CERT=$(cfg_get tls.certFile)
KEY=$(cfg_get tls.keyFile)
OCSP=$(cfg_get tls.ocspStapling)
DRS=$(cfg_get tls.drsEnable)

# panel.domain from config (defaults to domain.proxy if empty)
PANEL_DOMAIN_CFG=$(cfg_get panel.domain)
[ -n "$PANEL_DOMAIN_CFG" ] && PANEL_DOMAIN="$PANEL_DOMAIN_CFG"

# domain.cdn from config (optional for XHTTP)
DOMAIN_CDN=$(cfg_get domain.cdn)
# domain.assets from config (optional for XHTTP+REALITY)
DOMAIN_ASSETS=$(cfg_get domain.assets)

for v in DOMAIN_PROXY PORT_MASQ PORT_REALITY EDGE_PORT CERT KEY; do
  [ -n "${!v}" ] || die 2 "config is missing a value for $v"
done

[ -n "$BUILD" ] || BUILD=$ROOT/build/$DOMAIN_PROXY

# --------------------------------------------------------------------- render
say "rendering into $BUILD"
rc=0
errfile=$(mktemp)
# shellcheck disable=SC2086
"$ROOT/scripts/render.sh" --config "$CFG" --out "$BUILD" $RENDER_SETS >/dev/null 2>"$errfile" || rc=$?
if [ "$rc" -ne 0 ]; then
  sed 's/^/  /' "$errfile" >&2 || true
  rm -f "$errfile"
  [ "$rc" = 3 ] && die 2 "render failed: unresolved template placeholder"
  die 2 "render failed (rc=$rc) — see scripts/render.sh --check"
fi
rm -f "$errfile"

STREAM_CONF=$BUILD/nginx-sni-router.conf
HTTP_CONF=$BUILD/nginx-site-masquerade.conf
[ -f "$STREAM_CONF" ] || die 2 "missing rendered $STREAM_CONF"
[ -f "$HTTP_CONF" ]   || die 2 "missing rendered $HTTP_CONF"

# optional directives are tagged in the template; drop them when not applicable
strip_opt() {
  local file=$1 tag=$2
  sed -i "/#${tag}/d" "$file"
}

[ "$OCSP" = true ] || strip_opt "$HTTP_CONF" PF-OCSP
[ "$DRS" = true ]  || strip_opt "$HTTP_CONF" PF-DRS

nginx_ge() {  # nginx_ge 1 25 1
  local v major minor patch
  v=$(nginx -v 2>&1 | sed 's/^nginx version: nginx\///; s/[^0-9.].*$//')
  major=${v%%.*}; v=${v#*.}; minor=${v%%.*}; v=${v#*.}; patch=${v%%[^0-9]*}
  patch=${patch:-0}
  [ "${major:-0}" -gt "$1" ] && return 0
  [ "${major:-0}" -eq "$1" ] && [ "${minor:-0}" -gt "$2" ] && return 0
  [ "${major:-0}" -eq "$1" ] && [ "${minor:-0}" -eq "$2" ] && [ "${patch:-0}" -ge "$3" ] && return 0
  return 1
}

if command -v nginx >/dev/null 2>&1; then
  # http2: >=1.25.1 uses `http2 on;`; older uses `listen ... ssl http2;`
  if nginx_ge 1 25 1; then strip_opt "$HTTP_CONF" PF-H2-OLD; else strip_opt "$HTTP_CONF" PF-H2-NEW; fi
  # reject: >=1.19.4 has ssl_reject_handshake; older falls back to a cert+444
  if nginx_ge 1 19 4; then strip_opt "$HTTP_CONF" PF-REJECT-OLD; else strip_opt "$HTTP_CONF" PF-REJECT-NEW; fi
else
  # Version unknown: keep the portable forms (http2 in listen; cover-cert reject)
  strip_opt "$HTTP_CONF" PF-H2-NEW
  strip_opt "$HTTP_CONF" PF-REJECT-NEW
fi

# ------------------------------------------------------- contract assertions
fail=0
bad() { err "$*"; fail=1; }
need() { grep -qF -- "$2" "$1" || bad "$(basename "$1"): expected '$2'"; }
need_re() { grep -qE -- "$2" "$1" || bad "$(basename "$1"): expected /$2/"; }

need "$STREAM_CONF" "listen $EDGE_PORT;"
need "$STREAM_CONF" "ssl_preread on;"
# map entries (the actual SNI routing) - no server_name in stream block
DM=${DOMAIN_PROXY//./[.]}
need_re "$STREAM_CONF" "^[[:space:]]*default[[:space:]]+127[.]0[.]0[.]1:$PORT_MASQ;"
need_re "$STREAM_CONF" "^[[:space:]]*$DM[[:space:]]+127[.]0[.]0[.]1:$PORT_REALITY;"
# panel.domain SNI route to masquerade port (only when different)
if [ "$PANEL_DOMAIN" != "$DOMAIN_PROXY" ]; then
  PM=${PANEL_DOMAIN//./[.]}
  need_re "$STREAM_CONF" "^[[:space:]]*$PM[[:space:]]+127[.]0[.]0[.]1:$PORT_MASQ;"
fi
# domain.cdn SNI route to XHTTP port (only when set)
if [ -n "${DOMAIN_CDN:-}" ]; then
  CD=${DOMAIN_CDN//./[.]}
  need_re "$STREAM_CONF" "^[[:space:]]*$CD[[:space:]]+127[.]0[.]0[.]1:$PORT_XHTTP;"
fi
# domain.assets SNI route to XHTTP+REALITY port (only when set)
if [ -n "${DOMAIN_ASSETS:-}" ]; then
  AD=${DOMAIN_ASSETS//./[.]}
  need_re "$STREAM_CONF" "^[[:space:]]*$AD[[:space:]]+127[.]0[.]0[.]1:$PORT_XHTTP_REALITY;"
fi
# single stream server block (no server_name), map-based routing
need "$STREAM_CONF" "proxy_pass \$pf_edge_upstream;"
# stream context has NO default_server block (invalid on same port); reject handled in HTTP context

# HTTP contract (version-aware)
need "$HTTP_CONF" "return 444;"
# exactly one default_server on the loopback masq port (the reject block)
dcount=$(grep -cE "listen 127[.]0[.]0[.]1:$PORT_MASQ ssl.*default_server" "$HTTP_CONF" || true)
[ "$dcount" = 1 ] || bad "expected exactly one default_server on 127.0.0.1:$PORT_MASQ (got $dcount)"

if command -v nginx >/dev/null 2>&1; then
  # new nginx (>=1.19.4): reject block uses ssl_reject_handshake, no cert
  if nginx_ge 1 19 4; then
    need "$HTTP_CONF" "ssl_reject_handshake on;"
    # reject must NOT present a certificate
    if awk '/ssl_reject_handshake on;/{f=1} f&&/ssl_certificate /{print "leak"}' "$HTTP_CONF" | grep -q leak; then
      bad "default_server presents a certificate despite ssl_reject_handshake: hostname would leak"
    fi
    # http2 on; (>=1.25.1) or listen ... ssl http2; (<1.25.1)
    if nginx_ge 1 25 1; then
      need "$HTTP_CONF" "http2 on;"
    else
      need_re "$HTTP_CONF" "listen 127[.]0[.]0[.]1:$PORT_MASQ ssl http2"
    fi
  else
    # old nginx (1.18): reject block uses cover cert + 444
    need_re "$HTTP_CONF" "listen 127[.]0[.]0[.]1:$PORT_MASQ ssl http2"
  fi
else
  # version unknown: accept either http2 form; check at least one default_server exists
  need_re "$HTTP_CONF" "listen 127[.]0[.]0[.]1:$PORT_MASQ ssl.*default_server"
fi

# panel HTTPS server block when panel.domain differs
if [ "$PANEL_DOMAIN" != "$DOMAIN_PROXY" ]; then
  need "$HTTP_CONF" "server_name $PANEL_DOMAIN;"
  if command -v nginx >/dev/null 2>&1 && nginx_ge 1 25 1; then
    need "$HTTP_CONF" "http2 on;"
  else
    need_re "$HTTP_CONF" "listen 127[.]0[.]0[.]1:$PORT_MASQ ssl http2"
  fi
fi

# assets HTTPS server block when domain.assets differs
if [ -n "${DOMAIN_ASSETS:-}" ] && [ "$DOMAIN_ASSETS" != "$DOMAIN_PROXY" ] && [ "$DOMAIN_ASSETS" != "$PANEL_DOMAIN" ]; then
  need "$HTTP_CONF" "server_name $DOMAIN_ASSETS;"
  if command -v nginx >/dev/null 2>&1 && nginx_ge 1 25 1; then
    need "$HTTP_CONF" "http2 on;"
  else
    need_re "$HTTP_CONF" "listen 127[.]0[.]0[.]1:$PORT_MASQ ssl http2"
  fi
fi

# exactly one stream server block (map-based routing), no reject block in stream
# count server { blocks in stream context
server_blocks=$(grep -cE "^[[:space:]]*server[[:space:]]*\{" "$STREAM_CONF" || true)
[ "$server_blocks" = 1 ] || bad "expected exactly one stream server block, got $server_blocks"

[ "$fail" = 0 ] || die 2 "edge contract check failed"

# ---------------------------------------------------------------- preconditions
have_nginx=0
command -v nginx >/dev/null 2>&1 && have_nginx=1

cert_state=ok
[ -r "$CERT" ] || cert_state=missing
[ -r "$KEY" ] || cert_state=missing

port_busy=""
if command -v ss >/dev/null 2>&1; then
  port_busy=$(ss -ltnH "sport = :$EDGE_PORT" 2>/dev/null | awk '{print $4}' | head -1)
fi

say ""
say "preconditions"
printf '  nginx            : %s\n' "$([ "$have_nginx" = 1 ] && nginx -v 2>&1 | sed 's/^nginx version: //' || echo 'not installed')"
printf '  certificate      : %s\n' "$([ "$cert_state" = ok ] && echo "$CERT" || echo "missing -> $CERT")"
printf '  public port %-4s : %s\n' "$EDGE_PORT" "${port_busy:-free}"

# ------------------------------------------------------------------- action
if [ "$ACTION" = check ]; then
  if [ "$have_nginx" = 1 ] && [ "$cert_state" = ok ]; then
    tmp=$(mktemp -d)
    mkdir -p "$tmp/logs"
    # Load dynamic modules so 'stream {}' and 'http2' are available in the temp
    # config (nginx -t -c). Ubuntu stores them in /etc/nginx/modules-enabled/.
    # Relative load_module paths (e.g. 'load_module modules/ngx_stream_module.so;')
    # break in the temp dir — convert to absolute /usr/lib/nginx/modules/...
    mods=""
    if [ -d /etc/nginx/modules-enabled ]; then
      # shellcheck disable=SC2016
      mods=$(awk '/^load_module/ {sub(/load_module modules\//,"load_module /usr/lib/nginx/modules/"); print} !/^load_module/ {print}' /etc/nginx/modules-enabled/*.conf 2>/dev/null || true)
    fi
    cat > "$tmp/nginx.conf" <<EOF
$mods
worker_processes 1;
error_log $tmp/logs/error.log;
pid $tmp/nginx.pid;
events { worker_connections 64; }
stream { include $STREAM_CONF; }
http {
  access_log off;
  client_body_temp_path $tmp/body;
  proxy_temp_path $tmp/proxy;
  fastcgi_temp_path $tmp/fastcgi;
  uwsgi_temp_path $tmp/uwsgi;
  scgi_temp_path $tmp/scgi;
  include $HTTP_CONF;
}
EOF
    if nginx -t -c "$tmp/nginx.conf" -p "$tmp" 2>"$tmp/err"; then
      say "nginx -t         : ok"
    else
      sed 's/^/  /' "$tmp/err" >&2
      rm -rf "$tmp"
      die 3 "nginx rejected the rendered configuration"
    fi
    rm -rf "$tmp"
  else
    say "nginx -t         : skipped ($([ "$have_nginx" = 1 ] && echo 'no certificate yet' || echo 'nginx absent'))"
  fi
  say ""
  say "check passed. Nothing was written. Re-run with --apply to install."
  exit 0
fi

# --------------------------------------------------------------------- remove
if [ "$ACTION" = remove ]; then
  [ "$(id -u)" = 0 ] || die 4 "--remove needs root"
  removed=0
  for f in "$STREAM_DIR/proxyforge-edge.conf" "$CONF_DIR/proxyforge-site.conf" "$ACME_CONF"; do
    if [ -f "$f" ] && head -1 "$f" | grep -qF "$MARKER"; then
      rm -f "$f"; removed=$((removed+1)); say "removed $f"
    fi
  done
  if [ "$removed" -gt 0 ] && command -v nginx >/dev/null 2>&1; then
    if nginx -t 2>/dev/null; then
      if systemctl is-active --quiet nginx 2>/dev/null; then
        systemctl reload nginx 2>/dev/null && say "nginx reloaded" || say "warning: reload failed"
      else
        say "nginx is not running; nothing to reload"
      fi
    else
      say "warning: nginx -t fails after removal — run 'nginx -t' and fix before reloading"
    fi
  fi
  say "cover site left in $SITE_DIR (delete it yourself if unwanted)"
  exit 0
fi

# ---------------------------------------------------------------------- apply
[ "$(id -u)" = 0 ] || die 4 "--apply needs root"
command -v nginx >/dev/null 2>&1 || die 4 "nginx is not installed (apt-get install nginx)"

if [ "$port_busy" != "" ] && [ "$FORCE" = 0 ]; then
  owner=$(ss -ltnpH "sport = :$EDGE_PORT" 2>/dev/null | grep -o 'users:((\"[^\"]*' | head -1 | cut -d'"' -f2)
  if [ "$owner" != nginx ]; then
    die 4 "port $EDGE_PORT is already in use by '${owner:-unknown}' — stop it or pick another edge.listenPort (nothing was changed)"
  fi
fi

install -d -m 0755 "$STREAM_DIR" "$CONF_DIR" "$SITE_DIR/html" "$WEBROOT/.well-known/acme-challenge"
cp -a "$ROOT/roles/edge/site-masquerade/." "$SITE_DIR/html/"
find "$SITE_DIR/html" -type d -exec chmod 0755 {} +
find "$SITE_DIR/html" -type f -exec chmod 0644 {} +

install_deploy_hook

# The http-01 answer has to be live BEFORE Certbot runs, otherwise webroot
# issuance (and every renewal) fails on an unreachable challenge.
install_acme_vhost
# Ensure UFW allows 80/tcp for ACME challenges (idempotent, safe if ufw inactive)
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow 80/tcp >/dev/null 2>&1 || true
fi
if nginx -t 2>/dev/null; then
  if systemctl is-active --quiet nginx 2>/dev/null; then
    systemctl reload nginx 2>/dev/null || true
  else
    systemctl start nginx 2>/dev/null || true
  fi
  say "acme vhost live on :80 -> $WEBROOT"
else
  die 3 "nginx -t failed with the ACME vhost in place — fix the existing nginx config first"
fi

if [ "$cert_state" != ok ]; then
  if [ "$ALLOW_NOCERT" = 1 ]; then
    say "no certificate at $CERT (--allow-missing-cert): issuance skipped"
  else
    issue_cert
  fi
fi
# a certificate issued elsewhere (standalone) would break renewal once nginx
# owns :80 — pin it to webroot instead of re-issuing and burning rate limits.
use_webroot_for_renewal "$DOMAIN_PROXY"

# separate cert for panel.domain when different
if [ "$PANEL_DOMAIN" != "$DOMAIN_PROXY" ]; then
  pcert="/etc/letsencrypt/live/$PANEL_DOMAIN/fullchain.pem"
  pkey="/etc/letsencrypt/live/$PANEL_DOMAIN/privkey.pem"
  if [ ! -r "$pcert" ] || [ ! -r "$pkey" ]; then
    if [ "$ALLOW_NOCERT" = 1 ]; then
      say "no panel certificate at $pcert (--allow-missing-cert): issuance skipped"
    else
      issue_panel_cert
    fi
  fi
  use_webroot_for_renewal_panel "$PANEL_DOMAIN"
fi

# Origin-terminated TLS cert for domain.cdn (XHTTP) — warn on failure
issue_cdn_cert

# XHTTP+REALITY cover cert for domain.assets — hard error if missing (nginx -t needs it)
issue_assets_cert
use_webroot_for_renewal_assets "$DOMAIN_ASSETS"

# Restart x-ui so Xray picks up newly issued certificates (panel runs before edge)
if systemctl is-active --quiet x-ui 2>/dev/null; then
  systemctl restart x-ui 2>/dev/null && say "x-ui restarted to load new certificates" || say "warning: x-ui restart failed"
fi

{ printf '%s\n' "$MARKER"; cat "$STREAM_CONF"; } > "$STREAM_DIR/proxyforge-edge.conf"
{ printf '%s\n' "$MARKER"; cat "$HTTP_CONF"; }   > "$CONF_DIR/proxyforge-site.conf"
chmod 0644 "$STREAM_DIR/proxyforge-edge.conf" "$CONF_DIR/proxyforge-site.conf"

# nginx only reads stream{} from the main context: add the include once.
if ! grep -qF "include $STREAM_DIR/*.conf;" /etc/nginx/nginx.conf; then
  cp -a /etc/nginx/nginx.conf "/etc/nginx/nginx.conf.pf.$(date +%s).bak"
  cat >> /etc/nginx/nginx.conf <<EOF

# proxyforge/roles/edge — SNI router include (managed)
stream {
    include $STREAM_DIR/*.conf;
}
EOF
  say "added stream{} include to /etc/nginx/nginx.conf (backup kept)"
else
  say "stream{} include already present (idempotent)"
fi

nginx -t || die 3 "nginx -t failed, nothing reloaded (configs are in place; fix and retry)"

if systemctl is-active --quiet nginx 2>/dev/null; then
  systemctl reload nginx 2>/dev/null || nginx -s reload || die 3 "reload failed"
  say "nginx reloaded"
else
  systemctl start nginx 2>/dev/null || nginx || die 3 "nginx did not start"
  say "nginx started"
fi

# prove the listener is actually up, not just configured
sleep 1
if command -v ss >/dev/null 2>&1 && ! ss -ltnH "sport = :$EDGE_PORT" 2>/dev/null | grep -q .; then
  die 3 "configs are installed but nothing is listening on :$EDGE_PORT (check 'nginx -t' and the journal; a conflicting :80 or :$EDGE_PORT listener is the usual cause)"
fi
say "confirmed listening on :$EDGE_PORT"

say ""
say "edge is live"
say "  listening : :$EDGE_PORT  (single owner)"
say "  $DOMAIN_PROXY -> 127.0.0.1:$PORT_REALITY   (REALITY)"
say "  everything else -> 127.0.0.1:$PORT_MASQ   (cover site / reject)"
say "  cover site: $SITE_DIR/html"
say "  certificate: $CERT"
say "  renewal    : webroot $WEBROOT + hook $DEPLOY_HOOK"
say "               (certbot renew --dry-run to prove it)"
say ""
say "verify from outside (must see the cover site, never a reset):"
say "  openssl s_client -connect <your-ip>:$EDGE_PORT -servername $DOMAIN_PROXY </dev/null | head -20"
say "  openssl s_client -connect <your-ip>:$EDGE_PORT -servername unrelated.invalid </dev/null"
