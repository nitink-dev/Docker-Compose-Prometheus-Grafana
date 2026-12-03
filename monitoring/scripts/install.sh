#!/usr/bin/env bash
# =============================================================================
# scripts/install.sh
# Idempotent installer for the monitoring stack. Safe to re-run.
# Usage:
#   cd /opt/monitoring
#   cp .env.example .env   # edit values first
#   ./scripts/install.sh
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; NC='\033[0m'
log()  { echo -e "${GREEN}[install]${NC} $*"; }
warn() { echo -e "${YELLOW}[install]${NC} $*"; }
fail() { echo -e "${RED}[install] ERROR:${NC} $*" >&2; exit 1; }

# -----------------------------------------------------------------------------
# 1. Verify Docker
# -----------------------------------------------------------------------------
log "Checking Docker..."
command -v docker >/dev/null 2>&1 || fail "Docker is not installed. Install Docker Engine first."
docker info >/dev/null 2>&1 || fail "Docker daemon is not reachable. Is it running / do you have permission (docker group)?"

# -----------------------------------------------------------------------------
# 2. Verify Docker Compose (v2 plugin)
# -----------------------------------------------------------------------------
log "Checking Docker Compose..."
if docker compose version >/dev/null 2>&1; then
  COMPOSE="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE="docker-compose"
  warn "Using legacy docker-compose binary; the Docker Compose v2 plugin is recommended."
else
  fail "Docker Compose is not available (neither 'docker compose' nor 'docker-compose')."
fi

# -----------------------------------------------------------------------------
# 3. Verify .env exists
# -----------------------------------------------------------------------------
if [[ ! -f .env ]]; then
  fail ".env not found. Run: cp .env.example .env  and edit it, then re-run this script."
fi
set -a
# shellcheck disable=SC1091
source .env
set +a

[[ -n "${GRAFANA_ADMIN_PASSWORD:-}" && "${GRAFANA_ADMIN_PASSWORD}" != "change_me_to_a_strong_password" ]] \
  || fail "Set a real GRAFANA_ADMIN_PASSWORD in .env before installing."

# -----------------------------------------------------------------------------
# 4. Create required directories (idempotent)
# -----------------------------------------------------------------------------
log "Ensuring directory structure exists..."
mkdir -p prometheus/rules grafana/provisioning/datasources grafana/provisioning/dashboards \
         alertmanager dashboards backups

# -----------------------------------------------------------------------------
# 5. Render Alertmanager config from template
# -----------------------------------------------------------------------------
log "Rendering alertmanager.yml from template..."
command -v envsubst >/dev/null 2>&1 || fail "envsubst not found (part of gettext-base). Install it: apt-get install -y gettext-base"
envsubst < alertmanager/alertmanager.yml.template > alertmanager/alertmanager.yml

# -----------------------------------------------------------------------------
# 6. Validate configuration before starting anything
# -----------------------------------------------------------------------------
log "Running configuration validation..."
"${SCRIPT_DIR}/validate.sh" --config-only || fail "Configuration validation failed. Fix the errors above before continuing."

# -----------------------------------------------------------------------------
# 7. Create the Docker network (compose also does this, but make it explicit
#    and idempotent so re-running is a no-op)
# -----------------------------------------------------------------------------
NETWORK_NAME="${NETWORK_NAME:-monitoring}"
if ! docker network inspect "${NETWORK_NAME}" >/dev/null 2>&1; then
  log "Creating Docker network '${NETWORK_NAME}'..."
  docker network create "${NETWORK_NAME}" >/dev/null
else
  log "Docker network '${NETWORK_NAME}' already exists, reusing it."
fi

# -----------------------------------------------------------------------------
# 8. Pull pinned images
# -----------------------------------------------------------------------------
log "Pulling images..."
${COMPOSE} pull

# -----------------------------------------------------------------------------
# 9. Start services
# -----------------------------------------------------------------------------
log "Starting services..."
${COMPOSE} up -d

# -----------------------------------------------------------------------------
# 10. Wait for health checks
# -----------------------------------------------------------------------------
log "Waiting for containers to report healthy (up to 120s)..."
SERVICES=(prometheus grafana node-exporter cadvisor alertmanager)
for i in $(seq 1 24); do
  ALL_HEALTHY=true
  for svc in "${SERVICES[@]}"; do
    cid=$(${COMPOSE} ps -q "${svc}" || true)
    [[ -z "${cid}" ]] && ALL_HEALTHY=false && continue
    status=$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}no-healthcheck{{end}}' "${cid}" 2>/dev/null || echo "unknown")
    [[ "${status}" == "healthy" || "${status}" == "no-healthcheck" ]] || ALL_HEALTHY=false
  done
  ${ALL_HEALTHY} && break
  sleep 5
done

# -----------------------------------------------------------------------------
# 11 & 12. Validate Prometheus / Grafana / exporters end-to-end
# -----------------------------------------------------------------------------
log "Running full validation..."
"${SCRIPT_DIR}/validate.sh" || warn "Some validation checks failed -- see output above. Services are started; investigate before relying on them."

# -----------------------------------------------------------------------------
# 13. Print final URLs / status
# -----------------------------------------------------------------------------
echo
log "Installation complete."
echo "  Grafana:      ${GRAFANA_ROOT_URL:-http://localhost:3000}  (user: ${GRAFANA_ADMIN_USER:-admin})"
echo "  Prometheus:   http://${PROMETHEUS_BIND_ADDRESS:-127.0.0.1}:9090  (bound to host, not the internet by default)"
echo "  Alertmanager: internal only -- docker compose exec alertmanager wget -qO- http://127.0.0.1:9093/-/healthy"
echo
warn "Reminder: configure a real Alertmanager receiver (Slack/email/webhook/Telegram) -- see alertmanager/alertmanager.yml.template."
warn "Reminder: put Grafana behind a reverse proxy with HTTPS before exposing it publicly -- see MONITORING_IMPLEMENTATION.md Section 20/21."
