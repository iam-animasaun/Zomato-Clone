#!/bin/sh
# Run ON the machine where your ADMIN kubectl works (the k3d host), after applying rbac.yaml.
# Writes zomato-deployer.kubeconfig: a kubeconfig that can only act as jenkins-deployer in
# the zomato namespace, with a token that expires (default 30 days; re-run to renew).
#
# Usage: ./make-deployer-kubeconfig.sh [duration] [api-server-url]
#   duration        token lifetime, default 720h
#   api-server-url  address Jenkins can reach, e.g. https://192.168.20.10:6443
#                   (use the same server value as in your existing k8s-netflix kubeconfig)
set -eu
NS=zomato
SA=jenkins-deployer
DURATION="${1:-720h}"

SERVER="${2:-$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.server}')}"
CA=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
TOKEN=$(kubectl -n "$NS" create token "$SA" --duration="$DURATION")

case "$SERVER" in
  *0.0.0.0*|*127.0.0.1*|*localhost*)
    echo "WARNING: server is $SERVER - Jenkins cannot reach that. Pass the real address as the 2nd argument." >&2 ;;
esac

cat > zomato-deployer.kubeconfig <<KUBECONFIG
apiVersion: v1
kind: Config
clusters:
  - name: k3d
    cluster:
      server: ${SERVER}
      certificate-authority-data: ${CA}
users:
  - name: ${SA}
    user:
      token: ${TOKEN}
contexts:
  - name: ${SA}@k3d
    context:
      cluster: k3d
      user: ${SA}
      namespace: ${NS}
current-context: ${SA}@k3d
KUBECONFIG
chmod 600 zomato-deployer.kubeconfig
echo "Wrote zomato-deployer.kubeconfig (server: ${SERVER}, token valid for ${DURATION})."
echo "Add it in Jenkins as a Secret file credential with ID k8s-zomato, then delete the local copy."
