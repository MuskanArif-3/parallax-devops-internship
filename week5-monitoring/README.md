# Week 5 - Observability (Prometheus, Grafana, Alertmanager)

Builds on Weeks 3-4: Kind cluster devops, Istio mTLS, Kong, ArgoCD. Request rate, error rate and latency come from Istio sidecar metrics, so the apps need no code changes. The apps run in the demo namespace.

## Contents

| Path | Purpose |
|---|---|
| helm/values.yaml | kube-prometheus-stack values (Prometheus, Grafana, Alertmanager and its receiver) |
| k8s/podmonitor-istio.yaml | Scrapes Istio sidecar metrics |
| k8s/alert-rules.yaml | 4 custom alert rules |
| k8s/alert-logger.yaml | Webhook notification channel that logs alert payloads |
| grafana/golden-signals.json | Grafana dashboard provisioned as code (ConfigMap + Grafana sidecar) |
| scripts/test-alerts.ps1 | Helper to port-forward and trigger test alerts |
| docs/RUNBOOK.md | Alert response runbook and test record |
| docs/evidence-*.txt | Output captured from the live cluster during the alert test |

## Install

    kubectl create namespace monitoring
    helm install kube-prometheus-stack oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack -n monitoring -f week5-monitoring/helm/values.yaml
    kubectl apply -f week5-monitoring/k8s/
    kubectl create configmap golden-signals-dashboard -n monitoring --from-file=golden-signals.json=week5-monitoring/grafana/golden-signals.json
    kubectl label configmap golden-signals-dashboard -n monitoring grafana_dashboard=1

## Dashboard

Grafana dashboard App Golden Signals (Istio) shows request rate, error rate (5xx), latency (p50/p95/p99) and container restarts, filtered by namespace.

## Alert rules

| Alert | Severity | Condition |
|---|---|---|
| HighLatency | warning | p95 latency above 500 ms for 1m |
| HighErrorRate | critical | 5xx ratio above 5% for 1m |
| PodCrashLooping | critical | more than 2 container restarts in 10m |
| PodNotReady | warning | pod not Ready for 2m |

Notifications: Alertmanager sends alerts to the alert-logger webhook. View them with:

    kubectl logs -n monitoring deploy/alert-logger --tail=100

## Test

    .\week5-monitoring\scripts\test-alerts.ps1 -Mode ports
    kubectl create deployment load-generator -n demo --image=mendhak/http-https-echo:31 --replicas=2 -- sh -c "sleep 20; while true; do wget -q -O /dev/null http://frontend.demo.svc.cluster.local:8080/; sleep 0.05; done"
    kubectl run crash-test -n demo --image=mendhak/http-https-echo:31 --restart=Always --command -- sh -c "exit 1"

Cleanup: kubectl delete pod crash-test -n demo ; kubectl delete deployment load-generator -n demo

## Status

Deployed and working: Prometheus, Alertmanager, Istio metrics scraping, 4 custom alert rules and the webhook notification channel. Custom alerts (for example PodNotReady) fired and were delivered to the webhook; captured output is in docs/evidence-*.txt.

Limitations: the Grafana pod could not start because of slow image pulls and DNS problems in the local Kind cluster. The dashboard JSON is provisioned as code but was not verified live, and dashboard screenshots are not included.

See docs/RUNBOOK.md for alert response steps.
