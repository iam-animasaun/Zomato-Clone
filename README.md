# 🍽️ **Zomato Clone: Secure Deployment with DevSecOps CI/CD**  

# Step 1: Fork and inspect the Zomato clone

## Goal
Understand what the app needs before automating anything, and decide how the
original AWS-based tutorial maps onto a Proxmox homelab).

## What we did
1. Mapped the tutorial's pipeline stages onto homelab equivalents
   (AWS services replaced by existing Jenkins, SonarQube, Trivy and the k3d cluster).
2. Forked the Zomato-Clone repository and reviewed its root files:
   `public/`, `src/`, `Dockerfile`, `jenkinsfile`, `package.json`, `package-lock.json`.
3. Read `package.json`, the `Dockerfile` and the `jenkinsfile`.

## Findings

| Finding | Why it matters | Resolution |
|---|---|---|
| `jenkinsfile` is a **MuleSoft/Anypoint Maven pipeline** (`mvn deploy`, CloudHub) | It has nothing to do with a React app and would fail immediately | Replace it with our own `Jenkinsfile` |
| File is named lowercase `jenkinsfile` | Jenkins' Script Path is case-sensitive | Rename to `Jenkinsfile` |
| `Dockerfile` ends with `CMD ["npm", "start"]` | That runs the webpack **development server** in production: slow, heavy on RAM, not meant to be exposed | Serve the static `build/` folder with nginx |
| Final image copies the whole `/app` (source, `node_modules`) | Large image and a bigger attack surface for Trivy to flag | Multi-stage build; only `build/` reaches the final image |
| Container runs as root | Violates least privilege | Use `nginx-unprivileged` (port 8080) |
| `react-scripts ^3.0.1` on Node 18 | webpack 4 fails with `ERR_OSSL_EVP_UNSUPPORTED` on OpenSSL 3 | `NODE_OPTIONS=--openssl-legacy-provider` in the build stage only |
| `react-scripts 3` has an old dependency tree | Expect many vulnerability findings later | Run scans in report-only mode first, then decide what to gate |
| `"test"` uses `--watchAll` | Never exits, would hang CI | Use `CI=true` when we add a test stage |
| `package-lock.json` present, no `.dockerignore` | Lockfile gives reproducible builds; without `.dockerignore` the build context is bloated | Use `npm ci`; add `.dockerignore` |
| No API keys needed | No secret to inject for the first build | Only registry credentials go into Jenkins |

# Step 2: Containerize the app and push it to Docker Hub

## Goal
Have Jenkins build a production-style image of the Zomato clone and publish it
to Docker Hub with an immutable tag, using credentials that never appear in the repo.

## Result
Jenkins build #5 finished with `SUCCESS` and pushed
`olatomiwa17/zomato-clone:5-5742551` (tag = build number + short commit SHA).

## What we built

| File | Purpose |
|---|---|
| `Dockerfile` | Multi-stage: Node 18 builds the React app, `nginxinc/nginx-unprivileged` serves the static files on port 8080 as a non-root user |
| `.dockerignore` | Keeps `node_modules`, `.git`, `.env` and docs out of the build context |
| `Jenkinsfile` | Stages: Git Checkout, Build Image, Push to Docker Hub; logout and local image cleanup in `post` |
| `package.json` / `package-lock.json` | `react-scripts` upgraded to 5.0.1, `typescript` ^4.9.5 added as a devDependency, `test:ci` script added |

## Setup done in the web UIs
1. Docker Hub: created a repository `zomato-clone` and a personal access token (Read & Write).
2. Jenkins: stored the token as a *Username with password* credential with ID `dockerhub`.
3. Jenkins: created the `zomato-pipeline` job using "Pipeline script from SCM" with script path `Jenkinsfile`.

## Challenges and solutions

| # | Problem | Cause | Solution |
|---|---|---|---|
| 1 | The repo's `jenkinsfile` could not work | It was a MuleSoft/Anypoint Maven pipeline unrelated to a React app, and the name was lowercase | Replaced it with our own `Jenkinsfile` |
| 2 | Original `Dockerfile` was unsuitable | It ran `npm start` (webpack dev server) as root and shipped source plus `node_modules` | Multi-stage build serving static files with non-root nginx |
| 3 | `npm ci` failed with network errors after ~3 minutes | Intermittent connectivity/DNS on the build agent; one dropped download fails the whole install | Retry loop (5 attempts), cache mount so retries resume, lower `maxsockets`, longer timeouts, `--no-audit` |
| 4 | Build refused to start (preflight check) | `react-scripts` 3 expects ESLint 5/6 but `package.json` also lists ESLint 8 | Temporary `SKIP_PREFLIGHT_CHECK=true` (later removed) |
| 5 | `ERR_PACKAGE_PATH_NOT_EXPORTED` from `eslint` | The ESLint plugin bundled with `react-scripts` 3 cannot work with ESLint 8 | Proper fix: upgrade to `react-scripts` 5.0.1, then remove both workarounds from the `Dockerfile` |
| 6 | First regenerated lockfile failed `npm ci` | npm resolved TypeScript 7 for an optional peer dependency, but `react-scripts` 5 accepts only TypeScript 3 or 4 | Added `typescript` ^4.9.5 as a devDependency and re-verified `npm ci` from a clean `node_modules` |

## Best practices applied
- Credentials are stored only in Jenkins and read through `withCredentials`; the secret is passed to `docker login` via stdin and never interpolated by Groovy.
- A Docker Hub access token is used instead of the account password, so it can be revoked on its own.
- Immutable tags (build number + commit SHA) instead of `latest`.
- Reproducible installs with `npm ci` and a lockfile; no dev server in the runtime image.
- The final image contains no Node, no source code and runs as a non-root user.
- `post` always runs `docker logout` and removes the local image to free disk space on the agent.

# Step 3: SonarQube code analysis and quality gate

## Goal
Analyse the source code before any image is built, and stop the pipeline if the
code does not meet the quality gate, so bad code never reaches Docker Hub.

## Result
Jenkins build #6 passed end to end: the SonarQube task finished with `SUCCESS`,
the quality gate returned `OK`, and the image `olatomiwa17/zomato-clone:6-efb6b9a`
was built and pushed.

## What we added

| File / setting | Purpose |
|---|---|
| `sonar-project.properties` | Project key `zomato-clone`, scans `src`, excludes `node_modules`, `build` and test files; contains no URL and no token |
| `Jenkinsfile`: **SonarQube Analysis** stage | Runs the scanner through `withSonarQubeEnv`, so Jenkins supplies the server URL and token |
| `Jenkinsfile`: **Quality Gate** stage | `waitForQualityGate abortPipeline: true` inside a 5-minute timeout |

## How it works
1. The scanner on the Jenkins agent reads the code and uploads the results to SonarQube.
2. SonarQube processes them in the background (the log shows `IN_PROGRESS`, then `SUCCESS`).
3. SonarQube calls the Jenkins webhook with the outcome, and the Quality Gate stage
   continues or aborts the build depending on the result.

The fact that the gate stage finished means the SonarQube-to-Jenkins webhook works.

## Challenges and lessons

| Problem | Cause | Solution / lesson |
|---|---|---|
| SonarQube was not running when we started | The compose stack had been brought down with `docker compose down` | `down` removes containers but keeps named volumes, so data survives. `down -v` would delete the volumes and the data. Start again with `docker compose up -d` after checking `docker volume ls` |
| Resource pressure | SonarQube needs about 2.5 GB of the 7.5 GB RAM | Run it only while it is needed; stop it afterwards |

# Step 4: Dependency install, unit tests and OWASP Dependency-Check

## Goal
Fail early if dependencies are broken or tests fail, and produce a dependency
vulnerability report, before any image is built or pushed.

## Result
Jenkins build #8 finished with `SUCCESS` and pushed `olatomiwa17/zomato-clone:8-992a98b`.

Pipeline order so far:
Git Checkout > SonarQube Analysis > Quality Gate > Install & Test >
OWASP Dependency-Check > Build Image > Push to Docker Hub

## Design decisions

| Decision | Reason |
|---|---|
| Run `npm ci` and the tests **inside Docker** (a `test` stage in the `Dockerfile`) instead of on the agent | The agent has Node 22 but the production image uses Node 18; testing on a different version than the one that ships hides problems. It also leaves no root-owned `node_modules` in the Jenkins workspace |
| `Dockerfile` split into `deps`, `test`, `builder` and runtime stages | `npm ci` runs once and is cached; the test stage is only built with `--target test`, so it never ends up in the production image |
| `CI=true` and `npm run test:ci -- --passWithNoTests` | Jest runs once and exits instead of waiting in watch mode; the stage stays green if the repo has no test files |
| Dependency-Check runs with `--noupdate` against a database kept fresh by the separate `dc-db-update` job | The first database download took about 14 minutes; refreshing it inside every build would make the pipeline unusably slow |
| Dependency-Check is **report-only** (no failure threshold) | Its npm coverage is weak (see below), so a gate would give false confidence; we first need to see what it finds |
| Scan `package-lock.json` only | It lists the exact installed versions and avoids scanning a huge `node_modules` tree |

## Things to understand
- **Why two scanners:** Dependency-Check matches library names against the NVD database.
  Its npm and yarn audit analyzers are disabled, so it can miss vulnerabilities that
  Trivy finds in the same lockfile. Comparing the two reports is part of the exercise.
- **The database ages:** re-run `dc-db-update` periodically, otherwise the report is based on old data.
- **Test coverage is still 0%:** the stage proves the tests run, not that the code is well tested.

## Findings
- **Dependency-Check:** "No Vulnerabilities Found". This is expected for an npm project here, not proof of a
  clean dependency tree: the npm/yarn audit analyzers are disabled, so it can only match libraries by name.
  `react-scripts` 5 also pulls in many old transitive packages, which Trivy should flag in the next step.
- **Unit tests:** Jest reported "No tests found". The stage is green only because of `--passWithNoTests`,
  so it proves the toolchain runs, not that the app is tested.

## Challenges and solutions

| Problem | Cause | Solution / lesson |
|---|---|---|
| Build #7 failed | CT 304 (SonarQube) had been stopped to free RAM, and the pipeline's analysis and quality-gate stages need the server | Start CT 304 before running the full pipeline; build #8 passed once it was up. The pipeline is correct to fail here: skipping a security gate should be a deliberate choice, not a side effect of a stopped container |
| Limited RAM (7.5 GB) forces services to be stopped | SonarQube needs about 2.5 GB | Consider a `RUN_SONAR` build parameter (default on) so skipping the analysis is explicit and visible in the build record |

# Step 5: Trivy scanning (repository and image)

## Goal
Scan the repository and the built image for known vulnerabilities, and stop a
vulnerable image from reaching Docker Hub.

## Result
Jenkins build #22 finished with `SUCCESS`. The Trivy image scan of
`olatomiwa17/zomato-clone:22-b025523` (alpine 3.24.4) reported **0 vulnerabilities**, and the
image was pushed.

## What the pipeline does now

| Stage | Behaviour |
|---|---|
| **Trivy FS Scan** | Scans the repo (`package-lock.json`) for HIGH/CRITICAL vulnerabilities and for committed secrets. Report-only; output archived as `trivy-fs.txt` |
| **Trivy Image Scan** | Runs **before** the push. First a full report of fixable HIGH/CRITICAL findings (`trivy-image.txt`), then a gate that fails the build on any fixable CRITICAL finding |
| Both scans | Use `--skip-db-update` (the database is refreshed by a separate job) and a 15-minute timeout |

## Challenges and solutions

| # | Problem | Cause | Solution |
|---|---|---|---|
| 1 | Gate stopped build #9: 9 fixable CRITICAL findings (brotli, OpenSSL, six nginx) | The `nginxinc/nginx-unprivileged:1.28-alpine` base was behind on fixes | Added `apk upgrade` (as root, then back to the unprivileged user): cleared brotli and OpenSSL. nginx remained |
| 2 | nginx findings stayed after moving to the 1.30 branch (4 CRITICAL, nginx 1.30.6 installed, fix in 1.30.7) | The nginx in nginx.org-based images is built into the image, so `apk upgrade` cannot update it; a fix only arrives when the image is rebuilt. `--pull` and a daily cache-busting build argument did not help | Replaced the runtime stage with `alpine:3.24` plus Alpine's own `nginx` package, which Alpine patches in its repository |
| 3 | The replacement needed a non-root nginx setup | Alpine's default config expects root and writes to root-owned directories | Added `nginx.conf`: port 8080, pid and temp files in `/tmp`, logs to stdout/stderr, numeric UID 10101 so Kubernetes can verify non-root. Config tested locally as an unprivileged user (200, 404, MIME types, headers, logging) |
| 4 | Trivy database download kept failing | Unreliable connection: `mirror.gcr.io` stalled at 18% and timed out; `ghcr.io` died at 89% with an HTTP/2 `PROTOCOL_ERROR`; with HTTP/1.1 it ended with `unexpected EOF` at 23%. Trivy's download cannot resume, so every retry started from zero | A separate Jenkins job (`trivy-db-update`) downloads the same file from `ghcr.io` with `curl` using resumable range requests, verifies its sha256 and installs it into Trivy's cache. The partial download survives in the job workspace between runs |

## Lessons
- **A tag is not a guarantee.** A base-image tag can lag behind upstream fixes; check where a package comes from before assuming `apk upgrade` can fix it.
- **Docker layer caching can hide updates.** A cached `apk upgrade` layer never re-runs; a build argument holding the date forces a daily refresh.
- **Fix before you except.** Every gate failure here had a real fix; no exception file was needed.
- **Separate slow downloads from the pipeline.** Like the Dependency-Check database, the Trivy database is refreshed by its own job so builds never wait on the network.

# Step 6: Smoke test the image before it is pushed

## Goal
Prove that the exact image about to be published starts, serves the app and runs as a
non-root user, so a broken image never reaches Docker Hub.

## Result
In Jenkins build #25 the **Smoke Test** stage passed (`Smoke test passed (bundle
/static/js/main.bec55dca.js, uid 10101)`) and the pipeline moved on to the push stage.

Pipeline order now:
Git Checkout > SonarQube Analysis > Quality Gate > Install & Test > OWASP Dependency-Check >
Trivy FS Scan > Build Image > Trivy Image Scan > **Smoke Test** > Push to Docker Hub

## What the stage does
It starts the built image with a Docker-chosen port bound to `127.0.0.1` (so concurrent builds
never clash), then checks:

1. The container stays running and answers HTTP (waits up to 30 seconds).
2. The home page references a local JavaScript file.
3. That JavaScript file is served with HTTP 200.
4. A missing file returns a real 404 (not the home page).
5. The `X-Content-Type-Options: nosniff` header is present.
6. The process inside the container runs as a non-root user.

On success or failure it prints the container logs and removes the container.

## Challenges and solutions

| # | Problem | Cause | Solution |
|---|---|---|---|
| 1 | Build #24: "index.html does not reference any local script"; the page printed was an Apache "It works" page | Two faults at once. The container had crashed because the `nginx.conf` copy in the fork was incomplete (`unexpected end of file` at line 45; the original is 42 lines and ends with `}`). With the container dead, Docker published no port, the `PORT` variable was empty, and `http://127.0.0.1:` means port 80, where an unrelated Apache server runs on the agent | Fixed both (see next rows) |
| 2 | The test requested a URL without proving the container was alive or that the port was known | Missing guard in the script | The wait loop now checks on every attempt that the container is running (printing its logs and failing if not), and refuses to make any request until a port number exists |
| 3 | A broken or half-pasted `nginx.conf` was only discovered when the container was run | The config was never validated at build time | The `Dockerfile` runs `nginx -t` during the build, so a bad config fails the build immediately with nginx's own message and line number |
| 4 | Start-up warning: `could not open error log file ... /var/lib/nginx/logs/error.log (Permission denied)` | nginx tries its built-in default log path before it reads the config; the non-root user cannot write there | `error_log stderr` in `nginx.conf` and `-e stderr` in the start command. The warning is cosmetic: request and error logging work and go to the container's stdout/stderr (see the access-log lines in the build log) |

## Lessons
- **A test must prove it is testing the right thing.** An empty variable silently pointed the test at a different server. A check that fails for the wrong reason, or worse passes against the wrong target, is dangerous.
- **Fail early and loudly.** Validating `nginx.conf` at build time turns a runtime crash into a build error with a line number.
- **Copy and paste is a failure point.** When files are moved by hand, compare the line count and let the build validate them.
- **Print evidence on failure.** Showing the received page and the container logs made the diagnosis possible from the build log alone.

## Known debt and follow-ups
- The smoke test runs on the agent's loopback and checks one page; it does not test the deployed cluster.
- The cosmetic start-up warning may still appear; it can be removed by giving nginx a writable or symlinked default log path if it becomes annoying.
- The lockfile scan result from `trivy-fs.txt` is still to be recorded in the Step 5 README.
- Images are tagged with build number and commit SHA only; no `latest` tag is published, by design.

# Step 7: Deploy the image to the Kubernetes (k3d) cluster

## Goal
Deploy an image that is already on Docker Hub into the homelab cluster, with the least privilege
possible, and confirm that the app is reachable.

## Result
The Zomato clone runs in the `zomato` namespace (pod `zomato-66b57548f6-ddmdr`, image
`olatomiwa17/zomato-clone:26-49a9079`, node `k3d-k3s-default-server-0`) and loads in a browser at
`http://192.168.20.10:8082`. The pod events show: Scheduled, Pulling, Pulled (image size about 11 MB,
**4 min 19 s** on this network), Created, Started.

## What was built

| File / object | Purpose |
|---|---|
| `k8s/rbac.yaml` | One-time admin setup: namespace `zomato` with the `restricted` pod-security level, ServiceAccount `jenkins-deployer`, and a namespaced Role that can create/update Deployments and Services and read pods and events. It cannot delete, read secrets or touch other namespaces |
| `k8s/deployment.yaml` | 1 replica, rolling update with `maxUnavailable: 0`, non-root user 10101, all capabilities dropped, read-only root filesystem (nginx writes only to a small `/tmp` volume), CPU/memory requests and limits, readiness and liveness probes, no service-account token mounted |
| `k8s/service.yaml` | NodePort service (port 80 to container port 8080) |
| `k8s/make-deployer-kubeconfig.sh` | Builds a kubeconfig for the deploy account with a **30-day token**; re-run to renew |
| `Jenkinsfile.deploy` | Separate job `zomato-deploy`: parameters `IMAGE_TAG` and `VERIFY_URL`; validates the tag, checks Docker Hub, applies the manifests, waits for the rollout, prints diagnostics on failure, then requests the app URL |
| Jenkins credential `k8s-zomato` | Secret-file credential holding the deployer kubeconfig |

The deploy job is separate from the build pipeline so the cluster only has to run when you deploy
(RAM is limited to 7.5 GB).

## Challenges and solutions

| # | Problem | Cause | Solution |
|---|---|---|---|
| 1 | First run: `IMAGE_TAG: parameter not set` | Jenkins learns a pipeline's parameters from the Jenkinsfile only after it has run once, so the first build had none | Use **Build with Parameters** afterwards; the Validate stage now fails with a plain message if the tag is empty |
| 2 | Validate rejected the tag | The check accepts only a build number plus a lowercase hex commit ID (for example `26-49a9079`), so values such as `latest` are refused | The stage now trims spaces, accepts a pasted `repo:tag` and prints the rejected value |
| 3 | Docker Hub check printed `000` | The request timed out on this network (no answer at all, not a 404) | By design only a definite 404 fails the stage; later the check returned 200. The real test is the image pull |
| 4 | Deploy stage failed instantly, Verify skipped | The credential `k8s-zomato` did not exist yet or was the wrong kind, so Jenkins could not bind it | Create it as a **Secret file** with the exact ID after applying the RBAC and generating the kubeconfig |
| 5 | Image pull took 4 min 19 s for an 11 MB image | Slow connection from the cluster to Docker Hub | The rollout waits up to 10 minutes; see the follow-up below |

## Best practices applied
- Least privilege: namespaced Role, no delete, no secrets, short-lived (30-day) token.
- Kubernetes enforces `restricted` pod security on the namespace; the pod meets it (non-root, no privilege escalation, capabilities dropped, seccomp default).
- Immutable image tags; the deploy job takes a tag as a parameter, so rollbacks are a re-run with an older tag.
- Resource limits and probes, rolling update without downtime.
- Diagnostics (pods and events) printed automatically when a rollout fails.

## Known debt and follow-ups
- The kubeconfig token expires after 30 days; re-run `make-deployer-kubeconfig.sh` and replace the Jenkins credential.
- Slow pulls: consider also pushing images to the local registry on the network and pulling from it in the cluster, keeping Docker Hub as the public copy.
- The NodePort in `k8s/service.yaml` must match the host-port mapping of the k3d cluster; keep the repo file in sync with what is actually deployed.
- One replica only: a pod restart or a rollout causes no downtime during updates, but a node failure would.

# Step 9: Monitoring with Prometheus and Grafana

## Goal
See at a glance whether the pipeline is healthy and whether the deployed app is running, using the
Prometheus and Grafana that already live in the `monitoring` namespace.

## Result
Grafana is running again (from an image mirrored into the local registry) and the **Zomato app**
dashboard is live: **Pods ready shows 1**.

| Dashboard | Source of the data | Status |
|---|---|---|
| `zomato-app-dashboard.json` (pods ready, desired vs available replicas, restarts, deployed image, memory vs limit, CPU) | kube-state-metrics and the container metrics Kubernetes already exposes; no new component | Working |
| `zomato-pipeline-dashboard.json` (last result, success/failed counts, health score, duration per Jenkins job) | Jenkins Prometheus metrics plugin, scraped by the new `jenkins` job in `prometheus-values.yaml` | To confirm: `up{job="jenkins"}` returns 1 in Grafana Explore |

## Design decisions
- **No extra probe.** kube-state-metrics was already enabled, so pod readiness, restarts and the running image tag come for free. A separate HTTP probe would have used memory that the 7.5 GB host does not have to spare.
- **Everything as files.** Dashboards are JSON files and Prometheus is configured through `prometheus-values.yaml`, so the setup can be recreated and reviewed in Git.
- **Lean settings kept:** 60-second scrape interval, 3-day retention, 2 GiB volume, Alertmanager and node-exporter off.

## Challenges and solutions

| # | Problem | Cause | Solution |
|---|---|---|---|
| 1 | Grafana pod in `ImagePullBackOff` | The manifest used `grafana/grafana:latest`. Kubernetes contacts the registry on every start for a `latest` tag, and Docker Hub is unreliable from here | Pin a specific image, set `imagePullPolicy: IfNotPresent`, and serve it from the local registry. Added `strategy: Recreate` because the data volume is ReadWriteOnce |
| 2 | The `mirror-image` job failed: `read tcp ... connection timed out` | Large Docker Hub layers do not finish over this connection; a partly downloaded layer restarts | More retries and a longer limit (completed layers are kept between attempts); as a reliable alternative, copy the image from a better-connected machine with `skopeo copy --dest-tls-verify=false` straight into the local registry |
| 3 | `helm upgrade` failed: conflict with `kubectl-edit` on `.data.prometheus.yml` | The live Prometheus config had been edited by hand, so Kubernetes would not let Helm overwrite a field owned by another tool | Back up the ConfigMap, check which scrape jobs exist, then upgrade with `--force-conflicts`; from now on change the configuration only through the values file |

## Lessons
- **`latest` is not just unpinned, it is unreliable on a flaky network:** it forces a registry lookup on every pod start.
- **Mirror what you depend on.** A local copy of each third-party image removes the internet from start-up.
- **Pick one owner per setting.** Mixing `kubectl edit` with Helm leads to conflicts; the values file is the single source of truth.

## Known debt
- No alerting: Alertmanager is disabled to save memory, so a failure shows on the dashboard but nothing notifies you.
- Dashboards are imported by hand; they could be provisioned automatically from a ConfigMap.
- Prometheus keeps 3 days of data, so long-term trends are not visible.
- Grafana is reached through the existing port mapping or port-forward at `192.168.20.10:3000`; if it is a port-forward it must be restarted after the pod restarts.
- Prometheus and Grafana images should be updated deliberately (mirror a new version, change the tag), not automatically.

# Step 10: Infrastructure as Code with Terraform

## Goal
Describe the CI infrastructure on Proxmox as code, so the containers can be reviewed, versioned and
recreated, instead of existing only as hand-made objects.

## Result
The SonarQube container (CT 304) is now managed by Terraform. It was **imported** into the existing Terraform
project (Proxmox provider, remote state in Garage), not recreated, so the running container and its data were
left untouched. The import worked.

## Approach
- Extend the project that already provisions the Jenkins and Ansible containers, with the same provider,
  backend and coding style, instead of starting a second project with its own state.
- The container was created by hand earlier (the original CT 301 was repurposed as CT 304; the only manual
  change inside it was a new user). Terraform manages the container, not what is inside the operating system,
  so that user stays outside Terraform.
- Use `terraform import <resource address> <node>/304` to attach the real container to the code, then adjust
  the code until `terraform plan` shows no unwanted change.

## Safety rules followed
| Rule | Why |
|---|---|
| Snapshot or back up CT 304 in Proxmox and save a copy of the state (`terraform state pull`) before starting | An undo for the container and for Terraform's records |
| Never change `vm_id` on an existing resource; remove the old address from state (`terraform state rm`) and import under the new ID | A changed ID makes Terraform plan a replacement, that is destroy and create |
| Read the last line of every plan and search it for `must be replaced` / `destroy` | A replacement of CT 304 would delete SonarQube's data |
| `lifecycle { prevent_destroy = true }` while learning | Terraform refuses any plan that would delete the container |
| `ignore_changes` only for values the provider cannot read back (for example initial passwords, the `clone` block) | Keeps the plan clean without hiding real drift |
| Secrets, `*.tfvars`, `.terraform/` and state files stay out of Git | Credentials and state can contain secrets |
| Enable `use_lockfile = true` in the S3 backend if the Terraform version supports it | Prevents two runs from writing the state at once |

## Lessons
- **Import before you apply.** For infrastructure that already exists, the first goal is a plan with zero
  changes, not a successful `apply`.
- **Plans are contracts.** The summary line and any "replace" or "destroy" wording are the part to read carefully.
- **Code describes, it does not guess.** Fields Terraform cannot read back must be ignored deliberately, not silently.

## Known debt
- Software inside the containers (Docker Compose for SonarQube, Jenkins settings) is not covered by Terraform; Ansible would be the next tool for that.

## Next
Final summary of the whole project: `README-project-summary.md`.
