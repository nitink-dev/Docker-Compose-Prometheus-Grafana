#!/usr/bin/env bash
# =============================================================================
# scripts/backup.sh
# Production-safe backup of the monitoring stack.
#
# What it backs up:
#   - prometheus/ (config + alert rules)
#   - grafana/provisioning/ + dashboards/
#   - alertmanager/alertmanager.yml.template (the template, not secrets-filled file)
#   - .env.example (never the real .env, which may contain secrets)
#   - Grafana's SQLite data (via Prometheus/Grafana-native snapshot mechanisms
#     where possible, to avoid copying a live/inconsistent file)
#   - Prometheus TSDB via its official /api/v1/admin/tsdb/snapshot endpoint
#     when enabled, otherwise a clearly-labeled best-effort volume copy
#
# NOTE ON CONSISTENCY: Prometheus's on-disk TSDB is a set of block files that
# are safe to copy only via its snapshot API (an atomic, consistent point-in-
# time copy) or while the container is stopped. Copying files from a *running*
# container without a snapshot can produce an inconsistent backup. This
# script uses the snapshot API when available and falls back to stopping
# Prometheus briefly only if you explicitly pass --stop-for-consistency.
#
# Usage:
#   ./scripts/backup.sh                     # config + Grafana data + best-effort TSDB snapshot
#   ./scripts/backup.sh --stop-for-consistency   # also briefly stops Prometheus for a clean copy
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

[[ -f .env ]] && { set -a; source .env; set +a; }
PROJECT_NAME="${PROJECT_NAME:-monitoring}"
PROM_HOST="${PROMETHEUS_BIND_ADDRESS:-127.0.0.1}"

if docker compose version >/dev/null 2>&1; then COMPOSE="docker compose"; else COMPOSE="docker-compose"; fi

STOP_FOR_CONSISTENCY=false
[[ "${1:-}" == "--stop-for-consistency" ]] && STOP_FOR_CONSISTENCY=true

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="${ROOT_DIR}/backups/${TIMESTAMP}"
mkdir -p "${BACKUP_DIR}"

echo "[backup] Writing backup to ${BACKUP_DIR}"

# --- 1. Configuration (safe to copy live; these are static files) ----------
echo "[backup] Backing up configuration files..."
mkdir -p "${BACKUP_DIR}/config"
cp -r prometheus "${BACKUP_DIR}/config/"
cp -r grafana/provisioning "${BACKUP_DIR}/config/grafana-provisioning"
cp -r dashboards "${BACKUP_DIR}/config/"
cp alertmanager/alertmanager.yml.template "${BACKUP_DIR}/config/"
cp docker-compose.yml "${BACKUP_DIR}/config/"
cp .env.example "${BACKUP_DIR}/config/"
# .env is intentionally NOT copied in plaintext form; note its existence only.
[[ -f .env ]] && echo "(.env exists on host; not included in backup archive for secret-safety)" > "${BACKUP_DIR}/config/ENV_NOTE.txt"

# --- 2. Grafana data (SQLite db + plugins) ----------------------------------
echo "[backup] Backing up Grafana data volume..."
docker run --rm \
  -v "${PROJECT_NAME}_grafana_data:/data:ro" \
  -v "${BACKUP_DIR}:/backup" \
  alpine:3.20 sh -c "cd /data && tar czf /backup/grafana_data.tar.gz ."

# --- 3. Alertmanager data (silences, notification log) ----------------------
echo "[backup] Backing up Alertmanager data volume..."
docker run --rm \
  -v "${PROJECT_NAME}_alertmanager_data:/data:ro" \
  -v "${BACKUP_DIR}:/backup" \
  alpine:3.20 sh -c "cd /data && tar czf /backup/alertmanager_data.tar.gz ."

# --- 4. Prometheus TSDB -----------------------------------------------------
if ${STOP_FOR_CONSISTENCY}; then
  echo "[backup] --stop-for-consistency requested: stopping Prometheus for a clean copy..."
  ${COMPOSE} stop prometheus
  docker run --rm \
    -v "${PROJECT_NAME}_prometheus_data:/data:ro" \
    -v "${BACKUP_DIR}:/backup" \
    alpine:3.20 sh -c "cd /data && tar czf /backup/prometheus_data.tar.gz ."
  ${COMPOSE} start prometheus
  echo "[backup] Prometheus restarted."
else
  echo "[backup] Attempting consistent snapshot via Prometheus admin API..."
  SNAP_RESPONSE=$(curl -fsS -XPOST "http://${PROM_HOST}:9090/api/v1/admin/tsdb/snapshot" 2>/dev/null || echo "")
  if [[ -n "${SNAP_RESPONSE}" ]]; then
    SNAP_NAME=$(echo "${SNAP_RESPONSE}" | python3 -c "import json,sys; print(json.load(sys.stdin)['data']['name'])" 2>/dev/null || echo "")
    if [[ -n "${SNAP_NAME}" ]]; then
      docker run --rm \
        -v "${PROJECT_NAME}_prometheus_data:/data:ro" \
        -v "${BACKUP_DIR}:/backup" \
        alpine:3.20 sh -c "cd /data/snapshots/${SNAP_NAME} && tar czf /backup/prometheus_snapshot.tar.gz ."
      echo "[backup] Prometheus snapshot captured: ${SNAP_NAME}"
    else
      echo "[backup] WARNING: snapshot API did not return a snapshot name. Is --web.enable-admin-api enabled?"
      echo "[backup] Skipping Prometheus TSDB backup this run. Re-run with --stop-for-consistency for a guaranteed copy."
    fi
  else
    echo "[backup] WARNING: Prometheus admin API snapshot endpoint is disabled by default (see docker-compose.yml notes)."
    echo "[backup] Skipping Prometheus TSDB backup this run. Re-run with --stop-for-consistency for a guaranteed copy,"
    echo "[backup] or enable --web.enable-admin-api temporarily (see MONITORING_IMPLEMENTATION.md Section 22)."
  fi
fi

# --- 5. Manifest -------------------------------------------------------------
cat > "${BACKUP_DIR}/MANIFEST.txt" <<EOF
Monitoring stack backup
Created: $(date -u +"%Y-%m-%dT%H:%M:%SZ")
Host: $(hostname)
Stop-for-consistency used: ${STOP_FOR_CONSISTENCY}
Contents:
  config/               - Prometheus, Grafana provisioning, Alertmanager template, compose file
  grafana_data.tar.gz   - Grafana SQLite DB + plugins
  alertmanager_data.tar.gz - Alertmanager silences/notification log
  prometheus_snapshot.tar.gz or prometheus_data.tar.gz (if captured) - TSDB data
EOF

echo "[backup] Done. Backup stored at: ${BACKUP_DIR}"
echo "[backup] Recommendation: copy this directory off-host (S3/rsync/etc). Local backups do not protect against VM loss."
