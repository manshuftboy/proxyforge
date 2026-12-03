#!/usr/bin/env bash
# proxyforge — render.sh
# Validate config/schema.yaml and render templates/**/*.j2 into an output dir.
# One config may be rendered many times with different domains/ports
# (--set) so several subdomains on one host never collide.
#
#   scripts/render.sh --check
#   scripts/render.sh --out build/edge.example.com
#   scripts/render.sh --out build/site2 \
#       --set domain.proxy=site2.example.com --set port.reality=9543 --set port.masq=8543
#
# Exit codes: 0 ok · 2 invalid config · 3 unresolved template placeholder
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
CFG=$ROOT/config/config.yaml
SCHEMA=$ROOT/config/schema.yaml
TPL=$ROOT/templates
OUT=""
CHECK=0
ONLY=""
OVR=""

while [ $# -gt 0 ]; do
  case $1 in
    --config) CFG=$2; shift 2 ;;
    --schema) SCHEMA=$2; shift 2 ;;
    --templates) TPL=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --only) ONLY=$2; shift 2 ;;
    --set) OVR="${OVR}${2}"$'\n'; shift 2 ;;
    --check) CHECK=1; shift ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

command -v python3 >/dev/null 2>&1 || { echo "python3 required" >&2; exit 2; }
[ -f "$CFG" ]    || { echo "missing config: $CFG (run scripts/bootstrap.sh)" >&2; exit 2; }
[ -f "$SCHEMA" ] || { echo "missing schema: $SCHEMA" >&2; exit 2; }

if [ "$CHECK" = 0 ] && [ -z "$OUT" ]; then
  # Parametric default: one directory per rendered identity.
  OUT=$ROOT/build/$(awk -F': *' '$1=="domain.proxy"{print $2; exit}' "$CFG")
fi

export PF_OVERRIDES="$OVR"
python3 - "$SCHEMA" "$CFG" "$TPL" "$OUT" "$CHECK" "$ONLY" <<'PY'
import os, re, sys, pathlib

schema_p, cfg_p, tpl_p, out_p, check, only = sys.argv[1:7]
check = check == "1"

def flat(path):
    d = {}
    for raw in open(path, encoding="utf-8"):
        if raw.lstrip().startswith("#"):
            continue
        line = re.split(r"\s+#", raw, maxsplit=1)[0].strip()
        if not line or ":" not in line:
            continue
        k, v = line.split(":", 1)
        d[k.strip()] = v.strip().strip("'\"")
    return d

schema = {}
for k, v in flat(schema_p).items():
    parts = v.split()
    typ = parts[0]
    req = len(parts) > 1 and parts[1] == "required"
    rx = parts[2] if len(parts) > 2 else None
    schema[k] = (typ, req, rx)

cfg = flat(cfg_p)
over = os.environ.get("PF_OVERRIDES") or ""
for line in over.splitlines():
    if "=" in line:
        k, v = line.split("=", 1)
        cfg[k.strip()] = v.strip()

errors = []
for k, (typ, req, rx) in schema.items():
    if k not in cfg or cfg[k] == "":
        if req:
            errors.append(f"{k}: required value missing")
        continue
    val = cfg[k]
    if typ == "int":
        if not re.fullmatch(r"[0-9]+", val):
            errors.append(f"{k}: expected integer, got {val!r}")
    elif typ == "bool":
        if val not in ("true", "false"):
            errors.append(f"{k}: expected true/false, got {val!r}")
    elif typ.startswith("enum:"):
        if val not in typ[5:].split(","):
            errors.append(f"{k}: must be one of {typ[5:]}, got {val!r}")
    if rx and not re.fullmatch(rx, val):
        errors.append(f"{k}: does not match {rx} (got {val!r})")

for k in cfg:
    if k not in schema:
        errors.append(f"{k}: unknown key (not in schema)")

if errors:
    print("invalid configuration:", file=sys.stderr)
    for e in errors:
        print("  " + e, file=sys.stderr)
    sys.exit(2)

# --- identity guards: silence beats a wrong answer --------------------------
if cfg["domain.proxy"] == cfg["domain.main"]:
    print("invalid: domain.proxy must be a subdomain (apex @ is not used)", file=sys.stderr); sys.exit(2)
loop = {cfg["port.reality"], cfg["port.masq"], cfg["port.xhttp"]}
if len(loop) != 3:
    print("invalid: loopback ports must be distinct", file=sys.stderr); sys.exit(2)
if int(cfg["edge.listenPort"]) in {int(x) for x in loop}:
    print("invalid: edge port must not be a loopback port", file=sys.stderr); sys.exit(2)

# --- panel guards: loopback only, no port/path collisions -------------------
if cfg.get("panel.enabled") == "true":
    for k in ("panel.bind", "panel.subBind"):
        if cfg[k] != "127.0.0.1":
            print(f"invalid: {k} must be 127.0.0.1 — the panel is loopback-only "
                  f"(edge is the sole public owner)", file=sys.stderr)
            sys.exit(2)
    reserved = {int(cfg["edge.listenPort"]), int(cfg["port.reality"]),
                int(cfg["port.masq"]), int(cfg["port.xhttp"])}
    if int(cfg["panel.port"]) in reserved:
        print(f"invalid: panel.port {cfg['panel.port']} collides with an edge/loopback port",
              file=sys.stderr); sys.exit(2)
    if int(cfg["panel.subPort"]) in reserved:
        print(f"invalid: panel.subPort {cfg['panel.subPort']} collides with an edge/loopback port",
              file=sys.stderr); sys.exit(2)
    if cfg["panel.port"] == cfg["panel.subPort"]:
        print("invalid: panel.port and panel.subPort must differ", file=sys.stderr); sys.exit(2)
    wb_raw, sp_raw = cfg["panel.webBasePath"], cfg["panel.subPath"]
    # "/" is a valid root webBasePath (3x-ui stores it bare); every other value
    # must be stored without a trailing slash.
    wb = "" if wb_raw == "/" else wb_raw.rstrip("/")
    sp = sp_raw.rstrip("/")
    if (wb_raw != "/" and wb_raw != wb) or sp_raw != sp:
        print("invalid: panel.webBasePath and panel.subPath must not end with '/' "
              "(3x-ui stores them bare; the template adds the slash)", file=sys.stderr)
        sys.exit(2)
    if wb == sp:
        print("invalid: panel.webBasePath and panel.subPath must differ", file=sys.stderr); sys.exit(2)
    if wb and (sp.startswith(wb + "/") or wb.startswith(sp + "/")):
        print("invalid: panel.webBasePath and panel.subPath must not nest",
              file=sys.stderr); sys.exit(2)

print(f"config ok: {len(cfg)} keys, dest={cfg['reality.dest']}, edge=:{cfg['edge.listenPort']}")

placeholders = [k for k, v in cfg.items()
                if "example.com" in v or "example.net" in v or "example.org" in v
                or "change-me" in v]
if placeholders:
    print("warning: placeholder values still in use: " + ", ".join(sorted(placeholders)),
          file=sys.stderr)
if check:
    sys.exit(0)

files = sorted(p for p in pathlib.Path(tpl_p).rglob("*.j2") if p.is_file())
if only:
    files = [p for p in files if only in str(p.relative_to(tpl_p))]
if not files:
    print(f"no templates under {tpl_p} (that is fine before roles exist)")
    sys.exit(0)

pat = re.compile(r"{{\s*([A-Za-z0-9_.]+)\s*}}")
unresolved = set()

def strip_block(text, begin, end):
    """Drop every line between the two marker comments (markers included)."""
    out, skip = [], False
    for line in text.splitlines(True):
        if begin in line:
            skip = True
            continue
        if end in line:
            skip = False
            continue
        if not skip:
            out.append(line)
    return "".join(out)

panel_on = cfg.get("panel.enabled") == "true"
# panel.domain defaults to domain.proxy when not set
if panel_on and not cfg.get("panel.domain"):
    cfg["panel.domain"] = cfg["domain.proxy"]
# panel HTTPS block is only needed when panel.domain differs from domain.proxy
panel_https_on = panel_on and cfg["panel.domain"] != cfg["domain.proxy"]
# panel SNI route only needed when panel.domain differs from domain.proxy
panel_sni_on = panel_on and cfg["panel.domain"] != cfg["domain.proxy"]
# cdn bridge: only when domain.cdn is non-empty
cdn_on = bool(cfg.get("domain.cdn"))
# xhttp-reality bridge: only when domain.assets set and inbound enabled
cfg.setdefault("domain.assets", "")
cfg.setdefault("port.xhttpReality", "")
xhttp_reality_on = (cfg.get("panel.inboundXhttpReality") == "true"
                    and bool(cfg.get("domain.assets")))
# assets HTTPS block: only when domain.assets is set and differs from other domains
assets_on = bool(cfg.get("domain.assets"))
assets_https_on = assets_on and cfg["domain.assets"] != cfg["domain.proxy"] and cfg["domain.assets"] != cfg.get("panel.domain", "")
written = 0
for src in files:
    # skip CDN-specific template entirely when XHTTP is disabled
    if not cdn_on and "xray-inbound-xhttp-cdn" in src.name:
        continue
    text = src.read_text(encoding="utf-8")
    def sub(m):
        key = m.group(1)
        if key in cfg:
            return cfg[key]
        unresolved.add(key)
        return m.group(0)
    body = pat.sub(sub, text)
    if unresolved:
        print("unresolved placeholders: " + ", ".join(sorted(unresolved)), file=sys.stderr)
        sys.exit(3)
    wb_is_root = cfg.get("panel.webBasePath", "") == "/"
    if not panel_on:
        body = strip_block(body, "#PF-PANEL-BEGIN", "#PF-PANEL-END")
        body = strip_block(body, "#PF-PANEL-MAP-BEGIN", "#PF-PANEL-MAP-END")
        body = strip_block(body, "#PF-PANEL-HTTPS-BEGIN", "#PF-PANEL-HTTPS-END")
        body = strip_block(body, "#PF-PANEL-SNI-BEGIN", "#PF-PANEL-SNI-END")
    elif not panel_https_on:
        body = strip_block(body, "#PF-PANEL-HTTPS-BEGIN", "#PF-PANEL-HTTPS-END")
        body = strip_block(body, "#PF-PANEL-SNI-BEGIN", "#PF-PANEL-SNI-END")
    # webBasePath-specific strips
    if wb_is_root:
        # cover site: drop hidden panel path (static masquerade takes over /)
        body = strip_block(body, "#PF-PANEL-BEGIN", "#PF-PANEL-END")
        # panel domain: drop BASE (444 + webBasePath), keep ROOT (proxy /)
        body = strip_block(body, "#PF-PANEL-HTTPS-BASE-BEGIN", "#PF-PANEL-HTTPS-BASE-END")
    else:
        # normal webBasePath: drop ROOT, keep BASE
        body = strip_block(body, "#PF-PANEL-HTTPS-ROOT-BEGIN", "#PF-PANEL-HTTPS-ROOT-END")
    if not cdn_on:
        # no CDN subdomain: drop its SNI route so the map stays valid
        body = strip_block(body, "#PF-CDN-SNI-BEGIN", "#PF-CDN-SNI-END")
    if not xhttp_reality_on:
        # no assets subdomain / inbound disabled: drop its SNI route
        body = strip_block(body, "#PF-XHTTP-REALITY-SNI-BEGIN", "#PF-XHTTP-REALITY-SNI-END")
    if not assets_https_on:
        # no assets HTTPS block: drop the assets server block
        body = strip_block(body, "#PF-ASSETS-BEGIN", "#PF-ASSETS-END")
    if not cfg.get("hysteria.geoipFile"):
        # no geoip.dat path configured: drop the geoip ACL lines
        body = strip_block(body, "#PF-HY-GEOIP-BEGIN", "#PF-HY-GEOIP-END")
    dst = pathlib.Path(out_p) / src.relative_to(tpl_p).with_suffix("")
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text(body, encoding="utf-8")
    os.chmod(dst, 0o644)
    written += 1

print(f"rendered {written} file(s) -> {out_p}")
PY
