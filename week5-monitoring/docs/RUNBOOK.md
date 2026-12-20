# Runbook - Alert Responses

Namespace: `default` | Cluster: Kind `devops` | Dashboard: Grafana > **App Golden Signals (Istio)**
Alerts are delivered by Alertmanager to the `alert-logger` webhook (`kubectl logs -n monitoring deploy/alert-logger --tail=40`).

| Alert | Severity | Condition |
|---|---|---|
| HighLatency | warning | p95 latency > 500 ms for 1m |
| HighErrorRate | critical | 5xx ratio > 5% for 1m |
| PodCrashLooping | critical | > 2 container restarts in 10m |
| PodNotReady | warning | Pod not Ready for 2m |

First steps for any alert: open the dashboard, note the time it started, run `kubectl get pods -n default`.

## HighLatency
**Impact:** users see slow responses.
**Diagnose**
1. Dashboard > Latency panel: is it one workload or all?
2. `kubectl top pods -n default` (CPU/memory pressure?)
3. `kubectl logs deploy/<workload> -n default --tail=50`
4. `kubectl get virtualservice -n default` (leftover delay/fault rules?)

**Fix:** remove fault rules, scale up (`kubectl scale deploy/<workload> --replicas=3 -n default`), or roll back the last deploy (`kubectl rollout undo deploy/<workload> -n default`).
**Escalate:** if p95 stays > 500 ms for 15 min after the fix.

## HighErrorRate
**Impact:** requests are failing (5xx).
**Diagnose**
1. Dashboard > Error rate panel: which workload?
2. `kubectl logs deploy/<workload> -n default --tail=100`
3. `kubectl get pods -n default` (restarts, not ready?)
4. Recent change? Check ArgoCD / GitHub Actions run.

**Fix:** roll back (`kubectl rollout undo`), restart (`kubectl rollout restart deploy/<workload> -n default`), or remove fault rules (`kubectl delete virtualservice fault-test -n default`).
**Escalate:** immediately if error rate > 25% or the issue lasts > 10 min.

## PodCrashLooping
**Impact:** reduced capacity or service down.
**Diagnose**
1. `kubectl get pods -n default` (look for CrashLoopBackOff)
2. `kubectl describe pod <pod> -n default` (exit code, OOMKilled, probe failures)
3. `kubectl logs <pod> -n default --previous`

**Fix:** fix config/image, raise memory limits if OOMKilled, or roll back. Delete test pods: `kubectl delete pod crash-test -n default`.
**Escalate:** if it keeps crashing after rollback.

## PodNotReady
**Impact:** pod is not receiving traffic.
**Diagnose:** `kubectl describe pod <pod> -n default` (readiness probe, image pull, scheduling events).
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