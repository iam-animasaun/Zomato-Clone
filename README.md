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

## Things to understand about the gate
- The default quality gate evaluates **new code**, not the whole codebase. A pass does
  not mean the project has no issues; open the SonarQube dashboard to read the findings.
- There are no automated tests yet, so coverage is 0%. The default gate does not fail
  on that until a coverage condition is added.
- Treat the gate as a baseline. Tightening it later (coverage, reliability and security
  ratings) is a deliberate decision, not something that happens automatically.

## Next
Step 4: install dependencies with `npm ci`, run the tests with `npm run test:ci`, and add
OWASP Dependency-Check, reusing the existing vulnerability database and API key.
