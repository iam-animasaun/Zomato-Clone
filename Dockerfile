# syntax=docker/dockerfile:1

# ---- Build stage: compile the React app into static files ----
FROM node:18-alpine AS builder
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

COPY . .

# react-scripts 3 uses webpack 4, which needs the legacy OpenSSL provider
# on Node 17+. Set only for the build stage; it never reaches the final image.
ENV NODE_OPTIONS=--openssl-legacy-provider

# react-scripts 3 refuses to build because package.json also lists eslint 8
# (it expects eslint 5/6). Known, documented workaround; the real fix is
# upgrading react-scripts to 5
ENV SKIP_PREFLIGHT_CHECK=true
RUN npm run build

# ---- Runtime stage: static files served by nginx, no Node, no source ----
FROM nginxinc/nginx-unprivileged:1.28-alpine

# Runs as a non-root user and listens on 8080 (non-root cannot bind port 80).
COPY --from=builder /app/build /usr/share/nginx/html
EXPOSE 8080
