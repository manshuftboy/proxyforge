#!/usr/bin/env bash
# proxyforge — scripts/status.sh
# Read-only stack summary: services, listeners, rendered state.
# Changes NOTHING: no writes, no systemctl start/stop, no firewall/NAT, no restarts.
#   --config FILE   config path (default ROOT/config/config.yaml)
# exit: 0 all up, or nothing installed · 1 degraded / :443 ownership violation
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
CFG=$ROOT/config/config.yaml

while [ $# -gt 0 ]; do
  case $1 in
    --config) CFG=$2; shift 2 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

cfg_get() { awk -v k="$1" -F': *' '$1==k{sub(/^[^:]*:[ ]*/,""); sub(/[ ]+#.*$/,""); gsub(/^"|"$/,""); print; exit}' "$CFG" 2>/dev/null || true; }
val_or() { local v; v=$(cfg_get "$1"); printf '%s' "${v:-$2}"; }

EDGE_PORT=$(val_or edge.listenPort 443)
P_REALITY=$(val_or port.reality 9443)
P_MASQ=$(val_or port.masq 8443)
P_XHTTP=$(val_or port.xhttp 9444)
P_HY=$(val_or hysteria.listenPort 443)
PANEL_ON=$(val_or panel.enabled false)
P_PANEL=$(val_or panel.port 2053)
P_SUBPORT=$(val_or panel.subPort 2096)

UP=0; DOWN=0; OWNER_BAD=0; BIND_BAD=0

printf 'proxyforge status — %s\n' "$ROOT"
printf 'config: %s\n' "$([ -f "$CFG" ] && echo "$CFG" || echo "<missing>")"

# ------------------------------------------------------------------ services
printf '\n-- services --\n'
if ! command -v systemctl >/dev/null 2>&1; then
  printf '  n/a    systemctl unavailable (container?) — service state unknown\n'
else
  if [ "$PANEL_ON" = "true" ]; then
    UNITS="x-ui:panel-3xui nginx:edge"
  else
    UNITS="proxyforge-xray:xray nginx:edge"
  fi
  # hysteria unit only if enabled in config
  HY_ON=$(val_or hysteria.enabled false)
  if [ "$HY_ON" = "true" ]; then
    UNITS="proxyforge-hysteria:hysteria $UNITS"
  fi
  for pair in $UNITS; do
    u=${pair%%:*}; label=${pair##*:}
    if ! systemctl cat "$u" >/dev/null 2>&1; then
      printf '  absent %-20s %s role not installed\n' "$u" "$label"
      DOWN=$((DOWN+1)); continue
    fi
    st=$(systemctl is-active "$u" 2>/dev/null || true)
    if [ "$st" = "active" ]; then
      printf '  up     %-20s %s\n' "$u" "$label"
      UP=$((UP+1))
    else
      printf '  down   %-20s %s (state: %s)\n' "$u" "$label" "${st:-unknown}"
      DOWN=$((DOWN+1))
    fi
  done
fi

# ------------------------------------------------------------------ listeners
port_row() { # proto port label
  local proto=$1 p=$2 label=$3 hits procs
  if [ "$proto" = "tcp" ]; then
    hits=$(ss -Hltnp "sport = :$p" 2>/dev/null || true)
  else
    hits=$(ss -Hlunp "sport = :$p" 2>/dev/null || true)
  fi
  if [ -n "$hits" ]; then
    procs=$(printf '%s\n' "$hits" | grep -oE 'users:\(\("[^"]+"' | sed 's/.*"//' | sort -u | tr '\n' ',' | sed 's/,$//' || true)
    printf '  open   %-4s %-5s %-28s%s\n' "$proto" "$p" "$label" "${procs:+ ($procs)}"
  else
    printf '  closed %-4s %-5s %s\n' "$proto" "$p" "$label"
  fi
}

bind_guard() { # port label — the panel must never listen off loopback
  local p=$1 label=$2 addrs a bad=""
  addrs=$(ss -Hltn "sport = :$p" 2>/dev/null | awk '{print $4}' || true)
  if [ -z "$addrs" ]; then
    printf '  n/a    %-5s %s not listening\n' "$p" "$label"
    return 0
  fi
  for a in $addrs; do
    case $a in
      127.0.0.1:$p|"[::1]:$p"|"[::ffff:127.0.0.1]:$p") ;;
      *) bad="$bad $a" ;;
    esac
  done
  if [ -n "$bad" ]; then
    printf '  EXPOSED %-5s %-28s bound to%s (must be 127.0.0.1 only)\n' "$p" "$label" "$bad"
    BIND_BAD=1
  else
    printf '  ok     %-5s %-28s loopback only\n' "$p" "$label"
  fi
}

printf '\n-- listeners --\n'
if command -v ss >/dev/null 2>&1; then
  port_row tcp "$EDGE_PORT" "edge (only :443 owner)"
  port_row tcp "$P_MASQ" "nginx masquerade (loopback)"
  if [ "$PANEL_ON" = "true" ]; then
    port_row tcp "$P_PANEL" "panel web (loopback only)"
    port_row tcp "$P_SUBPORT" "panel sub (loopback only)"
  else
    port_row tcp "$P_REALITY" "xray REALITY (loopback)"
    port_row tcp "$P_XHTTP" "xray XHTTP (loopback)"
  fi
  HY_ON=$(val_or hysteria.enabled false)
  if [ "$HY_ON" = "true" ]; then
    port_row udp "$P_HY" "hysteria2 (QUIC)"
  fi
  if [ "$PANEL_ON" = "true" ]; then
    bind_guard "$P_PANEL" "panel.port"
    bind_guard "$P_SUBPORT" "panel.subPort"
  fi
else
  printf '  n/a    ss unavailable — listener check skipped\n'
fi

# ------------------------------------------------------------------ :443 ownership (ARCHITECTURE §4 rule)
printf '\n-- :443 ownership --\n'
if command -v ss >/dev/null 2>&1; then
  socks=$(ss -Hltn "sport = :443" 2>/dev/null | grep -c . || true)
  owners=$(ss -Hltnp "sport = :443" 2>/dev/null | grep -oE 'users:\(\("[^"]+"' | sed 's/.*"//' | sort -u || true)
  n=$(printf '%s\n' "$owners" | grep -c . || true)
  if [ "${socks:-0}" -eq 0 ]; then
    printf '  none   nobody listening on :443 (fail-closed — expected if edge is down)\n'
  elif [ "$n" -eq 0 ]; then
    printf '  open   %s socket(s) on :443, owner not readable (other netns?) — single ownership unproven\n' "$socks"
  elif [ "$n" -eq 1 ]; then
    printf '  ok     single owner: %s\n' "$owners"
  else
    printf '  VIOLATION %s processes own :443 -> %s\n' "$n" "$(printf '%s' "$owners" | tr '\n' ' ')"
    OWNER_BAD=1
  fi
else
  printf '  n/a    ss unavailable\n'
fi

# ------------------------------------------------------------------ rendered state
printf '\n-- rendered state --\n'
[ -f "$CFG" ] && printf '  config   present\n' || printf '  config   missing (run scripts/bootstrap.sh)\n'
[ -d "$ROOT/config/keys" ] && printf '  keys     present (%s file(s))\n' "$(find "$ROOT/config/keys" -type f | wc -l)" \
  || printf '  keys     missing (run scripts/bootstrap.sh)\n'
[ -d "$ROOT/build" ] && printf '  build    rendered (%s file(s))\n' "$(find "$ROOT/build" -type f | wc -l)" \
  || printf '  build    not rendered (run scripts/render.sh)\n'

# ------------------------------------------------------------------ verdict
printf '\n-- verdict --\n'
if [ "$OWNER_BAD" -eq 1 ]; then
  printf '  DEGRADED: more than one process owns :443 — violates edge ownership (§4)\n'
  exit 1
fi
if [ "$BIND_BAD" -eq 1 ]; then
  printf '  DEGRADED: a panel port is listening off loopback — it must be 127.0.0.1 only\n'
  exit 1
fi
if [ "$UP" -eq 0 ]; then
  printf '  NOT INSTALLED: no proxyforge service is running (%d absent/down)\n' "$DOWN"
  exit 0
fi
if [ "$DOWN" -gt 0 ]; then
  printf '  DEGRADED: %d service(s) up, %d down\n' "$UP" "$DOWN"
  exit 1
fi
printf '  OK: %d service(s) up (%s mode)\n' "$UP" \
  "$([ "$PANEL_ON" = "true" ] && echo panel || echo no-panel)"
exit 0
