# Builds the whole platform. Safe to re-run. From repo root:
#   powershell -ExecutionPolicy Bypass -File .\scripts\bootstrap.ps1
$ErrorActionPreference = "Continue"
function Check($msg) { if ($LASTEXITCODE -ne 0) { Write-Host "STOPPED: $msg" -ForegroundColor Red; exit 1 } }
function Ns($n) { kubectl create namespace $n --dry-run=client -o yaml | kubectl apply -f - }
function Installed($name, $ns) { helm status $name -n $ns *> $null; return ($LASTEXITCODE -eq 0) }

docker info *> $null; Check "Start Docker Desktop first"
if ((kind get clusters) -notcontains "devops") { kind create cluster --name devops; Check "kind create" }
docker start devops-control-plane *> $null
kubectl config use-context kind-devops
kubectl wait --for=condition=Ready node --all --timeout=300s; Check "cluster not ready"

helm repo add istio https://istio-release.storage.googleapis.com/charts --force-update
helm repo add kong https://charts.konghq.com --force-update
helm repo update

Ns istio-system; Ns demo; Ns kong; Ns monitoring; Ns argocd; Ns argo-rollouts
kubectl label namespace demo istio-injection=enabled --overwrite
kubectl label namespace kong istio-injection=enabled --overwrite

if (-not (Installed istio-base istio-system)) { helm install istio-base istio/base -n istio-system --set defaultRevision=default; Check "istio-base" }
if (-not (Installed istiod istio-system)) { helm install istiod istio/istiod -n istio-system --wait --timeout 10m; Check "istiod" }
if (-not (Installed kong kong)) { helm install kong kong/ingress -n kong -f helm/kong-values.yaml --wait --timeout 10m; Check "kong" }
if (-not (Installed kube-prometheus-stack monitoring)) {
  helm install kube-prometheus-stack oci://ghcr.io/prometheus-community/charts/kube-prometheus-stack -n monitoring -f week5-monitoring/helm/values.yaml --timeout 15m
  Check "monitoring"
}
kubectl wait --for=condition=established crd/prometheusrules.monitoring.coreos.com --timeout=180s
kubectl apply -f week5-monitoring/k8s/; Check "monitoring manifests"
kubectl create configmap golden-signals-dashboard -n monitoring --from-file=golden-signals.json=week5-monitoring/grafana/golden-signals.json --dry-run=client -o yaml | kubectl apply -f -
kubectl label configmap golden-signals-dashboard -n monitoring grafana_dashboard=1 --overwrite

kubectl apply -n argo-rollouts --server-side --force-conflicts -f https://github.com/argoproj/argo-rollouts/releases/latest/download/install.yaml; Check "argo rollouts"
kubectl wait --for=condition=available deployment/argo-rollouts -n argo-rollouts --timeout=600s; Check "argo rollouts not ready"

kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml; Check "argocd"
kubectl wait --for=condition=available deployment --all -n argocd --timeout=600s; Check "argocd not ready"

kubectl apply -f kong/ -n demo; Check "kong routes"
kubectl apply -f argocd/application.yaml; Check "application"
Write-Host "DONE. Check: kubectl get applications -n argocd" -ForegroundColor Green
