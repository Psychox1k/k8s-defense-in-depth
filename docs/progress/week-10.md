# Week 10 (Prometheus, branch `feat/prometheus`)

## Done
- Prometheus 3.17 in the `monitoring` namespace: every 15 s it reads CPU and memory of all containers from
  cAdvisor in the kubelet
- Every metric gets a `layer` label (WAF, Falco, Suricata, Responder, Application, Monitoring, Kubernetes)
- Grafana dashboard "Resource cost of the layers": usage over time and a table with average and maximum
  values for the selected time range, prepared for the experiments
- Metrics are kept on a persistent volume for 30 days (at most 1 GB)
- Permissions: list of nodes and their metrics, read only; only Grafana may connect to Prometheus

## Notes
- cAdvisor reports containers and also subtotals of whole pods. Adding everything would count the same
  usage twice, so only the containers and the total of the node are kept.
- CPU usage is calculated from the last 2 minutes, so the values are too low right after the start.

## Limitations
- The cost of NetworkPolicy is not visible as a separate layer: k3s enforces it in its own process.

## Next
- Stage 3.1: Terraform and AWS
