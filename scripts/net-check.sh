#!/usr/bin/env bash
# Can a sensor on the node see pod-to-pod traffic? (needed before installing Suricata)
#
# Starts a temporary pod in the node's network, runs tcpdump on one interface, sends a few
# requests from the attacker pod and prints the packets with pod names instead of IPs.
#
#   bash scripts/net-check.sh          listen on cni0, the bridge that connects the pods
#   IFACE=any bash scripts/net-check.sh
set -euo pipefail

NAMESPACE="${NAMESPACE:-defense-lab}"
IFACE="${IFACE:-cni0}"
# 10.42.0.1 is the node itself: kubelet health checks, not interesting here
FILTER="(tcp port 8080 or tcp port 3000) and not host 10.42.0.1"

node=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
sniffer=$(kubectl -n default debug "node/$node" --profile=sysadmin --image=nicolaka/netshoot \
  -- timeout 40 tcpdump -lni "$IFACE" -c 40 "$FILTER" 2>&1 | grep -o 'node-debugger-[a-z0-9-]*' | head -1)
trap 'kubectl -n default delete pod "$sniffer" --wait=false >/dev/null 2>&1' EXIT

echo "Listening on $IFACE of $node ..."
kubectl -n default wait --for=condition=Ready "pod/$sniffer" --timeout=90s >/dev/null
sleep 3

from_attacker() {
  kubectl -n "$NAMESPACE" exec deploy/attacker -- \
    curl -s -o /dev/null -m 3 -w '%{http_code}' "$1" 2>/dev/null || true
}
echo "attacker -> waf:            HTTP $(from_attacker http://waf/)"
echo "attacker -> juiceshop:3000: HTTP $(from_attacker http://juiceshop:3000/)  (000 = blocked by NetworkPolicy)"
sleep 3

names=$(kubectl -n "$NAMESPACE" get pods \
  -o jsonpath='{range .items[*]}{.status.podIP}{" "}{.metadata.labels.app}{"\n"}{end}')
packets=$(kubectl -n default logs "$sniffer" | grep ' IP ' || true)
while read -r ip app; do
  [ -n "$ip" ] && packets="${packets//$ip./$app:}"
done <<< "$names"

echo
if [ -z "$packets" ]; then
  echo "No pod-to-pod packets on $IFACE."
else
  echo "$packets" | cut -c1-110
fi
