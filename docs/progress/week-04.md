# Week 4 (stage 1.3 observability, branch `feat/observability`)

## Done
- Monitoring stack in its own namespace `monitoring`: Loki (log storage), Grafana Alloy (log collector),
  Grafana (dashboards). Plain manifests in `k8s/monitoring/`, images pinned with `make pin`
- Alloy reads the logs of the lab pods through the Kubernetes API under its own ServiceAccount with a
  least-privilege Role (pods and pods/log in `defense-lab` only)
- ModSecurity audit entries are labelled `log_type="audit"`; client IP, HTTP status and rule id are
  extracted from the JSON at query time (LogQL), so Loki stores only a few labels
- Grafana dashboard "WAF overview" kept as code (`k8s/monitoring/dashboards/waf-overview.json`):
  events over time by status, counters for 403 / 429 / 401, top source IPs, top CRS rules, latest events
- `make monitoring-up`, `make grafana`, `make monitoring-reload`, `make monitoring-down`

## Results
After `make attack` (screenshot of the dashboard to `docs/img/week-04-dashboard.png`):

| Panel | Value | Matches `make attack`? |
|---|---|---|
| Blocked by WAF (403) | | |
| Rate limited (429) | | |
| Failed logins (401) | | |
| Top source IP | | |
| Top CRS rules | | |

Memory used by the monitoring pods (`kubectl -n monitoring top pods`, if metrics are available):

## Falco pre-check (decides week 5)
Does eBPF work in the OrbStack VM? Result:

## Why fields are extracted at query time
Every distinct label value creates a separate stream in Loki. Client IPs and rule ids as labels would
create thousands of streams. Keeping one label (`log_type`) and parsing JSON in the query keeps Loki
small, at the cost of slightly slower queries, which does not matter at lab scale.

## Problems and how they were solved
-

## Next
- Stage 2.2 NetworkPolicy, stage 2.1 Falco
