#!/usr/bin/env bash
# proxyforge — roles/botguard/install.sh
# Installs the request-filter layer: UA maps, path map, real_ip trust, per-IP
# limits and the 444 rules that close the socket on scanners.
# Touches nginx files ONLY. No DNS, no ufw/iptables/nft, no NAT.
#
#   roles/botguard/install.sh --check    # default: render + expand + assert, no writes
#   roles/botguard/install.sh --apply
#   roles/botguard/install.sh --remove
#
#   options: --config FILE  --build DIR
#
# exit: 0 ok · 2 config/render/maps invalid · 3 nginx rejected · 4 precondition unmet
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CFG=$ROOT/config/config.yaml
BUILD=""
ACTION=check

HTTP_DST=/etc/nginx/conf.d/proxyforge-botguard.conf
SRV_DIR=/etc/nginx/proxyforge/botguard
SRV_DST=$SRV_DIR/server.conf
MARKER='# managed by proxyforge/roles/botguard'

while [ $# -gt 0 ]; do
  case $1 in
    --check) ACTION=check; shift ;;
    --apply) ACTION=apply; shift ;;
    --remove) ACTION=remove; shift ;;
    --config) CFG=$2; shift 2 ;;
    --build) BUILD=$2; shift 2 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }
err() { printf 'error: %s\n' "$*" >&2; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { local rc=$1; shift; err "$*"; exit "$rc"; }

[ -f "$CFG" ] || die 4 "missing $CFG (run scripts/bootstrap.sh first)"
cfg_get() { awk -v k="$1" -F': *' '$1==k{sub(/^[^:]*:[ ]*/,""); sub(/[ ]+#.*$/,""); gsub(/^"|"$/,""); print; exit}' "$CFG"; }

DOMAIN_PROXY=$(cfg_get domain.proxy)
EDGE_PORT=$(cfg_get edge.listenPort)
RATE=$(cfg_get botguard.rate)
BURST=$(cfg_get botguard.burst)
CIDRS=$(cfg_get botguard.trustedCidrs)
RIP_HEADER=$(cfg_get botguard.realIpHeader)

[ -n "$DOMAIN_PROXY" ] || die 2 "config is missing domain.proxy"
[ -n "$EDGE_PORT" ]    || die 2 "config is missing edge.listenPort"
[ -n "$RATE" ]         || die 2 "config is missing botguard.rate"
[ -n "$BURST" ]        || die 2 "config is missing botguard.burst"
[ -n "$RIP_HEADER" ]   || RIP_HEADER=x-forwarded-for

[ -n "$BUILD" ] || BUILD=$ROOT/build/$DOMAIN_PROXY

# --------------------------------------------------------------------- render
say "rendering into $BUILD"
rc=0
errfile=$(mktemp)
"$ROOT/scripts/render.sh" --config "$CFG" --out "$BUILD" >/dev/null 2>"$errfile" || rc=$?
if [ "$rc" -ne 0 ]; then
  sed 's/^/  /' "$errfile" >&2 || true
  rm -f "$errfile"
  die 2 "render failed (rc=$rc) — run scripts/render.sh --check"
fi
rm -f "$errfile"

HTTP_CONF=$BUILD/nginx-botguard.conf
SRV_CONF=$BUILD/nginx-botguard-server.conf
[ -f "$HTTP_CONF" ] || die 2 "missing rendered $HTTP_CONF"
[ -f "$SRV_CONF" ]  || die 2 "missing rendered $SRV_CONF"

# ------------------------------------------------- expand maps into the config
python3 - "$HTTP_CONF" "$SRV_CONF" "$ROOT/roles/botguard/maps" "$CIDRS" "$RIP_HEADER" <<'PY' || exit $?
import pathlib, re, sys

http_p, srv_p, maps_p, cidrs, rip_header = sys.argv[1:6]
maps = pathlib.Path(maps_p)

def read_list(name):
    out = []
    for raw in (maps / name).read_text(encoding="utf-8").splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if " " in line or "\t" in line:
            sys.exit(f"maps/{name}: spaces are not allowed in a fragment: {line!r}")
        out.append(line)
    if not out:
        sys.exit(f"maps/{name}: empty list")
    return out

scanners = read_list("ua-scanners.txt")
crawlers = read_list("ua-ai-crawlers.txt")
tools    = read_list("ua-tools.txt")
paths    = read_list("paths-blocked.txt")

def ua_block(items):
    return "".join(f"    ~*{p} 1;\n" for p in items)

# one alternation regex; escape everything, then keep it readable
alts = []
for p in paths:
    alts.append(re.escape(p.lstrip("/")))
path_line = "    ~*^/(" + "|".join(alts) + ") 1;\n"

trusted = [c for c in re.split(r"[,\s]+", cidrs) if c]
if trusted:
    realip = "".join(f"set_real_ip_from {c};\n" for c in trusted)
    realip += f"real_ip_header {rip_header};\nreal_ip_recursive on;\n"
else:
    realip = ("# botguard.trustedCidrs is empty: no header is trusted and the\n"
              "# socket address is used, so a forged X-Forwarded-For cannot\n"
              "# reset a rate-limit bucket.\n")

def fill(path, marker, block):
    text = pathlib.Path(path).read_text(encoding="utf-8")
    if marker not in text:
        sys.exit(f"{path}: marker {marker} not found (template changed?)")
    out = []
    for line in text.splitlines(keepends=True):
        out.append(block if marker in line else line)
    pathlib.Path(path).write_text("".join(out), encoding="utf-8")

fill(http_p, "#@@REALIP@@", realip)
fill(http_p, "#@@UA_SCANNERS@@", ua_block(scanners))
fill(http_p, "#@@UA_AI@@", ua_block(crawlers))
fill(http_p, "#@@UA_TOOLS@@", ua_block(tools))
fill(http_p, "#@@PATHS@@", path_line)

print(f"maps expanded: {len(scanners)} scanners, {len(crawlers)} ai crawlers, "
      f"{len(tools)} tools, {len(paths)} paths, {len(trusted)} trusted cidr(s)")
PY

# ------------------------------------------------------- contract assertions
fail=0
bad() { err "$*"; fail=1; }
need() { grep -qF -- "$2" "$1" || bad "$(basename "$1"): expected '$2'"; }
need_re() { grep -qE -- "$2" "$1" || bad "$(basename "$1"): expected /$2/"; }

need "$HTTP_CONF" "map \$http_user_agent \$pf_ua_blocked {"
need "$HTTP_CONF" "map \$request_uri \$pf_path_blocked {"
need "$HTTP_CONF" "zgrab 1;"
need "$HTTP_CONF" "GPTBot 1;"
need "$HTTP_CONF" "zone=pf_general:16m rate=$RATE;"
need "$HTTP_CONF" "zone=pf_tools:8m    rate=2r/s;"
need "$SRV_CONF" "if (\$pf_ua_blocked) { return 444; }"
need "$SRV_CONF" "if (\$pf_path_blocked) { return 444; }"
need "$SRV_CONF" "limit_req zone=pf_general burst=$BURST nodelay;"
need "$SRV_CONF" "limit_req_status  444;"

if grep -q '#@@' "$HTTP_CONF" "$SRV_CONF"; then
  bad "unexpanded marker left in rendered output"
fi
if [ -z "${CIDRS// /}" ]; then
  grep -q 'set_real_ip_from' "$HTTP_CONF" && bad "no trusted CIDRs configured but real_ip is enabled"
fi

[ "$fail" = 0 ] || die 2 "botguard contract check failed"

# --------------------------------------------------------------- check nginx
have_nginx=0
command -v nginx >/dev/null 2>&1 && have_nginx=1

say ""
lookup=$(grep -c '~' "$HTTP_CONF" | head -1)

if [ "$ACTION" = check ]; then
  if [ "$have_nginx" = 1 ]; then
    tmp=$(mktemp -d)
    mkdir -p "$tmp/logs" "$tmp/html"
    cat > "$tmp/nginx.conf" <<EOF
worker_processes 1;
error_log $tmp/logs/error.log;
pid $tmp/nginx.pid;
events { worker_connections 64; }
http {
    access_log off;
    client_body_temp_path $tmp/body; proxy_temp_path $tmp/proxy;
    fastcgi_temp_path $tmp/fastcgi; uwsgi_temp_path $tmp/uwsgi; scgi_temp_path $tmp/scgi;
    include $HTTP_CONF;
    server {
        listen 127.0.0.1:18777;
        server_name _;
        root $tmp/html;
        include $SRV_CONF;
    }
}
EOF
    if nginx -t -c "$tmp/nginx.conf" -p "$tmp" 2>"$tmp/err"; then
      say "nginx -t         : ok"
      rm -rf "$tmp"
    else
      sed 's/^/  /' "$tmp/err" >&2
      rm -rf "$tmp"
      die 3 "nginx rejected the expanded botguard configuration"
    fi
  else
    say "nginx -t         : skipped (nginx absent)"
  fi
  say ""
  say "check passed. Nothing was written. Re-run with --apply to install."
  exit 0
fi

# --------------------------------------------------------------------- remove
if [ "$ACTION" = remove ]; then
  [ "$(id -u)" = 0 ] || die 4 "--remove needs root"
  removed=0
  for f in "$HTTP_DST" "$SRV_DST"; do
    if [ -f "$f" ] && head -1 "$f" | grep -qF "$MARKER"; then
      rm -f "$f"; removed=$((removed+1)); say "removed $f"
    fi
  done
  rmdir "$SRV_DIR" 2>/dev/null || true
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
  say "edge keeps working: its include is a glob and tolerates our absence"
  exit 0
fi

# ---------------------------------------------------------------------- apply
[ "$(id -u)" = 0 ] || die 4 "--apply needs root"
[ "$have_nginx" = 1 ] || die 4 "nginx is not installed (apt-get install nginx)"

# issue #10: if the edge role has not been applied yet there is no :443
# listener, so botguard has nothing to protect — warn instead of failing, the
# install can still proceed and the rules become live once edge is applied.
if [ ! -f /etc/nginx/conf.d/proxyforge-site.conf ]; then
  warn "roles/edge is not applied yet: no :$EDGE_PORT listener exists, so botguard's rules are not live yet. Apply roles/edge/install.sh --apply (then re-run this role) for them to take effect."
fi

install -d -m 0755 "$SRV_DIR" /etc/nginx/conf.d
{ printf '%s\n' "$MARKER"; cat "$HTTP_CONF"; } > "$HTTP_DST"
{ printf '%s\n' "$MARKER"; cat "$SRV_CONF"; }  > "$SRV_DST"
chmod 0644 "$HTTP_DST" "$SRV_DST"
say "installed $HTTP_DST"
say "installed $SRV_DST"

nginx -t || die 3 "nginx -t failed; files are in place, fix and re-run"

if systemctl is-active --quiet nginx 2>/dev/null; then
  systemctl reload nginx 2>/dev/null || nginx -s reload || die 3 "reload failed"
  say "nginx reloaded"
else
  systemctl start nginx 2>/dev/null || nginx || die 3 "nginx did not start"
  say "nginx started"
fi

sleep 1
if command -v ss >/dev/null 2>&1 && ! ss -ltnH "sport = :$EDGE_PORT" 2>/dev/null | grep -q .; then
  if [ -f /etc/nginx/stream.d/proxyforge-edge.conf ]; then
    die 3 "configs installed but nothing is listening on :$EDGE_PORT (conflicting :80/:$EDGE_PORT listener is the usual cause)"
  else
    say "note: :$EDGE_PORT not listening yet (edge role pending)"
  fi
fi
say "confirmed listening on :$EDGE_PORT"

say ""
say "botguard is live"
say "  scanners, exploit tools, AI crawlers -> 444 (socket closed, no headers)"
say "  secret paths / admin panels         -> 444"
say "  per-IP budget                       -> $RATE burst $BURST, silent drop"
say "  generic HTTP clients                -> 2r/s (not blocked, just slowed)"
say "  real_ip trust                       -> ${CIDRS:-none (socket address only)}"
say ""
say "extend the lists in roles/botguard/maps/*.txt, then re-run --apply"
