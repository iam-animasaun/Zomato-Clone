# 🍽️ **Ziomato Clone: Secure Deployment with DevSecOps CI/CD**  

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

## Decisions
- Build the app as-is first (baseline); consider upgrading to `react-scripts` 5 later.
- Push images to **Docker Hub** using an access token stored as a Jenkins credential.
- Run scans **before** pushing, so a failing image never reaches the registry.
- Run SonarQube only when needed to stay within RAM.

## Next
Step 2: containerize the app, push the image to Docker Hub from Jenkins.
