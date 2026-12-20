# Week 5 - Observability: Prometheus + Grafana + Alertmanager (Helm)
# Run from the repo root:  powershell -ExecutionPolicy Bypass -File .\week5.ps1
# Options: -Namespace <ns where your apps run> -Service <frontend service name> -FilesOnly (create files, skip deploy)
param(
  [string]$Namespace = "default",
  [string]$Service = "frontend",
  [switch]$FilesOnly
)
$ErrorActionPreference = "Stop"

function Chk { if ($LASTEXITCODE -ne 0) { throw "Command failed (exit $LASTEXITCODE)" } }
function W($p, $c) {
  $full = Join-Path (Get-Location) $p
  New-Item -ItemType Directory -Force -Path (Split-Path $full) | Out-Null
  $c = ($c -replace "`r`n", "`n").Replace('__NS__', $Namespace).Replace('__SVC__', $Service)
  [System.IO.File]::WriteAllText($full, $c, (New-Object System.Text.UTF8Encoding($false)))
  Write-Host "  created $p"
}

Write-Host "== Creating Week 5 files in week5-monitoring/ =="

# ---------------------------------------------------------------- Helm values
W "week5-monitoring/helm/values.yaml" @'
# kube-prometheus-stack values (Kind cluster "devops")
grafana:
  adminPassword: admin123        # local demo only
  defaultDashboardsTimezone: browser
  sidecar:
    dashboards:
      enabled: true
      label: grafana_dashboard
      labelValue: "1"
      searchNamespace: ALL
prometheus:
  prometheusSpec:
    retention: 2d
    serviceMonitorSelectorNilUsesHelmValues: false
    podMonitorSelectorNilUsesHelmValues: false
    ruleSelectorNilUsesHelmValues: false
    resources:
      requests:
        cpu: 100m
        memory: 400Mi
alertmanager:
  config:
    global:
      resolve_timeout: 5m
    route:
      receiver: alert-logger
      group_by: [alertname, namespace]
      group_wait: 10s
      group_interval: 30s
      repeat_interval: 1h
      routes:
        - receiver: "null"
          matchers: ['alertname=~"Watchdog|InfoInhibitor"']
    receivers:
      - name: "null"
      - name: alert-logger
        webhook_configs:
          - url: http://alert-logger.monitoring.svc:8080/
            send_resolved: true
# Not useful on Kind - avoids "target down" noise
nodeExporter:
  enabled: false
kubeEtcd:
  enabled: false
kubeScheduler:
  enabled: false
kubeControllerManager:
  enabled: false
kubeProxy:
  enabled: false
'@

# ---------------------------------------------------------------- Istio metrics scraping
W "week5-monitoring/k8s/podmonitor-istio.yaml" @'
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: envoy-stats
  namespace: monitoring
  labels:
    release: kube-prometheus-stack
spec:
  namespaceSelector:
    any: true
  selector:
    matchExpressions:
      - {key: istio-prometheus-ignore, operator: DoesNotExist}
  podMetricsEndpoints:
    - port: http-envoy-prom
      path: /stats/prometheus
      interval: 15s
      relabelings:
        - action: keep
          sourceLabels: [__meta_kubernetes_pod_container_name]
          regex: istio-proxy
'@

# ---------------------------------------------------------------- Notification channel (webhook receiver that logs alerts)
W "week5-monitoring/k8s/alert-logger.yaml" @'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: alert-logger
  namespace: monitoring
spec:
  replicas: 1
  selector:
    matchLabels: {app: alert-logger}
  template:
    metadata:
      labels: {app: alert-logger}
    spec:
      containers:
        - name: echo
          image: mendhak/http-https-echo:31
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: alert-logger
  namespace: monitoring
spec:
  selector: {app: alert-logger}
  ports:
    - port: 8080
      targetPort: 8080
'@

# ---------------------------------------------------------------- Alert rules
W "week5-monitoring/k8s/alert-rules.yaml" @'
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: app-alerts
  namespace: monitoring
  labels:
    release: kube-prometheus-stack
spec:
  groups:
    - name: app.rules
      rules:
        - alert: HighLatency
          expr: histogram_quantile(0.95, sum(rate(istio_request_duration_milliseconds_bucket{reporter="source",destination_workload_namespace="__NS__"}[1m])) by (le, destination_workload)) > 500
          for: 1m
          labels:
            severity: warning
          annotations:
            summary: "High p95 latency on {{ $labels.destination_workload }}"
            description: "p95 latency is {{ $value | printf \"%.0f\" }} ms (threshold 500 ms) for 1m."
            runbook: "week5-monitoring/docs/RUNBOOK.md#highlatency"
        - alert: HighErrorRate
          expr: 100 * sum(rate(istio_requests_total{reporter="source",destination_workload_namespace="__NS__",response_code=~"5.."}[1m])) by (destination_workload) / sum(rate(istio_requests_total{reporter="source",destination_workload_namespace="__NS__"}[1m])) by (destination_workload) > 5
          for: 1m
          labels:
            severity: critical
          annotations:
            summary: "5xx error rate above 5% on {{ $labels.destination_workload }}"
            description: "Error rate is {{ $value | printf \"%.1f\" }}% for 1m."
            runbook: "week5-monitoring/docs/RUNBOOK.md#higherrorrate"
        - alert: PodCrashLooping
          expr: increase(kube_pod_container_status_restarts_total{namespace="__NS__"}[10m]) > 2
          for: 1m
          labels:
            severity: critical
          annotations:
            summary: "Pod {{ $labels.pod }} is crash looping"
            description: "Container {{ $labels.container }} restarted {{ $value | printf \"%.0f\" }} times in 10m."
            runbook: "week5-monitoring/docs/RUNBOOK.md#podcrashlooping"
        - alert: PodNotReady
          expr: kube_pod_status_ready{namespace="__NS__",condition="true"} == 0
          for: 2m
          labels:
            severity: warning
          annotations:
            summary: "Pod {{ $labels.pod }} not ready"
            description: "Pod has been NotReady for over 2m."
            runbook: "week5-monitoring/docs/RUNBOOK.md#podnotready"
'@

# ---------------------------------------------------------------- Grafana dashboard (provisioned via ConfigMap + sidecar)
$sel = 'reporter=\"source\",destination_workload_namespace=~\"$namespace\"'
$ds  = '{"type":"prometheus","uid":"prometheus"}'
$dash = @'
{
  "uid": "golden-signals",
  "title": "App Golden Signals (Istio)",
  "tags": ["week5", "golden-signals"],
  "timezone": "browser",
  "schemaVersion": 39,
  "version": 1,
  "refresh": "10s",
  "time": {"from": "now-15m", "to": "now"},
  "templating": {"list": [{
    "name": "namespace", "label": "Namespace", "type": "query",
    "datasource": __DS__,
    "query": "label_values(istio_requests_total, destination_workload_namespace)",
    "refresh": 2, "includeAll": true, "multi": true,
    "current": {"selected": true, "text": "All", "value": "$__all"}
  }]},
  "panels": [
    {"id": 1, "type": "stat", "title": "Requests / sec", "datasource": __DS__,
     "gridPos": {"x": 0, "y": 0, "w": 6, "h": 4},
     "fieldConfig": {"defaults": {"unit": "reqps"}, "overrides": []},
     "targets": [{"refId": "A", "expr": "sum(rate(istio_requests_total{__SEL__}[1m]))"}]},
    {"id": 2, "type": "stat", "title": "Error rate (5xx)", "datasource": __DS__,
     "gridPos": {"x": 6, "y": 0, "w": 6, "h": 4},
     "fieldConfig": {"defaults": {"unit": "percent", "thresholds": {"mode": "absolute", "steps": [{"color": "green", "value": null}, {"color": "orange", "value": 1}, {"color": "red", "value": 5}]}}, "overrides": []},
     "targets": [{"refId": "A", "expr": "100 * (sum(rate(istio_requests_total{__SEL__,response_code=~\"5..\"}[1m])) or vector(0)) / sum(rate(istio_requests_total{__SEL__}[1m]))"}]},
    {"id": 3, "type": "stat", "title": "p95 latency", "datasource": __DS__,
     "gridPos": {"x": 12, "y": 0, "w": 6, "h": 4},
     "fieldConfig": {"defaults": {"unit": "ms", "thresholds": {"mode": "absolute", "steps": [{"color": "green", "value": null}, {"color": "orange", "value": 300}, {"color": "red", "value": 500}]}}, "overrides": []},
     "targets": [{"refId": "A", "expr": "histogram_quantile(0.95, sum(rate(istio_request_duration_milliseconds_bucket{__SEL__}[1m])) by (le))"}]},
    {"id": 4, "type": "stat", "title": "Container restarts (5m)", "datasource": __DS__,
     "gridPos": {"x": 18, "y": 0, "w": 6, "h": 4},
     "fieldConfig": {"defaults": {"thresholds": {"mode": "absolute", "steps": [{"color": "green", "value": null}, {"color": "red", "value": 3}]}}, "overrides": []},
     "targets": [{"refId": "A", "expr": "sum(increase(kube_pod_container_status_restarts_total{namespace=~\"$namespace\"}[5m])) or vector(0)"}]},
    {"id": 5, "type": "timeseries", "title": "Request rate by workload", "datasource": __DS__,
     "gridPos": {"x": 0, "y": 4, "w": 12, "h": 8},
     "fieldConfig": {"defaults": {"unit": "reqps"}, "overrides": []},
     "targets": [{"refId": "A", "legendFormat": "{{destination_workload}}", "expr": "sum(rate(istio_requests_total{__SEL__}[1m])) by (destination_workload)"}]},
    {"id": 6, "type": "timeseries", "title": "Error rate % by workload (5xx)", "datasource": __DS__,
     "gridPos": {"x": 12, "y": 4, "w": 12, "h": 8},
     "fieldConfig": {"defaults": {"unit": "percent", "min": 0}, "overrides": []},
     "targets": [{"refId": "A", "legendFormat": "{{destination_workload}}", "expr": "100 * (sum(rate(istio_requests_total{__SEL__,response_code=~\"5..\"}[1m])) by (destination_workload) or sum(rate(istio_requests_total{__SEL__}[1m])) by (destination_workload) * 0) / sum(rate(istio_requests_total{__SEL__}[1m])) by (destination_workload)"}]},
    {"id": 7, "type": "timeseries", "title": "Latency p50 / p95 / p99", "datasource": __DS__,
     "gridPos": {"x": 0, "y": 12, "w": 12, "h": 8},
     "fieldConfig": {"defaults": {"unit": "ms"}, "overrides": []},
     "targets": [
       {"refId": "A", "legendFormat": "p50", "expr": "histogram_quantile(0.50, sum(rate(istio_request_duration_milliseconds_bucket{__SEL__}[1m])) by (le))"},
       {"refId": "B", "legendFormat": "p95", "expr": "histogram_quantile(0.95, sum(rate(istio_request_duration_milliseconds_bucket{__SEL__}[1m])) by (le))"},
       {"refId": "C", "legendFormat": "p99", "expr": "histogram_quantile(0.99, sum(rate(istio_request_duration_milliseconds_bucket{__SEL__}[1m])) by (le))"}]},
    {"id": 8, "type": "timeseries", "title": "Container restarts by pod", "datasource": __DS__,
     "gridPos": {"x": 12, "y": 12, "w": 12, "h": 8},
     "fieldConfig": {"defaults": {}, "overrides": []},
     "targets": [{"refId": "A", "legendFormat": "{{pod}}", "expr": "sum(increase(kube_pod_container_status_restarts_total{namespace=~\"$namespace\"}[5m])) by (pod)"}]}
  ]
}
'@
$dash = $dash.Replace('__SEL__', $sel).Replace('__DS__', $ds)
W "week5-monitoring/grafana/golden-signals.json" $dash

# ---------------------------------------------------------------- Test / demo helper
W "week5-monitoring/scripts/test-alerts.ps1" @'
# Simulate load and deliberately trigger alerts.
# Usage: .\week5-monitoring\scripts\test-alerts.ps1 -Mode load|latency|errors|crash|ports|status|cleanup
param(
  [ValidateSet("load","latency","errors","crash","ports","status","cleanup")][string]$Mode = "status",
  [string]$Namespace = "__NS__",
  [string]$Service = "__SVC__"
)
$Target = "http://$Service.$Namespace.svc.cluster.local"

function Fault($fault) {
@"
apiVersion: networking.istio.io/v1beta1
kind: VirtualService
metadata:
  name: fault-test
  namespace: $Namespace
spec:
  hosts: [$Service]
  http:
    - fault:
$fault
      route:
        - destination:
            host: $Service
"@ | kubectl apply -f -
}

switch ($Mode) {
  "load" {
    # Needs sidecar injection in the namespace (mTLS STRICT rejects plain pods)
    kubectl create deployment load-generator -n $Namespace --image=curlimages/curl --replicas=2 -- sh -c "sleep 20; while true; do curl -s -o /dev/null $Target/; curl -s -o /dev/null $Target/health; sleep 0.05; done"
    Write-Host "Load running (starts in ~30s). Open Grafana > App Golden Signals."
  }
  "latency" {
    Fault "        delay:`n          percentage: {value: 100}`n          fixedDelay: 1s"
    Write-Host "1s delay injected -> HighLatency fires after ~2-3 min (needs load running)."
  }
  "errors" {
    Fault "        abort:`n          percentage: {value: 50}`n          httpStatus: 503"
    Write-Host "50% 503s injected -> HighErrorRate fires after ~2-3 min (needs load running)."
  }
  "crash" {
    kubectl run crash-test -n $Namespace --image=busybox --restart=Always -- sh -c "exit 1"
    Write-Host "Crashing pod created -> PodCrashLooping fires after ~3 min."
  }
  "ports" {
    Start-Process kubectl "port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80"
    Start-Process kubectl "port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090"
    Start-Process kubectl "port-forward -n monitoring svc/kube-prometheus-stack-alertmanager 9093:9093"
    Write-Host "Grafana http://localhost:3000 (admin / admin123) | Prometheus :9090 | Alertmanager :9093"
  }
  "status" {
    kubectl get pods -n monitoring
    kubectl get prometheusrule -n monitoring
    Write-Host "Alert notifications:  kubectl logs -n monitoring deploy/alert-logger --tail=40"
  }
  "cleanup" {
    kubectl delete deployment load-generator -n $Namespace --ignore-not-found
    kubectl delete virtualservice fault-test -n $Namespace --ignore-not-found
    kubectl delete pod crash-test -n $Namespace --ignore-not-found
  }
}
'@

# ---------------------------------------------------------------- Runbook
W "week5-monitoring/docs/RUNBOOK.md" @'
# Runbook - Alert Responses

Namespace: `__NS__` | Cluster: Kind `devops` | Dashboard: Grafana > **App Golden Signals (Istio)**
Alerts are delivered by Alertmanager to the `alert-logger` webhook (`kubectl logs -n monitoring deploy/alert-logger --tail=40`).

| Alert | Severity | Condition |
|---|---|---|
| HighLatency | warning | p95 latency > 500 ms for 1m |
| HighErrorRate | critical | 5xx ratio > 5% for 1m |
| PodCrashLooping | critical | > 2 container restarts in 10m |
| PodNotReady | warning | Pod not Ready for 2m |

First steps for any alert: open the dashboard, note the time it started, run `kubectl get pods -n __NS__`.

## HighLatency
**Impact:** users see slow responses.
**Diagnose**
1. Dashboard > Latency panel: is it one workload or all?
2. `kubectl top pods -n __NS__` (CPU/memory pressure?)
3. `kubectl logs deploy/<workload> -n __NS__ --tail=50`
4. `kubectl get virtualservice -n __NS__` (leftover delay/fault rules?)

**Fix:** remove fault rules, scale up (`kubectl scale deploy/<workload> --replicas=3 -n __NS__`), or roll back the last deploy (`kubectl rollout undo deploy/<workload> -n __NS__`).
**Escalate:** if p95 stays > 500 ms for 15 min after the fix.

## HighErrorRate
**Impact:** requests are failing (5xx).
**Diagnose**
1. Dashboard > Error rate panel: which workload?
2. `kubectl logs deploy/<workload> -n __NS__ --tail=100`
3. `kubectl get pods -n __NS__` (restarts, not ready?)
4. Recent change? Check ArgoCD / GitHub Actions run.

**Fix:** roll back (`kubectl rollout undo`), restart (`kubectl rollout restart deploy/<workload> -n __NS__`), or remove fault rules (`kubectl delete virtualservice fault-test -n __NS__`).
**Escalate:** immediately if error rate > 25% or the issue lasts > 10 min.

## PodCrashLooping
**Impact:** reduced capacity or service down.
**Diagnose**
1. `kubectl get pods -n __NS__` (look for CrashLoopBackOff)
2. `kubectl describe pod <pod> -n __NS__` (exit code, OOMKilled, probe failures)
3. `kubectl logs <pod> -n __NS__ --previous`

**Fix:** fix config/image, raise memory limits if OOMKilled, or roll back. Delete test pods: `kubectl delete pod crash-test -n __NS__`.
**Escalate:** if it keeps crashing after rollback.

## PodNotReady
**Impact:** pod is not receiving traffic.
**Diagnose:** `kubectl describe pod <pod> -n __NS__` (readiness probe, image pull, scheduling events).
**Fix:** correct the probe/config or image tag; check node resources.

## Alert test record
Fill in after running the test (see `scripts/test-alerts.ps1`).

| Item | Result |
|---|---|
| Alert triggered | PodCrashLooping (`test-alerts.ps1 -Mode crash`) |
| Time triggered | |
| Time notification received | |
| Steps followed from this runbook | |
| Time to resolve | |
| Notes | |
'@

# ---------------------------------------------------------------- Week 5 README
W "week5-monitoring/README.md" @'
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
'@

W "week5-monitoring/docs/screenshots/.gitkeep" ""

# Pointer in root README
if (Test-Path "README.md") {
  if (-not (Select-String -Path "README.md" -Pattern "week5-monitoring" -Quiet)) {
    Add-Content "README.md" "`n## Week 5 - Observability`nPrometheus + Grafana + Alertmanager via Helm. See [week5-monitoring/README.md](week5-monitoring/README.md) and the [runbook](week5-monitoring/docs/RUNBOOK.md).`n"
    Write-Host "  updated README.md"
  }
}

if ($FilesOnly) { Write-Host "Files created (deploy skipped)."; return }

# ---------------------------------------------------------------- Deploy
Write-Host "== Deploying to cluster =="
kubectl config use-context kind-devops; Chk
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts; Chk
helm repo update; Chk
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -; Chk
helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack -n monitoring -f week5-monitoring/helm/values.yaml --wait --timeout 10m; Chk
kubectl apply -f week5-monitoring/k8s/; Chk
kubectl create configmap golden-signals-dashboard -n monitoring --from-file=golden-signals.json=week5-monitoring/grafana/golden-signals.json --dry-run=client -o yaml | kubectl apply -f -; Chk
kubectl label configmap golden-signals-dashboard -n monitoring grafana_dashboard=1 --overwrite; Chk

Write-Host ""
Write-Host "== Done. Next =="
Write-Host "1) .\week5-monitoring\scripts\test-alerts.ps1 -Mode ports     (Grafana: http://localhost:3000  admin / admin123)"
Write-Host "2) .\week5-monitoring\scripts\test-alerts.ps1 -Mode load      then open dashboard 'App Golden Signals (Istio)'"
Write-Host "3) .\week5-monitoring\scripts\test-alerts.ps1 -Mode crash     (or latency / errors) and wait ~3 min"
Write-Host "4) Save screenshots to week5-monitoring\docs\screenshots\, then:"
Write-Host "   git add . ; git commit -m 'Week 5: Prometheus, Grafana, Alertmanager, runbook' ; git push"