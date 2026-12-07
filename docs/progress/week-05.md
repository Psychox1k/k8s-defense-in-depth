# Week 5 (stage 2.2 NetworkPolicy, branch `feat/netpol`)

## Done
- Three NetworkPolicies in `k8s/netpol/netpol.yaml`:
  - `default-deny-ingress`: every pod in `defense-lab` denies incoming traffic unless another policy allows it
  - `waf-allow-ingress`: the WAF accepts traffic from anywhere, only on its container port 8080
  - `juiceshop-allow-from-waf`: Juice Shop accepts traffic only from pods labelled `app=waf`, only on port 3000
- Policies are on by default (`make up`); `make netpol-off` / `make netpol-on` switch them for experiments
  (configuration "no protection" needs direct access to the app); `make status` lists them
- `attack-demo.sh`: does not stop when direct access is blocked, shows `BLOCKED BY NETWORK` for HTTP code 000
- `make help` grouped into sections with aligned columns

## Results
Requests from the attacker pod:

| Request | Without policies | With policies |
|---|---|---|
| directly to `juiceshop:3000` | 200 | 000 (curl exit code 7, connection rejected) |
| through the WAF (`waf:80` -> pod port 8080) | 200 | 200 |

`make attack` with policies on:

| Request | Direct | Through WAF |
|---|---|---|
| SQL injection | BLOCKED BY NETWORK (000) | BLOCKED (403) |
| XSS | BLOCKED BY NETWORK (000) | BLOCKED (403) |
| Path traversal | BLOCKED BY NETWORK (000) | BLOCKED (403) |
| Normal request | BLOCKED BY NETWORK (000) | not blocked (200) |
| socket.io polling | BLOCKED BY NETWORK (000) | not blocked (400) |
| Brute force (12 logins) | BLOCKED BY NETWORK (000x12) | THROTTLED (401x6 429x6) |

## Two kinds of blocking
- **000, NetworkPolicy (network layer, L3/L4):** the TCP connection is rejected before any HTTP request is
  sent; the application never sees the request, so there is no HTTP status code at all.
- **403 / 429, WAF (application layer, L7):** the connection is established, nginx and ModSecurity read the
  request and refuse it (attack signature or rate limit).

The two layers protect different things: the WAF inspects the content of requests, NetworkPolicy enforces
the path requests must take. A compromised pod inside the cluster can no longer skip the WAF.

## Problems and how they were solved
- `make attack` stopped with "Cannot reach juiceshop:3000": the reachability check assumed direct access.
  Now only an unreachable WAF is an error; blocked direct access is a warning.
- kubectl was pointed at a stopped minikube cluster after another lab (`connection refused` to the API
  server). Fixed with `kubectl config use-context k3d-defense`; `make up` switches the context itself.
- `make attack-local` (from the Mac) is not throttled: the two ServiceLB pods (one per node) replace the
  client IP with their node IP, so the rate limiter sees two clients with six attempts each. Attacks from
  the attacker pod keep the real source IP. On AWS: `externalTrafficPolicy: Local` or PROXY protocol.

## Limitations
- The k3s network policy controller does not log rejected connections, so they do not appear in Loki and
  Grafana. Flow visibility comes with Cilium and Hubble (after the beta).
- `kubectl port-forward` reaches the pod through the API server and kubelet, not through the pod network,
  so NetworkPolicy does not apply to it. Access to it is protected by RBAC (`pods/portforward`).
- Only ingress is restricted. A compromised pod can still open outgoing connections (egress policy is optional).

## Next
- Stage 2.1 Falco: first check whether eBPF works in the OrbStack VM (`/sys/kernel/btf/vmlinux`)
