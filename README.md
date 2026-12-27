# Parallax Labs DevOps Internship (Track B)

A small two-service platform on Kubernetes with a service mesh, API gateway, CI, GitOps, monitoring and metric-driven canary releases.

## Architecture

```mermaid
flowchart LR
    Dev[git push] --> CI[GitHub Actions<br/>test, build]
    CI --> REG[GHCR image :sha]
    CI -->|commit new tag| Git[Git repo]
    Git --> Argo[ArgoCD]
    Argo --> RO[Argo Rollouts]
    subgraph Kind cluster with Istio STRICT mTLS
      C[Client + apikey] --> Kong --> FE[frontend]
      FE --> VS{VirtualService}
      VS --> ST[backend stable]
      VS --> CA[backend canary]
      RO -->|sets weights| VS
      P[Prometheus] -->|analysis| RO
    end
```

## Set up from scratch (Windows PowerShell)

Needs Docker Desktop (8 GB memory recommended), kind, kubectl, Helm and Git.

```powershell
git clone https://github.com/MuskanArif-3/parallax-devops-internship.git
cd parallax-devops-internship
powershell -ExecutionPolicy Bypass -File .\scripts\bootstrap.ps1
kubectl get applications -n argocd
kubectl get rollout,pods -n demo
```

The GHCR packages `parallax-backend` and `parallax-frontend` must be public. To reproduce in a fork, change the image and repo names in `ci.yml`, `values.yaml` and `argocd/application.yaml`.

## Release flow

1. A push that changes `services/` runs lint and tests, then builds and pushes both images.
2. The `deploy` job commits the new image tags to `helm/microservices/values.yaml`.
3. ArgoCD syncs the change and Argo Rollouts starts a canary for the backend.

The frontend is a normal Deployment with rolling updates. Run `git pull` before your next push, because CI adds a commit.

## Canary strategy

| Step | Canary traffic | Gate |
|------|----------------|------|
| 1 | 20% | wait 90s, then analysis |
| 2 | 50% | wait 60s, then analysis |
| 3 | 100% | canary becomes stable |

Analysis (Prometheus, Istio metrics of `backend-canary`): success rate at least 95% and p95 latency at most 500 ms. Each is checked 3 times; one failure aborts. A small `loadgen` pod provides traffic (`loadgen.enabled`).

## Automated rollback

When an analysis fails, Argo Rollouts aborts, sets canary traffic back to 0% and keeps the stable version serving. The rollout shows `Degraded` until Git is fixed. No manual cluster command is needed.

Test it:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\canary.ps1 -Mode bad   # every /info on the new version returns 500
powershell -ExecutionPolicy Bypass -File .\scripts\canary.ps1 -Mode fix
```

Manual recovery for any other bad release: `git revert <commit>` then `git push`.

## Verify end to end

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\canary.ps1 -Mode status
powershell -ExecutionPolicy Bypass -File .\scripts\canary.ps1 -Mode kong
```

Outputs are saved in `docs/evidence-*.txt`. Screenshots are in `docs/screenshots/`.

## More

- [Monitoring and alerts](week5-monitoring/README.md) and [runbook](week5-monitoring/docs/RUNBOOK.md)
- [Weeks 1-4 notes](docs/weekly-notes.md)

## Status

Verified: CI build and image tag update, ArgoCD sync (Synced/Healthy), backend rollout Healthy. Not yet verified on the live cluster: automated rollback and the Kong route after the Week 6 changes.
