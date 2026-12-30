#!/usr/bin/env python3
"""Responder: isolate suspicious pods automatically.

Every few seconds it asks Loki for three signals:
- WAF: client IPs with several blocked (403) or rate limited (429) requests,
- Falco: containers in which a shell was opened,
- Suricata: pods that scan ports inside the cluster.
Lab pods are labelled quarantine=true, and the NetworkPolicy "quarantine" cuts
all their traffic. The WAF and pods outside the lab only raise an alert.

It runs as a pod (make responder-up) and talks to the Kubernetes API with its own
ServiceAccount. For debugging it also runs on the Mac (make responder-local), where
kubectl port-forward and kubectl proxy give it access to Loki and to the API.
"""
import json
import os
import ssl
import time
import urllib.parse
import urllib.request
import urllib.error

LOKI = os.environ.get("LOKI_URL", "http://localhost:3100")
K8S_API = os.environ.get("K8S_API", "http://localhost:8001")   # default: kubectl proxy
SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"       # token and CA, mounted into every pod
THRESHOLD = 3      # blocked requests from one IP within WINDOW
WINDOW = "1m"
INTERVAL = 5       # seconds between checks
COOLDOWN = 90      # seconds before the same source can trigger again (longer than WINDOW)
GRAFANA_URL = os.environ.get("GRAFANA_URL") or "http://localhost:3000"

TELEGRAM_TOKEN = os.environ.get("TELEGRAM_TOKEN", "")
TELEGRAM_CHAT_ID = os.environ.get("TELEGRAM_CHAT_ID", "")

LAB_NAMESPACE = "defense-lab"   # the only namespace where the responder may change pods
PROTECTED_APPS = {"waf"}        # never isolated: without the WAF the whole site is down

WAF_QUERY = (
    'sum by (client_ip) (count_over_time('
    '{namespace="defense-lab", app="waf", log_type="audit"} '
    '| json client_ip="transaction.client_ip", status="transaction.response.http_code" '
    f'| status=~"403|429" [{WINDOW}]))'
)

SHELL_QUERY = (
    'sum by (target_ns, target_pod) (count_over_time('
    '{app="falco", log_type="runtime"} '
    '| json rule="rule", target_ns="output_fields[\\"k8s.ns.name\\"]", '
    'target_pod="output_fields[\\"k8s.pod.name\\"]" '
    f'| rule="Terminal shell in container" [{WINDOW}]))'
)

SCAN_QUERY = (
    'sum by (src) (count_over_time('
    '{app="suricata", log_type="network"} '
    '| json signature="alert.signature", src="src_ip" '
    f'| signature="LAB port scan inside the cluster" [{WINDOW}]))'
)


def loki(query):
    """Run an instant LogQL query, return a list of (labels, value)."""
    url = f"{LOKI}/loki/api/v1/query?" + urllib.parse.urlencode({"query": query})
    with urllib.request.urlopen(url, timeout=10) as resp:
        data = json.load(resp)
    return [(item["metric"], int(float(item["value"][1]))) for item in data["data"]["result"]]


def k8s(method, path, body=None):
    """Call the Kubernetes API, return the decoded JSON answer."""
    headers = {"Accept": "application/json"}
    context = None
    if K8S_API.startswith("https"):        # inside the cluster: log in as the ServiceAccount
        with open(f"{SA_DIR}/token") as f:  # read every time, Kubernetes rotates the token
            headers["Authorization"] = f"Bearer {f.read().strip()}"
        context = ssl.create_default_context(cafile=f"{SA_DIR}/ca.crt")
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/merge-patch+json"
    req = urllib.request.Request(K8S_API + path, data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=10, context=context) as resp:
        return json.load(resp)


def detections():
    """Collect suspicious pods from all layers as (key, field, value, reason)."""
    found = []
    for labels, count in loki(WAF_QUERY):
        ip = labels.get("client_ip")
        if ip and count >= THRESHOLD:
            found.append((f"waf/{ip}", "ip", ip, f"{count} requests blocked by the WAF"))
    for labels, _ in loki(SHELL_QUERY):
        pod = (labels.get("target_ns"), labels.get("target_pod"))
        if all(pod):
            found.append((f"shell/{pod[0]}/{pod[1]}", "name", pod, "shell opened in the container"))
    for labels, _ in loki(SCAN_QUERY):
        ip = labels.get("src")
        if ip:
            found.append((f"scan/{ip}", "ip", ip, "port scan seen by Suricata"))
    return found


def find_pod(pods, field, value):
    """Find a lab pod by IP or by (namespace, name)."""
    for pod in pods:
        meta = pod["metadata"]
        if field == "ip" and pod["status"].get("podIP") == value:
            return pod
        if field == "name" and (meta["namespace"], meta["name"]) == value:
            return pod
    return None


def may_isolate(pod):
    """Response policy: every lab pod may be isolated, except the protected ones."""
    return pod["metadata"].get("labels", {}).get("app") not in PROTECTED_APPS


def quarantine(name):
    k8s("PATCH", f"/api/v1/namespaces/{LAB_NAMESPACE}/pods/{name}",
        {"metadata": {"labels": {"quarantine": "true"}}})


def check(handled):
    """One cycle: detect, decide, act. Returns the lines for the notification."""
    now = time.time()
    new = [d for d in detections() if now - handled.get(d[0], 0) > COOLDOWN]
    if not new:
        return []

    pods = k8s("GET", f"/api/v1/namespaces/{LAB_NAMESPACE}/pods")["items"]
    events = []
    for key, field, value, reason in new:
        source = value if field == "ip" else "/".join(value)
        pod = find_pod(pods, field, value)
        if pod is None:
            line = f"⚠️ ALERT ONLY {source}: {reason}, not a lab pod"
        elif not may_isolate(pod):
            line = f"⚠️ ALERT ONLY {pod['metadata']['name']}: {reason}, protected, check it manually"
        else:
            quarantine(pod["metadata"]["name"])
            line = f"🚨 ISOLATED {pod['metadata']['name']}: {reason}"
        handled[key] = now      # only after the action worked, otherwise it is retried
        print(f"{time.strftime('%H:%M:%S')}  {line}", flush=True)
        events.append(line)
    return events


def main():
    handled = {}
    print(f"Responder: WAF blocks ({THRESHOLD}+ in {WINDOW}), shells in containers, port scans.", flush=True)
    while True:
        try:
            events = check(handled)
        except Exception as err:   # keep running if Loki or the API is briefly unavailable
            print(f"{time.strftime('%H:%M:%S')}  error: {err}", flush=True)
            events = []

        if events:                 # one message per cycle, however many pods
            more = f"\n...and {len(events) - 10} more" if len(events) > 10 else ""
            notify(
                "\n".join(events[:10]) + more,
                link=f"{GRAFANA_URL}/d/waf-overview?from=now-15m&to=now",
            )
        time.sleep(INTERVAL)


def notify(text, link=None):
    """Send a Telegram message, with an "Open in Grafana" button if a link is given."""
    if not (TELEGRAM_TOKEN and TELEGRAM_CHAT_ID):
        return
    params = {"chat_id": TELEGRAM_CHAT_ID, "text": text}
    if link:
        button = {"text": "Open in Grafana", "url": link}
        params["reply_markup"] = json.dumps({"inline_keyboard": [[button]]})
    url = f"https://api.telegram.org/bot{TELEGRAM_TOKEN}/sendMessage"
    try:
        urllib.request.urlopen(url, data=urllib.parse.urlencode(params).encode(), timeout=10)
    except urllib.error.HTTPError as err:
        if link and err.code == 400:
            # Telegram rejects some button URLs (for example localhost): send the link as text
            notify(f"{text}\nGrafana: {link}")
        else:
            print(f"telegram error: {err}", flush=True)
    except Exception as err:   # a failed alert must never stop the isolation
        print(f"telegram error: {err}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\nResponder stopped.")
