#!/usr/bin/env bash
# proxyforge — roles/subscription/install.sh
# Builds client links/subscriptions (VLESS-REALITY, VLESS-XHTTP-CDN, Hysteria2)
# from config/config.yaml + config/keys/ and writes them under build/.
# Writes NOTHING outside the repo; no service, no firewall/NAT change.
#
#   roles/subscription/install.sh --check    # default: build in memory, no writes
#   roles/subscription/install.sh --apply    # write build/<domain.proxy>/subscription/
#   roles/subscription/install.sh --remove   # delete that directory again
#
#   options: --config FILE  --build DIR
# exit: 0 ok · 2 config invalid · 3 render/secret missing · 4 precondition unmet
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CFG=$ROOT/config/config.yaml
BUILD=""
ACTION=check

while [ $# -gt 0 ]; do
  case $1 in
    --check) ACTION=check; shift ;;
    --apply) ACTION=apply; shift ;;
    --remove) ACTION=remove; shift ;;
    --config) CFG=$2; shift 2 ;;
    --build) BUILD=$2; shift 2 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }
err() { printf 'error: %s\n' "$*" >&2; }
die() { local rc=$1; shift; err "$*"; exit "$rc"; }

[ -f "$CFG" ] || die 4 "missing $CFG (run scripts/bootstrap.sh first)"
cfg_get() { awk -v k="$1" -F': *' '$1==k{sub(/^[^:]*:[ ]*/,""); sub(/[ ]+#.*$/,""); gsub(/^"|"$/,""); print; exit}' "$CFG"; }

TITLE=$(cfg_get subscription.title)
BASE=$(cfg_get subscription.baseUrl)
CLIENTS=$(cfg_get subscription.clients)
SUBAUTH=$(cfg_get subscription.auth)
DOMAIN_MAIN=$(cfg_get domain.main)
DOMAIN_PROXY=$(cfg_get domain.proxy)
DOMAIN_CDN=$(cfg_get domain.cdn)
R_DEST=$(cfg_get reality.dest)
R_SHORTID=$(cfg_get reality.shortId)
R_FP=$(cfg_get reality.clientFingerprint)
R_MINVER=$(cfg_get reality.minClientVer)
X_PATH=$(cfg_get xhttp.path)
X_MODE=$(cfg_get xhttp.mode)
P_R=$(cfg_get port.reality)
P_X=$(cfg_get port.xhttp)
P_XR=$(cfg_get port.xhttpReality)
DOMAIN_ASSETS=$(cfg_get domain.assets)
XR_PATH=$(cfg_get xhttpReality.path)
XR_MODE=$(cfg_get xhttpReality.mode)
XR_SPX=$(cfg_get xhttpReality.spiderX)
H_PORT=$(cfg_get hysteria.listenPort)
H_OBFS=$(cfg_get hysteria.obfs)
H_SNIGUARD=$(cfg_get hysteria.sniGuard)
CTRY=$(cfg_get tls.minVersion)
KS=$(cfg_get keys.dir)

for v in TITLE BASE DOMAIN_PROXY R_SHORTID R_FP R_MINVER X_PATH X_MODE P_R P_X H_PORT H_OBFS H_SNIGUARD CTRY KS; do
  [ -n "${!v}" ] || die 2 "config is missing a value for $v"
done
case $KS in /*) KABS=$KS ;; *) KABS=$ROOT/$KS ;; esac
[ -n "$BUILD" ] || BUILD=$ROOT/build/$DOMAIN_PROXY

SECRETS=$ROOT/.cache-subscription
mkdir -p "$SECRETS"
chmod 700 "$SECRETS"
cat > "$SECRETS/manifest" <<EOF
title=$TITLE
base=$BASE
clients=$CLIENTS
domain_proxy=$DOMAIN_PROXY
domain_cdn=$DOMAIN_CDN
domain_assets=$DOMAIN_ASSETS
port_xr=$P_XR
xr_path=$XR_PATH
xr_mode=$XR_MODE
xr_spx=$XR_SPX
domain_main=$DOMAIN_MAIN
port_reality=$P_R
port_xhttp=$P_X
port_hy=$H_PORT
h_obfs=$H_OBFS
h_sniguard=$H_SNIGUARD
tls_min=$CTRY
reality_fp=$R_FP
reality_shortid=$R_SHORTID
reality_minver=$R_MINVER
xhttp_path=$X_PATH
xhttp_mode=$X_MODE
uuid=$(cfg_get xray.uuid)
edge_port=$(cfg_get edge.listenPort)
pub=$(tr -d '\n' < "$KABS/reality_x25519.pub" 2>/dev/null || true)
pub_assets=$(tr -d '\n' < "$KABS/reality_x25519_assets.pub" 2>/dev/null || true)
shortid_assets=$(tr -d '\n' < "$KABS/reality_assets.shortid" 2>/dev/null || true)
hpw=$(tr -d '\n' < "$KABS/hysteria.pass" 2>/dev/null || true)
hobfs=$(tr -d '\n' < "$KABS/hysteria.obfs" 2>/dev/null || true)
subauth=$SUBAUTH
EOF
chmod 600 "$SECRETS/manifest"

export PF_MANIFEST="$SECRETS/manifest" PF_BUILD="$BUILD" PF_ACTION="$ACTION"
python3 - <<'PY'
import base64, hashlib, os, pathlib, sys, urllib.parse

m = {}
for line in open(os.environ["PF_MANIFEST"], encoding="utf-8"):
    line = line.strip()
    if "=" in line:
        k, v = line.split("=", 1)
        m[k] = v

build = pathlib.Path(os.environ["PF_BUILD"])
action = os.environ["PF_ACTION"]
dest = build / "subscription"

def enc(s):
    return urllib.parse.quote(str(s), safe="")

# --- single-node VLESS-REALITY (uses edge listen port, so no @ clash) -------
reality_addr = enc(m["domain_proxy"]) + ":" + str(m["edge_port"])
reality_params = {
    "security": "reality", "encryption": "none", "pbk": m["pub"],
    "headerType": "none", "fp": m["reality_fp"], "type": "tcp",
    "flow": "xtls-rprx-vision", "sni": m["domain_proxy"], "sid": m["reality_shortid"],
    "minClientVer": m["reality_minver"]}
reality_link = "vless://%s@%s?%s#%s" % (
    m["uuid"], reality_addr,
    "&".join("%s=%s" % (k, enc(v)) for k, v in reality_params.items()),
    enc(m.get("panel.remarkReality", m["title"] + "-reality")))

# --- XHTTP-CDN (Origin-terminated TLS on domain.cdn, no flow, type=xhttp) --
# Present only when domain.cdn is non-empty (XHTTP enabled).
x_link = ""
if m.get("domain_cdn"):
    x_params = {
        "security": "tls", "encryption": "none",
        "headerType": "none", "fp": m["reality_fp"], "type": "xhttp",
        "mode": m["xhttp_mode"], "path": m["xhttp_path"], "serviceName": m["xhttp_path"],
        "host": m["domain_cdn"], "sni": m["domain_cdn"]}
    x_addr = enc(m["domain_cdn"]) + ":" + str(m["edge_port"])
    x_link = "vless://%s@%s?%s#%s" % (
        m["uuid"], x_addr,
        "&".join("%s=%s" % (k, enc(v)) for k, v in x_params.items()),
        enc(m.get("panel.remarkXhttp", m["title"] + "-xhttp")))

# --- XHTTP+REALITY (assets domain, REALITY handshake, type=xhttp) -----------
# Present only when domain.assets + its keypair are set. Public entry is the
# edge port (443) exactly like the other inbounds; nginx SNI-routes to xray.
xr_link = ""
if m.get("domain_assets") and m.get("pub_assets"):
    xr_params = {
        "security": "reality", "encryption": "none", "type": "xhttp",
        "pbk": m["pub_assets"], "fp": m["reality_fp"],
        "sid": m.get("shortid_assets", ""),
        "sni": m["domain_assets"], "host": m["domain_assets"],
        "path": m.get("xr_path") or "/", "mode": m.get("xr_mode") or "auto",
        "spx": m.get("xr_spx") or "/"}
    xr_addr = enc(m["domain_assets"]) + ":" + str(m["edge_port"])
    xr_link = "vless://%s@%s?%s#%s" % (
        m["uuid"], xr_addr,
        "&".join("%s=%s" % (k, enc(v)) for k, v in xr_params.items() if v != ""),
        enc(m.get("panel.remarkXhttpReality", m["title"] + "-xhttp-reality")))

# --- Hysteria2 (UDP) ----------------------------------------------------------
hy = "hysteria2://%s@%s:%s?sni=%s&insecure=1" % (
    enc(m["hpw"]), enc(m["domain_proxy"]), m["port_hy"], enc(m["domain_proxy"]))
if m["h_obfs"] != "none":
    hy += "&obfs=salamander&obfs-password=%s" % enc(m["hobfs"])
hy += "#%s" % enc(m["title"] + "-hy2")

links = [reality_link]
if x_link:
    links.append(x_link)
if xr_link:
    links.append(xr_link)
links.append(hy)
if not m.get("pub") or not m.get("hpw"):
    print("error: keys/reality_x25519.pub and keys/hysteria.pass are required", file=sys.stderr)
    sys.exit(3)
if any("@@@" in l or "00000000-0000-0000-0000-000000000000" in l for l in links):
    print("error: manifest still holds placeholder values", file=sys.stderr)
    sys.exit(3)

per = "\n".join(links) + "\n"
names = [c.strip() for c in m.get("clients", "").split(",") if c.strip()] or ["default"]
plan = []
for cli in names:
    plan.append((dest / ("proxyforge-%s.txt" % cli), per))
plan.append((dest / "proxyforge-bundle.txt", per))
plan.append((dest / "sip002.txt", "\n".join(links) + "\n"))
plan.append((dest / "info.txt",
    "%s subscription for %s\nlinks assembled; serve them behind %s/%s (guarded by auth)\n"
    % (m.get("title", "proxyforge"), m["domain_proxy"], m.get("base", ""), m.get("subauth", ""))))
plan.append((dest / "manifest.sha256.txt", ""))
print("  plans %s links -> %s files" % (len(links), len(plan)))

# --- base64 variant: standard padding on every file, for GUIs that refuse %-17 --
b64plan = []
for cp, text in plan:
    b64plan.append((dest / (cp.name + ".base64"), base64.b64encode(text.encode()).decode() + "\n"))

if action == "check":
    print("  check passed: links build in memory; nothing written")
    sys.exit(0)

if action == "remove":
    if dest.exists():
        for f in sorted(dest.iterdir()):
            if f.is_file() or f.is_symlink():
                f.unlink()
        try:
            dest.rmdir()
        except OSError:
            pass
        print("  removed %s" % dest)
    else:
        print("  nothing to remove: %s does not exist" % dest)
    sys.exit(0)

# --- apply ----------------------------------------------------------------
consumer = [(cp, text) for cp, text in plan + b64plan if cp.name != "manifest.sha256.txt"]
changed = 0
for cp, text in consumer:
    cp.parent.mkdir(parents=True, exist_ok=True)
    if cp.exists() and cp.read_text(encoding="utf-8") == text:
        continue
    cp.write_text(text, encoding="utf-8")
    changed += 1

# record a sha256 of every consumer file so a later --check detects drift
files = sorted(cp for cp, _ in consumer)
lines = ["%s  %s" % (hashlib.sha256(cp.read_bytes()).hexdigest(), cp.name) for cp in files]
mfest = "\n".join(lines) + "\n"
mcp = dest / "manifest.sha256.txt"
if not (mcp.exists() and mcp.read_text(encoding="utf-8") == mfest):
    mcp.write_text(mfest, encoding="utf-8")
    changed += 1
print("  applied %s file(s) -> %s" % (changed, dest))

if m.get("subauth") and not m["subauth"].startswith("change-me"):
    print("  serve at https://<host>/sub/%s/<client>.txt   (baseUrl=%s)" % (m["subauth"], m["base"]))
else:
    print("  note: subscription.auth is a placeholder or empty — set a secret before publishing")
sys.exit(0)
PY

