#!/usr/bin/env bash
set -euo pipefail

MAX_STALE="${HEALTH_MAX_STALE:-180}"

ip link show wg0 >/dev/null 2>&1
ip route show default | grep -q 'dev wg0'

latest_hs="$(wg show wg0 latest-handshakes 2>/dev/null | awk 'NR==1{print $2}')"
[[ -n "$latest_hs" && "$latest_hs" -gt 0 ]]

now_ts="$(date +%s)"
(( now_ts - latest_hs <= MAX_STALE ))
