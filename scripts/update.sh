#!/usr/bin/env bash
# =============================================================================
# scripts/update.sh
# Safely updates the monitoring stack to the image versions pinned in
# docker-compose.yml (bump versions there first, then run this script).
#
# Steps: backup -> pull -> validate -> restart one service at a time -> verify
# Never runs destructive Docker cleanup commands (no `docker system prune`,
# no volume removal).
#
# Usage:
#   ./scripts/update.sh
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'
log()  { echo -e "${GREEN}[update]${NC} $*"; }
fail() { echo -e "${RED}[update] ERROR:${NC} $*" >&2; exit 1; }

[[ -f .env ]] || fail ".env not found."
set -a; source .env; set +a

if docker compose version >/dev/null 2>&1; then COMPOSE="docker compose"; else COMPOSE="docker-compose"; fi

# --- 1. Backup configuration before touching anything -----------------------
log "Step 1/6: Backing up current state..."
"${SCRIPT_DIR}/backup.sh"

# --- 2. Re-render Alertmanager config in case .env or the template changed --
log "Step 2/6: Re-rendering alertmanager.yml from template..."
envsubst < alertmanager/alertmanager.yml.template > alertmanager/alertmanager.yml

# --- 3. Pull approved (pinned) image versions -------------------------------
log "Step 3/6: Pulling pinned image versions from docker-compose.yml..."
${COMPOSE} pull

# --- 4. Validate configuration before restarting anything -------------------
log "Step 4/6: Validating configuration..."
"${SCRIPT_DIR}/validate.sh" --config-only || fail "Configuration validation failed. Aborting update -- nothing was restarted."

# --- 5. Restart services one at a time (rolling, not all-at-once) -----------
log "Step 5/6: Restarting services..."
SERVICES=(alertmanager node-exporter cadvisor prometheus grafana)
for svc in "${SERVICES[@]}"; do
  log "  Recreating ${svc}..."
  ${COMPOSE} up -d --no-deps "${svc}"
  # Wait briefly for health before moving to the next service
  for i in $(seq 1 12); do
    cid=$(${COMPOSE} ps -q "${svc}" || true)
    [[ -z "${cid}" ]] && sleep 5 && continue
    status=$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}no-healthcheck{{end}}' "${cid}" 2>/dev/null || echo "unknown")
    [[ "${status}" == "healthy" || "${status}" == "no-healthcheck" ]] && break
    sleep 5
  done
done

# --- 6. Verify health and report -------------------------------------------
log "Step 6/6: Verifying stack health..."
if "${SCRIPT_DIR}/validate.sh"; then
  log "Update completed successfully. All checks PASS."
else
  fail "Update completed but validation reports failures. Review output above; consider rolling back image tags in docker-compose.yml and re-running this script."
fi
