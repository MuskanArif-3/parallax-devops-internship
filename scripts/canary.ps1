# Run from repo root: powershell -ExecutionPolicy Bypass -File .\scripts\canary.ps1 -Mode <mode>
#   status : watch the rollout and save evidence
#   bad    : release a failing version (automatic rollback expected)
#   fix    : restore the healthy version
#   kong   : check the route through Kong
param([ValidateSet("status","bad","fix","kong")][string]$Mode = "status", [string]$Name = "good")
$ErrorActionPreference = "Continue"

function Watch($file) {
  $log = @()
  for ($i = 0; $i -lt 48; $i++) {
    $phase = kubectl get rollout backend -n demo -o jsonpath="{.status.phase}"
    $step = kubectl get rollout backend -n demo -o jsonpath="{.status.currentStepIndex}"
    $weight = kubectl get virtualservice backend -n demo -o jsonpath="{.spec.http[0].route[1].weight}"
    $line = "$(Get-Date -Format HH:mm:ss) phase=$phase step=$step canaryWeight=$weight"
    Write-Host $line; $log += $line
    if ($i -gt 3 -and ($phase -eq "Healthy" -or $phase -eq "Degraded")) { break }
    Start-Sleep 10
  }
  $log += kubectl get rollout,analysisrun,pods -n demo
  $log += kubectl get rollout backend -n demo -o jsonpath="{.status.message}"
  $log | Out-File "docs/evidence-$file.txt" -Encoding utf8
  Write-Host "Saved docs/evidence-$file.txt" -ForegroundColor Green
}

function Release($rate, $msg) {
  git pull --rebase --autostash
  $f = "$PWD\helm\microservices\values.yaml"
  $t = [IO.File]::ReadAllText($f) -replace 'failRate: "[\d.]+"', "failRate: `"$rate`""
  [IO.File]::WriteAllText($f, $t)
  git commit -m $msg helm/microservices/values.yaml
  git push
  if ($LASTEXITCODE -ne 0) { Write-Host "git push failed" -ForegroundColor Red; exit 1 }
  kubectl annotate application microservices -n argocd argocd.argoproj.io/refresh=normal --overwrite
  Start-Sleep 20
}

if ($Mode -eq "status") { Watch $Name }
if ($Mode -eq "bad") { Release "1" "Canary test: release a failing backend"; Watch "rollback" }
if ($Mode -eq "fix") { Release "0" "Canary test: restore healthy backend"; Watch "restored" }
if ($Mode -eq "kong") {
  $pf = Start-Process kubectl -ArgumentList "port-forward -n kong svc/kong-gateway-proxy 8000:80" -PassThru -WindowStyle Hidden
  Start-Sleep 5
  $out = @("Without key:") + (curl.exe -s -i http://localhost:8000/) + @("", "With key:") + (curl.exe -s -i -H "apikey: parallax-demo-key" http://localhost:8000/)
  Stop-Process $pf.Id
  $out
  $out | Out-File docs/evidence-kong.txt -Encoding utf8
}
