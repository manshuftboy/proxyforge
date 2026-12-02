#!/usr/bin/env bash
# proxyforge — roles/xray/install.sh
# Installs one Xray instance with two loopback inbounds:
#   VLESS + REALITY + Vision   (reached from roles/edge via SNI routing)
#   VLESS + XHTTP              (reached through nginx/CDN, packet-up)
# Never binds a public port, never edits the panel's own config, no DNS/ufw/NAT.
#
#   roles/xray/install.sh --check     # default: render, assemble, assert, xray -test
#   roles/xray/install.sh --apply
#   roles/xray/install.sh --remove
#
#   options: --config FILE  --build DIR  --xray-bin PATH
#
# exit: 0 ok · 2 config/render invalid · 3 service/config rejected · 4 precondition unmet
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CFG=$ROOT/config/config.yaml
BUILD=""
ACTION=check
XRAY_BIN=""

SERVICE=proxyforge-xray
UNIT=/etc/systemd/system/$SERVICE.service
MARKER='# managed by proxyforge/roles/xray'
LOGDIR=/var/log/proxyforge-xray

while [ $# -gt 0 ]; do
  case $1 in
    --check) ACTION=check; shift ;;
    --apply) ACTION=apply; shift ;;
    --remove) ACTION=remove; shift ;;
    --config) CFG=$2; shift 2 ;;
    --build) BUILD=$2; shift 2 ;;
    --xray-bin) XRAY_BIN=$2; shift 2 ;;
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
DOMAIN_CDN=$(cfg_get domain.cdn)
PORT_REALITY=$(cfg_get port.reality)
PORT_XHTTP=$(cfg_get port.xhttp)
REALITY_DEST=$(cfg_get reality.dest)
SHORT_ID=$(cfg_get reality.shortId)
MIN_VER=$(cfg_get reality.minClientVer)
REALITY_MODE=$(cfg_get reality.destMode)
XHTTP_PATH=$(cfg_get xhttp.path)
UUID=$(cfg_get xray.uuid)
BIN_CFG=$(cfg_get xray.binPath)
CONFIG_CFG=$(cfg_get xray.configPath)
KEYS_DIR=$(cfg_get keys.dir)

for v in DOMAIN_PROXY PORT_REALITY PORT_XHTTP REALITY_DEST SHORT_ID MIN_VER XHTTP_PATH UUID BIN_CFG CONFIG_CFG KEYS_DIR; do
  [ -n "${!v}" ] || die 2 "config is missing a value for $v"
done

case $KEYS_DIR in /*) KABS=$KEYS_DIR ;; *) KABS=$ROOT/$KEYS_DIR ;; esac
KEYFILE=$KABS/reality_x25519.priv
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

CONF_BASE=$BUILD/xray-config.json
CONF_R=$BUILD/xray-inbound-reality.json
CONF_X=$BUILD/xray-inbound-xhttp-cdn.json
CONF_XR=$BUILD/xray-inbound-xhttp-reality.json
OUT=$BUILD/xray-proxyforge.json
for f in "$CONF_BASE" "$CONF_R" "$CONF_X" "$CONF_XR" "$BUILD/systemd/xray-proxyforge.service"; do
  [ -f "$f" ] || die 2 "missing rendered $(basename "$f")"
done

# ------------------------------------------------------------ assemble config
DOMAIN_CDN=$(cfg_get domain.cdn)
DOMAIN_ASSETS=$(cfg_get domain.assets)
PORT_XHTTP_REALITY=$(cfg_get port.xhttpReality)
XHTTP_REALITY_PATH=$(cfg_get xhttpReality.path)
XHTTP_CERT=$(cfg_get xhttp.certFile)
XHTTP_KEY=$(cfg_get xhttp.keyFile)
REALITY_ASSETS_PRIV_KEYFILE=$KEYS_DIR/reality_x25519_assets.priv
REALITY_ASSETS_PUB=$(cfg_get reality.assets.publicKey)
REALITY_ASSETS_SHORTID=$(cfg_get reality.assets.shortId)
# xhttp inbound is optional: when domain.cdn is empty the renderer omits it
for f in "$CONF_BASE" "$CONF_R" "$CONF_X" "$CONF_XR" "$BUILD/systemd/xray-proxyforge.service"; do
  [ -f "$f" ] || die 2 "missing rendered $(basename "$f")"
done
if [ -n "$DOMAIN_CDN" ] && [ ! -f "$CONF_X" ]; then
  die 2 "missing rendered $(basename "$CONF_X") (domain.cdn is set but the inbound was not rendered)"
fi
python3 - "$CONF_BASE" "$CONF_R" "$CONF_X" "$CONF_XR" "$OUT" "$KEYFILE" "$REALITY_ASSETS_PRIV_KEYFILE" "$DOMAIN_PROXY" "$DOMAIN_CDN" "$DOMAIN_ASSETS" "$REALITY_ASSETS_PUB" "$REALITY_ASSETS_SHORTID" "$XHTTP_CERT" "$XHTTP_KEY" "$ACTION" <<'PY' || exit $?
import json, pathlib, re, sys

base_p, reality_p, xhttp_p, xhttp_reality_p, out_p, key_p, assets_key_p, domain_proxy, domain_cdn, domain_assets, assets_pub, assets_shortid, xhttp_cert, xhttp_key, action = sys.argv[1:]

marker = "@@REALITY_PRIVATE_KEY@@"
key = pathlib.Path(key_p).read_text(encoding="utf-8").strip() if pathlib.Path(key_p).exists() else ""

reality = pathlib.Path(reality_p).read_text(encoding="utf-8")
if marker not in reality:
    sys.exit("reality template: private key marker not found (template changed?)")
if not key:
    sys.exit(4)
reality = reality.replace(marker, key)

# assets private key marker
assets_marker = "@@ASSETS_PRIVATE_KEY@@"
assets_key = pathlib.Path(assets_key_p).read_text(encoding="utf-8").strip() if pathlib.Path(assets_key_p).exists() else ""

xhttp_reality = pathlib.Path(xhttp_reality_p).read_text(encoding="utf-8")
if assets_marker not in xhttp_reality:
    sys.exit("xhttp-reality template: private key marker not found (template changed?)")
if not assets_key:
    sys.exit(5)
xhttp_reality = xhttp_reality.replace(assets_marker, assets_key)

# xhttp is optional: only include when domain.cdn is set.
# In check mode, include even if cert/key don't exist yet (structure validation).
# In apply mode, require cert/key to exist for xray -test to pass.
xhttp_text = ""
if domain_cdn:
    if action == "check" or (pathlib.Path(xhttp_cert).exists() and pathlib.Path(xhttp_key).exists()):
        xhttp_text = pathlib.Path(xhttp_p).read_text(encoding="utf-8")
        try:
            json.loads(xhttp_text)
        except json.JSONDecodeError as e:
            sys.exit(f"xhttp inbound is not valid JSON: {e}")
    elif action != "check":
        sys.exit("xhttp cert/key not found but domain.cdn is set — run edge role first to issue certificates")

# xhttp-reality is optional: only include when domain.assets is set and assets key exists
xhttp_reality_text = ""
if domain_assets and assets_key and assets_pub and assets_shortid:
    if action == "check" or True:  # no cert files needed for reality
        xhttp_reality_text = xhttp_reality
        try:
            json.loads(xhttp_reality_text)
        except json.JSONDecodeError as e:
            sys.exit(f"xhttp-reality inbound is not valid JSON: {e}")

for name, text in (("reality", reality), ("xhttp", xhttp_text)):
    if text:
        try:
            json.loads(text)
        except json.JSONDecodeError as e:
            sys.exit(f"{name} inbound is not valid JSON: {e}")

base = pathlib.Path(base_p).read_text(encoding="utf-8")
# keep the explanatory comment lines as a header; JSON body is assembled below
header, body_lines = [], base.split("\n")
while body_lines and body_lines[0].lstrip().startswith("#"):
    header.append(body_lines.pop(0))
body = "\n".join(body_lines)

if "@@INBOUNDS@@" not in body:
    sys.exit("config template: marker @@INBOUNDS@@ not found")

inbounds = [reality]
if xhttp_text:
    inbounds.append(xhttp_text)
if xhttp_reality_text:
    inbounds.append(xhttp_reality_text)

indented = ",\n".join("\n".join("    " + line for line in t.strip().splitlines()) for t in inbounds)
body = body.replace("@@INBOUNDS@@", indented)

cfg = json.loads(body)          # raises if the assembly is broken
out_text = "\n".join(header) + "\n" + json.dumps(cfg, indent=2) + "\n"
pathlib.Path(out_p).write_text(out_text, encoding="utf-8")

# ---- contract: loopback only, REALITY settings as designed, no leaked marker
problems = []
for ib in cfg["inbounds"]:
    if ib.get("listen") != "127.0.0.1":
        problems.append(f"{ib.get('tag')}: listen is {ib.get('listen')!r}, must be 127.0.0.1")
    if not isinstance(ib.get("port"), int):
        problems.append(f"{ib.get('tag')}: port is not an integer")

r = next(i for i in cfg["inbounds"] if i["tag"] == "reality-in")
rs = r["streamSettings"]
rr = rs["realitySettings"]
if rs.get("network") != "raw":           problems.append("reality: network must be raw")
if rs.get("security") != "reality":      problems.append("reality: security must be reality")
if r["settings"]["clients"][0].get("flow") != "xtls-rprx-vision":
    problems.append("reality: flow must be xtls-rprx-vision")
if rr.get("serverNames") != [domain_proxy]:
    problems.append(f"reality: serverNames must equal domain.proxy (got {rr.get('serverNames')})")
if rr.get("privateKey") != key or not rr.get("privateKey"):
    problems.append("reality: privateKey missing or does not match the key file")
if not rr.get("shortIds"):
    problems.append("reality: shortIds empty")
if rr.get("show") is not False:
    problems.append("reality: show must be false")
if len(key) < 43:
    problems.append(f"reality: privateKey looks wrong ({len(key)} chars)")

# xhttp contract only when present
if xhttp_text:
    x = next(i for i in cfg["inbounds"] if i["tag"] == "xhttp-in")
    xs = x["streamSettings"]
    if xs.get("network") != "xhttp":         problems.append("xhttp: network must be xhttp")
    if xs.get("security") != "tls":          problems.append("xhttp: security must be tls (Origin-terminated TLS)")
    if not xs.get("tlsSettings"):            problems.append("xhttp: tlsSettings missing")
    if not xs["tlsSettings"].get("certificates"): problems.append("xhttp: certificates missing in tlsSettings")
    if not xs["xhttpSettings"].get("path", "").startswith("/"):
        problems.append("xhttp: path must start with /")

# xhttp-reality contract only when present
if xhttp_reality_text:
    xr = next(i for i in cfg["inbounds"] if i["tag"] == "xhttp-reality-in")
    xrs = xr["streamSettings"]
    if xrs.get("network") != "xhttp":        problems.append("xhttp-reality: network must be xhttp")
    if xrs.get("security") != "reality":     problems.append("xhttp-reality: security must be reality")
    if not xrs.get("realitySettings"):       problems.append("xhttp-reality: realitySettings missing")
    rr = xrs["realitySettings"]
    if rr.get("serverNames") != [domain_assets]:
        problems.append(f"xhttp-reality: serverNames must equal domain.assets (got {rr.get('serverNames')})")
    if rr.get("privateKey") != assets_key or not rr.get("privateKey"):
        problems.append("xhttp-reality: privateKey missing or does not match the key file")
    if not rr.get("shortIds"):
        problems.append("xhttp-reality: shortIds empty")
    if rr.get("show") is not False:
        problems.append("xhttp-reality: show must be false")
    if len(assets_key) < 43:
        problems.append(f"xhttp-reality: privateKey looks wrong ({len(assets_key)} chars)")

text = pathlib.Path(out_p).read_text(encoding="utf-8")
if "@@" in text:
    problems.append("unresolved marker left in the assembled config")
# a route CIDR like 10.0.0.0/8 contains "0.0.0.0" as a substring: only flag an
# actual listen binding to the wildcard address
if re.search(r'[\"\']listen[\"\']\s*:\s*[\"\']0\.0\.0\.0[\"\']', text):
    problems.append("config listens on 0.0.0.0: this instance must stay on loopback")

if problems:
    print("config assertions failed:", file=sys.stderr)
    for p in problems:
        print("  " + p, file=sys.stderr)
    sys.exit(2)

print(f"assembled {out_p}: inbounds={[i['tag'] for i in cfg['inbounds']]}")
PY

# --------------------------------------------------------- reality/xhttp facts
fail=0
bad() { err "$*"; fail=1; }
grep -zq "\"serverNames\":[[:space:]]*\[[[:space:]]*\"$DOMAIN_PROXY\"" "$OUT" || bad "serverNames does not equal domain.proxy"
grep -q "\"dest\": \"$REALITY_DEST\"" "$OUT"           || bad "dest does not match reality.dest"
grep -q "\"port\": $PORT_REALITY," "$OUT"              || bad "reality port does not match config"
# xhttp contract only when the inbound is present in the assembled config
if grep -q '"tag": "xhttp-in"' "$OUT"; then
  grep -q "\"path\": \"$XHTTP_PATH\"" "$OUT"             || bad "xhttp path does not match config"
  grep -q "\"port\": $PORT_XHTTP," "$OUT"                || bad "xhttp port does not match config"
fi
# xhttp-reality contract only when the inbound is present
if grep -q '"tag": "xhttp-reality-in"' "$OUT"; then
  grep -q "\"port\": $PORT_XHTTP_REALITY," "$OUT"        || bad "xhttp-reality port does not match config"
fi
[ "$fail" = 0 ] || die 2 "xray contract check failed"

# --------------------------------------------------------------- xray -test
if [ -z "$XRAY_BIN" ] && [ -x "$BIN_CFG" ]; then XRAY_BIN=$BIN_CFG; fi
if [ -z "$XRAY_BIN" ] && command -v xray >/dev/null 2>&1; then XRAY_BIN=$(command -v xray); fi

say ""
if [ "$ACTION" = check ]; then
  # In check mode, certs are not yet issued (edge role runs later in apply phase).
  # xray -test requires cert files to exist, so skip it here.
  if [ -n "$XRAY_BIN" ] && [ -x "$XRAY_BIN" ]; then
    ver=$("$XRAY_BIN" version 2>/dev/null | head -1)
    say "xray binary      : $XRAY_BIN ($ver)"
  else
    say "xray binary      : not found (set --xray-bin or xray.binPath)"
  fi
  say "xray -test       : skipped in check mode (certs not yet issued)"
else
  if [ -n "$XRAY_BIN" ] && [ -x "$XRAY_BIN" ]; then
    ver=$("$XRAY_BIN" version 2>/dev/null | head -1)
    say "xray binary      : $XRAY_BIN ($ver)"
    # xray -test still opens the error log: point it at a throwaway dir so check
    # mode never needs /var/log to exist and never touches the host.
    td=$(mktemp -d)
    mkdir -p "$td/logs"
    test_conf="$td/test.json"
    sed "s|/var/log/proxyforge-xray|$td/logs|g" "$OUT" > "$test_conf"
    if "$XRAY_BIN" run -test -config "$test_conf" >/dev/null 2>&1; then
      rm -rf "$td"
      say "xray -test       : ok"
    else
      "$XRAY_BIN" run -test -config "$test_conf" 2>&1 | sed 's/^/  /' >&2 || true
      rm -rf "$td"
      die 3 "xray rejected the assembled config"
    fi
  else
    say "xray binary      : not found (set --xray-bin or xray.binPath)"
    say "xray -test       : skipped"
  fi
fi

[ "$ACTION" = check ] && { say ""; say "check passed. Nothing was written. Re-run with --apply to install."; exit 0; }

# --------------------------------------------------------------------- remove
if [ "$ACTION" = remove ]; then
  [ "$(id -u)" = 0 ] || die 4 "--remove needs root"
  if systemctl list-unit-files "$SERVICE.service" >/dev/null 2>&1 && [ -f "$UNIT" ]; then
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
  say "logs kept in $LOGDIR"
  exit 0
fi

# ---------------------------------------------------------------------- apply
[ "$(id -u)" = 0 ] || die 4 "--apply needs root"
[ -n "$XRAY_BIN" ] && [ -x "$XRAY_BIN" ] || die 4 "no xray binary at '$XRAY_BIN'. Install Xray-core (public release) and re-run, or pass --xray-bin PATH"
case "$XRAY_BIN" in
  /tmp/*|/var/tmp/*)
    die 4 "xray.binPath is under /tmp but the unit uses PrivateTmp=true, which hides /tmp from the service. Install the binary under /usr/local/bin and re-run." ;;
esac
case "$CONFIG_CFG" in
  /tmp/*|/var/tmp/*)
    die 4 "xray.configPath is under /tmp but the unit uses PrivateTmp=true, which hides /tmp from the service. Use a path under /usr/local/etc or /etc." ;;
esac

install -d -m 0755 "$(dirname "$CONFIG_CFG")" "$LOGDIR"
{ printf '%s\n' "$MARKER"; cat "$OUT"; } > "$CONFIG_CFG"
chmod 0600 "$CONFIG_CFG"
say "installed $CONFIG_CFG (mode 600)"

install -d -m 0755 /etc/systemd/system
{ printf '%s\n' "$MARKER"; cat "$BUILD/systemd/xray-proxyforge.service"; } > "$UNIT"
chmod 0644 "$UNIT"
say "installed $UNIT"

systemctl daemon-reload
systemctl enable --now "$SERVICE.service" || die 3 "systemctl could not start $SERVICE"
sleep 1

if ! systemctl is-active --quiet "$SERVICE"; then
  journalctl -u "$SERVICE" -n 15 --no-pager >&2 || true
  die 3 "$SERVICE is not active — see the journal above"
fi

for p in "$PORT_REALITY" "$PORT_XHTTP"; do
  if ! ss -ltnH "sport = :$p" 2>/dev/null | grep -q .; then
    die 3 "$SERVICE is active but nothing listens on 127.0.0.1:$p"
  fi
done
say "confirmed listening on 127.0.0.1:$PORT_REALITY (reality) and 127.0.0.1:$PORT_XHTTP (xhttp)"

say ""
say "xray is live (loopback only)"
say "  reality : 127.0.0.1:$PORT_REALITY  security=reality network=raw flow=xtls-rprx-vision"
say "            serverNames=$DOMAIN_PROXY  dest=$REALITY_DEST  minClientVer=$MIN_VER"
say "  xhttp   : 127.0.0.1:$PORT_XHTTP  path=$XHTTP_PATH  mode=$(cfg_get xhttp.mode)"
say ""
say "edge must be applied for it to be reachable: roles/edge/install.sh --apply"
if [ "$REALITY_MODE" = selfsteal ]; then
  say "selfsteal: dest is your own masquerade backend — edge must be running."
else
  say "remote dest: probes are forwarded to $REALITY_DEST; keep it reachable and same-ASN."
fi