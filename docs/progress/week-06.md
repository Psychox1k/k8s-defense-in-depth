# Week 6 (stages 2.1 Falco and 4.2 response prototype, branches `feat/falco`, `feat/responder`)

## Done
- Falco from the official Helm chart (9.2.2, Falco 0.45.2), modern eBPF driver, JSON output;
  `make falco-up`, `make falco-down`, `make falco-alerts`
- Local cluster reduced to one node (see "Problems")
- `quarantine` NetworkPolicy: a pod labelled `quarantine=true` loses all traffic, incoming and outgoing
- Response prototype `responder/responder.py` (Python standard library only, runs on the Mac):
  every 5 s it asks Loki how many requests the WAF blocked (403, 429) per client IP in the last minute;
  at 3 or more it finds the pod with that IP and puts the quarantine label on it
- Telegram notification with a link to the Grafana dashboard, one message per cycle for all isolated pods
- `make attack-swarm N=3`: the same attack from several attacker pods at once

## Results

| Scenario | Detected by | Result |
|---|---|---|
| Shell in the WAF container (`kubectl exec`) | Falco, "Terminal shell in container", MITRE T1059 | alert with pod name and command |
| Repeated SQL injection from one pod | WAF, then responder | 403, then 000: pod isolated |
| The same from several pods (`make attack-swarm`) | WAF, then responder | every pod isolated, one Telegram message |

Time from the attack to isolation: about 5-15 s (observed by hand, not measured yet).

## Problems and how they were solved
- With two k3d nodes Falco reported the shell but without pod and namespace names. The k3d nodes share one
  kernel: Falco on one node saw the process of a pod running on the other and asked the wrong containerd
  for its name. Fixed by using a single node, which also matches the AWS plan.
- The WAF crash-looped after a cluster restart: nginx resolves the backend name at startup, and CoreDNS
  was not ready yet. Fixed with `rollout restart`.
- A distributed attack sent one Telegram message per pod (alert fatigue). Pods are still isolated
  immediately, but the notifications of one cycle are grouped.
- Several responder processes running at the same time sent duplicate alerts.

## Limitations
- The responder reacts only to WAF events. Falco alerts are not in Loki yet and trigger no response.
- The responder runs outside the cluster with the kubeconfig of the administrator. It needs its own
  ServiceAccount with minimal permissions.
- The responder remembers handled IP addresses until it is restarted: after `make responder-reset` the same
  pod is not isolated again.
- The quarantine label belongs to the pod, not to its Deployment: if the pod is deleted, the replacement
  starts without the label.
- Falco's TOCTOU mitigation does not attach on the OrbStack kernel (missing tracepoints); detection works.

## Next
- Falco alerts to Loki and Grafana through Alloy, then a response to "Terminal shell in container"
- Responder inside the cluster: image, ServiceAccount, RBAC, Secret
