# Week 5 - Observability (Prometheus, Grafana, Alertmanager)

Builds on Weeks 3-4: Kind cluster `devops`, Istio mTLS, Kong, ArgoCD. App metrics come from Istio sidecars (no app code changes).

## Contents
| Path | Purpose |
|---|---|
| `helm/values.yaml` | kube-prometheus-stack values (Prometheus, Grafana, Alertmanager + receiver) |
| `k8s/podmonitor-istio.yaml` | Scrapes Istio sidecar metrics |
| `k8s/alert-rules.yaml` | 4 alert rules: HighLatency, HighErrorRate, PodCrashLooping, PodNotReady |
| `k8s/alert-logger.yaml` | Webhook notification channel (logs alert payloads) |
| `grafana/golden-signals.json` | Dashboard provisioned as code (ConfigMap + Grafana sidecar) |
| `scripts/test-alerts.ps1` | Load generator and alert triggers |
| `docs/RUNBOOK.md` | Alert response runbook + test record |
| `docs/screenshots/` | Dashboard and alert screenshots |

## Install
```powershell
powershell -ExecutionPolicy Bypass -File .\week5.ps1 -Namespace <app-namespace> -Service <frontend-service>
```

## Demo
```powershell
.\week5-monitoring\scripts\test-alerts.ps1 -Mode ports      # open Grafana/Prometheus/Alertmanager
.\week5-monitoring\scripts\test-alerts.ps1 -Mode load       # simulated traffic
.\week5-monitoring\scripts\test-alerts.ps1 -Mode latency    # or errors / crash
kubectl logs -n monitoring deploy/alert-logger --tail=40    # see notification
.\week5-monitoring\scripts\test-alerts.ps1 -Mode cleanup
```

## Screenshots
Dashboard under load, Prometheus Alerts page (firing), Alertmanager UI, alert-logger notification (in `docs/screenshots/`).