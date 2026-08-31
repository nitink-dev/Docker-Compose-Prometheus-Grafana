#!/usr/bin/env bash
# =============================================================================
# scripts/uninstall.sh
# Removes ONLY this monitoring stack's containers, and optionally its network
# and persistent volumes. Never touches unrelated containers, networks, or
# volumes, and never runs `docker system prune` or similar host-wide commands.
#
# Usage:
#   ./scripts/uninstall.sh              # stop & remove containers only
#   ./scripts/uninstall.sh --with-data  # also delete persistent volumes (asks to confirm)
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

RED='\033[0;31m'; YELLOW='\033[1;33m'; NC='\033[0m'

[[ -f .env ]] && { set -a; source .env; set +a; }
PROJECT_NAME="${PROJECT_NAME:-monitoring}"
NETWORK_NAME="${NETWORK_NAME:-monitoring}"

if docker compose version >/dev/null 2>&1; then COMPOSE="docker compose"; else COMPOSE="docker-compose"; fi

WITH_DATA=false
[[ "${1:-}" == "--with-data" ]] && WITH_DATA=true

echo -e "${YELLOW}This will stop and remove the containers for the '${PROJECT_NAME}' monitoring stack only.${NC}"
echo "Containers: ${PROJECT_NAME}_prometheus, ${PROJECT_NAME}_grafana, ${PROJECT_NAME}_node_exporter, ${PROJECT_NAME}_cadvisor, ${PROJECT_NAME}_alertmanager"
echo "Network:    ${NETWORK_NAME} (only removed if nothing else uses it)"
if ${WITH_DATA}; then
  echo -e "${RED}--with-data was passed: this will ALSO permanently delete Prometheus, Grafana and Alertmanager data volumes.${NC}"
fi
read -r -p "Type 'yes' to continue: " CONFIRM
[[ "${CONFIRM}" == "yes" ]] || { echo "Aborted. Nothing was changed."; exit 0; }

echo "[uninstall] Stopping and removing containers (compose project scope only)..."
${COMPOSE} down

if ${WITH_DATA}; then
  echo -e "${RED}[uninstall] Deleting persistent volumes for this stack...${NC}"
  read -r -p "Are you ABSOLUTELY sure? This cannot be undone. Type 'delete-data' to confirm: " CONFIRM2
  if [[ "${CONFIRM2}" == "delete-data" ]]; then
    for vol in prometheus_data grafana_data alertmanager_data; do
      docker volume rm "${PROJECT_NAME}_${vol}" 2>/dev/null && echo "  removed ${PROJECT_NAME}_${vol}" || echo "  ${PROJECT_NAME}_${vol} not found, skipping"
    done
  else
    echo "Data deletion skipped (confirmation text did not match). Volumes preserved."
  fi
else
  echo "[uninstall] Persistent volumes were preserved (prometheus_data, grafana_data, alertmanager_data)."
  echo "[uninstall] Re-run install.sh later to resume with the same data, or pass --with-data to delete them."
fi

echo "[uninstall] Done. Only resources belonging to project '${PROJECT_NAME}' were touched."
