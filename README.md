# Parallax Labs DevOps Internship (Track B)

This repo has my work for the 6-week DevOps internship.
I use one repo for all weeks and update this README every week.

**Current progress:** Week 1 ✅ | Week 2 (Helm, Istio, mTLS)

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
├── services/
│   ├── frontend/    # app/main.py, Dockerfile, requirements.txt, .dockerignore
│   └── backend/     # app/main.py, Dockerfile, requirements.txt, .dockerignore
├── helm/
│   └── microservices/
└── README.md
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