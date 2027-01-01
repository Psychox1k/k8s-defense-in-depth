CLUSTER   ?= defense
NAMESPACE ?= defense-lab
GRAFANA_PORT ?= 3000
FALCO_CHART_VERSION ?= 9.2.2

.PHONY: help check up lab-up waf-reload attack attack-local attacker-shell pin pin-check logs status pf pf-stop \
	monitoring-up monitoring-reload monitoring-down grafana prometheus netpol-on netpol-off stop start down falco-up falco-down falco-alerts \
	suricata-up suricata-down suricata-alerts scan responder-up responder-down responder-logs responder-local responder-reset attack-swarm attack-swarm-reset

##@ Lab lifecycle

help: ## show available targets
	@awk 'BEGIN {FS = ":.*## "} \
		/^[a-z-]+:.*## / {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2} \
		/^##@ / {printf "\n\033[1m%s\033[0m\n", substr($$0, 5)}' $(MAKEFILE_LIST)
	@echo

check: ## verify local prerequisites
	@bash scripts/check-prereqs.sh

up: check ## create cluster, deploy app, WAF and attacker pod, open direct port-forward
	@k3d cluster list 2>/dev/null | grep -q "^$(CLUSTER) " || \
		k3d cluster create $(CLUSTER) --servers 1 --agents 0 \
			--k3s-arg "--disable=traefik@server:0" \
			--port "8080:80@loadbalancer" --wait
	kubectl config use-context k3d-$(CLUSTER)
	kubectl apply -f k8s/base/
	kubectl apply -f k8s/waf/
	kubectl apply -f k8s/attacker/
	kubectl apply -f k8s/netpol/
	kubectl -n $(NAMESPACE) rollout status deploy/juiceshop --timeout=180s
	kubectl -n $(NAMESPACE) rollout status deploy/waf --timeout=120s
	kubectl -n $(NAMESPACE) rollout status deploy/attacker --timeout=120s
	@$(MAKE) --no-print-directory pf
	@echo "Ready. Attacks run from inside the cluster: make attack"
	@echo "From the Mac: through WAF http://localhost:8080  Direct: http://localhost:8081"

# Falco and Suricata go before monitoring: they bring the RBAC that lets Alloy read their logs.
lab-up: ## start everything: app, WAF, policies, Falco, Suricata, monitoring, responder
	@$(MAKE) --no-print-directory up
	@$(MAKE) --no-print-directory falco-up
	@$(MAKE) --no-print-directory suricata-up
	@$(MAKE) --no-print-directory monitoring-up
	@$(MAKE) --no-print-directory responder-up
	@$(MAKE) --no-print-directory grafana
	@$(MAKE) --no-print-directory status

status: ## show pods, services and policies of the whole lab
	kubectl -n $(NAMESPACE) get pods,svc,networkpolicy
	@for ns in falco suricata monitoring response; do \
		echo; echo "namespace $$ns:"; \
		kubectl get namespace $$ns >/dev/null 2>&1 && kubectl -n $$ns get pods || echo "  not installed"; \
	done

stop: pf-stop ## pause the lab: frees RAM, keeps the cluster
	k3d cluster stop $(CLUSTER)

start: ## resume a paused lab
	k3d cluster start $(CLUSTER)
	@$(MAKE) --no-print-directory up

down: pf-stop ## delete the cluster completely
	k3d cluster delete $(CLUSTER)

##@ Attacks

attack: ## run the demo attacks from the attacker pod, directly and through the WAF
	@MODE=cluster NAMESPACE=$(NAMESPACE) bash scripts/attack-demo.sh

attack-local: ## same attacks, sent from the Mac through the port-forwards
	@MODE=local bash scripts/attack-demo.sh

scan: ## port scan and WAF bypass attempt from the attacker pod (seen by Suricata, not by the WAF)
	@NAMESPACE=$(NAMESPACE) bash scripts/scan-demo.sh

attacker-shell: ## open a shell in the attacker pod
	kubectl -n $(NAMESPACE) exec -it deploy/attacker -- sh

logs: ## show requests matched by the WAF with the CRS rules that fired
	@NAMESPACE=$(NAMESPACE) bash scripts/waf-log.sh

##@ WAF

waf-reload: ## apply WAF config changes (exclusions, rate limit, env) and restart the WAF pod
	kubectl apply -f k8s/waf/
	kubectl -n $(NAMESPACE) rollout restart deploy/waf
	kubectl -n $(NAMESPACE) rollout status deploy/waf --timeout=120s

##@ Monitoring

monitoring-up: ## deploy Loki, Alloy, Prometheus and Grafana into the monitoring namespace
	kubectl apply -f k8s/monitoring/00-namespace.yaml
	kubectl -n monitoring create configmap grafana-dashboards \
		--from-file=k8s/monitoring/dashboards/ --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f k8s/monitoring/
	kubectl -n monitoring rollout status deploy/loki --timeout=180s
	kubectl -n monitoring rollout status deploy/alloy --timeout=120s
	kubectl -n monitoring rollout status deploy/prometheus --timeout=180s
	kubectl -n monitoring rollout status deploy/grafana --timeout=180s
	@echo "Monitoring is up. Open Grafana with: make grafana"

monitoring-reload: ## apply monitoring config changes and restart Loki, Alloy, Prometheus and Grafana
	@$(MAKE) --no-print-directory monitoring-up
	kubectl -n monitoring rollout restart deploy/loki deploy/alloy deploy/prometheus deploy/grafana
	kubectl -n monitoring rollout status deploy/loki --timeout=180s
	kubectl -n monitoring rollout status deploy/alloy --timeout=120s
	kubectl -n monitoring rollout status deploy/grafana --timeout=180s

monitoring-down: ## remove the monitoring stack (collected logs and metrics are deleted)
	kubectl delete -f k8s/monitoring/ --ignore-not-found

grafana: ## port-forward Grafana to http://localhost:3000
	@if [ -f .pf-grafana.pid ] && kill -0 $$(cat .pf-grafana.pid) 2>/dev/null; then \
		echo "Grafana port-forward already running"; \
	else \
		kubectl -n monitoring port-forward svc/grafana $(GRAFANA_PORT):3000 >/dev/null 2>&1 & echo $$! > .pf-grafana.pid; \
		sleep 2; \
	fi
	@echo "Grafana: http://localhost:$(GRAFANA_PORT)  (opens on the WAF overview dashboard)"

prometheus: ## port-forward the Prometheus UI to http://localhost:9090 (Ctrl+C to stop)
	@echo "Prometheus: http://localhost:9090  (Status -> Target health shows if scraping works)"
	@kubectl -n monitoring port-forward svc/prometheus 9090:9090 >/dev/null

##@ Port-forwards and images

pf: ## port-forward the app directly on :8081 (for the no-WAF comparison from the Mac)
	@if [ -f .pf.pid ] && kill -0 $$(cat .pf.pid) 2>/dev/null; then \
		echo "port-forward already running"; \
	else \
		kubectl -n $(NAMESPACE) port-forward svc/juiceshop 8081:3000 >/dev/null 2>&1 & echo $$! > .pf.pid; \
		sleep 2; echo "port-forward started on :8081"; \
	fi

pf-stop: ## stop the port-forwards (app and Grafana)
	@if [ -f .pf.pid ]; then kill $$(cat .pf.pid) 2>/dev/null || true; rm -f .pf.pid; fi
	@pkill -f "port-forward svc/juiceshop" 2>/dev/null || true
	@if [ -f .pf-grafana.pid ]; then kill $$(cat .pf-grafana.pid) 2>/dev/null || true; rm -f .pf-grafana.pid; fi
	@pkill -f "port-forward svc/grafana" 2>/dev/null || true

pin: ## pin all container images in k8s/ to digests (pulls them, needs Docker)
	@python3 scripts/pin_images.py

pin-check: ## list images that are not pinned to a digest
	@python3 scripts/pin_images.py --check

##@ Network policies

netpol-on: ## apply NetworkPolicies: the app is reachable only through the WAF
	kubectl apply -f k8s/netpol/
	kubectl -n $(NAMESPACE) get networkpolicy

netpol-off: ## remove NetworkPolicies: direct access to the app is allowed again (experiments)
	kubectl delete -f k8s/netpol/ --ignore-not-found

##@ Runtime security

falco-up: ## install or upgrade Falco (Helm chart, modern eBPF) into the falco namespace
	helm repo add falcosecurity https://falcosecurity.github.io/charts --force-update >/dev/null
	helm upgrade --install falco falcosecurity/falco --namespace falco --create-namespace \
		--version $(FALCO_CHART_VERSION) -f k8s/falco/values.yaml
	kubectl apply -f k8s/falco/alloy-access.yaml
	kubectl -n falco rollout status daemonset/falco --timeout=180s

falco-down: ## uninstall Falco
	helm uninstall falco --namespace falco --ignore-not-found

falco-alerts: ## show Falco alerts from the last 10 minutes (rule, pod, command)
	@kubectl -n falco logs -l app.kubernetes.io/name=falco -c falco --since=10m \
		| grep '"rule"' \
		| jq -c '{rule, pod: .output_fields."k8s.pod.name", cmd: .output_fields."proc.cmdline"}'


##@ Network security

suricata-up: ## deploy Suricata (network IDS on the pod bridge), or update its config and rules
	kubectl apply -f k8s/suricata/
	kubectl -n suricata create configmap suricata-config \
		--from-file=k8s/suricata/config/ --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n suricata rollout restart daemonset/suricata
	kubectl -n suricata rollout status daemonset/suricata --timeout=180s

suricata-down: ## remove Suricata
	kubectl delete -f k8s/suricata/ --ignore-not-found

suricata-alerts: ## show Suricata alerts from the last 10 minutes (signature, source, target)
	@kubectl -n suricata logs daemonset/suricata --since=10m \
		| grep '"event_type":"alert"' \
		| jq -c '{signature: .alert.signature, src: .src_ip, dst: .dest_ip, port: .dest_port}'

##@ Response

responder-up: ## deploy the responder into the cluster (namespace response), or update it
	kubectl apply -f k8s/responder/
	@kubectl -n response create configmap responder-code \
		--from-file=responder/responder.py --dry-run=client -o yaml | kubectl apply -f -
	@if [ -f .env ]; then \
		set -a; . ./.env; set +a; \
		kubectl -n response create secret generic responder-telegram \
			--from-literal=TELEGRAM_TOKEN="$$TELEGRAM_TOKEN" \
			--from-literal=TELEGRAM_CHAT_ID="$$TELEGRAM_CHAT_ID" \
			--from-literal=GRAFANA_URL="$$GRAFANA_URL" \
			--dry-run=client -o yaml | kubectl apply -f -; \
	else \
		echo "No .env file: the responder will work without Telegram messages"; \
	fi
	kubectl -n response rollout restart deploy/responder
	kubectl -n response rollout status deploy/responder --timeout=120s

responder-down: ## remove the responder from the cluster
	kubectl delete -f k8s/responder/ --ignore-not-found

responder-logs: ## follow the responder log (Ctrl+C to stop)
	kubectl -n response logs deploy/responder -f

responder-local: ## debug: run the responder on the Mac instead of the cluster (Ctrl+C to stop)
	@if kubectl -n response get deploy/responder >/dev/null 2>&1; then \
		echo "The responder already runs in the cluster. Run 'make responder-down' first, two would send duplicate alerts."; exit 1; \
	fi
	@if [ -f .env ]; then set -a; . ./.env; set +a; fi; \
	kubectl -n monitoring port-forward svc/loki 3100:3100 >/dev/null 2>&1 & PF=$$!; \
	kubectl proxy --port=8001 >/dev/null 2>&1 & PX=$$!; \
	trap 'kill $$PF $$PX 2>/dev/null' EXIT; sleep 2; \
	python3 responder/responder.py

responder-reset: ## remove the quarantine label from all lab pods
	kubectl -n $(NAMESPACE) label pods --all quarantine-


attack-swarm: ## distributed attack: scale attackers to N pods (default 3) and attack from all at once
	kubectl -n $(NAMESPACE) scale deploy/attacker --replicas=$(N)
	kubectl -n $(NAMESPACE) rollout status deploy/attacker --timeout=120s
	@NAMESPACE=$(NAMESPACE) bash scripts/attack-swarm.sh

attack-swarm-reset: ## back to one attacker pod
	kubectl -n $(NAMESPACE) scale deploy/attacker --replicas=1
