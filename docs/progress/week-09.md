# Week 9 (stage 3.3a Suricata on k3d, branch `feat/suricata-local`)

## Done
- `scripts/net-check.sh`: checks that a sensor on the node sees pod-to-pod traffic on the `cni0` bridge
- Suricata 8.0 as a DaemonSet in the node network, listening on `cni0`; it only watches, it does not block
- Five own rules (`k8s/suricata/config/lab.rules`): port scan, connection rejected by NetworkPolicy,
  WAF bypass, SQL injection in the URL, attack tools in the User-Agent
- Alerts labelled `log_type="network"` in Loki, a Suricata panel on the dashboard
- The responder has a third signal: a pod that scans ports inside the cluster
- `make scan`: port scan and WAF bypass attempt from the attacker pod
- Falco exception: Suricata opens a raw packet socket as part of its job

## Results
`make scan`, seen on the dashboard:

| Attack | WAF | Suricata |
|---|---|---|
| Direct request to the app, rejected by NetworkPolicy | not visible | "LAB connection rejected by NetworkPolicy" |
| Port scan of the WAF and the app (ports 20-60) | not visible | "LAB port scan inside the cluster" |

The other three rules were tested on a separate test network with the same layout (Suricata 7.0.3), and
normal traffic there raised no alert. They still have to be checked in the cluster.

## How NetworkPolicy became visible
The k3s policy controller writes no logs (limitation from week 5). When it rejects a connection, the node
answers the sender with an ICMP "port unreachable" packet. Suricata sees this packet on the bridge.

## Problems and how they were solved
- Suricata stopped right after the start: its container has only the NET_ADMIN, NET_RAW and SYS_NICE
  capabilities, and without DAC_OVERRIDE even root cannot write to a folder of another user. Solved with
  empty volumes for these folders instead of an additional capability.
- `rollout status` reported success although the pod crashed a second later. Solved with `minReadySeconds: 15`.

## Limitations
- Only own rules, the public ET Open rule set is not included yet.
- A slow scan (fewer than 15 ports in a minute) stays below the threshold.
- The bypass rule trusts the `X-Forwarded-For` header, which an attacker can add.
- Suricata reads HTTP only because the traffic inside the cluster is not encrypted. With TLS between the
  pods the rules for URLs and headers would see nothing.

## Next
- Prometheus: CPU and memory cost of every layer; `make demo`; tag `v0.9-beta`
