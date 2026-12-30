#!/usr/bin/env bash
# Network attacks from the attacker pod: a port scan and an attempt to bypass the WAF.
# The WAF sees neither of them, Suricata sees both. Lab use only, targets are the lab's own pods.
set -euo pipefail

NAMESPACE="${NAMESPACE:-defense-lab}"

pod_ip() { kubectl -n "$NAMESPACE" get pod -l "app=$1" -o jsonpath='{.items[0].status.podIP}'; }
from_attacker() { kubectl -n "$NAMESPACE" exec deploy/attacker -- curl -s -o /dev/null "$@" 2>/dev/null || true; }

waf=$(pod_ip waf)
app=$(pod_ip juiceshop)

echo "1. Bypass: attacker -> juiceshop:3000 without the WAF"
echo "   HTTP $(from_attacker -m 3 -w '%{http_code}' "http://$app:3000/")  (000 = rejected by NetworkPolicy)"

echo "2. Port scan: ports 20-60 of waf ($waf) and juiceshop ($app)"
for ip in "$waf" "$app"; do
  from_attacker -Z --connect-timeout 1 -m 15 "http://$ip:[20-60]/"
done

echo "Done. See the alerts: make suricata-alerts, or the Grafana dashboard."
