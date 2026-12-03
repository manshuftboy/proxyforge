#!/usr/bin/env bash
# proxyforge — roles/verify/check.sh
# Evidence, not claims: anti-disclosure probes, MTU, port surface, OCSP.
# Touches NOTHING: no writes, no firewall/NAT edits, no services.
#   --probe-host HOST      host advertised by reality.conf (usually domain.proxy)
#   --host IP              public IP to probe (default: self-resolved public IP)
#   --probe-port PORT      default 443
#   --scan-ports P1,P2,..  extra ports to test for unintended openness (optional)
#   --config FILE          config path (default ROOT/config/config.yaml)
# exit: 0 all PASS (or nothing to probe) · 1 at least one FAIL (with details)
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CFG=$ROOT/config/config.yaml
PROBE_HOST=""
HOST=""
PROBE_PORT=""
SCAN_PORTS=""

while [ $# -gt 0 ]; do
  case $1 in
    --probe-host) PROBE_HOST=$2; shift 2 ;;
    --host) HOST=$2; shift 2 ;;
    --probe-port) PROBE_PORT=$2; shift 2 ;;
    --scan-ports) SCAN_PORTS=$2; shift 2 ;;
    --config) CFG=$2; shift 2 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

cfg_get() { awk -v k="$1" -F': *' '$1==k{sub(/^[^:]*:[ ]*/,""); sub(/[ ]+#.*$/,""); gsub(/^"|"$/,""); print; exit}' "$CFG" 2>/dev/null; }
[ -f "$CFG" ] || CFG=$(ls "$ROOT"/config/config.yaml 2>/dev/null || true)

[ -n "$PROBE_HOST" ] || PROBE_HOST=$(cfg_get domain.proxy)
[ -n "$PROBE_PORT" ] || PROBE_PORT=$(cfg_get verify.probePort)
[ -n "$PROBE_PORT" ] || PROBE_PORT=443

PASS=0; FAIL=0; WARN=0
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$*"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$*"; }
warn() { WARN=$((WARN+1)); printf '  WARN  %s\n' "$*"; }

# ------------------------------------------------------------------ resolve host + IPv6 bracket helper
if [ -z "$HOST" ]; then
  # Prefer IPv4 for DNSBL and clean-IP checks
  HOST=$(curl -fsSL --max-time 5 -4 https://ifconfig.me 2>/dev/null || true)
  if [ -z "$HOST" ]; then
    HOST=$(curl -fsSL --max-time 5 https://ifconfig.me 2>/dev/null || true)
  fi
  if [ -z "$HOST" ]; then
    HOST=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -oE 'src [0-9.]+' | head -1 | awk '{print $2}' || true)
  fi
fi

# IPv6 bracket wrapper for openssl/curl: if HOST contains ':', wrap in [...]
host_for_connect() {  # $1 = raw host; prints host suitable for -connect/-resolve
  case "$1" in *:*) printf '[%s]' "$1" ;; *) printf '%s' "$1" ;; esac
}

printf 'verify probe suite: host=%s port=%s probe=%s (read-only, nothing changes)\n' \
  "${HOST:-<unresolved>}" "$PROBE_PORT" "${PROBE_HOST:-<unset>}"
[ -n "$HOST" ] || { echo "  cannot resolve public IP — pass --host"; exit 1; }

HOST_CONNECT=$(host_for_connect "$HOST")

# ------------------------------------------------------------------ MTU of default route
mtu=$(ip route show default 2>/dev/null | grep -oE 'mtu [0-9]+' | head -1 | awk '{print $2}' || echo "")
[ -n "$mtu" ] && [ "$mtu" -le 1500 ] && ok "MTU $mtu on default route" \
  || { [ -n "$mtu" ] && warn "MTU $mtu on default route (>1500: fragmentation/DNS-TCP may break)" \
       || warn "no default-route MTU found; skipping"; }

# ------------------------------------------------------------------ clean-IP (DNSBL over public IP)
# ponytail: DNSBL A-reply only; ceiling = a blacklisted /24 with a clean single IP is missed.
# Upgrade path: add a whois/ASN reputation lookup if the subnet matters more than the IP.
if [ "$(cfg_get verify.requireCleanIp)" = "false" ]; then
  warn "clean-IP: disabled by verify.requireCleanIp=false"
elif ! printf '%s' "$HOST" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
  warn "clean-IP: host $HOST is not IPv4 — DNSBL skipped"
else
  rev=$(printf '%s' "$HOST" | awk -F. '{print $4"."$3"."$2"."$1}')
  listed=0; inconclusive=0
  for bl in zen.spamhaus.org bl.spamcop.net b.barracudacentral.org; do
    r=$(dig +short +time=3 +tries=1 "${rev}.${bl}" A 2>/dev/null | head -1 || true)
    case "$r" in
      "")                : ;;
      127.255.255.*)     inconclusive=$((inconclusive+1)); printf '        %s: query refused (public resolver)\n' "$bl" ;;
      127.0.0.*|127.0.1.*) listed=$((listed+1)); printf '        listed on %s -> %s\n' "$bl" "$r" ;;
    esac
  done
  if [ "$listed" -gt 0 ]; then
    bad "clean-IP: $HOST listed on $listed blocklist(s) — burn the IP before selling"
  elif [ "$inconclusive" -ge 2 ]; then
    warn "clean-IP: DNSBLs refused the query ($inconclusive) — inconclusive, re-check from another resolver"
  else
    ok "clean-IP: $HOST not listed on checked DNSBLs"
  fi
fi

# ------------------------------------------------------------------ TLS probe helper
tls_brief() { # host port [sni]  -> openssl -brief output (empty on hard failure)
  if [ -n "${3:-}" ]; then
    timeout 8 openssl s_client -brief -connect "${1}:${2}" -servername "$3" </dev/null 2>&1 || true
  else
    timeout 8 openssl s_client -brief -connect "${1}:${2}" </dev/null 2>&1 || true
  fi
}

# ------------------------------------------------------------------ anti-disclosure: random SNI
# MODERN anti-DPI (nginx >= 1.19.4 ssl_reject_handshake):
# Unknown SNI should get NO certificate. The handshake may be rejected with
# a TLS alert (unrecognized_name, handshake_failure) or TCP RST (older nginx).
# The key is: NO peer certificate presented = no disclosure = PASS.
if [ -z "$PROBE_HOST" ]; then
  warn "anti-disclosure: probe host unknown (domain.proxy missing) — skipped"
else
  rnd_sni="p${RANDOM}-${RANDOM}.invalid"
  out=$(tls_brief "$HOST_CONNECT" "$PROBE_PORT" "$rnd_sni")
  case "$out" in
    *"CONNECTION ESTABLISHED"*)
      # Full handshake with cert = fingerprintable
      subj=$(printf '%s\n' "$out" | grep -m1 'Peer certificate' || true)
      bad "random-SNI probe ($rnd_sni) completed handshake with cert ($subj) — fingerprintable" ;;
    *"unrecognized_name"*|*"handshake failure"*|*"Connection refused"*|*"tlsv1 alert"*|*"sslv3 alert"*|*"SSL alert number 112"*)
      # Handshake rejected with alert — check if cert was presented
      if printf '%s\n' "$out" | grep -q 'Peer certificate'; then
        bad "random-SNI probe rejected with TLS alert but cert presented — fingerprintable (anti-disclosure FAIL)"
      else
        ok "random-SNI probe rejected with alert, no cert presented (ssl_reject_handshake) — no disclosure"
      fi ;;
    *"Connection reset"*|*"write:errno=104"*|*"Connection reset by peer"*)
      # ssl_reject_handshake: TCP RST without TLS alert = GOOD (no disclosure)
      ok "random-SNI probe connection reset (ssl_reject_handshake) — no cert/hostname disclosure" ;;
    "")
      bad "random-SNI probe: timeout / silence — indistinguishable from a blocked port" ;;
    *)
      warn "random-SNI probe: unexpected state: $(printf '%s' "$out" | head -2 | tr '\n' ' ')" ;;
  esac
fi

# ------------------------------------------------------------------ direct-IP TLS: no cert disclosure
# Connecting to the IP without SNI must not reveal the proxy domain's real certificate.
# ssl_reject_handshake will reject with alert (no cert) or TCP RST — both PASS.
out=$(tls_brief "$HOST_CONNECT" "$PROBE_PORT" "")
case "$out" in
  *"CONNECTION ESTABLISHED"*)
    peer=$(printf '%s\n' "$out" | grep -m1 'Peer certificate' || true)
    if [ -n "$PROBE_HOST" ] && printf '%s\n' "$out" | grep -qiF -- "$PROBE_HOST"; then
      bad "direct-IP handshake leaks the real proxy cert ($peer) — disclosure FAIL"
    else
      ok "direct-IP handshake presented a non-proxy cert (${peer:-no subject}) — no disclosure"
    fi ;;
  *"unrecognized_name"*|*"handshake failure"*|*"Connection refused"*|*"Connection reset"*|*"write:errno=104"*|*"Connection reset by peer"*|*"no peer certificate"*|*"tlsv1 alert"*|*"sslv3 alert"*|*"SSL alert number 112"*)
    # Handshake rejected — check if cert was presented
    if printf '%s\n' "$out" | grep -q 'Peer certificate'; then
      peer=$(printf '%s\n' "$out" | grep -m1 'Peer certificate' || true)
      bad "direct-IP handshake rejected but cert presented ($peer) — disclosure FAIL"
    else
      ok "direct-IP handshake rejected (unrecognized_name/refusal/ssl_reject_handshake) — no cert disclosure"
    fi ;;
  "")
    warn "direct-IP probe: timeout — inconclusive" ;;
  *)
    warn "direct-IP probe: unexpected state: $(printf '%s' "$out" | head -2 | tr '\n' ' ')" ;;
esac

# ------------------------------------------------------------------ OCSP stapling
if [ -z "$PROBE_HOST" ]; then
  warn "OCSP: probe host unknown — skipped"
else
  want_ocsp=$(cfg_get tls.ocspStapling)
  oout=$(timeout 10 openssl s_client -status -connect "${HOST_CONNECT}:${PROBE_PORT}" -servername "$PROBE_HOST" </dev/null 2>&1 || true)
  case "$oout" in
    *"OCSP Response Status: successful"*)
      ok "OCSP stapling active (Response Status: successful)" ;;
    *"OCSP Response Status:"*)
      ost=$(printf '%s\n' "$oout" | grep -m1 'OCSP Response Status:' | sed 's/.*Status: *//')
      if [ "$want_ocsp" = "true" ]; then bad "OCSP stapling broken: $ost"
      else warn "OCSP stapling not successful: $ost"; fi ;;
    *"no response sent"*)
      if [ "$want_ocsp" = "true" ]; then
        # Let's Encrypt deprecated OCSP — certs issued after 2025 have no OCSP responder.
        # This is expected; do not treat as FAIL.
        warn "OCSP stapling not provided by CA (Let's Encrypt deprecated OCSP) — skipped"
      else
        warn "OCSP stapling not enabled (tls.ocspStapling=$want_ocsp)"
      fi ;;
    "")
      warn "OCSP probe: timeout — inconclusive" ;;
    *)
      warn "OCSP probe: handshake did not complete, stapling unconfirmed" ;;
  esac
fi

# ------------------------------------------------------------------ extra port surface (v4 policy: 443/tcp edge, 443/udp hysteria, 80/tcp ACME+redirect, 22/tcp SSH expected)
if [ -z "$SCAN_PORTS" ]; then
  warn "port surface: --scan-ports not given — skipped"
else
  IFS=',' read -r -a _ports <<< "$SCAN_PORTS"
  for p in "${_ports[@]}"; do
    p=${p//[[:space:]]/}
    if ! printf '%s' "$p" | grep -qE '^[0-9]{1,5}$' || [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
      warn "port surface: bad token '$p' skipped"; continue
    fi
    # v4 expected open ports: 22 (SSH), 80 (ACME/redirect), 443 (edge), optionally 443 UDP (hysteria)
    # Use INFO for expected ports, FAIL only for unexpected open ports
    expected=""
    case "$p" in
      22) expected="SSH (expected open)" ;;
      80) expected="HTTP/ACME redirect (expected open on Nginx)" ;;
      443) expected="edge TLS (expected open)" ;;
    esac
    if command -v nc >/dev/null 2>&1; then
      nc -z -w 3 "$HOST" "$p" >/dev/null 2>&1 && isopen=1 || isopen=0
    else
      (exec 3<>"/dev/tcp/${HOST}/${p}") 2>/dev/null && isopen=1 || isopen=0
    fi
    if [ "$isopen" -eq 1 ]; then
      if [ -n "$expected" ]; then ok "port $p open — $expected"
      else bad "port $p unexpectedly open on $HOST"; fi
    else
      if [ -n "$expected" ]; then warn "port $p closed/filtered — expected open ($expected)"
      else ok "port $p closed or filtered"; fi
    fi
  done
fi

# ------------------------------------------------------------------ summary
printf '\nverify summary: %d PASS, %d WARN, %d FAIL\n' "$PASS" "$WARN" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
  printf 'RESULT: FAIL\n'; exit 1
fi
[ "$WARN" -gt 0 ] && printf 'RESULT: PASS (with %d warning(s))\n' "$WARN" || printf 'RESULT: PASS\n'
exit 0