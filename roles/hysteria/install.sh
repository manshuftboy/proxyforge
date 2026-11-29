#!/usr/bin/env bash
# proxyforge — roles/hysteria/install.sh
# Installs one Hysteria 2 server: QUIC on a UDP port, password auth, optional
# salamander/gecko obfuscation, optional masquerade.
# Applies NO firewall or NAT rules — port hopping needs them, so they are
# printed for the operator instead of being installed behind their back.
#
#   roles/hysteria/install.sh --check    # default: render + inject + assert, no writes
#   roles/hysteria/install.sh --apply
#   roles/hysteria/install.sh --remove
#
#   options: --config FILE  --build DIR  --hysteria-bin PATH
#
# exit: 0 ok · 2 config/render invalid · 3 service rejected · 4 precondition unmet
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CFG=$ROOT/config/config.yaml
BUILD=""
ACTION=check
HY_BIN=""

SERVICE=proxyforge-hysteria
UNIT=/etc/systemd/system/$SERVICE.service
MARKER='# managed by proxyforge/roles/hysteria'

while [ $# -gt 0 ]; do
  case $1 in
    --check) ACTION=check; shift ;;
    --apply) ACTION=apply; shift ;;
    --remove) ACTION=remove; shift ;;
    --config) CFG=$2; shift 2 ;;
    --build) BUILD=$2; shift 2 ;;
    --hysteria-bin) HY_BIN=$2; shift 2 ;;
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
HY_PORT=$(cfg_get hysteria.listenPort)
HY_OBFS=$(cfg_get hysteria.obfs)
HY_HOP=$(cfg_get hysteria.portHopping)
HY_SNIGUARD=$(cfg_get hysteria.sniGuard)
HY_MASQ=$(cfg_get hysteria.masqueradeUrl)
BIN_CFG=$(cfg_get hysteria.binPath)
CONFIG_CFG=$(cfg_get hysteria.configPath)
KEYS_DIR=$(cfg_get keys.dir)

for v in DOMAIN_PROXY HY_PORT HY_OBFS HY_HOP HY_SNIGUARD BIN_CFG CONFIG_CFG KEYS_DIR; do
  [ -n "${!v}" ] || die 2 "config is missing a value for $v"
done
case $HY_OBFS in none|salamander|gecko) ;; *) die 2 "hysteria.obfs must be none|salamander|gecko" ;; esac

case $KEYS_DIR in /*) KABS=$KEYS_DIR ;; *) KABS=$ROOT/$KEYS_DIR ;; esac
PASSFILE=$KABS/hysteria.pass
OBFSFILE=$KABS/hysteria.obfs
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

SRC=$BUILD/hysteria-config.yaml
OUT=$BUILD/hysteria-proxyforge.yaml
UNIT_SRC=$BUILD/systemd/hysteria-proxyforge.service
[ -f "$SRC" ] || die 2 "missing rendered $(basename "$SRC")"
[ -f "$UNIT_SRC" ] || die 2 "missing rendered systemd unit"

# --------------------------------------- strip inapplicable blocks, add secrets
python3 - "$SRC" "$OUT" "$PASSFILE" "$OBFSFILE" "$HY_OBFS" <<'PY' || exit $?
import pathlib, re, sys

src_p, out_p, pass_p, obfs_p, obfs = sys.argv[1:6]

def read_secret(path):
    p = pathlib.Path(path)
    return p.read_text(encoding="utf-8").strip() if p.exists() else ""

def block(text, name, keep):
    """Drop everything between #PF-<name>-BEGIN and #PF-<name>-END."""
    out, inside = [], False
    for line in text.splitlines(keepends=True):
        if f"#PF-{name}-BEGIN" in line:
            inside = not keep
            continue
        if f"#PF-{name}-END" in line:
            if keep:
                out.append(line.split("#PF-")[0].rstrip() + "\n")
            inside = False
            continue
        if not inside:
            out.append(line)
    return "".join(out)

text = pathlib.Path(src_p).read_text(encoding="utf-8")
text = block(text, "OBFS", obfs != "none")
# masquerade only makes sense while packets still look like QUIC
text = block(text, "MASQ", obfs == "none")

pw = read_secret(pass_p)
if not pw:
    sys.exit(4)
text = text.replace("@@HY2_PASSWORD@@", pw)
if obfs != "none":
    opw = read_secret(obfs_p)
    if not opw:
        sys.exit(4)
    text = text.replace("@@HY2_OBFS_PASSWORD@@", opw)

# the obfs password line and its END marker share a line after stripping
text = re.sub(r'(password: "[^"]*")#PF-OBFS-END', r"\1", text)

if "@@" in text:
    sys.exit("unresolved marker left in the assembled config")
if obfs == "none" and "masquerade" not in text:
    sys.exit("obfs=none but the masquerade block was dropped")

pathlib.Path(out_p).write_text(text, encoding="utf-8")

# structural sanity without a yaml dependency: top-level keys we must see
body = text.splitlines()
top = {l.split(":")[0] for l in body if l and not l[0].isspace() and ":" in l and not l.startswith("#")}
need = {"listen", "tls", "auth", "quic"}
if obfs != "none":
    need.add("obfs")
else:
    need.add("masquerade")
missing = need - top
if missing:
    sys.exit(f"assembled config is missing top-level keys: {sorted(missing)}")

print(f"assembled {out_p}: obfs={obfs} masquerade={'yes' if obfs == 'none' else 'stripped'}")
PY

# ------------------------------------------------------- contract assertions
fail=0
bad() { err "$*"; fail=1; }
need() { grep -qF -- "$2" "$1" || bad "$(basename "$1"): expected '$2'"; }

need "$OUT" "listen: :$HY_PORT"
need "$OUT" "sniGuard: $HY_SNIGUARD"
need "$OUT" "auth:"
need "$OUT" "quic:"
need "$OUT" "reject(127.0.0.0/8)"
grep -q '@@' "$OUT" && bad "unresolved marker in $OUT"
if [ "$HY_OBFS" = none ]; then
  grep -q '^obfs:' "$OUT" && bad "obfs block present although hysteria.obfs=none"
  need "$OUT" "masquerade:"
else
  need "$OUT" "obfs:"
  need "$OUT" "  $HY_OBFS:"
  grep -q '^masquerade:' "$OUT" && bad "masquerade block present although obfs is enabled (server is meant to be silent)"
fi
[ "$fail" = 0 ] || die 2 "hysteria contract check failed"

# ------------------------------------------------------------ binary / result
if [ -z "$HY_BIN" ] && [ -x "$BIN_CFG" ]; then HY_BIN=$BIN_CFG; fi
if [ -z "$HY_BIN" ] && command -v hysteria >/dev/null 2>&1; then HY_BIN=$(command -v hysteria); fi

say ""
if [ "$ACTION" != remove ]; then
if [ -n "$HY_BIN" ] && [ -x "$HY_BIN" ]; then
  say "hysteria binary  : $HY_BIN ($("$HY_BIN" version 2>/dev/null | tr -d '\r' | grep -iE '^version:' | head -1 || echo unknown))"
else
  say "hysteria binary  : not found (set --hysteria-bin or hysteria.binPath)"
fi
if command -v ss >/dev/null 2>&1; then
  busy=$(ss -lunH "sport = :$HY_PORT" 2>/dev/null | awk '{print $4}' | head -1)
  say "udp port $HY_PORT      : ${busy:-free}"
fi
fi

[ "$ACTION" = check ] && { say ""; say "check passed. Nothing was written. Re-run with --apply to install."; exit 0; }

# --------------------------------------------------------------------- remove
if [ "$ACTION" = remove ]; then
  [ "$(id -u)" = 0 ] || die 4 "--remove needs root"
  if [ -f "$UNIT" ]; then
    systemctl disable --now "$SERVICE.service" 2>/dev/null || true
    rm -f "$UNIT"
    systemctl daemon-reload || true
    say "removed $UNIT and stopped $SERVICE"
  else
    say "unit not installed; nothing to stop"
  fi
  if [ -f "$CONFIG_CFG" ] && head -1 "$CONFIG_CFG" | grep -qF "$MARKER"; then
    rm -f "$CONFIG_CFG"; say "removed $CONFIG_CFG"
  fi
  say "no firewall or NAT rule was ever added by this role, nothing to undo"
  exit 0
fi

# ---------------------------------------------------------------------- apply
[ "$(id -u)" = 0 ] || die 4 "--apply needs root"
# auto-install the binary when missing (issue #9): use the value from
# hysteria.binPath if it points somewhere writable, else /usr/local/bin
if [ -z "$HY_BIN" ] || [ ! -x "$HY_BIN" ]; then
  say "hysteria binary not found; downloading the latest release..."
  arch=$(uname -m); case $arch in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) die 4 "unsupported architecture: $arch" ;; esac
  rel=$(curl -fsSL --max-time 15 https://api.github.com/repos/apernet/hysteria/releases/latest 2>/dev/null | grep -m1 '"tag_name"' | cut -d'"' -f4 || true)
  [ -n "$rel" ] || die 4 "could not resolve the latest hysteria release tag (network?)"
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  curl -fsSL --max-time 120 -o "$tmp/hy.gz" \
    "https://github.com/apernet/hysteria/releases/download/$rel/hysteria-linux-$arch" || die 3 "download failed"
  if [ -z "$HY_BIN" ]; then
    case "$BIN_CFG" in
      /usr/local/*|/opt/*) HY_BIN=$BIN_CFG ;;
      *) HY_BIN=/usr/local/bin/hysteria ;;
    esac
  fi
  install -d -m 0755 "$(dirname "$HY_BIN")"
  install -m 0755 "$tmp/hy.gz" "$HY_BIN"
  say "installed hysteria -> $HY_BIN ($rel)"
fi
[ -x "$HY_BIN" ] || die 4 "no executable hysteria at '$HY_BIN'"
case "$HY_BIN" in
  /tmp/*|/var/tmp/*) die 4 "hysteria.binPath is under /tmp but the unit uses PrivateTmp=true, which hides /tmp from the service. Use /usr/local/bin." ;;
esac
case "$CONFIG_CFG" in
  /tmp/*|/var/tmp/*) die 4 "hysteria.configPath is under /tmp but the unit uses PrivateTmp=true. Use /etc/hysteria or /usr/local/etc." ;;
esac

# The service cannot see /tmp either: a cert placed there fails at startup with
# "tls.cert: stat ...: no such file or directory", which reads like a bad path.
CERT_CFG=$(cfg_get tls.certFile)
KEY_CFG=$(cfg_get tls.keyFile)
for f in "$CERT_CFG" "$KEY_CFG"; do
  case "$f" in
    /tmp/*|/var/tmp/*) die 4 "certificate path '$f' is under /tmp but the unit uses PrivateTmp=true. Put certs under /etc/letsencrypt or /etc/hysteria." ;;
  esac
  [ -r "$f" ] || die 4 "cannot read '$f' — issue the certificate first (certbot) or fix tls.certFile/tls.keyFile"
done

if [ -n "$busy" ]; then
  # Our own unit often owns the port on a re-apply; that is not a conflict.
  owner=$(ss -lunpH "sport = :$HY_PORT" 2>/dev/null | grep -oE 'pid=[0-9]+' | head -1 | cut -d= -f2)
  main=$(systemctl show -p MainPID --value "$SERVICE.service" 2>/dev/null || echo 0)
  if [ -z "$owner" ] || [ "$owner" != "$main" ]; then
    die 4 "udp port $HY_PORT is already in use ($busy) — pick another hysteria.listenPort or stop that service (nothing was changed)"
  fi
fi

install -d -m 0755 "$(dirname "$CONFIG_CFG")"
{ printf '%s\n' "$MARKER"; cat "$OUT"; } > "$CONFIG_CFG"
chmod 0600 "$CONFIG_CFG"
say "installed $CONFIG_CFG (mode 600)"

{ printf '%s\n' "$MARKER"; cat "$UNIT_SRC"; } > "$UNIT"
chmod 0644 "$UNIT"
say "installed $UNIT"

systemctl daemon-reload
systemctl enable --now "$SERVICE.service" || die 3 "systemctl could not start $SERVICE"
sleep 2

if ! systemctl is-active --quiet "$SERVICE"; then
  journalctl -u "$SERVICE" -n 20 --no-pager >&2 || true
  die 3 "$SERVICE is not active — see the journal above"
fi
if command -v ss >/dev/null 2>&1 && ! ss -lunH "sport = :$HY_PORT" 2>/dev/null | grep -q .; then
  journalctl -u "$SERVICE" -n 20 --no-pager >&2 || true
  die 3 "$SERVICE is active but nothing is listening on udp/$HY_PORT"
fi
say "confirmed listening on udp/$HY_PORT"

say ""
say "hysteria 2 is live"
say "  udp/$HY_PORT  auth=password  obfs=$HY_OBFS  sniGuard=$HY_SNIGUARD"
if [ "$HY_OBFS" = none ]; then
  say "  masquerade: $HY_MASQ (unauthenticated HTTP/3 visitors see the cover site)"
else
  say "  masquerade: disabled by design — with obfs the server stays silent"
fi
if [ "$HY_HOP" = true ]; then
  say ""
  say "port hopping is enabled in config; these rules are NOT applied by this role:"
  say "  iptables -t nat -A PREROUTING -p udp --dport 20000:40000 -j REDIRECT --to-ports $HY_PORT"
  say "  (ufw users: put it in /etc/ufw/before.rules before *filter, and re-add after any ufw reset)"
fi
exit 0
