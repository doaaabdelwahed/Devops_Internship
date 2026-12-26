#!/usr/bin/env bash
# Prepares good and bad releases of the backend, and shows what a canary is doing.
# "errors", "latency" and "off" only edit values.yaml. YOU commit and push: Git is the only way in.
#
# Usage (Git Bash / Linux / macOS, from the repo root):
#   ./Week6/load/canary-demo.sh errors    # next release: 50% of /info requests fail  -> automatic rollback
#   ./Week6/load/canary-demo.sh latency   # next release: 1.5 s slower                -> automatic rollback
#   ./Week6/load/canary-demo.sh off       # healthy again
#   ./Week6/load/canary-demo.sh watch     # weight, phase and analysis, every 5 s (Ctrl+C to stop)
#   ./Week6/load/canary-demo.sh split     # requests/s and error % per version, from Prometheus
set -euo pipefail
export MSYS_NO_PATHCONV=1
NS=microservices
VALUES="$(cd "$(dirname "$0")/.." && pwd)/helm/microservices/values.yaml"

set_fault() { # errorPercent latencyMs
  sed -i.bak -E "s/^( +errorPercent:) [0-9]+/\1 $1/; s/^( +latencyMs:) [0-9]+/\1 $2/" "$VALUES"
  rm -f "$VALUES.bak"
  grep -nE '^ +(errorPercent|latencyMs):' "$VALUES"
  echo; echo "Now release it:"
  echo "  git add Week6/helm/microservices/values.yaml && git commit -m \"$3\" && git push origin master"
}
prom() {
  kubectl exec -n monitoring prometheus-monitoring-kube-prometheus-prometheus-0 -c prometheus -- \
    promtool query instant http://localhost:9090 "$1" | sed -E 's/ @\[.*//'
}

case "${1:-}" in
  errors)  set_fault 50 0 "test: bad backend release (errors)" ;;
  latency) set_fault 0 1500 "test: bad backend release (slow)" ;;
  off)     set_fault 0 0 "test: healthy backend release" ;;
  watch)
    while true; do
      W=$(kubectl get virtualservice backend -n "$NS" -o jsonpath='{.spec.http[0].route[1].weight}')
      P=$(kubectl get rollout backend -n "$NS" -o jsonpath='{.status.phase} step={.status.currentStepIndex} {.status.message}')
      A=$(kubectl get analysisrun -n "$NS" --sort-by=.metadata.creationTimestamp \
        -o jsonpath='{.items[-1:].status.phase} {range .items[-1:].status.metricResults[*]}{.name}={.measurements[-1:].value} {end}' 2>/dev/null || true)
      printf '%s  canary=%3s%%  rollout=%s  analysis=%s\n' "$(date +%T)" "${W:-0}" "$P" "${A:-none yet}"
      sleep 5
    done ;;
  split)
    SEL='reporter="source",destination_service_name=~"backend-(stable|canary)"'
    echo "Requests/s:"; prom "sum by (destination_service_name) (rate(istio_requests_total{$SEL}[1m]))"
    echo "Failed %:";   prom "100 * sum by (destination_service_name) (rate(istio_requests_total{$SEL,response_code=~\"5..|0\"}[1m])) / sum by (destination_service_name) (rate(istio_requests_total{$SEL}[1m]))" ;;
  *) sed -n '2,11p' "$0"; exit 1 ;;
esac
