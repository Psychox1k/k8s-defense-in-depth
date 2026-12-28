# Week 8 (stage 4 automatic response, branch `feat/responder-falco`)

## Done
- The responder reacts to two layers: WAF blocks (3 or more in a minute from one IP) and
  Falco "Terminal shell in container"
- Response policy: lab pods are isolated; the WAF and pods outside the lab only raise an alert
- The responder runs in the cluster (`make responder-up`, namespace `response`) and calls the Kubernetes API
  directly, without kubectl; `make responder-local` runs the same code on the Mac for debugging
- `make lab-up` starts the whole lab; `make status` shows all namespaces and the policies
- `make up` applies the NetworkPolicies

## Security of the responder itself
- ServiceAccount with a Role in `defense-lab` only: list and patch pods, nothing else
- Runs as non-root, read-only file system, no Linux capabilities, incoming traffic denied
- Telegram token in a Kubernetes Secret created from `.env`, never in git
- One replica with the `Recreate` strategy, so two instances never send duplicate alerts

## Results

| Scenario | Detected by | Reaction |
|---|---|---|
| Shell in the WAF container | Falco | alert only |
| Shell in the attacker container | Falco | isolated, requests to the WAF end with 000 |
| SQL injection from 3 pods (`make attack-swarm N=3`) | WAF | all 3 isolated in one cycle |

## Problems and how they were solved
- The first version remembered handled sources until a restart, so a pod released with
  `make responder-reset` was never isolated again. Now a source is ignored only for 90 s
  (longer than the 1 minute query window, so old events do not trigger a second isolation).
- `make up` did not apply the NetworkPolicies. In a new cluster the WAF bypass would be open and the
  quarantine label would have no effect.

## Limitations
- Availability against security: an attacker with a shell in the WAF is reported, not cut off.
- RBAC cannot limit `patch` to labels, so the permission is wider than the responder needs.
- The label is on the pod: a pod deleted and recreated by its Deployment starts without quarantine.
- The responder has no health check beyond "the process is running".

## Next
- Stage 3.3a Suricata
