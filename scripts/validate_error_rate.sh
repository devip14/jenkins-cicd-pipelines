#!/usr/bin/env bash
# Checks CloudWatch error rate for the ALB target group after a traffic shift.
# Fails if error rate exceeds threshold — triggers automatic rollback in the pipeline.
set -euo pipefail

TRAFFIC_PERCENT="${1:?Usage: $0 <traffic_percent>}"
ERROR_THRESHOLD="${ERROR_RATE_THRESHOLD:-5}"
REGION="${AWS_REGION:-us-east-1}"
EVAL_PERIOD=60  # seconds

log() { echo "[$(date '+%H:%M:%S')] $*"; }

get_error_rate() {
    local end_time
    end_time=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    local start_time
    start_time=$(date -u -d "${EVAL_PERIOD} seconds ago" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
              || date -u -v-"${EVAL_PERIOD}S" +%Y-%m-%dT%H:%M:%SZ)

    local total errors error_rate

    total=$(aws cloudwatch get-metric-statistics \
      --namespace AWS/ApplicationELB \
      --metric-name RequestCount \
      --dimensions Name=LoadBalancer,Value="${LOAD_BALANCER_ARN}" \
      --start-time "$start_time" \
      --end-time "$end_time" \
      --period "$EVAL_PERIOD" \
      --statistics Sum \
      --region "$REGION" \
      --query 'Datapoints[0].Sum' \
      --output text 2>/dev/null || echo "0")

    errors=$(aws cloudwatch get-metric-statistics \
      --namespace AWS/ApplicationELB \
      --metric-name HTTPCode_Target_5XX_Count \
      --dimensions Name=LoadBalancer,Value="${LOAD_BALANCER_ARN}" \
      --start-time "$start_time" \
      --end-time "$end_time" \
      --period "$EVAL_PERIOD" \
      --statistics Sum \
      --region "$REGION" \
      --query 'Datapoints[0].Sum' \
      --output text 2>/dev/null || echo "0")

    total="${total//None/0}"
    errors="${errors//None/0}"

    if (( $(echo "$total > 0" | bc -l) )); then
        echo "$(echo "scale=2; $errors / $total * 100" | bc)"
    else
        echo "0"
    fi
}

log "Validating error rate after ${TRAFFIC_PERCENT}% traffic shift..."
sleep 30  # Allow metrics to populate

error_rate=$(get_error_rate)
log "Current 5xx error rate: ${error_rate}% (threshold: ${ERROR_THRESHOLD}%)"

if (( $(echo "$error_rate > $ERROR_THRESHOLD" | bc -l) )); then
    log "ERROR: Error rate ${error_rate}% exceeds threshold ${ERROR_THRESHOLD}% — triggering rollback"
    exit 1
fi

log "Error rate acceptable at ${TRAFFIC_PERCENT}% traffic split. Proceeding."
