#!/usr/bin/env python3
"""Response prototype: isolate pods that keep attacking the WAF.

Every few seconds it asks Loki how many requests the WAF blocked (403) or
rate limited (429) per client IP in the last minute. When an IP goes over
the threshold, it finds the pod with that IP and labels it quarantine=true.
The NetworkPolicy "quarantine" then cuts all traffic of that pod.

Runs on the Mac for now: Loki through a port-forward, the cluster through kubectl.
"""
import json
import os
import subprocess
import time
import urllib.parse
import urllib.request
import urllib.error

LOKI = "http://localhost:3100"
THRESHOLD = 3      # blocked requests from one IP within WINDOW
WINDOW = "1m"
INTERVAL = 5       # seconds between checks
GRAFANA_URL = os.environ.get("GRAFANA_URL", "http://localhost:3000")

TELEGRAM_TOKEN = os.environ.get("TELEGRAM_TOKEN", "")
TELEGRAM_CHAT_ID = os.environ.get("TELEGRAM_CHAT_ID", "")

QUERY = (
    'sum by (client_ip) (count_over_time('
    '{namespace="defense-lab", app="waf", log_type="audit"} '
    '| json client_ip="transaction.client_ip", status="transaction.response.http_code" '
    f'| status=~"403|429" [{WINDOW}]))'
)


def blocked_counts():
    """Return {client_ip: number of blocked requests} from Loki."""
    url = f"{LOKI}/loki/api/v1/query?" + urllib.parse.urlencode({"query": QUERY})
    with urllib.request.urlopen(url, timeout=10) as resp:
        data = json.load(resp)
    return {
        item["metric"].get("client_ip", ""): float(item["value"][1])
        for item in data["data"]["result"]
    }


def kubectl(*args):
    return subprocess.run(["kubectl", *args], capture_output=True, text=True, check=True).stdout


def pod_by_ip(ip):
    """Find (namespace, pod name) for a pod IP, or None."""
    pods = json.loads(kubectl("get", "pods", "-A", "-o", "json"))["items"]
    for pod in pods:
        if pod["status"].get("podIP") == ip:
            return pod["metadata"]["namespace"], pod["metadata"]["name"]
    return None


def quarantine(namespace, name):
    kubectl("-n", namespace, "label", "pod", name, "quarantine=true", "--overwrite")


def main():
    handled = set()
    print(f"Responder: isolating pods with {THRESHOLD}+ blocked requests in {WINDOW}. Ctrl+C to stop.")
    while True:
        isolated = []                      # pods isolated in this cycle
        try:
            for ip, count in blocked_counts().items():
                if count < THRESHOLD or ip in handled:
                    continue
                handled.add(ip)
                target = pod_by_ip(ip)
                now = time.strftime("%H:%M:%S")
                if target is None:
                    print(f"{now}  {ip}: {int(count)} blocked requests, no pod with this IP")
                    continue
                quarantine(*target)
                print(f"{now}  ISOLATED {target[0]}/{target[1]} ({ip}): {int(count)} blocked requests")
                isolated.append(f"{target[1]} ({ip}, {int(count)} blocked)")
        except Exception as err:   # keep running if Loki or kubectl is briefly unavailable
            print(f"{time.strftime('%H:%M:%S')}  error: {err}")

        if isolated:                       # one message per cycle, however many pods
            shown = isolated[:10]
            more = f"\n...and {len(isolated) - 10} more" if len(isolated) > 10 else ""
            notify(
                f"🚨 {len(isolated)} pod(s) isolated at {time.strftime('%H:%M:%S')}\n"
                + "\n".join(f"• {p}" for p in shown) + more
                + f"\nReason: {THRESHOLD}+ requests blocked by the WAF in {WINDOW}.",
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
            print(f"telegram error: {err}")
    except Exception as err:   # a failed alert must never stop the isolation
        print(f"telegram error: {err}")

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\nResponder stopped.")