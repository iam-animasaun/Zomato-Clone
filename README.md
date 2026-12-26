# Zomato clone: DevSecOps CI/CD on a Proxmox homelab

![Zomato home](home-page.png)

A React app (Zomato clone) built, scanned, tested, published and deployed by Jenkins on a
single Proxmox laptop (7.5 GB RAM), with no AWS. Every security check runs **before** an image is published.

## Architecture

| Role | Where it runs | Notes |
|---|---|---|
| Jenkins controller | LXC container (CT 302) | Pipelines and credentials |
| Jenkins agent | LXC container (CT 303) | Docker, Trivy, scanners; runs the builds |
| SonarQube | LXC container (CT 304), Docker Compose | Imported into Terraform; started only when needed (about 2.5 GB RAM) |
| Local registry | `192.168.20.90:5000` | Plain HTTP, LAN only; deploys pull from here |
| Docker Hub | `olatomiwa17/zomato-clone` | Public copy of every released image |
| Kubernetes | k3d cluster, namespace `zomato` | Restricted pod security; app on host port 8082 |
| Monitoring | Prometheus and Grafana in namespace `monitoring` | Grafana on port 3000 |
| Terraform | Proxmox provider, state in Garage (S3) | Manages the CI containers |

## Pipeline (`Jenkinsfile`)

1. **Git Checkout** (immutable tag = build number + short commit SHA)
2. **SonarQube Analysis** and **Quality Gate** (build stops if the gate fails)
3. **Install & Test** (`npm ci` and Jest inside the Dockerfile `test` stage, Node 18)
4. **OWASP Dependency-Check** (report-only)
5. **Trivy FS Scan** (repository vulnerabilities and secrets, report-only)
6. **Build Image** (`--pull`, daily-refreshed OS packages)
7. **Trivy Image Scan** (full report, plus a gate on fixable CRITICAL findings)
8. **Smoke Test** (starts the image: page, JS bundle, 404, security header, non-root)
9. **Push to Local Registry**, then **Push to Docker Hub**

## Other jobs
| Job / file | Purpose |
|---|---|
| `Jenkinsfile.deploy` (job `zomato-deploy`) | Deploys a chosen tag to the cluster from the local registry or Docker Hub, waits for the rollout, checks the URL |
| `Jenkinsfile.trivy-db` (job `trivy-db-update`) | Resumable, checksum-verified download of Trivy's vulnerability database |
| `Jenkinsfile.mirror` (job `mirror-image`) | Copies third-party images (for example Grafana) into the local registry |
| Dependency-Check database job | Refreshes the OWASP vulnerability data outside the pipeline |

## Files in the repository
| Path | Purpose |
|---|---|
| `Dockerfile` | Stages: `deps`, `test`, `builder`, runtime (Alpine's nginx, non-root user 10101, config validated at build time) |
| `nginx.conf` | Non-root nginx on port 8080, logs to stdout/stderr, security headers |
| `.dockerignore`, `sonar-project.properties` | Build context and SonarQube settings |
| `src/App.test.js` | Smoke test that renders the whole app |
| `k8s/` | `rbac.yaml`, `deployment.yaml`, `service.yaml`, `make-deployer-kubeconfig.sh` |
| `monitoring/` | `prometheus-values.yaml`, `grafana.yaml`, two Grafana dashboards (JSON) |
| `README-step-01.md` to `README-step-10.md` | What was done in each step and the problems solved |

![Grafana-page](grafana.png)

## How the original AWS design maps to the homelab

| Original | Homelab |
|---|---|
| EC2 servers via Terraform | Proxmox LXC containers via Terraform |
| Docker Hub only | Local registry for deploys, Docker Hub as the public copy |
| Scan after the push | Scan **before** the push |
| Deploy to a container | Deploy to Kubernetes with a least-privilege account |
| Prometheus and Grafana | Same, kept lean for the RAM budget |

## Lessons learned (the short list)
1. **Read the files you are given.** The repo's `jenkinsfile` was for MuleSoft and its Dockerfile ran a dev server.
2. **Fix the cause, not the symptom.** Skipping a preflight check hid a real version mismatch; upgrading `react-scripts` fixed it.
3. **A base-image tag can lag.** `apk upgrade` cannot update software built into an image; switching the nginx source fixed what retries could not.
4. **Make the unreliable parts resumable and separate.** Slow downloads (vulnerability databases, images) got their own jobs with retries and checksums.
5. **A test must prove it tests the right thing.** An empty port number once made the smoke test hit a different server.
6. **Validate early.** `nginx -t` at build time turns a runtime crash into a build error with a line number.
7. **Pin versions and mirror dependencies.** `latest` tags and remote pulls fail on a flaky network.
8. **Keep one owner per setting.** Mixing `kubectl edit` with Helm caused a conflict; the values file is the source of truth.
9. **Import before you apply** when bringing existing infrastructure under Terraform.
10. **Keep the repository equal to reality** (the NodePort mismatch would have broken access on the next deploy).

## Known debt and ideas for later
- Confirm the Jenkins metrics reach Prometheus (`up{job="jenkins"}`) so the pipeline dashboard fills in.
- Record the Trivy filesystem finding count in `README-step-05.md` and compare it with Dependency-Check's zero.
- Add real tests beyond the single smoke test, then import coverage into SonarQube.
- Alerting is off (Alertmanager disabled for RAM); failures are visible only on dashboards.
- The Trivy and Dependency-Check databases age: refresh them at the start of each work session.
- The deploy token expires after 30 days; the local registry has no authentication and no cleanup; there is one replica.
- Replace the remaining hand-made infrastructure with Terraform, and consider Ansible for what runs inside the containers.
