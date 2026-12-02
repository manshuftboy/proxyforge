#!/usr/bin/env bash
# proxyforge — tests/sanity.sh
# Fast, non-destructive repo health check: syntax, required files, templates,
# config structure, and absence of secrets/real identifiers.
# Changes NOTHING outside a mktemp dir under /tmp (removed on exit). No network.
# exit: 0 all checks pass (warnings allowed) · 1 at least one FAIL
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/proxyforge-sanity.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

PASS=0; FAIL=0; WARN=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$*"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$*"; }
warn() { WARN=$((WARN+1)); printf '  WARN  %s\n' "$*"; }

printf 'proxyforge sanity — %s\n' "$ROOT"

# ------------------------------------------------------------------ 1. syntax
printf '\n-- syntax (bash -n) --\n'
shs=$(cd "$ROOT" && find . -type f -name '*.sh' | sort)
[ -n "$shs" ] || bad "no .sh files found"
for f in $shs; do
  if (cd "$ROOT" && bash -n "$f") 2>"$WORK/err"; then
    ok "syntax $f"
  else
    bad "syntax $f: $(head -2 "$WORK/err" | tr '\n' ' ')"
  fi
done

# ------------------------------------------------------------------ 2. required files
printf '\n-- required files --\n'
for f in .gitignore docs/ARCHITECTURE.md docs/RESEARCH.md config/schema.yaml \
         config/config.example.yaml scripts/bootstrap.sh scripts/render.sh \
         scripts/status.sh roles/verify/check.sh roles/edge/install.sh \
         roles/botguard/install.sh roles/xray/install.sh roles/hysteria/install.sh \
         roles/subscription/install.sh roles/panel/install.sh install.sh; do
  [ -f "$ROOT/$f" ] && ok "present $f" || bad "missing $f"
done
# Publish blockers: needed on GitHub, not needed to run the stack.
for f in README.md LICENSE; do
  [ -f "$ROOT/$f" ] && ok "present $f" || warn "missing $f (publish blocker, not a runtime dependency)"
done

# ------------------------------------------------------------------ 3. templates
printf '\n-- executables --\n'
nsh=0; nonexec=""
for f in $shs; do
  nsh=$((nsh+1))
  [ -x "$ROOT/$f" ] || nonexec="$nonexec $f"
done
[ -z "$nonexec" ] && ok "$nsh .sh files are executable" || bad "not executable:$nonexec"
[ "$nsh" -eq 12 ] && ok "expected 12 .sh files" || warn "found $nsh .sh files (expected 12)"

printf '\n-- templates --\n'
for t in nginx-sni-router.conf.j2 nginx-botguard.conf.j2 nginx-botguard-server.conf.j2 \
         nginx-site-masquerade.conf.j2 xray-config.json.j2 xray-inbound-reality.json.j2 \
         xray-inbound-xhttp-cdn.json.j2 hysteria-config.yaml.j2 \
         systemd/xray-proxyforge.service.j2 systemd/hysteria-proxyforge.service.j2; do
  [ -s "$ROOT/templates/$t" ] && ok "template $t" || bad "template missing/empty templates/$t"
done

# ------------------------------------------------------------------ 4. config structure
printf '\n-- config structure --\n'
if [ ! -f "$ROOT/config/schema.yaml" ] || [ ! -f "$ROOT/config/config.example.yaml" ]; then
  bad "config/schema.yaml or config/config.example.yaml missing"
else
  missing=""
  total=0
  while IFS= read -r k; do
    total=$((total+1))
    grep -qE "^${k//./\\.}:" "$ROOT/config/config.example.yaml" || missing="$missing $k"
  done < <(awk -F: '!/^#/ && NF>=2 && $1 ~ /\./ {gsub(/[ \t]+$/,"",$1); print $1}' "$ROOT/config/schema.yaml")
  if [ -n "$missing" ]; then
    bad "config.example.yaml misses schema key(s):$missing"
  else
    ok "config.example.yaml covers all $total schema keys"
  fi
  empty=$(grep -cE '^[a-z]+\.[A-Za-z.]+:[[:space:]]*$' "$ROOT/config/config.example.yaml" || true)
  [ "${empty:-0}" -eq 0 ] && ok "no empty values in config.example.yaml" \
    || warn "$empty key(s) with empty value in config.example.yaml"
fi

# ------------------------------------------------------------------ 4b. panel binding
printf '\n-- panel binding --\n'
EXCFG=$ROOT/config/config.example.yaml
if [ -f "$EXCFG" ]; then
  pb=$(awk -F': *' '$1=="panel.bind"{print $2; exit}' "$EXCFG")
  sb=$(awk -F': *' '$1=="panel.subBind"{print $2; exit}' "$EXCFG")
  wb=$(awk -F': *' '$1=="panel.webBasePath"{print $2; exit}' "$EXCFG")
  sp=$(awk -F': *' '$1=="panel.subPath"{print $2; exit}' "$EXCFG")
  if [ "$pb" = "127.0.0.1" ] && [ "$sb" = "127.0.0.1" ]; then
    ok "panel.bind and panel.subBind are loopback only"
  else
    bad "panel.bind='$pb' panel.subBind='$sb' — both must be 127.0.0.1"
  fi
  case "$wb$sp" in
    */) bad "panel paths must not end with '/' (3x-ui stores them bare)" ;;
    *)  ok "panel paths carry no trailing slash" ;;
  esac
fi

# ------------------------------------------------------------------ 5. no secrets / real identifiers
printf '\n-- secrets & identifiers --\n'

# 5a. private key material
if grep -rlE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' "$ROOT" --exclude-dir=.git 2>/dev/null | grep -q .; then
  bad "private key material found: $(grep -rlE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' "$ROOT" --exclude-dir=.git | tr '\n' ' ')"
else
  ok "no private key blocks"
fi

# 5b. IPv4 literals that are neither private, loopback, link-local nor documentation ranges
ips=$(grep -rhoE --exclude-dir=.git '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b' "$ROOT" 2>/dev/null | sort -u || true)
bad_ips=""
while IFS= read -r ip; do
  [ -n "$ip" ] || continue
  case $ip in
    10.*|127.*|0.0.0.0|255.*|169.254.*|192.168.*) continue ;;
    172.1[6-9].*|172.2[0-9].*|172.3[01].*) continue ;;
    203.0.113.*|198.51.100.*|192.0.2.*) continue ;;
    # public anycast resolvers used as REALITY dest / route-probe targets — not server identity
    1.1.1.1|8.8.8.8|8.8.4.4|9.9.9.9) continue ;;
  esac
  bad_ips="$bad_ips $ip"
done <<< "$ips"
[ -z "$bad_ips" ] && ok "no public IPv4 literal (only private/doc ranges)" \
  || bad "public IPv4 literal(s):$bad_ips"

# 5c. non-zero UUIDs (a real client id must never ship)
uuids=$(grep -rhoE --exclude-dir=.git '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' "$ROOT" 2>/dev/null | sort -u || true)
real_uuid=""
while IFS= read -r u; do
  [ -n "$u" ] || continue
  case $u in 00000000-0000-0000-0000-000000000000) continue ;; esac
  real_uuid="$real_uuid $u"
done <<< "$uuids"
[ -z "$real_uuid" ] && ok "only zero-UUID placeholders" || bad "non-placeholder UUID(s):$real_uuid"

# 5d. domains: only example.*, *.invalid/.test/.local and public project/doc hosts are allowed.
# No private identifier is ever hardcoded in this file. To block an operator-specific
# pattern in CI, pass it at runtime: PF_SANITY_FORBIDDEN='my-host\.tld' tests/sanity.sh
ALLOWED_SUFFIXES='example.com example.net example.org github.com githubusercontent.com hysteria.network spamhaus.org spamcop.net barracudacentral.org ifconfig.me ipify.org dev.to censys.io nginx.org'
domains=$(grep -rhoE --exclude-dir=.git '\b[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\.(com|net|org|io|dev|ir|xyz|info|me|co|uk|de|ru|cn|cloud|app|site|online|tech|network|link|pro|tv|cc|gg|to|invalid|test|local)\b' "$ROOT" 2>/dev/null | sort -u || true)
unexpected=""
while IFS= read -r d; do
  [ -n "$d" ] || continue
  case $d in *.invalid|*.test|*.local) continue ;; esac
  keep=0
  for s in $ALLOWED_SUFFIXES; do
    case $d in "$s"|*."$s") keep=1; break ;; esac
  done
  [ "$keep" -eq 1 ] || unexpected="$unexpected $d"
done <<< "$domains"
[ -z "$unexpected" ] && ok "only example.* / public documentation domains" \
  || bad "unexpected domain literal(s):$unexpected"

if [ -n "${PF_SANITY_FORBIDDEN:-}" ]; then
  if grep -rniE --exclude-dir=.git -- "$PF_SANITY_FORBIDDEN" "$ROOT" 2>/dev/null | grep -q .; then
    bad "PF_SANITY_FORBIDDEN matched — private identifier present in repo"
  else
    ok "PF_SANITY_FORBIDDEN pattern absent"
  fi
else
  ok "no PF_SANITY_FORBIDDEN override (optional private-pattern guard)"
fi

# 5e. generated artifacts must not be committed
for p in config/config.yaml config/keys build .cache-subscription; do
  [ -e "$ROOT/$p" ] && bad "generated artifact present in repo: $p" || ok "absent $p"
done

# 5f. .gitignore covers the generated paths
for p in 'config/config.yaml' 'config/keys/' 'build/'; do
  grep -qxF -- "$p" "$ROOT/.gitignore" 2>/dev/null && ok ".gitignore covers $p" \
    || warn ".gitignore does not list $p"
done

# 5g. secret-looking literal assignments (placeholders excluded)
leaks=$(grep -rnEi --exclude-dir=.git \
  '(password|passwd|secret|api[_-]?key|token)[[:space:]]*[:=][[:space:]]*["'"'"']?[A-Za-z0-9._-]{12,}' "$ROOT" 2>/dev/null \
  | grep -viE 'change-me|placeholder|@@[A-Z_]+@@|<SECRET|\$[A-Z_]+|%s' || true)
[ -z "$leaks" ] && ok "no hardcoded credential literals" \
  || warn "possible hardcoded credential(s): $(printf '%s' "$leaks" | head -3 | cut -c1-100 | tr '\n' ' ')"

# ------------------------------------------------------------------ summary
printf '\nsanity summary: %d PASS, %d WARN, %d FAIL\n' "$PASS" "$WARN" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
  printf 'RESULT: FAIL\n'; exit 1
fi
[ "$WARN" -gt 0 ] && printf 'RESULT: PASS (with %d warning(s))\n' "$WARN" || printf 'RESULT: PASS\n'
exit 0
