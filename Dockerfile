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

# ---- Runtime stage: Alpine's own nginx package, running as a non-root user ----
# Why not the nginx.org based nginxinc/nginx-unprivileged image? Its nginx is built into
# the image and `apk upgrade` cannot update it, so a patched nginx only arrives when the
# image is rebuilt (the 1.30 tag still shipped 1.30.6 after 1.30.7 was out). Alpine ships
# patched nginx in its own repository, which `apk` can install the same day.
FROM alpine:3.24

# Docker caches RUN layers while the text and base are unchanged, which would keep old
# packages forever. The Jenkinsfile passes today's date, so this re-runs at least daily.
ARG REFRESH_DATE=unset
RUN echo "OS packages refreshed on ${REFRESH_DATE}" && \
    apk upgrade --no-cache && \
    apk add --no-cache nginx && \
    adduser -D -H -u 10101 -s /sbin/nologin webapp

COPY nginx.conf /etc/nginx/nginx.conf
COPY --from=builder /app/build /usr/share/nginx/html

# Fail the BUILD (not the running container) if nginx.conf is broken or was copied
# incompletely. Runs as root, then removes the files the test creates in /tmp.
RUN nginx -t -e stderr && rm -rf /tmp/*_temp /tmp/nginx.pid

# Numeric UID so Kubernetes can verify the container is non-root (runAsNonRoot).
USER 10101
EXPOSE 8080
CMD ["nginx", "-e", "stderr", "-g", "daemon off;"]
