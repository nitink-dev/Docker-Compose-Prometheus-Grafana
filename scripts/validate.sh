#!/usr/bin/env bash
# =============================================================================
# scripts/validate.sh
# Validates configuration and, unless --config-only is passed, runtime health
# of the monitoring stack. Prints PASS/FAIL per check and an overall status.
#
# Usage:
#   ./scripts/validate.sh                # full validation (config + runtime)
#   ./scripts/validate.sh --config-only   # config validation only (pre-start)
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

CONFIG_ONLY=false
[[ "${1:-}" == "--config-only" ]] && CONFIG_ONLY=true

PASS=0
FAIL=0
GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'

check() {
  local desc="$1"; local result="$2"
  if [[ "${result}" -eq 0 ]]; then
    echo -e "  ${GREEN}PASS${NC}  ${desc}"
    PASS=$((PASS+1))
  else
    echo -e "  ${RED}FAIL${NC}  ${desc}"
    FAIL=$((FAIL+1))
  fi
}

if [[ -f .env ]]; then
  set -a; source .env; set +a
fi

if docker compose version >/dev/null 2>&1; then COMPOSE="docker compose"; else COMPOSE="docker-compose"; fi

echo "=== Configuration checks ==="

command -v docker >/dev/null 2>&1
check "Docker installed" $?

docker info >/dev/null 2>&1
check "Docker daemon reachable" $?

${COMPOSE} version >/dev/null 2>&1
check "Docker Compose available" $?

[[ -f .env ]]
check ".env file present" $?

${COMPOSE} config -q
check "docker-compose.yml syntax valid" $?

docker run --rm -v "${ROOT_DIR}/prometheus/prometheus.yml:/etc/prometheus/prometheus.yml:ro" \
  -v "${ROOT_DIR}/prometheus/rules:/etc/prometheus/rules:ro" \
  --entrypoint promtool prom/prometheus:v2.55.1 check config /etc/prometheus/prometheus.yml >/dev/null 2>&1
check "prometheus.yml valid (promtool)" $?

docker run --rm -v "${ROOT_DIR}/prometheus/rules:/etc/prometheus/rules:ro" \
  --entrypoint promtool prom/prometheus:v2.55.1 check rules /etc/prometheus/rules/alerts.yml >/dev/null 2>&1
check "alert rules valid (promtool)" $?

if [[ -f alertmanager/alertmanager.yml ]]; then
  docker run --rm -v "${ROOT_DIR}/alertmanager/alertmanager.yml:/etc/alertmanager/alertmanager.yml:ro" \
    --entrypoint amtool prom/alertmanager:v0.27.0 check-config /etc/alertmanager/alertmanager.yml >/dev/null 2>&1
  check "alertmanager.yml valid (amtool)" $?
else
  check "alertmanager.yml present (run install.sh to render from template)" 1
fi

[[ -f grafana/provisioning/datasources/prometheus.yml && -f grafana/provisioning/dashboards/dashboards.yml ]]
check "Grafana provisioning files present" $?

for f in dashboards/*.json; do
  [[ -e "$f" ]] || continue
  python3 -c "import json; json.load(open('$f'))" >/dev/null 2>&1 || { check "dashboard JSON valid: $f" 1; continue; }
done
check "Grafana dashboard JSON files valid" 0

if ${CONFIG_ONLY}; then
  echo
  echo "=== Summary === PASS: ${PASS}  FAIL: ${FAIL}"
  [[ ${FAIL} -eq 0 ]] && { echo "OVERALL: PASS"; exit 0; } || { echo "OVERALL: FAIL"; exit 1; }
fi

echo
echo "=== Runtime checks ==="

for svc in prometheus grafana node-exporter cadvisor alertmanager; do
  cid=$(${COMPOSE} ps -q "${svc}" 2>/dev/null || true)
  [[ -n "${cid}" ]] && [[ "$(docker inspect -f '{{.State.Running}}' "${cid}" 2>/dev/null)" == "true" ]]
  check "container running: ${svc}" $?
done

for svc in prometheus grafana node-exporter cadvisor alertmanager; do
  cid=$(${COMPOSE} ps -q "${svc}" 2>/dev/null || true)
  if [[ -n "${cid}" ]]; then
    status=$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${cid}" 2>/dev/null)
    [[ "${status}" == "healthy" || "${status}" == "none" ]]
    check "healthcheck OK: ${svc} (${status})" $?
  else
    check "healthcheck OK: ${svc}" 1
  fi
done

NETWORK_NAME="${NETWORK_NAME:-monitoring}"
docker network inspect "${NETWORK_NAME}" >/dev/null 2>&1
check "Docker network '${NETWORK_NAME}' exists" $?

for vol in prometheus_data grafana_data alertmanager_data; do
  docker volume inspect "${PROJECT_NAME:-monitoring}_${vol}" >/dev/null 2>&1
  check "volume exists: ${PROJECT_NAME:-monitoring}_${vol}" $?
done

PROM_HOST="${PROMETHEUS_BIND_ADDRESS:-127.0.0.1}"
curl -fsS "http://${PROM_HOST}:9090/-/healthy" >/dev/null 2>&1
check "Prometheus HTTP /-/healthy" $?

curl -fsS "http://${PROM_HOST}:9090/-/ready" >/dev/null 2>&1
check "Prometheus HTTP /-/ready" $?

curl -fsS "http://localhost:3000/api/health" >/dev/null 2>&1
check "Grafana HTTP /api/health" $?

# Prometheus targets: verify node-exporter, cadvisor, alertmanager, grafana are up
TARGETS_JSON=$(curl -fsS "http://${PROM_HOST}:9090/api/v1/targets" 2>/dev/null || echo "")
if [[ -n "${TARGETS_JSON}" ]]; then
  for job in node-exporter cadvisor alertmanager grafana prometheus; do
    echo "${TARGETS_JSON}" | python3 -c "
import json,sys
d=json.load(sys.stdin)
active=d.get('data',{}).get('activeTargets',[])
sys.exit(0 if any(t.get('labels',{}).get('job')=='${job}' and t.get('health')=='up' for t in active) else 1)
" 2>/dev/null
    check "Prometheus target UP: ${job}" $?
  done
else
  check "Prometheus /api/v1/targets reachable" 1
fi

echo
echo "=== Summary === PASS: ${PASS}  FAIL: ${FAIL}"
if [[ ${FAIL} -eq 0 ]]; then
  echo "OVERALL: PASS"
  exit 0
else
  echo "OVERALL: FAIL"
  exit 1
fi
