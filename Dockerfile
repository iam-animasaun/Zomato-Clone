# syntax=docker/dockerfile:1

# ---- deps: install dependencies once; later stages reuse this cached layer ----
FROM node:18-alpine AS deps
WORKDIR /app

# Copy only the dependency manifests first so this layer is cached
# until package.json / package-lock.json change.
COPY package.json package-lock.json ./

# npm ci = install exactly what the lockfile says (reproducible).
# Retries + a cache mount make flaky homelab networks survivable.
RUN --mount=type=cache,target=/root/.npm \
    npm config set fetch-retries 5 && \
    npm config set fetch-retry-mintimeout 20000 && \
    npm config set fetch-retry-maxtimeout 120000 && \
    npm config set maxsockets 2 && \
    for i in 1 2 3 4 5; do \
        npm ci --no-audit --no-fund && exit 0; \
        echo "npm ci failed (attempt $i), retrying in 10s..."; \
        sleep 10; \
    done; \
    exit 1

# ---- test: only built when requested with `docker build --target test` ----
FROM deps AS test
COPY . .
ENV CI=true
# CI=true makes Jest run once and exit; --passWithNoTests keeps the stage
# green if the project has no test files yet.
RUN npm run test:ci -- --passWithNoTests

# ---- builder: compile the React app into static files ----
FROM deps AS builder
COPY . .
RUN npm run build

# ---- Runtime stage: static files served by nginx, no Node, no source ----
FROM nginxinc/nginx-unprivileged:1.30-alpine

# Pull in OS security fixes published after the base image was built
# (this cleared the brotli and openssl findings Trivy reported).
# The nginx fixes themselves come from the 1.30 branch, not from apk.
# upgrade is re-run at least once a day.
ARG REFRESH_DATE=unset
USER root
RUN echo "OS packages refreshed on ${REFRESH_DATE}" && apk upgrade --no-cache
# Back to the image's unprivileged user (UID 101, "nginx").
USER 101

# Runs as a non-root user and listens on 8080 (non-root cannot bind port 80).
COPY --from=builder /app/build /usr/share/nginx/html
EXPOSE 8080
