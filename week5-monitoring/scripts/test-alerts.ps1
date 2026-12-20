# Simulate load and deliberately trigger alerts.
# Usage: .\week5-monitoring\scripts\test-alerts.ps1 -Mode load|latency|errors|crash|ports|status|cleanup
param(
  [ValidateSet("load","latency","errors","crash","ports","status","cleanup")][string]$Mode = "status",
  [string]$Namespace = "default",
  [string]$Service = "frontend"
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