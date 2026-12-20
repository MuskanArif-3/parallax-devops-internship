# Parallax Labs DevOps Internship (Track B)

This repo has my work for the 6-week DevOps internship.
I use one repo for all weeks and update this README every week.

**Current progress:** Week 1 âœ… | Week 2 âœ… | Week 3 (Kong, CI)

---

## What I built in Week 1

Two small microservices in Python (FastAPI), each running in its own Docker container:

- **Backend**: JSON API on port `8000`
- **Frontend**: web page on port `8080` that calls the backend

Both have `/health` and `/info` endpoints.

## Architecture

```mermaid
flowchart LR
    U[User / curl] -->|port 8080| F[Frontend container]
    F -->|http://backend:8000| B[Backend container]
    U -->|port 8000| B
```

## Folder structure

```
.
â”œâ”€â”€ services/
â”‚   â”œâ”€â”€ frontend/    # app/main.py, Dockerfile, requirements.txt, .dockerignore
â”‚   â””â”€â”€ backend/     # app/main.py, Dockerfile, requirements.txt, .dockerignore
â”œâ”€â”€ helm/
â”‚   â””â”€â”€ microservices/
â”œâ”€â”€ kong/
â”œâ”€â”€ .github/workflows/ci.yml
â”œâ”€â”€ requirements-dev.txt
â””â”€â”€ README.md
```

## Tool versions

| Tool | Version |
|------|---------|
| Docker | Docker version 29.9.2, build a82e528 |
| kubectl | Client Version: v1.36.1 (Kustomize v5.8.1) |
| Helm | v4.3.2+g8346aaa |
| Terraform | Terraform v1.17.2 on windows_amd64 |
| Kind | paste output of `kind version` |
| Istio | paste output of `helm list -n istio-system` |

## Endpoints

| Service | Port | Endpoints |
|---------|------|-----------|
| Backend | 8000 | `/health`, `/info`, `/api/items` |
| Frontend | 8080 | `/`, `/health`, `/info` |

## How the Dockerfiles work

- **Multi-stage build:** stage 1 installs the Python packages, stage 2 copies only what is needed. This keeps the final image small.
- **Light base image:** `python:3.12-slim`.
- **Non-root user:** both images run as `USER 1001`.
- **.dockerignore:** keeps cache, git and venv files out of the image.
- **Pinned versions** in `requirements.txt`, so builds are the same every time.

## How to run (PowerShell)

```powershell
# 1. Build both images
docker build -t microservices/backend:1.0.0 services\backend
docker build -t microservices/frontend:1.0.0 services\frontend

# 2. Create a network so frontend can find backend by name
docker network create appnet

# 3. Run both containers
docker run -d --name backend --network appnet -p 8000:8000 microservices/backend:1.0.0
docker run -d --name frontend --network appnet -p 8080:8080 -e BACKEND_URL=http://backend:8000 microservices/frontend:1.0.0

# 4. Check
docker ps
```

Then open http://localhost:8080 in the browser.

To stop everything:

```powershell
docker rm -f backend frontend
docker network rm appnet
```

## Test results

```text
curl.exe localhost:8000/health
{"status":"ok"}

curl.exe localhost:8000/info
{"service":"backend","version":"1.0.0","hostname":"c48e5609269c","uptime_seconds":1951}

curl.exe localhost:8080/health
{"status":"ok"}

curl.exe localhost:8080/info
{"service":"frontend","version":"1.0.0","hostname":"110d3157979c","uptime_seconds":363}
```

Non-root check:

```text
docker exec backend id
uid=1001 gid=0(root) groups=0(root)

docker exec frontend id
uid=1001 gid=0(root) groups=0(root)
```

Both containers run as user `1001`, not root.

## Image sizes

```text
microservices/backend:1.0.0     200MB (content size 48.5MB)
microservices/frontend:1.0.0    200MB (content size 48.5MB)
```

## Notes

- The frontend finds the backend using the Docker network name `backend`.
- `/health` has no dependencies, so it can be used for Kubernetes probes later.
- My first backend build failed because of a pip download timeout (slow internet). I fixed it by pinning package versions and adding `--default-timeout=100 --retries=5` to the pip command in the Dockerfile.
- Next week: Kubernetes (Minikube/Kind), Helm chart and Istio mTLS.

---

# Week 2: Helm, Service Mesh and mTLS

## What I built

- A local Kubernetes cluster using Kind
- A Helm chart in `helm/microservices` for the frontend and backend
- Istio installed with Helm, with automatic sidecar injection on the `demo` namespace
- Strict mTLS between frontend and backend using a `PeerAuthentication` resource
- A test from a pod without a sidecar, which is blocked

## Architecture

```mermaid
flowchart LR
    U[kubectl port-forward] --> F
    subgraph demo namespace - sidecar injection on
      F[frontend pod + envoy] -->|mTLS| B[backend pod + envoy]
    end
    X[test pod, no sidecar<br/>default namespace] -.->|plain HTTP blocked| B
```

## Helm chart values

| Value | Meaning | Default |
|-------|---------|---------|
| `backend.image` | backend image | `microservices/backend:1.0.0` |
| `backend.replicas` | number of backend pods | `1` |
| `backend.port` | backend port | `8000` |
| `frontend.image` | frontend image | `microservices/frontend:1.0.0` |
| `frontend.replicas` | number of frontend pods | `1` |
| `frontend.port` | frontend port | `8080` |
| `frontend.backendUrl` | address the frontend uses for the backend | `http://backend:8000` |
| `mtls.strict` | create the STRICT PeerAuthentication | `true` |

## Steps to reproduce (PowerShell)

Docker Desktop must be running with at least 6 GB memory.

**1. Create the cluster and load the images**

```powershell
kind create cluster --name devops
kubectl get nodes
kind load docker-image microservices/backend:1.0.0 --name devops
kind load docker-image microservices/frontend:1.0.0 --name devops
```

**2. Install Istio with Helm**

```powershell
helm repo add istio https://istio-release.storage.googleapis.com/charts
helm repo update
kubectl create namespace istio-system
helm install istio-base istio/base -n istio-system --set defaultRevision=default
helm install istiod istio/istiod -n istio-system --wait
kubectl get pods -n istio-system
```

**3. Create the app namespace with sidecar injection**

```powershell
kubectl create namespace demo
kubectl label namespace demo istio-injection=enabled
kubectl get namespace demo --show-labels
```

**4. Install the Helm chart**

```powershell
helm lint helm/microservices
helm install microservices helm/microservices -n demo
kubectl get pods -n demo
```

Each pod should show `2/2` (app container + Envoy sidecar).

**5. Check that frontend can reach backend**

```powershell
kubectl port-forward -n demo svc/frontend 8080:8080
```

In another terminal:

```powershell
curl.exe localhost:8080
```

**6. Check strict mTLS**

```powershell
kubectl get peerauthentication -n demo
kubectl run test-pod --rm -it --image=curlimages/curl -n default --restart=Never -- curl -sv --max-time 5 http://backend.demo.svc.cluster.local:8000/health
```

The test pod is in the `default` namespace, which has no sidecar. It sends plain HTTP, so the backend sidecar refuses it.

## Test results

Cluster:

```text
paste output of: kubectl get nodes
```

Istio:

```text
paste output of: kubectl get pods -n istio-system
```

App pods (2/2 means sidecar is injected):

```text
paste output of: kubectl get pods -n demo
```

Frontend to backend (allowed):

```text
paste output of: curl.exe localhost:8080
```

Mesh status:

```text
paste output of: kubectl get peerauthentication -n demo
paste output of: helm list -A
```

Un-injected pod (blocked):

```text
paste output of the test-pod curl command
```

## Notes

- Kind does not use Docker Desktop images directly, so I load them with `kind load docker-image`.
- Service ports are named `http`, which Istio needs to detect the protocol.
- `mtls.strict` in `values.yaml` turns the STRICT policy on or off, so I can test both cases.
## Approach

1. I started a local Kubernetes cluster with Kind, because it is light and runs inside Docker Desktop.
2. I turned the two Week 1 services into Kubernetes Deployments and Services, and packed them in one Helm chart so image, replicas, ports and the mTLS switch can be changed from `values.yaml`.
3. I installed Istio with its two Helm charts (`istio-base` and `istiod`). The base chart adds the Istio resource types (CRDs), and `istiod` is the control plane.
4. I labeled the `demo` namespace with `istio-injection=enabled`, so every pod there gets an Envoy sidecar automatically. This is why the pods show `2/2`.
5. I added a `PeerAuthentication` with mode `STRICT`, so only traffic with mTLS is accepted in the namespace.
6. To prove it works, I called the backend from a pod in the `default` namespace, which has no sidecar. The connection was reset. The frontend, which has a sidecar, still reaches the backend.

## Problems I faced

- Installing the Helm chart first failed with `no matches for kind PeerAuthentication`, because Istio was not installed yet. Installing Istio first fixed it.
- Docker Desktop was not running when I first created the Kind cluster, so I started it and created the cluster again.

---

# Week 3: Kong Gateway and CI Pipeline

## What I built

- Kong API Gateway installed with Helm in the `kong` namespace, inside the Istio mesh
- An Ingress that sends traffic from Kong to the frontend
- API key authentication on the route (header `apikey`)
- Rate limiting of 5 requests per minute
- A GitHub Actions workflow that lints, tests, builds and pushes both Docker images
- Images tagged with the Git commit SHA and `latest`, pushed to GitHub Container Registry (ghcr.io)

## Architecture

```mermaid
flowchart LR
    C[curl with apikey] --> K[Kong gateway<br/>key-auth + rate-limit]
    subgraph kong namespace
      K
    end
    subgraph demo namespace
      F[frontend + envoy] -->|mTLS| B[backend + envoy]
    end
    K -->|mTLS| F
```

```mermaid
flowchart LR
    P[git push to main] --> T[lint and tests]
    T --> D[docker build]
    D --> R[ghcr.io image tagged with commit SHA]
```

## Gateway settings

| Setting | Value |
|---------|-------|
| Ingress class | `kong` |
| Route | `/` goes to service `frontend` on port 8080 |
| Auth | key-auth, header name `apikey` |
| Demo API key | `parallax-demo-key` (demo only, not a real secret) |
| Rate limit | 5 requests per minute, `policy: local` |

I put the `kong` namespace in the mesh (`istio-injection=enabled`). The `demo` namespace has strict mTLS, so a gateway without a sidecar would be rejected.

## Steps to reproduce (PowerShell)

The Kind cluster, Istio and the Helm chart from Week 2 must be running.

**1. Install Kong with Helm**

```powershell
helm repo add kong https://charts.konghq.com
helm repo update
kubectl create namespace kong
kubectl label namespace kong istio-injection=enabled
helm install kong kong/ingress -n kong -f helm/kong-values.yaml --wait --timeout 10m
kubectl get pods -n kong
```

**2. Apply the route, plugins and API key**

```powershell
kubectl apply -f kong/ -n demo
kubectl get ingress -n demo
kubectl get kongplugin -n demo
kubectl get kongconsumer -n demo
```

**3. Test the gateway**

```powershell
kubectl port-forward -n kong svc/kong-gateway-proxy 8000:80
```

In another terminal:

```powershell
curl.exe -i localhost:8000/
curl.exe -i -H "apikey: parallax-demo-key" localhost:8000/
```

**4. Test rate limiting** (wait one minute first)

```powershell
1..7 | ForEach-Object { curl.exe -s -o NUL -w "%{http_code}`n" -H "apikey: parallax-demo-key" localhost:8000/ }
```

The first requests return `200`, and after 5 in one minute the rest return `429`.

**5. CI pipeline**

Push to `main`, then open the Actions tab on GitHub. The `test` jobs run for backend and frontend, and then the `build` jobs push the images. The images are listed under Packages on the GitHub profile.

## Test results

Kong pods:

```text
paste output of: kubectl get pods -n kong
```

Route, plugins and consumer:

```text
paste output of: kubectl get ingress -n demo and kubectl get kongplugin -n demo and kubectl get kongconsumer -n demo
```

Without API key (blocked):

```text
paste output of: curl.exe -i localhost:8000/
```

With API key (allowed):

```text
paste output of: curl.exe -i -H "apikey: parallax-demo-key" localhost:8000/
```

Rate limiting:

```text
paste output of the rate limit loop
```

CI run and images:

```text
paste the link of the successful Actions run and the image tags from Packages
```

## Approach

1. I installed Kong with Helm as the single entry point and kept it inside the mesh, so traffic from Kong to the frontend still uses mTLS.
2. I used a standard Kubernetes Ingress for the route, and Kong plugins (`key-auth`, `rate-limiting`) attached to it with an annotation.
3. I wrote a small workflow with two jobs. The first one lints with flake8 and runs pytest for each service. The second one builds and pushes the images only after the tests pass and only on a push to `main`.
4. Every image gets two tags: the full commit SHA, so each build can be traced back to its code, and `latest`.
5. Kong runs inside the mesh (sidecar injected, pods 2/2) and routes with
   `service-upstream: true` (Service annotation) and `preserve-host: false`
   (Ingress annotation), so the Istio sidecar matches the request to the
   frontend service and applies mTLS under STRICT mode.

## Week 4: GitOps with ArgoCD

### What I built
- ArgoCD installed in the argocd namespace
- An ArgoCD Application (argocd/application.yaml) that watches helm/microservices in this repo, with automated sync, prune and self-heal
- Failure notifications through a Slack webhook (argocd/notifications.yaml, trigger on-sync-failed)

### Architecture
```mermaid
flowchart LR
    P[git push] --> CI[GitHub Actions: test + build]
    CI --> R[ghcr.io image tagged with commit SHA]
    P --> G[GitHub repo]
    G -->|ArgoCD watches| A[ArgoCD]
    A -->|sync| K[Kind cluster: demo namespace]
    A -.->|sync failed| S[Slack]
```

### Steps to reproduce (PowerShell)
```powershell
kubectl create namespace argocd
kubectl apply -n argocd --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
helm uninstall microservices -n demo
kubectl apply -f argocd/application.yaml
kubectl get applications -n argocd
```

### GitOps test
I changed backend.replicas from 2 to 3 in helm/microservices/values.yaml and pushed. ArgoCD synced it without any manual command. Time from push until the cluster had 3 ready backend pods: 69 seconds (ArgoCD polls Git about every 3 minutes by default).

### Test results
See week4-outputs.txt for pod and application status.
## Week 5 - Observability
Prometheus + Grafana + Alertmanager via Helm. See [week5-monitoring/README.md](week5-monitoring/README.md) and the [runbook](week5-monitoring/docs/RUNBOOK.md).

