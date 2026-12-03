# VM Monitoring Stack

Docker Compose based monitoring for a single VM: **Prometheus + Grafana +
Node Exporter + cAdvisor + Alertmanager**.

For the full runbook (architecture, security, backup/restore, troubleshooting,
adding application metrics, etc.) see **`MONITORING_IMPLEMENTATION.md`** —
that document is written to be pasted directly into Google Docs.

## Quick start

```bash
# 1. Copy this directory to your VM, e.g. into /opt/monitoring
cd /opt/monitoring

# 2. Configure secrets/domain
cp .env.example .env
nano .env   # set GRAFANA_ADMIN_PASSWORD at minimum

# 3. Install
./scripts/install.sh
```

After a successful run:

- Grafana: the URL/port printed at the end (default `http://<vm-ip>:3000`)
- Prometheus: bound to `127.0.0.1:9090` by default (not internet-reachable)
- Alertmanager: internal only

## Day-2 operations

```bash
./scripts/validate.sh   # PASS/FAIL health check of the whole stack
./scripts/backup.sh     # back up config + Grafana/Alertmanager data + Prometheus snapshot
./scripts/update.sh     # bump versions in docker-compose.yml first, then run this
./scripts/uninstall.sh  # removes only this stack's containers (data preserved by default)
```

## Directory structure

```
monitoring/
├── docker-compose.yml
├── .env.example
├── .gitignore
├── prometheus/
│   ├── prometheus.yml
│   └── rules/alerts.yml
├── grafana/provisioning/{datasources,dashboards}/
├── dashboards/                # pre-built Grafana dashboard JSON
├── alertmanager/
│   └── alertmanager.yml.template
├── scripts/{install,validate,backup,update,uninstall}.sh
├── MONITORING_IMPLEMENTATION.md
└── README.md
```

## Adding your own applications to monitoring

Add a static target under the `applications` job (or a new job) in
`prometheus/prometheus.yml`, then reload:

```bash
docker compose exec prometheus kill -HUP 1
```

See `MONITORING_IMPLEMENTATION.md` Section 18 for Spring Boot / Node.js /
Python / Go examples and the Docker-label opt-in alternative.
