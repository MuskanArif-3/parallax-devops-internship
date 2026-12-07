# Week 4: ArgoCD GitOps setup. Run from repo root:
#   powershell -ExecutionPolicy Bypass -File .\week4.ps1
# Optional Slack webhook: .\week4.ps1 -SlackWebhook "https://hooks.slack.com/services/..."
param([string]$SlackWebhook = "")

$ErrorActionPreference = "Continue"
$utf8 = New-Object Text.UTF8Encoding $false

function Stop-Script($msg) { Write-Host "STOPPED: $msg" -ForegroundColor Red; exit 1 }

# 0. Docker + cluster
docker info *> $null
if ($LASTEXITCODE -ne 0) { Stop-Script "Docker Desktop is not running. Start it, wait for 'Engine running', run again." }
docker start devops-control-plane 2>$null | Out-Null
kubectl config use-context kind-devops | Out-Null
Write-Host "Waiting for cluster..."
$ok = $false
for ($i = 0; $i -lt 40; $i++) {
  kubectl get nodes *> $null
  if ($LASTEXITCODE -eq 0) { $ok = $true; break }
  Start-Sleep 5
}
if (-not $ok) { Stop-Script "Cluster not reachable. Run 'kind get clusters' and tell me the output." }
kubectl wait --for=condition=Ready node --all --timeout=180s

# 1. Install ArgoCD
New-Item -ItemType Directory -Force argocd | Out-Null
kubectl create namespace argocd 2>$null
kubectl apply -n argocd --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
if ($LASTEXITCODE -ne 0) { Stop-Script "ArgoCD install failed (internet/cluster). Send me the error above." }
kubectl wait --for=condition=established crd/applications.argoproj.io --timeout=180s
kubectl wait --for=condition=available deployment --all -n argocd --timeout=420s
kubectl rollout status statefulset/argocd-application-controller -n argocd --timeout=420s
kubectl get crd applications.argoproj.io *> $null
if ($LASTEXITCODE -ne 0) { Stop-Script "ArgoCD CRDs missing, install did not complete." }

# 2. Application manifest
@'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: microservices
  namespace: argocd
  annotations:
    notifications.argoproj.io/subscribe.on-sync-failed.slack: ""
spec:
  project: default
  source:
    repoURL: https://github.com/MuskanArif-3/parallax-devops-internship.git
    targetRevision: main
    path: helm/microservices
  destination:
    server: https://kubernetes.default.svc
    namespace: demo
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
'@ | Set-Content argocd/application.yaml -Encoding ascii

# 3. Slack notifications
@'
apiVersion: v1
kind: ConfigMap
metadata:
  name: argocd-notifications-cm
  namespace: argocd
data:
  service.webhook.slack: |
    url: $slack-url
    headers:
    - name: Content-Type
      value: application/json
  template.app-sync-failed: |
    webhook:
      slack:
        method: POST
        body: |
          {"text": "ArgoCD sync FAILED for {{.app.metadata.name}}: {{.app.status.operationState.message}}"}
  trigger.on-sync-failed: |
    - when: app.status.operationState.phase in ['Error', 'Failed']
      send: [app-sync-failed]
'@ | Set-Content argocd/notifications.yaml -Encoding ascii
if ($SlackWebhook -ne "") {
  kubectl apply -f argocd/notifications.yaml
  $patch = '{"stringData":{"slack-url":"' + $SlackWebhook + '"}}'
  kubectl -n argocd patch secret argocd-notifications-secret --type merge -p $patch
  kubectl rollout restart deployment argocd-notifications-controller -n argocd
}

# 4. Hand over to ArgoCD
helm uninstall microservices -n demo 2>$null
kubectl apply -f argocd/application.yaml
if ($LASTEXITCODE -ne 0) { Stop-Script "Could not apply argocd/application.yaml" }
Write-Host "Waiting for Synced/Healthy (up to 10 min)..."
$state = ""
for ($i = 0; $i -lt 120; $i++) {
  $state = kubectl get application microservices -n argocd -o jsonpath="{.status.sync.status}/{.status.health.status}" 2>$null
  if ($state -eq "Synced/Healthy") { break }
  Start-Sleep 5
}
kubectl get applications -n argocd
kubectl get pods -n demo
if ($state -ne "Synced/Healthy") { Stop-Script "Application is '$state', not Synced/Healthy. Send me: kubectl describe application microservices -n argocd" }

# 5. GitOps test: change backend replicas in Git, measure time until the cluster matches
$vf = "helm/microservices/values.yaml"
$txt = [IO.File]::ReadAllText("$PWD\$vf")
$m = [regex]::Match($txt, '(?s)backend:.*?replicas:\s*(\d+)')
if (-not $m.Success) { Stop-Script "backend replicas not found in values.yaml" }
$cur = [int]$m.Groups[1].Value
$target = if ($cur -eq 2) { 3 } else { 2 }
$new = $txt.Remove($m.Groups[1].Index, $m.Groups[1].Length).Insert($m.Groups[1].Index, "$target")
[IO.File]::WriteAllText("$PWD\$vf", $new, $utf8)
git add .
git commit -m "Week 4: GitOps test, backend replicas $cur to $target"
git push
if ($LASTEXITCODE -ne 0) { Stop-Script "git push failed" }
Write-Host "Pushed. Waiting for ArgoCD to sync (default Git poll is about 3 min)..."
$sw = [Diagnostics.Stopwatch]::StartNew()
$synced = $false
for ($i = 0; $i -lt 180; $i++) {
  $spec = kubectl get deploy backend -n demo -o jsonpath="{.spec.replicas}" 2>$null
  $ready = kubectl get deploy backend -n demo -o jsonpath="{.status.readyReplicas}" 2>$null
  if ($spec -eq "$target" -and $ready -eq "$target") { $synced = $true; break }
  Start-Sleep 5
}
$syncSeconds = [math]::Round($sw.Elapsed.TotalSeconds)
if (-not $synced) { Stop-Script "ArgoCD did not apply replicas=$target within 15 min. Send me: kubectl get application microservices -n argocd -o yaml" }
Write-Host "Push to $target ready replicas: $syncSeconds seconds"

# 6. Save outputs
$o = "week4-outputs.txt"
"== kubectl get pods -n argocd ==" | Out-File $o -Encoding utf8
kubectl get pods -n argocd | Out-File $o -Append -Encoding utf8
"" | Out-File $o -Append -Encoding utf8
"== kubectl get applications -n argocd ==" | Out-File $o -Append -Encoding utf8
kubectl get applications -n argocd | Out-File $o -Append -Encoding utf8
"" | Out-File $o -Append -Encoding utf8
"== kubectl get pods -n demo ==" | Out-File $o -Append -Encoding utf8
kubectl get pods -n demo | Out-File $o -Append -Encoding utf8
"" | Out-File $o -Append -Encoding utf8
"== GitOps test: backend.replicas $cur -> $target, push to cluster match = $syncSeconds seconds ==" | Out-File $o -Append -Encoding utf8

# 7. README: replace any old Week 4 section, fix progress line
$r = [IO.File]::ReadAllText("$PWD\README.md")
$idx = $r.IndexOf("## Week 4: GitOps with ArgoCD")
if ($idx -ge 0) { $r = $r.Substring(0, $idx).TrimEnd() + "`r`n" }
$r = [regex]::Replace($r, '(?m)^Current progress:.*$', 'Current progress: Week 1 done | Week 2 done | Week 3 done | Week 4 (GitOps)')
$sec = @"

## Week 4: GitOps with ArgoCD

### What I built
- ArgoCD installed in the argocd namespace
- An ArgoCD Application (argocd/application.yaml) that watches helm/microservices in this repo, with automated sync, prune and self-heal
- Failure notifications through a Slack webhook (argocd/notifications.yaml, trigger on-sync-failed)

### Architecture
``````mermaid
flowchart LR
    P[git push] --> CI[GitHub Actions: test + build]
    CI --> R[ghcr.io image tagged with commit SHA]
    P --> G[GitHub repo]
    G -->|ArgoCD watches| A[ArgoCD]
    A -->|sync| K[Kind cluster: demo namespace]
    A -.->|sync failed| S[Slack]
``````

### Steps to reproduce (PowerShell)
``````powershell
kubectl create namespace argocd
kubectl apply -n argocd --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
helm uninstall microservices -n demo
kubectl apply -f argocd/application.yaml
kubectl get applications -n argocd
``````

### GitOps test
I changed backend.replicas from $cur to $target in helm/microservices/values.yaml and pushed. ArgoCD synced it without any manual command. Time from push until the cluster had $target ready backend pods: $syncSeconds seconds (ArgoCD polls Git about every 3 minutes by default).

### Test results
See week4-outputs.txt for pod and application status.
"@
[IO.File]::WriteAllText("$PWD\README.md", $r + $sec, $utf8)
git add .
git commit -m "Week 4: README and outputs"
git push
Write-Host "DONE. Week 4 setup complete." -ForegroundColor Green