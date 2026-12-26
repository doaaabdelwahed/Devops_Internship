#!/usr/bin/env bash
# Builds the whole platform from an empty machine: Minikube, Istio, Kong, Prometheus/Grafana,
# Argo Rollouts, ArgoCD, and finally the app (deployed by ArgoCD from Git).
# Safe to run again: every step installs or updates.
#
# Usage (Git Bash / Linux / macOS, from the repo root):
#   SLACK_WEBHOOK_URL=https://hooks.slack.com/services/... ./Week6/scripts/bootstrap.sh
#
# Optional: MINIKUBE_PROFILE=week6-test   build a second, separate cluster
#           MEMORY=10240 CPUS=4           Minikube size
set -euo pipefail
WEEK6="$(cd "$(dirname "$0")/.." && pwd)"
source "$WEEK6/scripts/versions.env"
cd "$WEEK6"   # relative paths below also work with Windows kubectl/helm in Git Bash

PROFILE=${MINIKUBE_PROFILE:-minikube}
MEMORY=${MEMORY:-10240}
CPUS=${CPUS:-4}
SLACK_WEBHOOK_URL=${SLACK_WEBHOOK_URL:-}

step() { echo; echo "==> $*"; }
namespace() { kubectl create namespace "$1" --dry-run=client -o yaml | kubectl apply -f - >/dev/null; }
secret() { # namespace name key=value
  kubectl create secret generic "$2" -n "$1" --from-literal="$3" --dry-run=client -o yaml | kubectl apply -f -
}

step "Checking tools"
for tool in minikube kubectl helm; do
  command -v "$tool" >/dev/null || { echo "Missing: $tool (see README, Prerequisites)"; exit 1; }
done

step "1/8 Minikube ($PROFILE: Kubernetes $KUBERNETES_VERSION, $MEMORY MB, $CPUS CPUs)"
if minikube status -p "$PROFILE" >/dev/null 2>&1; then
  echo "Already running, keeping it."
else
  minikube start -p "$PROFILE" --kubernetes-version="$KUBERNETES_VERSION" --memory="$MEMORY" --cpus="$CPUS"
fi
kubectl config use-context "$PROFILE"

step "2/8 Istio $ISTIO_VERSION"
helm repo add istio https://istio-release.storage.googleapis.com/charts --force-update >/dev/null
helm repo add kong https://charts.konghq.com --force-update >/dev/null
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update >/dev/null
helm repo update >/dev/null
namespace istio-system
helm upgrade --install istio-base istio/base -n istio-system --version "$ISTIO_VERSION" --set defaultRevision=default
helm upgrade --install istiod istio/istiod -n istio-system --version "$ISTIO_VERSION" --wait --timeout 10m

# Labels first: a pod only gets its istio-proxy sidecar if the namespace is labelled when it starts
for ns in microservices kong; do
  namespace "$ns"
  kubectl label namespace "$ns" istio-injection=enabled --overwrite
done

step "3/8 Kong (chart $KONG_CHART_VERSION)"
helm upgrade --install kong kong/ingress -n kong --version "$KONG_CHART_VERSION" --wait --timeout 10m

step "4/8 Prometheus, Alertmanager, Grafana (chart $KUBE_PROMETHEUS_STACK_VERSION)"
namespace monitoring
if [ -n "$SLACK_WEBHOOK_URL" ]; then
  secret monitoring alertmanager-slack "slack-webhook-url=$SLACK_WEBHOOK_URL"
elif ! kubectl get secret alertmanager-slack -n monitoring >/dev/null 2>&1; then
  echo "SLACK_WEBHOOK_URL not set: using a placeholder, alerts will not reach Slack."
  secret monitoring alertmanager-slack "slack-webhook-url=https://slack.invalid/not-configured"
fi
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack -n monitoring \
  --version "$KUBE_PROMETHEUS_STACK_VERSION" -f monitoring/kube-prometheus-stack-values.yaml --wait --timeout 15m

step "5/8 Argo Rollouts $ARGO_ROLLOUTS_VERSION"
namespace argo-rollouts
kubectl apply -n argo-rollouts --server-side --force-conflicts \
  -f "https://github.com/argoproj/argo-rollouts/releases/download/$ARGO_ROLLOUTS_VERSION/install.yaml" >/dev/null
kubectl rollout status deploy/argo-rollouts -n argo-rollouts --timeout=5m

step "6/8 ArgoCD $ARGOCD_VERSION"
namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml" >/dev/null
kubectl patch configmap argocd-cm -n argocd --patch-file argocd/argocd-cm-patch.yaml
kubectl apply --server-side --force-conflicts -f argocd/notifications-cm.yaml
[ -n "$SLACK_WEBHOOK_URL" ] && secret argocd argocd-notifications-secret "slack-webhook-url=$SLACK_WEBHOOK_URL"
kubectl rollout restart statefulset/argocd-application-controller -n argocd
kubectl rollout status statefulset/argocd-application-controller -n argocd --timeout=10m
kubectl rollout status deploy/argocd-repo-server -n argocd --timeout=10m
kubectl rollout status deploy/argocd-server -n argocd --timeout=10m

step "7/8 The application (ArgoCD deploys it from Git)"
kubectl apply -f argocd/application.yaml
kubectl apply -f kong/consumer.yaml
echo "Waiting for ArgoCD: Synced + Healthy (the first image pull takes a few minutes) ..."
kubectl wait application/microservices -n argocd --for=jsonpath='{.status.sync.status}'=Synced --timeout=10m
kubectl wait application/microservices -n argocd --for=jsonpath='{.status.health.status}'=Healthy --timeout=15m

step "8/8 Load generator (the canary analysis needs traffic)"
kubectl apply -f load/load-generator.yaml
kubectl rollout status deploy/load-generator -n microservices --timeout=5m

step "Done"
kubectl get pods -n microservices
cat <<'EOF'

Next:   ./Week6/scripts/e2e-test.sh verify        check every part (wait ~2 min for metrics first)
Kong    kubectl port-forward -n kong svc/kong-gateway-proxy 8080:80             http://localhost:8080
Grafana kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80       http://localhost:3000
ArgoCD  kubectl port-forward -n argocd svc/argocd-server 8081:443               https://localhost:8081
EOF
