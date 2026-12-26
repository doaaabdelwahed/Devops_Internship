#!/usr/bin/env bash
# Deliberately triggers the alerts (see docs/RUNBOOK.md, "Testing the alerts").
# Needs: the load generator running (kubectl apply -f Week6/load/load-generator.yaml)
#        and backend.chaos.enabled=true in values.yaml (the default in this week's chart).
#
# Usage (Git Bash / Linux / macOS, from the repo root):
#   ./Week6/load/chaos.sh errors  [duration]   # 5xx burst        -> HighErrorRate   (~3-4 min)
#   ./Week6/load/chaos.sh latency [duration]   # 1.5 s responses  -> HighLatency     (~3-4 min)
#   ./Week6/load/chaos.sh crash                # 4 crashes        -> PodCrashLooping (~2-3 min)
#   ./Week6/load/chaos.sh down                 # backend to 0     -> ServiceDown     (~2 min)
#   ./Week6/load/chaos.sh status               # list alerts as Alertmanager sees them
#
# This breaks the RUNNING version. To test a bad RELEASE (canary rollback): load/canary-demo.sh.
# Don't run both together: chaos traffic also reaches the canary and would abort it.
set -euo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash: don't turn /usr/bin/fortio into C:/Program Files/Git/usr/bin/fortio

NS=microservices
MON=monitoring
DURATION=${2:-6m}
AM_POD=alertmanager-monitoring-kube-prometheus-alertmanager-0

fortio() { kubectl exec -n "$NS" deploy/load-generator -c backend-health -- /usr/bin/fortio "$@"; }

require_load_generator() {
  kubectl get deploy/load-generator -n "$NS" >/dev/null 2>&1 || {
    echo "Load generator not found. Start it first: kubectl apply -f Week6/load/load-generator.yaml"; exit 1; }
}

case "${1:-}" in
  errors)
    require_load_generator
    echo "Sending 10 req/s to /simulate/error for $DURATION (~30% of backend traffic becomes 5xx)."
    echo "Expect HighErrorRate: PENDING after ~1 min, FIRING after ~3 min, Slack ~30 s later."
    fortio load -qps 10 -c 2 -t "$DURATION" -allow-initial-errors -loglevel Error \
      "http://backend:3000/simulate/error" | tail -n 8 || true
    ;;
  latency)
    require_load_generator
    echo "Sending 8 req/s to /simulate/slow?ms=1500 for $DURATION (backend p95 goes above 1 s)."
    echo "Expect HighLatency: PENDING after ~1 min, FIRING after ~3 min."
    fortio load -qps 8 -c 16 -t "$DURATION" -allow-initial-errors -loglevel Error \
      "http://backend:3000/simulate/slow?ms=1500" | tail -n 8 || true
    ;;
  crash)
    require_load_generator
    for i in 1 2 3 4; do
      echo "[$i/4] Crashing the backend (/simulate/crash) ..."
      fortio curl "http://backend:3000/simulate/crash" >/dev/null 2>&1 || true
      sleep 5
      echo "      waiting for the backend to come back (restart back-off grows each time) ..."
      kubectl wait -n "$NS" --for=condition=Ready pod -l app=backend --timeout=180s >/dev/null || true
    done
    kubectl get pods -n "$NS" -l app=backend
    echo "Expect PodCrashLooping FIRING within ~1 min (3+ restarts in 10 min)."
    ;;
  down)
    echo "Pausing ArgoCD self-heal (otherwise it scales the backend back up within seconds) ..."
    kubectl patch application microservices -n argocd --type merge \
      -p '{"spec":{"syncPolicy":{"automated":{"selfHeal":false}}}}' >/dev/null
    restore() {
      echo "Restoring: backend replicas from Git + ArgoCD self-heal ON"
      kubectl patch application microservices -n argocd --type merge \
        -p '{"spec":{"syncPolicy":{"automated":{"selfHeal":true}}}}' >/dev/null
    }
    trap restore EXIT
    kubectl scale rollouts.argoproj.io/backend -n "$NS" --replicas=0
    echo "Backend scaled to 0. Waiting 150 s for ServiceDown to fire (for: 1m) ..."
    sleep 150
    ;;
  status)
    kubectl exec -n "$MON" "$AM_POD" -c alertmanager -- \
      amtool alert query --alertmanager.url=http://localhost:9093 -o extended | grep -v -E "Watchdog|InfoInhibitor" || true
    ;;
  *)
    sed -n '2,14p' "$0"; exit 1 ;;
esac
