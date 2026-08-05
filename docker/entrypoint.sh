#!/usr/bin/env bash
set -euo pipefail

WG_CONFIG="${WG_CONFIG:-/config/wireguard/wg0.conf}"
WEBUI_PORT="${WEBUI_PORT:-8080}"
HEALTH_MAX_STALE="${HEALTH_MAX_STALE:-180}"
MONITOR_INTERVAL="${MONITOR_INTERVAL:-20}"

log() {
  printf '[entrypoint] %s\n' "$*"
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    log "Missing required command: $1"
    exit 1
  }
}

require_cmd ip
require_cmd iptables
require_cmd wg
require_cmd wg-quick
require_cmd qbittorrent-nox

if [[ ! -f "$WG_CONFIG" ]]; then
  log "WireGuard config not found at $WG_CONFIG"
  exit 1
fi

mkdir -p /downloads /config

# Read endpoint and DNS from wg config.
WG_ENDPOINT_RAW="$(awk -F'=' '/^[[:space:]]*Endpoint[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' "$WG_CONFIG")"
WG_DNS_RAW="$(awk -F'=' '/^[[:space:]]*DNS[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' "$WG_CONFIG")"

if [[ -z "$WG_ENDPOINT_RAW" ]]; then
  log "No Endpoint found in $WG_CONFIG"
  exit 1
fi

WG_ENDPOINT_HOST="${WG_ENDPOINT_RAW%:*}"
WG_ENDPOINT_PORT="${WG_ENDPOINT_RAW##*:}"

if [[ -z "$WG_ENDPOINT_HOST" || -z "$WG_ENDPOINT_PORT" ]]; then
  log "Invalid Endpoint format in $WG_CONFIG (expected host:port)"
  exit 1
fi

if [[ "$WG_ENDPOINT_HOST" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  WG_ENDPOINT_IP="$WG_ENDPOINT_HOST"
else
  WG_ENDPOINT_IP="$(dig +short A "$WG_ENDPOINT_HOST" | awk 'NR==1{print $1}')"
fi

if [[ -z "$WG_ENDPOINT_IP" ]]; then
  log "Unable to resolve Endpoint host: $WG_ENDPOINT_HOST"
  exit 1
fi

WAN_IF="$(ip route show default | awk 'NR==1{print $5}')"
if [[ -z "$WAN_IF" ]]; then
  log "Unable to detect default network interface"
  exit 1
fi

cleanup() {
  log "Shutting down WireGuard"
  wg-quick down wg0 >/dev/null 2>&1 || true
}
trap cleanup EXIT

log "Applying firewall kill-switch"
iptables -F
iptables -X
iptables -t nat -F
iptables -t mangle -F
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP

iptables -A INPUT -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT

iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# Allow Docker-published qBittorrent Web UI traffic to enter.
iptables -A INPUT -i "$WAN_IF" -p tcp --dport "$WEBUI_PORT" -j ACCEPT

# Allow only WireGuard control traffic over WAN before tunnel is established.
iptables -A OUTPUT -o "$WAN_IF" -p udp -d "$WG_ENDPOINT_IP" --dport "$WG_ENDPOINT_PORT" -j ACCEPT

log "Starting WireGuard tunnel"
wg-quick up wg0 >/dev/null

iptables -A INPUT -i wg0 -j ACCEPT
iptables -A OUTPUT -o wg0 -j ACCEPT

if [[ -n "$WG_DNS_RAW" ]]; then
  log "Applying WireGuard DNS to resolv.conf"
  : > /etc/resolv.conf
  IFS=',' read -ra DNS_SERVERS <<< "$WG_DNS_RAW"
  for dns_server in "${DNS_SERVERS[@]}"; do
    [[ -n "$dns_server" ]] && echo "nameserver $dns_server" >> /etc/resolv.conf
  done
  chmod 444 /etc/resolv.conf || true
fi

log "Waiting for initial WireGuard handshake"
start_ts="$(date +%s)"
while true; do
  latest_hs="$(wg show wg0 latest-handshakes 2>/dev/null | awk 'NR==1{print $2}')"
  now_ts="$(date +%s)"

  if [[ -n "$latest_hs" && "$latest_hs" -gt 0 ]]; then
    break
  fi

  if (( now_ts - start_ts > 45 )); then
    log "WireGuard did not handshake in time, exiting"
    exit 1
  fi

  sleep 2
done

log "Starting qBittorrent"
qbittorrent-nox --profile=/config --webui-port="$WEBUI_PORT" &
QBT_PID=$!

monitor_vpn() {
  while true; do
    sleep "$MONITOR_INTERVAL"

    if ! ip link show wg0 >/dev/null 2>&1; then
      log "wg0 interface disappeared, terminating container"
      kill "$QBT_PID" >/dev/null 2>&1 || true
      exit 1
    fi

    latest_hs="$(wg show wg0 latest-handshakes 2>/dev/null | awk 'NR==1{print $2}')"
    now_ts="$(date +%s)"

    if [[ -z "$latest_hs" || "$latest_hs" -eq 0 ]]; then
      log "No WireGuard handshake detected, terminating container"
      kill "$QBT_PID" >/dev/null 2>&1 || true
      exit 1
    fi

    if (( now_ts - latest_hs > HEALTH_MAX_STALE )); then
      log "WireGuard handshake is stale (> ${HEALTH_MAX_STALE}s), terminating container"
      kill "$QBT_PID" >/dev/null 2>&1 || true
      exit 1
    fi

    if ! ip route show default | grep -q 'dev wg0'; then
      log "Default route is no longer wg0, terminating container"
      kill "$QBT_PID" >/dev/null 2>&1 || true
      exit 1
    fi
  done
}

monitor_vpn &
MONITOR_PID=$!

wait "$QBT_PID"
QBT_EXIT=$?

kill "$MONITOR_PID" >/dev/null 2>&1 || true
wait "$MONITOR_PID" 2>/dev/null || true

exit "$QBT_EXIT"
