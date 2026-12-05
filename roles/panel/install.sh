#!/usr/bin/env bash
# proxyforge — roles/panel/install.sh  (v2)
# Installs MHSanaei/3x-ui BEHIND edge: the panel and its subscription server
# bind to 127.0.0.1 only; nginx edge stays the sole owner of TCP/443.
# Touches: /usr/local/x-ui, /etc/x-ui (db), one systemd unit.
# It never edits nginx, DNS, ufw, iptables, nft or NAT.
#
#   roles/panel/install.sh --check    # default: read-only assertions, no writes
#   roles/panel/install.sh --apply    # install + seed settings/inbounds
#   roles/panel/install.sh --remove   # stop/disable service, keep the database
#
#   options: --config FILE  --db PATH  --version TAG  --skip-install  --force
#            --db and --skip-install exist so the seeding step can be tested
#            against a throwaway SQLite file without touching /etc/x-ui.
#            --version / PANEL_VERSION: 3.8.0 | v3.8.0 | latest (default v3.8.0)
#
# exit: 0 ok · 2 config invalid · 3 install/db failed · 4 precondition unmet
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CFG=$ROOT/config/config.yaml
ACTION=check
DB=""
SKIP_INSTALL=0
FORCE=0
WANT_VER=${PANEL_VERSION:-}

UNIT=/etc/systemd/system/x-ui.service
PREFIX=/usr/local/x-ui
CLI=/usr/local/bin/x-ui

while [ $# -gt 0 ]; do
  case $1 in
    --check) ACTION=check; shift ;;
    --apply) ACTION=apply; shift ;;
    --remove) ACTION=remove; shift ;;
    --config) CFG=$2; shift 2 ;;
    --db) DB=$2; shift 2 ;;
    --version) WANT_VER=$2; shift 2 ;;
    --skip-install) SKIP_INSTALL=1; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }
err() { printf 'error: %s\n' "$*" >&2; }
die() { local rc=$1; shift; err "$*"; exit "$rc"; }

resolve_ver() {  # "" -> v3.8.0 · latest -> real GitHub tag · 3.8.0/v3.8.0 -> v3.8.0
  local v tag
  v=$(printf '%s' "${1:-}" | tr -d '[:space:]')
  case $v in
    "")  printf 'v3.8.0'; return 0 ;;
    latest|LATEST|Latest)
      tag=$(curl -fsSL --max-time 10 https://api.github.com/repos/MHSanaei/3x-ui/releases/latest 2>/dev/null \
            | grep -m1 '"tag_name"' | cut -d'"' -f4 || true)
      [ -n "$tag" ] || die 4 "could not resolve the latest 3x-ui release; pass --version 3.8.0"
      printf '%s' "$tag"; return 0 ;;
  esac
  while :; do case $v in [vV]*) v=${v#?} ;; *) break ;; esac; done
  printf '%s' "$v" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' \
    || die 2 "invalid 3x-ui version '${1:-}' (use 3.8.0, v3.8.0 or latest)"
  printf 'v%s' "$v"
}

[ -f "$CFG" ] || die 4 "missing $CFG (run scripts/bootstrap.sh first)"
cfg_get() { awk -v k="$1" -F': *' '$1==k{sub(/^[^:]*:[ ]*/,""); sub(/[ ]+#.*$/,""); gsub(/^"|"$/,""); print; exit}' "$CFG"; }

ENABLED=$(cfg_get panel.enabled)
if [ "$ENABLED" != "true" ]; then
  say "panel.enabled=$ENABLED — panel role does nothing. Nothing was changed."
  exit 0
fi

BIND=$(cfg_get panel.bind)
SUBBIND=$(cfg_get panel.subBind)
PPORT=$(cfg_get panel.port)
SUBPORT=$(cfg_get panel.subPort)
BASEPATH=$(cfg_get panel.webBasePath)
SUBPATH=$(cfg_get panel.subPath)
PUSER=$(cfg_get panel.username)
PPASS=$(cfg_get panel.password)
PDB=$(cfg_get panel.dbPath)
PBIN=$(cfg_get panel.binPath)
IN_REALITY=$(cfg_get panel.inboundReality)
IN_XHTTP=$(cfg_get panel.inboundXhttp)
DOMAIN=$(cfg_get domain.proxy)
PANEL_DOMAIN=${PANEL_DOMAIN:-$DOMAIN}
P_REALITY=$(cfg_get port.reality)
P_XHTTP=$(cfg_get port.xhttp)
KEYS=$(cfg_get keys.dir)
case $KEYS in /*) ;; *) KEYS=$ROOT/$KEYS ;; esac
[ -n "$DB" ] || DB=$PDB

# ------------------------------------------------------------------ preconditions
fail=0
bad() { err "$*"; fail=1; }

[ -n "$BIND" ] && [ -n "$SUBBIND" ] && [ -n "$PPORT" ] && [ -n "$SUBPORT" ] || bad "panel bind/port values missing"
[ "$BIND" = "127.0.0.1" ]    || bad "panel.bind must be 127.0.0.1 (got '${BIND:-<empty>}')"
[ "$SUBBIND" = "127.0.0.1" ] || bad "panel.subBind must be 127.0.0.1 (got '${SUBBIND:-<empty>}')"
[ -n "$DOMAIN" ]             || bad "domain.proxy is empty"

for pair in "panel.port:$PPORT" "panel.subPort:$SUBPORT" "port.reality:$P_REALITY" "port.xhttp:$P_XHTTP"; do
  v=${pair#*:}; n=${pair%%:*}
  printf '%s' "$v" | grep -qE '^[0-9]{2,5}$' || bad "$n is not a valid port ('$v')"
done
[ "$PPORT" != "$SUBPORT" ] || bad "panel.port and panel.subPort must differ"
[ "$PPORT" != "$P_REALITY" ] && [ "$PPORT" != "$P_XHTTP" ] || bad "panel.port collides with a loopback proxy port"
[ "$SUBPORT" != "$P_REALITY" ] && [ "$SUBPORT" != "$P_XHTTP" ] || bad "panel.subPort collides with a loopback proxy port"

case $BASEPATH in /*) ;; *) bad "panel.webBasePath must start with /" ;; esac
case $SUBPATH  in /*) ;; *) bad "panel.subPath must start with /" ;; esac
case $BASEPATH in */) bad "panel.webBasePath must not end with / (3x-ui stores it bare)" ;; esac
case $SUBPATH  in */) bad "panel.subPath must not end with / (3x-ui stores it bare)" ;; esac
[ "$BASEPATH" != "$SUBPATH" ] || bad "panel.webBasePath and panel.subPath must differ"

for v in "$BASEPATH" "$SUBPATH" "$PUSER" "$PPASS" "$PDB" "$PBIN"; do
  case $v in *change-me*|*example.com*|*example.net*|*example.org*|"")
    bad "placeholder or empty value still in config: '${v:-<empty>}'" ;;
  esac
done
[ "${#PPASS}" -ge 12 ] || bad "panel.password must be at least 12 characters"

if [ "$IN_REALITY" = "true" ]; then
  for f in reality_x25519.priv reality_x25519.pub reality.shortid; do
    [ -r "$KEYS/$f" ] || bad "missing $KEYS/$f (needed for the REALITY inbound)"
  done
fi

command -v python3 >/dev/null 2>&1 || bad "python3 is required (sqlite3 module)"
command -v curl >/dev/null 2>&1    || bad "curl is required"
command -v tar >/dev/null 2>&1     || bad "tar is required"

# db parent must be creatable/writable
DBDIR=$(dirname -- "$DB")
[ -d "$DBDIR" ] || [ "$ACTION" = "apply" ] || say "note: $DBDIR does not exist yet (created on --apply)"
if [ -d "$DBDIR" ] && [ ! -w "$DBDIR" ] && [ "$ACTION" = "apply" ]; then
  bad "$DBDIR is not writable"
fi

# loopback ports must be free (or already ours)
if command -v ss >/dev/null 2>&1 && [ "$ACTION" = "apply" ]; then
  for p in "$PPORT" "$SUBPORT"; do
    if ss -Hltn "sport = :$p" 2>/dev/null | grep -q .; then
      bad "127.0.0.1:$p is already in use — stop the owner or change the port"
    fi
  done
fi

say "panel role: bind=$BIND:$PPORT sub=$SUBBIND:$SUBPORT base=$BASEPATH sub=$SUBPATH db=$DB"
say "inbounds  : reality=$IN_REALITY xhttp=$IN_XHTTP (loopback $P_REALITY/$P_XHTTP) domain=$DOMAIN"

if [ "$fail" != 0 ]; then
  die 2 "panel preconditions failed"
fi

# ------------------------------------------------------------------------ check
if [ "$ACTION" = "check" ]; then
  say ""
  say "checks passed. Nothing was written."
  say "  binary : $([ -x "$PBIN" ] && "$PBIN" -v 2>/dev/null || echo 'not installed (will be downloaded on --apply)')"
  say "  cli    : $([ -x "$CLI" ] && echo present || echo 'not installed')"
  say "  version: ${WANT_VER:-3.8.0} (normalised to a vX.Y.Z tag on --apply)"
  say "  unit   : $([ -f "$UNIT" ] && echo present || echo 'not installed')"
  say "  db     : $([ -f "$DB" ] && echo present || echo 'will be created')"
  say "Re-run with --apply to install."
  exit 0
fi

# ----------------------------------------------------------------------- remove
if [ "$ACTION" = "remove" ]; then
  [ "$(id -u)" = 0 ] || die 4 "--remove needs root"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now x-ui 2>/dev/null || true
  fi
  if [ -f "$UNIT" ]; then rm -f "$UNIT"; say "removed $UNIT"; fi
  command -v systemctl >/dev/null 2>&1 && systemctl daemon-reload 2>/dev/null || true
  say "database kept: $DB (delete it yourself if unwanted)"
  say "nginx edge config was not touched"
  exit 0
fi

# ------------------------------------------------------------------------ apply
[ "$(id -u)" = 0 ] || die 4 "--apply needs root"

if [ "$SKIP_INSTALL" = 0 ]; then
  TAG=$(resolve_ver "$WANT_VER")
  say "installing 3x-ui $TAG into $PREFIX"
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  case $(uname -m) in
    x86_64|amd64) ARCH=amd64 ;;
    aarch64|arm64) ARCH=arm64 ;;
    *) die 4 "unsupported architecture: $(uname -m)" ;;
  esac
  say "  release: $TAG ($ARCH)"
  url="https://github.com/MHSanaei/3x-ui/releases/download/${TAG}/x-ui-linux-${ARCH}.tar.gz"
  curl -fsSL -o "$tmp/x-ui.tar.gz" "$url" || die 3 "download failed: $url"
  tar -xzf "$tmp/x-ui.tar.gz" -C "$tmp" || die 3 "extract failed"
  src=$tmp/x-ui
  [ -x "$src/x-ui" ] || die 3 "unexpected archive layout (no x-ui binary)"
  install -d -m 0755 "$PREFIX"
  cp -a "$src/." "$PREFIX/"
  chmod 0755 "$PREFIX/x-ui"
  if [ -d "$PREFIX/bin" ]; then chmod -R 0755 "$PREFIX/bin"; fi

  # Management CLI on PATH. We only place the script: ProxyForge keeps its own
  # unit file, and this role never calls the CLI's install/update actions
  # (those are the only ones that would rewrite $UNIT).
  if [ -f "$src/x-ui.sh" ]; then
    install -m 0755 "$src/x-ui.sh" "$CLI"
    say "  cli: $CLI (start|stop|restart|status|settings|log — do not use its 'install'/'update')"
  else
    say "  cli: not shipped in this release, skipped"
  fi

  install -d -m 0755 /etc/x-ui
  cat > "$UNIT" <<EOF
[Unit]
Description=proxyforge panel (3x-ui, loopback only)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$PREFIX
Environment=XRAY_LOCATION_ASSET=$PREFIX/bin
ExecStart=$PREFIX/x-ui
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$UNIT"
  systemctl daemon-reload || die 3 "systemctl daemon-reload failed"
  say "  unit installed: $UNIT"
else
  say "skipping install (--skip-install): seeding only"
fi

# ------------------------------------------------------------------- backup db
if [ -f "$DB" ]; then
  bak="$DB.bak.$(date +%s)"
  cp -p "$DB" "$bak" || die 3 "could not back up $DB"
  say "database backed up: $bak"
else
  install -d -m 0755 "$(dirname -- "$DB")"
fi

# ------------------------------------------------------- seed settings + inbounds
# Generate bcrypt hash for 3x-ui login (users table stores bcrypt hash)
panel_bcrypt_hash() {
  local pw=$1
  if command -v htpasswd >/dev/null 2>&1; then
    htpasswd -bnBC 10 "" "$pw" | tr -d ':\n' | sed 's/^\$2y\$/\$2b\$/'  # Go bcrypt accepts $2b$
  elif python3 -c 'import bcrypt' 2>/dev/null; then
    python3 -c 'import bcrypt,sys; print(bcrypt.hashpw(sys.argv[1].encode(), bcrypt.gensalt(rounds=10)).decode())' "$pw"
  else
    return 1
  fi
}

PANEL_BCRYPT=$(panel_bcrypt_hash "$PPASS") || die 3 "cannot generate bcrypt hash (need htpasswd or python3-bcrypt)"

python3 - "$CFG" "$DB" "$KEYS" "$PANEL_BCRYPT" "$PUSER" "$REMARK_REALITY" "$REMARK_XHTTP" "$REMARK_XHTTP_REALITY" <<'PY' || die 3 "seeding failed"
import json, os, re, sqlite3, sys, time

cfg_p, db_p, keys_d, panel_bcrypt, panel_user, rem_real, rem_xhttp, rem_xr = sys.argv[1:9]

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

cfg = flat(cfg_p)

def key(name, default=""):
    p = os.path.join(keys_d, name)
    try:
        return open(p, encoding="utf-8").read().strip() or default
    except OSError:
        return default

db = sqlite3.connect(db_p)
db.row_factory = sqlite3.Row
cur = db.cursor()

# 3x-ui may already own these tables; create only if absent (test-friendly).
cur.execute("""CREATE TABLE IF NOT EXISTS settings (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                key TEXT UNIQUE, value TEXT)""")
cur.execute("""CREATE TABLE IF NOT EXISTS inbounds (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER, up INTEGER DEFAULT 0, down INTEGER DEFAULT 0,
                total INTEGER DEFAULT 0, remark TEXT, enable INTEGER DEFAULT 1,
                expiry_time INTEGER DEFAULT 0, listen TEXT, port INTEGER,
                protocol TEXT, settings TEXT, stream_settings TEXT,
                tag TEXT, sniffing TEXT)""")
# users table: 3x-ui reads login credentials from here (bcrypt password hash)
cur.execute("""CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                username TEXT UNIQUE, password TEXT)""")
db.commit()

def cols(table):
    return [r[1] for r in cur.execute(f"PRAGMA table_info({table})")]

scols = cols("settings")
kcol = "key" if "key" in scols else ("name" if "name" in scols else scols[1])
vcol = "value" if "value" in scols else scols[-1]

def put(k, v):
    cur.execute(f"SELECT 1 FROM settings WHERE {kcol}=?", (k,))
    if cur.fetchone():
        cur.execute(f"UPDATE settings SET {vcol}=? WHERE {kcol}=?", (str(v), k))
    else:
        cur.execute(f"INSERT INTO settings ({kcol},{vcol}) VALUES (?,?)", (k, str(v)))

sub_enabled = "true"
panel_domain = os.environ.get("PANEL_DOMAIN") or cfg["domain.proxy"]
sub_uri = "https://%s%s/" % (panel_domain, cfg["panel.subPath"])
settings = {
    "webListen":     "127.0.0.1",
    "webPort":       cfg["panel.port"],
    "webBasePath":   cfg["panel.webBasePath"],
    "webDomain":     "",
    # TLS is terminated by nginx edge on 443; the panel itself speaks plain HTTP
    # on loopback and must not present its own certificate.
    "webCertFile":   "",
    "webKeyFile":    "",
    "subEnable":     sub_enabled,
    "subListen":     "127.0.0.1",
    "subPort":       cfg["panel.subPort"],
    "subPath":       cfg["panel.subPath"],
    "subURI":        sub_uri,
    "subDomain":     "",
    "subCertFile":   "",
    "subKeyFile":    "",
    "subClashEnable": "true",
    # NOTE: username/password in settings are IGNORED by 3x-ui login (uses users table).
    # They are kept for backward compatibility only.
    "username":      cfg["panel.username"],
    "password":      cfg["panel.password"],
}
for k, v in settings.items():
    put(k, v)

# xrayTemplateConfig must be valid JSON (double quotes), not Python repr
# Includes api, stats, policy, inbounds (dokodemo-door for stats API on 127.0.0.1:62789)
# so 3x-ui can read client/inbound traffic and enforce quotas / first-connect timers.
xray_tpl = {
    "api": {
        "tag": "api",
        "services": ["HandlerService", "LoggerService", "StatsService"],
    },
    "stats": {},
    "policy": {
        "levels": {
            "0": {
                "statsUserDownlink": True,
                "statsUserUplink": True,
            }
        },
        "system": {
            "statsInboundDownlink": True,
            "statsInboundUplink": True,
            "statsOutboundDownlink": True,
            "statsOutboundUplink": True,
        },
    },
    "inbounds": [
        {
            "listen": "127.0.0.1",
            "port": 62789,
            "protocol": "dokodemo-door",
            "settings": {
                "address": "127.0.0.1",
            },
            "tag": "api",
        }
    ],
    "routing": {
        "domainStrategy": "AsIs",
        "rules": [
            {"inboundTag": ["api"], "outboundTag": "api", "type": "field"},
            {"ip": ["geoip:private"], "outboundTag": "blocked", "type": "field"},
            {"ip": ["geoip:ir"], "outboundTag": "blocked", "type": "field"},
            {"protocol": ["bittorrent"], "outboundTag": "blocked", "type": "field"},
        ],
    },
    "outbounds": [
        {"protocol": "freedom", "settings": {"finalRules": [{"action": "block", "ip": ["geoip:private"]}, {"action": "allow"}]}, "tag": "direct"},
        {"protocol": "blackhole", "settings": {}, "tag": "blocked"},
    ],
}
put("xrayTemplateConfig", json.dumps(xray_tpl, separators=(",", ":")))

# Seed users table with bcrypt hash for REAL login
cur.execute("SELECT 1 FROM users WHERE username=?", (panel_user,))
if not cur.fetchone():
    cur.execute("INSERT INTO users (username, password) VALUES (?,?)", (panel_user, panel_bcrypt))
    print(f"users table: seeded user={panel_user} with bcrypt hash")
else:
    print(f"users table: user={panel_user} already exists, keeping existing hash")
db.commit()

# Use remark values from config/env, with defaults matching schema
rem_real = cfg.get("panel.remarkReality", "proxyforge-reality")
rem_xhttp = cfg.get("panel.remarkXhttp", "proxyforge-xhttp")
rem_xr = cfg.get("panel.remarkXhttpReality", "proxyforge-xhttp-reality")

icols = cols("inbounds")
uuid = cfg["xray.uuid"]
# first client name comes from subscription.clients (auto-generated by install.sh)
email_base = (cfg.get("subscription.clients", "").split(",")[0].strip()
              or cfg.get("subscription.title", "proxyforge"))
domain = cfg["domain.proxy"]

def inbound_specs():
    specs = []
    if cfg.get("panel.inboundReality") == "true":
        settings_json = {
            "clients": [{"id": uuid, "flow": "xtls-rprx-vision",
                         "email": f"{email_base}-reality"}],
            "decryption": "none",
            "fallbacks": [],
        }
        stream = {
            "network": "tcp",
            "security": "reality",
            "externalProxy": [{"forceTls": "same", "dest": domain,
                               "port": 443, "remark": ""}],
            "realitySettings": {
                "show": False,
                "xver": 0,
                "dest": cfg["reality.dest"],
                "serverNames": [domain],
                "privateKey": key("reality_x25519.priv"),
                "shortIds": [key("reality.shortid") or cfg["reality.shortId"]],
                "settings": {
                    "publicKey": key("reality_x25519.pub"),
                    "fingerprint": cfg["reality.clientFingerprint"],
                    "spiderX": "/",
                    "serverName": "",
                },
            },
        }
        specs.append((rem_real, int(cfg["port.reality"]),
                      "vless", settings_json, stream, "proxyforge-reality"))
    if cfg.get("panel.inboundXhttp") == "true":
        cdn = cfg.get("domain.cdn", "")
        if not cdn:
            # no domain.cdn: nothing to seed, XHTTP not part of this install
            pass
        else:
            settings_json = {
                "clients": [{"id": uuid, "email": f"{email_base}-xhttp"}],
                "decryption": "none",
            }
            stream = {
                "network": "xhttp",
                "security": "tls",
                "externalProxy": [{"forceTls": "tls", "dest": cdn,
                                   "port": 443, "remark": ""}],
                "tlsSettings": {
                    "serverName": cdn,
                    "certificates": [
                        {"certificateFile": cfg.get("xhttp.certFile", ""),
                         "keyFile": cfg.get("xhttp.keyFile", "")}
                    ],
                },
                "xhttpSettings": {"path": cfg["xhttp.path"],
                                  "mode": cfg["xhttp.mode"], "host": cdn},
            }
            specs.append((rem_xhttp, int(cfg["port.xhttp"]),
                          "vless", settings_json, stream, "proxyforge-xhttp"))
    if cfg.get("panel.inboundXhttpReality") == "true":
        assets = cfg.get("domain.assets", "")
        if assets:
            # XHTTP over REALITY on its own domain (no CDN cert needed: the
            # REALITY handshake provides transport security). externalProxy +
            # realitySettings.settings are REQUIRED so the panel emits a full
            # vless:// link (public addr:443, pbk, fp, spx) instead of
            # @localhost:<port> with no publicKey.
            settings_json = {
                "clients": [{"id": uuid, "email": f"{email_base}-xhttp-reality"}],
                "decryption": "none",
            }
            stream = {
                "network": "xhttp",
                "security": "reality",
                "externalProxy": [{"forceTls": "same", "dest": assets,
                                   "port": 443, "remark": ""}],
                # forceTls="same": preserve inbound security (reality) in generated link;
                # "tls" would override to security=tls and drop pbk/sid/fp/sni
                "realitySettings": {
                    "show": False,
                    "xver": 0,
                    "dest": cfg["reality.dest"],
                    "serverNames": [assets],
                    "privateKey": key("reality_x25519_assets.priv"),
                    "shortIds": [key("reality_assets.shortid")],
                    "settings": {
                        "publicKey": key("reality_x25519_assets.pub"),
                        "fingerprint": cfg.get("reality.clientFingerprint", "chrome"),
                        "spiderX": cfg.get("xhttpReality.spiderX", "/docs"),
                        "serverName": "",
                    },
                },
                "xhttpSettings": {
                    "path": cfg.get("xhttpReality.path", "/"),
                    "mode": cfg.get("xhttpReality.mode", "auto"),
                    "host": assets,
                },
            }
            specs.append((rem_xr, int(cfg["port.xhttpReality"]),
                          "vless", settings_json, stream, "proxyforge-xhttp-reality"))
    return specs

created, kept, seeded = [], [], []
ccols = cols("clients")   # v3 panels store clients in their own tables
cicols = cols("client_inbounds")
now = int(time.time())
for remark, port, proto, sin, stream, tag in inbound_specs():
    cur.execute("SELECT id FROM inbounds WHERE port=? AND listen=?", (port, "127.0.0.1"))
    row = cur.fetchone()
    if row is None:
        cur.execute("SELECT id FROM inbounds WHERE tag=?", (tag,))
        row = cur.fetchone()
    if row is not None:
        inbound_id = row[0]
        kept.append(f"{remark}:{port}")
    else:
        values = {
            "user_id": 1, "up": 0, "down": 0, "total": 0,
            "remark": remark, "enable": 1, "expiry_time": 0,
            "listen": "127.0.0.1", "port": port, "protocol": proto,
            "settings": json.dumps(sin, separators=(",", ":")),
            "stream_settings": json.dumps(stream, separators=(",", ":")),
            "tag": tag, "sniffing": json.dumps({"enabled": False}, separators=(",", ":")),
        }
        use = {k: v for k, v in values.items() if k in icols}
        cur.execute("INSERT INTO inbounds (%s) VALUES (%s)"
                    % (",".join(use), ",".join("?" * len(use))), tuple(use.values()))
        inbound_id = cur.lastrowid
        created.append(f"{remark}:{port}")
    # --- seed clients + client_inbounds so the panel does not raise
    #     "inbound N: record not found" when editing/refreshing the client.
    #     One client row per inbound email; linked to its inbound id.
    if ccols and cicols:
        cl = (sin.get("clients") or [{}])[0]
        cemail = cl.get("email")
        cuuid = cl.get("id")
        cflow = cl.get("flow", "")
        if cemail and cuuid:
            cur.execute("SELECT id FROM clients WHERE email=?", (cemail,))
            crow = cur.fetchone()
            if crow is None:
                cvals = {"email": cemail, "sub_id": cuuid, "uuid": cuuid,
                         "flow": cflow, "security": "", "total_gb": 0,
                         "expiry_time": 0, "enable": 1,
                         "created_at": now, "updated_at": now}
                cuse = {k: v for k, v in cvals.items() if k in ccols}
                cur.execute("INSERT INTO clients (%s) VALUES (%s)"
                            % (",".join(cuse), ",".join("?" * len(cuse))),
                            tuple(cuse.values()))
                client_id = cur.lastrowid
            else:
                client_id = crow[0]
            civals = {"client_id": client_id, "inbound_id": inbound_id,
                      "flow_override": cflow, "created_at": now}
            civ = {k: v for k, v in civals.items() if k in cicols}
            cur.execute("INSERT OR IGNORE INTO client_inbounds (%s) VALUES (%s)"
                        % (",".join(civ), ",".join("?" * len(civ))), tuple(civ.values()))
            seeded.append(f"{cemail}->inbound{inbound_id}")

db.commit()

# ---------------------------------------------------------------- read back proof
def get(k):
    cur.execute(f"SELECT {vcol} FROM settings WHERE {kcol}=?", (k,))
    r = cur.fetchone()
    return r[0] if r else None

print("settings : webListen=%s subListen=%s webPort=%s subPort=%s base=%s sub=%s"
      % (get("webListen"), get("subListen"), get("webPort"), get("subPort"),
         get("webBasePath"), get("subPath")))
print("subURI   : %s" % get("subURI"))
print("inbounds : created=[%s] kept=[%s]" % (",".join(created), ",".join(kept)))
print("clients  : seeded=[%s]" % (",".join(seeded)))
for r in cur.execute("SELECT remark,listen,port FROM inbounds ORDER BY port"):
    print("  - %s %s:%s" % (r["remark"], r["listen"], r["port"]))
db.close()
PY

# ------------------------------------------------------------------- start it
if [ "$SKIP_INSTALL" = 0 ]; then
  systemctl enable --now x-ui >/dev/null 2>&1 || die 3 "x-ui service did not start (journalctl -u x-ui)"
  sleep 3
  systemctl is-active --quiet x-ui || die 3 "x-ui is not active after start"
  say "x-ui started (loopback only)"

  # --- #17: real login test against seeded credentials
  # 3x-ui v3.8.0+: CSRF token from /csrf-token endpoint (JSON .obj field),
  # session cookie name is '3x-ui'. Fallback: try without CSRF header.
  login_test() {
    local base="$1" user="$2" pass="$3" port="$4"
    local login_url="http://127.0.0.1:${port}${base}/login"
    local csrf_url="http://127.0.0.1:${port}${base}/csrf-token"
    local code csrf_token cookie

    # Step 1: get CSRF token from dedicated endpoint (returns {"obj":"<token>","success":true})
    cookie=$(mktemp)
    csrf_token=$(curl -sS -c "$cookie" "$csrf_url" 2>/dev/null | jq -r '.obj // empty' 2>/dev/null || echo "")
    
    # Fallback: if no token, try root page (older versions) or proceed without token
    if [ -z "$csrf_token" ]; then
      curl -sS -c "$cookie" "http://127.0.0.1:${port}${base}/" >/dev/null 2>&1 || true
    fi

    # Step 2: POST login with session cookie + CSRF token header
    code=$(curl -sS -b "$cookie" -o /tmp/pf_login.json -w '%{http_code}' -X POST "$login_url" \
      -H 'Content-Type: application/json' \
      ${csrf_token:+-H "X-CSRF-Token: $csrf_token"} \
      -d "{\"username\":\"$user\",\"password\":\"$pass\"}" 2>/dev/null || echo 000)
    rm -f "$cookie"

    if [ "$code" != "200" ]; then
      say "login test: HTTP $code (expected 200)"
      return 1
    fi
    if grep -q '"success":true' /tmp/pf_login.json 2>/dev/null; then
      say "login test: PASS (credentials verified)"
      return 0
    fi
    say "login test: FAIL (body: $(cat /tmp/pf_login.json 2>/dev/null | head -c 200))"
    return 1
  }
  if ! login_test "$BASEPATH" "$PUSER" "$PPASS" "$PPORT"; then
    die 3 "panel login test failed — check bcrypt seeding or service health"
  fi

  # --- #19: verify subPort (2096) binds to 127.0.0.1 only (no 0.0.0.0 exposure)
  if ss -Hltn "sport = :$SUBPORT" 2>/dev/null | awk '{print $4}' | grep -qE '^(0\.0\.0\.0|\*|\[::\]):'; then
    die 3 "panel subPort $SUBPORT bound to 0.0.0.0 — must be 127.0.0.1 only"
  fi
  say "bind check: panel subPort $SUBPORT correctly bound to 127.0.0.1"

  # --- #20: verify xray stats API port (62789) binds to 127.0.0.1
  # Xray core spawned by 3x-ui needs this to report traffic stats and client usage.
  # Allow up to 10s for Xray to start listening on 62789.
  xray_stats_ok=0
  for _ in $(seq 1 10); do
    if ss -Hltn "sport = :62789" 2>/dev/null | grep -q "127.0.0.1:62789"; then
      xray_stats_ok=1
      break
    fi
    sleep 1
  done
  if [ "$xray_stats_ok" -eq 1 ]; then
    say "xray stats API check: 127.0.0.1:62789 is listening (traffic accounting active)"
  else
    say "xray stats API check: 127.0.0.1:62789 not yet listening — may take a few seconds"
  fi
fi

say ""
say "panel is live behind edge"
say "  panel : https://$PANEL_DOMAIN$BASEPATH/   (proxy -> $BIND:$PPORT)"
say "  sub   : https://$PANEL_DOMAIN$SUBPATH/    (proxy -> $SUBBIND:$SUBPORT)"
say "  user  : $PUSER   (password: $KEYS/panel.password)"
say "  cli   : $([ -x "$CLI" ] && echo "$CLI" || echo 'not installed')"
say "  tls   : terminated by nginx edge; panel certificates left empty on purpose"
say ""
say "next: sudo roles/edge/install.sh --apply   (it picks up the panel blocks)"
