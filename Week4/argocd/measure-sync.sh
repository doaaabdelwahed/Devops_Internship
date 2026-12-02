#!/usr/bin/env bash
# Measures how long ArgoCD takes to deploy the commit you just pushed.
# Usage (Git Bash, from the repo root, right AFTER "git push"):
#   ./Week4/argocd/measure-sync.sh
# Optional: APP=microservices REV=<commit sha> ./Week4/argocd/measure-sync.sh
APP=${APP:-microservices}
REV=${REV:-$(git rev-parse HEAD)}
START=$(date +%s)
echo "Waiting for ArgoCD app '$APP' to sync revision ${REV:0:7} ..."

while true; do
  SYNCED_REV=$(kubectl get application "$APP" -n argocd -o jsonpath='{.status.sync.revision}' 2>/dev/null)
  STATUS=$(kubectl get application "$APP" -n argocd -o jsonpath='{.status.sync.status}' 2>/dev/null)
  HEALTH=$(kubectl get application "$APP" -n argocd -o jsonpath='{.status.health.status}' 2>/dev/null)
  NOW=$(date +%s); ELAPSED=$((NOW - START))
  printf "\r[%3ss] revision=%s sync=%s health=%s   " "$ELAPSED" "${SYNCED_REV:0:7}" "$STATUS" "$HEALTH"
  if [ "$SYNCED_REV" = "$REV" ] && [ "$STATUS" = "Synced" ] && [ "$HEALTH" = "Healthy" ]; then
    echo
    echo "Done: revision ${REV:0:7} synced and healthy after ${ELAPSED}s"
    echo "ArgoCD finishedAt: $(kubectl get application "$APP" -n argocd -o jsonpath='{.status.operationState.finishedAt}')"
    echo "Commit time:       $(git show -s --format=%cI "$REV")"
    break
  fi
  sleep 5
done
