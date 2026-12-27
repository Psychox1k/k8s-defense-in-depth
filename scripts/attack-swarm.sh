set -u

NAMESPACE="${NAMESPACE:-defense-lab}"
REQUESTS="${REQUESTS:-6}"

pods=$(kubectl -n "$NAMESPACE" get pods -l app=attacker -o jsonpath='{.items[*].metadata.name}')
echo "Attacking from: $pods"
echo

for pod in $pods; do
  (
    codes=""
    for i in $(seq "$REQUESTS"); do
      code=$(kubectl -n "$NAMESPACE" exec "$pod" -- curl -s -o /dev/null -w '%{http_code}' \
        --max-time 5 -G http://waf/rest/products/search --data-urlencode "q=' OR 1=1--" 2>/dev/null)
      codes="$codes ${code:-000}"
      sleep 2
    done
    echo "$pod:$codes"
  ) &
done
wait