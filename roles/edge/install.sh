#!/usr/bin/env bash
# proxyforge — roles/edge/install.sh
# Installs the 443 decision layer: SNI router + masquerade site + fail-closed
# default server. Touches nginx and the cover-site tree ONLY.
# It never edits DNS, ufw, iptables, nft or NAT rules.
#
#   roles/edge/install.sh --check     # default: render + assert contract, no writes
#   roles/edge/install.sh --apply     # install, nginx -t, reload
#   roles/edge/install.sh --remove    # drop our files, reload
#
#   options: --config FILE  --build DIR  --force  --allow-missing-cert
#
# exit: 0 ok · 2 config/render invalid · 3 nginx -t failed · 4 precondition unmet
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CFG=$ROOT/config/config.yaml
BUILD=""
ACTION=check
FORCE=0
ALLOW_NOCERT=0

STREAM_DIR=/etc/nginx/stream.d
CONF_DIR=/etc/nginx/conf.d
SITE_DIR=/var/www/proxyforge-cover
MARKER='# managed by proxyforge/roles/edge'

while [ $# -gt 0 ]; do
  case $1 in
    --check) ACTION=check; shift ;;
    --apply) ACTION=apply; shift ;;
    --remove) ACTION=remove; shift ;;
    --config) CFG=$2; shift 2 ;;
    --build) BUILD=$2; shift 2 ;;
    --force) FORCE=1; shift ;;
    --allow-missing-cert) ALLOW_NOCERT=1; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }
err() { printf 'error: %s\n' "$*" >&2; }
die() { local rc=$1; shift; err "$*"; exit "$rc"; }

[ -f "$CFG" ] || die 4 "missing $CFG (run scripts/bootstrap.sh first)"

cfg_get() { awk -v k="$1" -F': *' '$1==k{sub(/^[^:]*:[ ]*/,""); sub(/[ ]+#.*$/,""); gsub(/^"|"$/,""); print; exit}' "$CFG"; }

DOMAIN_PROXY=$(cfg_get domain.proxy)
PORT_MASQ=$(cfg_get port.masq)
PORT_REALITY=$(cfg_get port.reality)
EDGE_PORT=$(cfg_get edge.listenPort)
CERT=$(cfg_get tls.certFile)
KEY=$(cfg_get tls.keyFile)
OCSP=$(cfg_get tls.ocspStapling)
DRS=$(cfg_get tls.drsEnable)

for v in DOMAIN_PROXY PORT_MASQ PORT_REALITY EDGE_PORT CERT KEY; do
  [ -n "${!v}" ] || die 2 "config is missing a value for $v"
done

[ -n "$BUILD" ] || BUILD=$ROOT/build/$DOMAIN_PROXY

# --------------------------------------------------------------------- render
say "rendering into $BUILD"
rc=0
errfile=$(mktemp)
"$ROOT/scripts/render.sh" --config "$CFG" --out "$BUILD" >/dev/null 2>"$errfile" || rc=$?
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
  nginx_ge 1 25 1 || strip_opt "$HTTP_CONF" PF-H2
else
  strip_opt "$HTTP_CONF" PF-H2   # cannot know; keep the config portable
fi

# ------------------------------------------------------- contract assertions
fail=0
bad() { err "$*"; fail=1; }
need() { grep -qF -- "$2" "$1" || bad "$(basename "$1"): expected '$2'"; }
need_re() { grep -qE -- "$2" "$1" || bad "$(basename "$1"): expected /$2/"; }

need "$STREAM_CONF" "listen $EDGE_PORT;"
need "$STREAM_CONF" "ssl_preread on;"
DM=${DOMAIN_PROXY//./[.]}
need_re "$STREAM_CONF" "^[[:space:]]*default[[:space:]]+127[.]0[.]0[.]1:$PORT_MASQ;"
need_re "$STREAM_CONF" "^[[:space:]]*$DM[[:space:]]+127[.]0[.]0[.]1:$PORT_REALITY;"
need "$HTTP_CONF" "ssl_reject_handshake on;"
need "$HTTP_CONF" "return 444;"
need "$HTTP_CONF" "listen 127.0.0.1:$PORT_MASQ ssl default_server;"

# the reject block must never present a certificate
if awk '/ssl_reject_handshake on;/{f=1} f&&/ssl_certificate /{print "leak"}' "$HTTP_CONF" | grep -q leak; then
  bad "default_server presents a certificate: hostname would leak"
fi
# exactly one public listener in the rendered edge config
out_public=$(grep -cE "^[[:space:]]*listen[[:space:]]+$EDGE_PORT;" "$STREAM_CONF" || true)
[ "$out_public" = 1 ] || bad "expected exactly one 'listen $EDGE_PORT' in the stream config"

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
    cat > "$tmp/nginx.conf" <<EOF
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
  for f in "$STREAM_DIR/proxyforge-edge.conf" "$CONF_DIR/proxyforge-site.conf"; do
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

if [ "$cert_state" != ok ] && [ "$ALLOW_NOCERT" = 0 ]; then
  err "no readable certificate at $CERT"
  say "issue one first, from this host (port 80 block is installed by this role):" >&2
  say "  certbot certonly --webroot -w $SITE_DIR/acme -d $DOMAIN_PROXY" >&2
  say "then re-run --apply. (--allow-missing-cert is for staging only.)" >&2
  exit 4
fi

install -d -m 0755 "$STREAM_DIR" "$CONF_DIR" "$SITE_DIR/acme" "$SITE_DIR/html"
cp -a "$ROOT/roles/edge/site-masquerade/." "$SITE_DIR/html/"
find "$SITE_DIR/html" -type d -exec chmod 0755 {} +
find "$SITE_DIR/html" -type f -exec chmod 0644 {} +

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
say ""
say "verify from outside (must see the cover site, never a reset):"
say "  openssl s_client -connect <your-ip>:$EDGE_PORT -servername $DOMAIN_PROXY </dev/null | head -20"
say "  openssl s_client -connect <your-ip>:$EDGE_PORT -servername unrelated.invalid </dev/null"
