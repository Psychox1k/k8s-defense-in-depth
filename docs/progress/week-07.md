# Week 7 (stage 2.1 Falco events in Loki and Grafana, branch `feat/falco-logs`)

## Done
- Alloy reads the Falco logs: Role and RoleBinding in the `falco` namespace (`k8s/falco/alloy-access.yaml`,
  pods and pods/log only, applied by `make falco-up`)
- Falco alerts are labelled `log_type="runtime"` in Loki; other Falco output stays `log_type="app"`,
  logs of the `falcoctl` helper containers are dropped
- Grafana dashboard renamed to "Security overview (WAF + Falco)", new panel with Falco alerts
- Falco exception for Alloy (see "Problems")

## Results

| Check | Result |
|---|---|
| Alloy may read pod logs in `falco` (`kubectl auth can-i`) | yes |
| Alloy may read secrets in `falco` | no |
| Shell in the WAF container | "Terminal shell in container" in Loki, with pod name and command |
| Alloy restarted after the exception was added | no new "Contact K8S API Server From Container" alert |

## Problems and how they were solved
- **False positive.** Falco reported "Contact K8S API Server From Container" for Alloy, which reads pod logs
  through the API server. The rule is useful (a compromised pod talking to the API is a bad sign), so it stays
  on, with an exception only for the `alloy` process in the `monitoring` namespace. The same approach as the
  CRS rule 920420 exclusion in the WAF.
- **Forgotten quarantine.** `make attack` could not reach the WAF: the attacker pod was still quarantined
  from the test on 15 December. The label is stored in the cluster and survives restarts. Fixed with
  `make responder-reset`; the error message of the script now mentions quarantine.

## Limitations
- Quarantine has no expiry, a pod stays isolated until someone removes the label.
- The responder does not react to Falco alerts yet.

## Next
- Responder reacts to "Terminal shell in container"
- Responder inside the cluster: image, ServiceAccount, RBAC, Secret
