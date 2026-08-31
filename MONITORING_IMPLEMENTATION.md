# Monitoring Infrastructure Implementation

**Stack:** Docker Compose + Prometheus + Grafana + Node Exporter + cAdvisor + Alertmanager
**Scope:** Single VM, production-oriented, no Kubernetes
**Audience:** DevOps/SRE engineers deploying or maintaining this stack for the first time

---

## 1. Executive Summary

This document describes a self-contained monitoring stack for a single Linux
VM, deployed entirely through Docker Compose. It collects host metrics (CPU,
memory, disk, network), container metrics (per-container CPU/memory/network),
and application metrics from any service exposing a Prometheus endpoint. It
stores time-series data locally, visualizes it in Grafana with pre-provisioned
dashboards, and evaluates alert rules that Alertmanager routes to a
notification channel of your choice (Slack, email, Telegram, or a generic
webhook).

The design deliberately avoids Kubernetes, Loki, Tempo, an OpenTelemetry
Collector, Thanos, and Elasticsearch — none are required to monitor a single
VM well, and each would add operational surface area without a corresponding
benefit at this scale.

## 2. Objectives

- Full visibility into host and container resource usage on one VM
- Zero manual Grafana configuration after install (datasource + dashboards
  auto-provisioned)
- Sensible default alerts with no noisy false positives
- A clear, documented path to add new applications to monitoring later
- Backup/restore and upgrade procedures that a different engineer can follow
  without guesswork
- No secrets committed to version control

## 3. Architecture

```
                         ┌───────────────────────────────────────┐
                         │                  VM                    │
                         │                                         │
  Internet ──HTTPS──▶ [Reverse Proxy] ──▶ Grafana :3000            │
    (optional)              (Nginx/NPM/Caddy, outside this stack)  │
                         │        │                                │
                         │        ▼                                │
                         │   Prometheus :9090 (loopback only)      │
                         │     │      │      │        │            │
                         │     ▼      ▼      ▼        ▼            │
                         │  Node   cAdvisor  Alert-  Application   │
                         │  Exp.   :8080     manager  containers   │
                         │  :9100            :9093    (/metrics)   │
                         │                     │                   │
                         │                     ▼                   │
                         │           Slack / Email / Telegram /    │
                         │           Webhook (your choice)         │
                         └───────────────────────────────────────┘
```

All inter-service traffic flows over a dedicated Docker bridge network
(`monitoring`) using Docker's internal DNS (service names). Only Grafana (and
optionally Prometheus, discouraged) are published on host ports.

## 4. Components

| Component | Role |
|---|---|
| **Prometheus** | Pulls (scrapes) metrics from all targets on an interval, stores them as time series, evaluates alert rules, forwards firing alerts to Alertmanager. |
| **Grafana** | Reads from Prometheus and renders dashboards. Datasource and dashboards are provisioned from files, not clicked together manually. |
| **Node Exporter** | Runs on the host network/PID namespace and exposes OS-level metrics (CPU, memory, disk, filesystem, network, load, uptime). |
| **cAdvisor** | Exposes per-container resource usage metrics (CPU, memory, network, filesystem, restarts) by reading cgroups and the Docker runtime. |
| **Alertmanager** | Receives alerts from Prometheus, deduplicates/groups them, and routes them to configured receivers. |

## 5. Requirements

- A Linux VM with Docker Engine 24+ and the Docker Compose v2 plugin
- Outbound internet access (to pull images) or a private registry mirror
- A user with permission to run Docker (root or a member of the `docker` group)
- `envsubst` (package `gettext-base` on Debian/Ubuntu) for Alertmanager
  templating
- `curl` and `python3` for the validation script

## 6. VM Requirements

| Resource | Minimum | Recommended |
|---|---|---|
| CPU | 1 vCPU | 2 vCPU |
| RAM | 2 GB | 4 GB |
| Disk | 20 GB free | 50+ GB free (scales with retention and number of monitored containers) |
| OS | Any Linux with Docker support (Ubuntu 22.04/24.04 LTS assumed below) | same |
| Docker | 24.x+ | latest stable |
| Docker Compose | v2 plugin | v2 plugin |

Disk sizing depends on `PROMETHEUS_RETENTION` and the number of scraped
series. As a rough rule of thumb, expect on the order of 1–2 GB of TSDB
storage per week for a small stack (5 targets, 15s scrape interval); scale up
if you add many application targets.

## 7. Directory Structure

```
monitoring/
├── docker-compose.yml
├── .env.example
├── .gitignore
├── prometheus/
│   ├── prometheus.yml
│   └── rules/
│       └── alerts.yml
├── grafana/
│   └── provisioning/
│       ├── datasources/prometheus.yml
│       └── dashboards/dashboards.yml
├── dashboards/
│   ├── vm-node-overview.json
│   ├── docker-cadvisor-overview.json
│   └── prometheus-self-overview.json
├── alertmanager/
│   └── alertmanager.yml.template     (rendered to alertmanager.yml at install/update time)
├── scripts/
│   ├── install.sh
│   ├── validate.sh
│   ├── backup.sh
│   ├── update.sh
│   └── uninstall.sh
├── MONITORING_IMPLEMENTATION.md
└── README.md
```

## 8. Deployment Procedure

```bash
# 1. Copy this package to the VM (scp, rsync, git clone, etc.)
scp -r monitoring/ user@your-vm:/opt/monitoring

# 2. SSH in and prepare the environment file
ssh user@your-vm
cd /opt/monitoring
cp .env.example .env
nano .env   # at minimum, set GRAFANA_ADMIN_PASSWORD to a strong value

# 3. Run the installer
./scripts/install.sh
```

`install.sh` is idempotent — safe to re-run after changing `.env` or pulling
new configuration. It will not destroy existing data or unrelated Docker
resources.

## 9. Configuration

| File | Purpose |
|---|---|
| `docker-compose.yml` | Defines all five services, the `monitoring` network, persistent volumes, health checks, and restart policies. |
| `.env` (from `.env.example`) | All environment-specific values: credentials, retention, domain, timezone. Never committed. |
| `prometheus/prometheus.yml` | Scrape targets, scrape/evaluation intervals, rule file location, Alertmanager address. |
| `prometheus/rules/alerts.yml` | All alert rule definitions (infrastructure, Docker, monitoring self-health). |
| `grafana/provisioning/datasources/prometheus.yml` | Auto-registers Prometheus as Grafana's default datasource. |
| `grafana/provisioning/dashboards/dashboards.yml` | Tells Grafana to load JSON dashboards from `./dashboards`. |
| `alertmanager/alertmanager.yml.template` | Alertmanager routing/receivers, with secrets substituted from `.env` at install/update time into the generated (git-ignored) `alertmanager.yml`. |

## 10. Docker Networking

All five services join a single bridge network named `monitoring` (configurable
via `NETWORK_NAME`). Services address each other by Docker DNS service name:
`prometheus`, `grafana`, `node-exporter`, `cadvisor`, `alertmanager`. No
service needs a static IP or `links:` entry. Only Grafana — and, if you
explicitly choose to, Prometheus — are published to the host; the rest have
no `ports:` mapping and are unreachable outside the `monitoring` network.

## 11. Security

- **Grafana authentication:** self-signup and org-creation are disabled
  (`GF_USERS_ALLOW_SIGN_UP=false`). The only account created at first boot is
  the admin account from `.env`.
- **Grafana admin password:** must be set to a non-default value in `.env`;
  `install.sh` refuses to proceed with the placeholder value.
- **Prometheus exposure:** bound to `127.0.0.1:9090` by default. Prometheus
  has no built-in authentication — if you bind it to `0.0.0.0` or expose it
  through a reverse proxy, anyone who can reach it can read all metrics and
  (if `--web.enable-admin-api` is ever turned on) delete TSDB data. Leave it
  loopback-only unless you put it behind the same authenticated reverse proxy
  as Grafana.
- **Docker socket:** not mounted into any container in the default
  configuration. The optional Docker Service Discovery block in
  `prometheus.yml` requires mounting the socket read-only into Prometheus;
  this grants Prometheus visibility into all container metadata on the host,
  which is a real increase in blast radius if Prometheus itself is ever
  compromised. Only enable it if the convenience is worth that trade-off, and
  keep the mount read-only.
- **Container privileges:** cAdvisor runs unprivileged with a minimal,
  explicit set of read-only mounts (see Section 17) plus one device
  (`/dev/kmsg`) it needs for kernel event correlation. No service in this
  stack runs `privileged: true`.
- **Filesystem permissions:** Prometheus and Alertmanager run as UID 65534
  (`nobody`), Grafana as UID 472 — all non-root, matching each image's
  documented default, set explicitly rather than left implicit.
- **Secrets:** all credentials live in `.env`, which is git-ignored. No
  secret appears in any file that gets committed.
- **Network isolation:** internal services (Prometheus, Node Exporter,
  cAdvisor, Alertmanager) are not published to the host at all; only Docker
  containers on the `monitoring` network can reach them.
- **HTTPS:** not handled inside this stack — terminate TLS at a reverse proxy
  in front of Grafana (Section 20/21).

## 12. Firewall

Recommended host firewall policy (example using `ufw`):

```bash
# Allow SSH (adjust port if you use a non-default one)
sudo ufw allow 22/tcp

# Allow HTTP/HTTPS only if a reverse proxy runs on this host
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp

# Do NOT open 9090 (Prometheus), 9100 (Node Exporter), 8080 (cAdvisor),
# or 9093 (Alertmanager) — none of them are published by docker-compose.yml
# by default, and none should be reachable from the internet.

sudo ufw enable
sudo ufw status verbose
```

If you must expose Grafana directly without a reverse proxy (not
recommended), open only `3000/tcp` and rely on Grafana's own auth.

## 13. Grafana

- Reachable at `http://<vm-ip>:3000` (or your reverse-proxy domain) using
  `GRAFANA_ADMIN_USER` / `GRAFANA_ADMIN_PASSWORD` from `.env`.
- The Prometheus datasource is created automatically; you will not see an
  "Add datasource" prompt.
- Dashboards under **Monitoring** folder are provisioned from
  `dashboards/*.json` and are editable in the UI but will be reset to the
  file's content on Grafana restart (`allowUiUpdates: true` lets you tweak
  them at runtime, but persist real changes by exporting the JSON back into
  the `dashboards/` folder).
- **Resetting the admin password** if lost:
  ```bash
  docker compose exec grafana grafana-cli admin reset-admin-password <new-password>
  ```

## 14. Prometheus

- Config: `prometheus/prometheus.yml`. Reload without restarting the
  container:
  ```bash
  docker compose exec prometheus kill -HUP 1
  # or, since --web.enable-lifecycle is set:
  curl -X POST http://127.0.0.1:9090/-/reload
  ```
- Retention is time-based by default (`PROMETHEUS_RETENTION`, default `30d`)
  and optionally size-based (`PROMETHEUS_STORAGE_SIZE`).
- **Durability limitation:** Prometheus's local TSDB is a single copy on a
  single disk — it is *not* replicated. If the VM's disk is lost, all metric
  history is lost unless you have a separate backup (Section 22). This is an
  accepted trade-off for a single-VM architecture; if you later need
  durability guarantees beyond "restore from backup," that is the point at
  which a remote-write target (e.g. a managed Prometheus-compatible backend)
  would be considered — out of scope here.
- Self-monitoring: Prometheus scrapes itself (`job_name: prometheus`) and
  alert rules watch scrape/rule-evaluation health (Section 25).

## 15. Alertmanager

Configuration lives in `alertmanager/alertmanager.yml.template`. Because
Alertmanager does not interpolate environment variables itself,
`install.sh`/`update.sh` render the template into `alertmanager.yml` (git-
ignored) using `envsubst` and the values in `.env`.

**Default state:** all alerts route to a `null` receiver — they fire and are
visible in the Prometheus/Alertmanager UI and API, but no notification is
sent anywhere, until you configure one of the receivers below.

**To enable Slack:**
1. Create a Slack Incoming Webhook, put its URL in `ALERT_SLACK_WEBHOOK_URL`
   in `.env`, and set `ALERT_SLACK_CHANNEL`.
2. In `alertmanager.yml.template`, uncomment the `slack` receiver block and
   change the relevant `route` entries' `receiver:` from `"null"` to
   `"slack"`.
3. Re-run `./scripts/update.sh` (or manually
   `envsubst < alertmanager/alertmanager.yml.template > alertmanager/alertmanager.yml && docker compose restart alertmanager`).

**To enable Email:** set the `ALERT_SMTP_*` and `ALERT_EMAIL_TO` variables in
`.env`, uncomment the `smtp_*` lines under `global:` and the `email` receiver
block in the template, point routes at `"email"`, then re-render/restart as
above.

**To enable Telegram:** create a bot via BotFather, set
`ALERT_TELEGRAM_BOT_TOKEN` and `ALERT_TELEGRAM_CHAT_ID` in `.env`, uncomment
the `telegram` receiver block, point routes at `"telegram"`, re-render/restart.

**To enable a generic webhook:** set `ALERT_WEBHOOK_URL` in `.env`, uncomment
the `webhook` receiver block, point routes at `"webhook"`, re-render/restart.

## 16. Node Exporter

Runs with `pid: host` and read-only mounts of `/proc`, `/sys`, and `/` (as
`/rootfs`) so it can read host-level kernel statistics from inside a
container without needing `privileged: true`. It does not need access to the
Docker socket — cAdvisor covers container-level metrics separately. No ports
are published; Prometheus reaches it over the `monitoring` network.

## 17. cAdvisor

Mounts, and why each is needed:

| Mount | Reason |
|---|---|
| `/:/rootfs:ro` | Read host filesystem info for disk metrics |
| `/var/run:/var/run:ro` | Read the Docker daemon's runtime socket directory for container enumeration |
| `/sys:/sys:ro` | Read cgroup stats (CPU/memory/network accounting per container) |
| `/var/lib/docker:/var/lib/docker:ro` | Read container filesystem/layer information |
| `/dev/disk:/dev/disk:ro` | Resolve block device names for disk metrics |
| `/dev/kmsg` (device) | Correlate container OOM-kill and other kernel events |

All mounts are read-only except the `/dev/kmsg` device, which cAdvisor needs
to read (not write) kernel ring-buffer messages. The container does not run
`privileged: true`.

## 18. Adding Application Monitoring

### Step 0: expose a Prometheus metrics endpoint

Your service must expose metrics in Prometheus text format before Prometheus
can scrape it. Framework-specific setup:

**Spring Boot (Micrometer):**
```xml
<!-- pom.xml -->
<dependency>
    <groupId>org.springframework.boot</groupId>
    <artifactId>spring-boot-starter-actuator</artifactId>
</dependency>
<dependency>
    <groupId>io.micrometer</groupId>
    <artifactId>micrometer-registry-prometheus</artifactId>
</dependency>
```
```yaml
# application.yml
management:
  endpoints:
    web:
      exposure:
        include: prometheus,health
  endpoint:
    prometheus:
      enabled: true
```
Verify: `curl http://localhost:8080/actuator/prometheus` returns plaintext metrics.

| Framework | Metrics path | Notes |
|---|---|---|
| Spring Boot (Micrometer) | `/actuator/prometheus` | Requires the two dependencies above |
| Node.js (prom-client) | `/metrics` | `npm install prom-client`, expose a route that calls `register.metrics()` |
| Python (prometheus_client) | `/metrics` | `pip install prometheus_client`, use `start_http_server()` or expose via your web framework |
| Go (client_golang) | `/metrics` | `promhttp.Handler()` mounted on a route |

### Step 1: put the service on the `monitoring` Docker network

If the service is defined in this same `docker-compose.yml`, just add it as
another service under `networks: - monitoring`.

If it lives in its **own** compose file (the common case — a separate
project/repo), join the existing external network instead of duplicating it:

```yaml
# my-service's own docker-compose.yml
services:
  my-service:
    # ... your existing service config ...
    networks:
      - monitoring

networks:
  monitoring:
    external: true
    name: monitoring   # matches NETWORK_NAME in this stack's .env
```

Then `docker compose up -d` in the service's own project. It will now be
reachable from Prometheus by its Docker service/container name — no IP
addresses needed.

If the service runs directly on the VM (not in Docker at all), skip this
step and use the VM's IP (or `host.docker.internal` if your Docker
configuration enables it) as the scrape target instead of a container name,
making sure the firewall/network allows the Prometheus container to reach
that port.

### Step 2: add a scrape job

**Static config (simplest, used by default in this stack):** add a job to
`prometheus/prometheus.yml`:

```yaml
scrape_configs:
  - job_name: "my-service"
    metrics_path: /actuator/prometheus   # or /metrics — see table above
    static_configs:
      - targets:
          - "my-service:8080"   # Docker service/container name + port
        labels:
          service: "my-service"
```

**Docker-native approach (opt-in, better once you have several services):**
enable the commented Docker Service Discovery block at the bottom of
`prometheus.yml` and mount the Docker socket (read-only) into Prometheus,
then label services you want scraped — nothing is scraped unless labeled:

```yaml
services:
  my-service:
    labels:
      monitoring.scrape: "true"
      monitoring.port: "8080"
      monitoring.path: "/actuator/prometheus"
    networks:
      - monitoring
```

With this enabled, no `prometheus.yml` edit is needed for future services —
just add the three labels. See the security trade-off noted in Section 11
(Docker socket access) before enabling this.

### Step 3: apply and verify

After editing `prometheus.yml`, reload Prometheus without restarting it:

```bash
curl -X POST http://127.0.0.1:9090/-/reload
```

Confirm the target is being scraped successfully:

```bash
curl -s http://127.0.0.1:9090/api/v1/targets | grep -A2 my-service
```

or open the Prometheus UI → **Status → Targets** and confirm `my-service`
shows `UP`. If it shows `DOWN`, check that the container is actually on the
`monitoring` network (`docker network inspect monitoring`) and that the
metrics path returns data (`docker compose exec prometheus wget -qO- http://my-service:8080/actuator/prometheus`).

Once the target is `UP`, its metrics are queryable in Grafana immediately
(the Prometheus datasource is already provisioned) — add a panel with a
query like `up{job="my-service"}` or any metric your service exposes.

## 19. Adding Exporters

To monitor something this stack doesn't cover out of the box (e.g. a
database), add its exporter as a new service on the `monitoring` network,
give it no published ports, and add a static scrape job pointing at its
service name — following the same pattern as the existing services in
`docker-compose.yml`. No changes to Grafana provisioning are required beyond
optionally adding a new dashboard JSON file to `dashboards/`.

## 20. Reverse Proxy

Recommended: **whatever reverse proxy already runs on the VM**, if one does,
so you are not managing two TLS-terminating processes. If none exists yet,
**Caddy** is the simplest to set up for a single domain (automatic HTTPS with
no manual certificate handling).

**Nginx** (standalone), example server block:

```nginx
server {
    listen 80;
    server_name monitoring.example.com;

    location / {
        proxy_pass http://127.0.0.1:3000;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

**Nginx Proxy Manager:** create a Proxy Host with domain
`monitoring.example.com`, forward to `127.0.0.1:3000` (or the Docker service
name `grafana:3000` if NPM shares the same Docker network), enable "Force
SSL" and request a Let's Encrypt certificate through its UI.

**Caddy** (`Caddyfile`):

```
monitoring.example.com {
    reverse_proxy 127.0.0.1:3000
}
```

Caddy obtains and renews the TLS certificate automatically.

In all three cases, set `GRAFANA_ROOT_URL=https://monitoring.example.com` and
`GRAFANA_DOMAIN=monitoring.example.com` in `.env`, then
`docker compose up -d grafana` to apply.

## 21. HTTPS

Terminate TLS at the reverse proxy (Section 20), not inside Grafana/Prometheus
containers — this keeps certificate renewal and cipher configuration in one
place shared with any other services on the VM. Do not expose Prometheus
through the reverse proxy; it has no authentication of its own.

## 22. Backup

Run `./scripts/backup.sh` (see file contents and inline comments for exact
behavior). Summary:

- Configuration (Prometheus config/rules, Grafana provisioning, dashboards,
  the Alertmanager template, `docker-compose.yml`, `.env.example`) is copied
  directly — these are static files, safe to copy live.
- Grafana and Alertmanager data volumes are archived with `tar` via a
  short-lived helper container.
- Prometheus TSDB is backed up via its **snapshot API**
  (`/api/v1/admin/tsdb/snapshot`) when `--web.enable-admin-api` is enabled,
  which produces a consistent point-in-time copy without stopping the
  service. This flag is **off** by default for security (Section 11);
  either enable it temporarily for backups or run
  `./scripts/backup.sh --stop-for-consistency`, which briefly stops
  Prometheus, copies the TSDB directory, and restarts it.
- `.env` (containing secrets) is never included in the backup archive.

Copy the resulting `backups/<timestamp>/` directory off the VM (S3, rsync to
another host, etc.) — a local-only backup does not protect against VM/disk
loss.

Suggested schedule: daily via cron, e.g.

```cron
0 2 * * * cd /opt/monitoring && ./scripts/backup.sh >> /var/log/monitoring-backup.log 2>&1
```

## 23. Restore

**Configuration:** copy the relevant files from `backups/<timestamp>/config/`
back into place, then `docker compose up -d` to apply.

**Grafana data:**
```bash
docker compose stop grafana
docker run --rm -v monitoring_grafana_data:/data -v $(pwd)/backups/<timestamp>:/backup \
  alpine sh -c "rm -rf /data/* && tar xzf /backup/grafana_data.tar.gz -C /data"
docker compose start grafana
```

**Alertmanager data:** same pattern as Grafana, substituting
`monitoring_alertmanager_data` and `alertmanager_data.tar.gz`.

**Prometheus TSDB:**
```bash
docker compose stop prometheus
docker run --rm -v monitoring_prometheus_data:/data -v $(pwd)/backups/<timestamp>:/backup \
  alpine sh -c "rm -rf /data/* && tar xzf /backup/prometheus_snapshot.tar.gz -C /data"
docker compose start prometheus
```

Always verify with `./scripts/validate.sh` after a restore.

## 24. Upgrade

1. Review release notes for the images you're bumping.
2. Edit the pinned version tags in `docker-compose.yml`.
3. Run `./scripts/update.sh`, which backs up, pulls, validates configuration,
   restarts services one at a time, and re-validates.
4. If validation fails after an upgrade, revert the version tag(s) in
   `docker-compose.yml` and re-run `./scripts/update.sh` to roll back.

`update.sh` never runs `docker system prune` or removes volumes.

## 25. Monitoring Validation

Run `./scripts/validate.sh` any time. It checks, and prints PASS/FAIL for
each: Docker and Compose availability, `docker-compose.yml` syntax,
Prometheus config and rules (via `promtool` inside the official image),
Alertmanager config (via `amtool`), Grafana provisioning files, dashboard
JSON validity, container running/healthy status, the `monitoring` network,
all three data volumes, Prometheus and Grafana HTTP health endpoints, and
that every expected Prometheus target reports `up`. It ends with an overall
`PASS`/`FAIL` and a non-zero exit code on any failure (useful in cron/CI).

### Alert rule reference

| Alert | Condition | Severity |
|---|---|---|
| InstanceDown | `up == 0` for 2m | critical |
| HostHighCpuLoad | CPU > 85% for 10m | warning |
| HostCriticalCpuLoad | CPU > 95% for 5m | critical |
| HostHighMemoryUsage | Memory > 85% for 10m | warning |
| HostCriticalMemoryUsage | Memory > 95% for 5m | critical |
| HostDiskAlmostFull | Filesystem > 85% used for 15m | warning |
| HostDiskCriticallyFull | Filesystem > 95% used for 5m | critical |
| HostFilesystemReadOnly | Filesystem remounted read-only | critical |
| HostHighLoadAverage | 5m load > 2x core count for 15m | warning |
| ContainerDown | No cAdvisor heartbeat for 2m | critical |
| ContainerRestartingRepeatedly | Frequent restarts in 15m | warning |
| ContainerHighCpuUsage | Container CPU > 85% for 10m | warning |
| ContainerHighMemoryUsage | Container memory > 90% of its limit for 10m | warning |
| PrometheusTargetMissing | Any scrape target down 5m | warning |
| PrometheusScrapeFailure | Scrape body-size/order errors in 10m | warning |
| PrometheusRuleEvaluationFailures | Rule evaluation errors in 10m | warning |
| PrometheusConfigReloadFailed | Last config reload failed | warning |
| AlertmanagerDown | Prometheus can't reach Alertmanager for 2m | critical |

## 26. Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `install.sh` fails at "Docker daemon is not reachable" | User lacks Docker permissions | `sudo usermod -aG docker $USER`, log out/in, retry |
| Grafana shows "no data" on all panels | Prometheus datasource unreachable | `docker compose logs prometheus`; confirm `curl http://127.0.0.1:9090/-/healthy` from inside the `grafana` container |
| A Prometheus target shows `down` | Wrong service name/port, or target container not on the `monitoring` network | Check `docker compose ps`, confirm the target service joined the `monitoring` network, check `/api/v1/targets` for the exact error |
| Alerts fire but no Slack/email/Telegram message arrives | Receiver not enabled, or route still points at `"null"` | Confirm `alertmanager/alertmanager.yml` (generated file) has the receiver uncommented and routes updated; check `docker compose logs alertmanager` |
| `envsubst: command not found` during install | `gettext-base` not installed | `sudo apt-get install -y gettext-base` |
| `validate.sh` reports promtool/amtool check failures | Syntax error in `prometheus.yml`, `alerts.yml`, or `alertmanager.yml` | Read the promtool/amtool output printed by re-running the same `docker run ... check ...` command manually for full error detail |
| Disk filling up faster than expected | Retention too long for the number of series scraped | Lower `PROMETHEUS_RETENTION` or set `PROMETHEUS_STORAGE_SIZE`, then restart Prometheus |
| Grafana admin password lost | — | `docker compose exec grafana grafana-cli admin reset-admin-password <new-password>` |

## 27. Disaster Recovery

Scenario: total VM loss.

1. Provision a new VM meeting the requirements in Section 6.
2. Install Docker + Compose.
3. Copy the monitoring package (from your own git remote/artifact store, not
   from the lost VM) to `/opt/monitoring`.
4. Copy the most recent off-host backup archive to the new VM.
5. `cp .env.example .env` and refill secrets (these were never in the
   backup archive by design).
6. `./scripts/install.sh` to bring up empty services.
7. Follow Section 23 (Restore) to load Grafana/Alertmanager/Prometheus data
   from the backup archive.
8. `./scripts/validate.sh` to confirm full health.

Recovery point objective (RPO) equals your backup frequency (Section 22);
recovery time objective (RTO) is dominated by VM provisioning time, typically
well under an hour for this stack's size.

## 28. Operational Runbook

**Daily:** nothing manual required; cron-driven backup runs unattended.

**Weekly:** skim Grafana's Prometheus Health dashboard for scrape duration
trends and TSDB growth; confirm the latest backup exists and is non-empty.

**On a critical alert:** check Grafana's relevant dashboard first (VM
Overview for host alerts, Docker Containers for container alerts), then
`docker compose logs <service>` for the affected component.

**Before any change to `docker-compose.yml` or configs:** run
`./scripts/validate.sh --config-only`, then apply, then
`./scripts/validate.sh` (full) to confirm.

**Common commands:**
```bash
docker compose ps                       # status of all services
docker compose logs -f prometheus       # tail logs for one service
docker compose restart grafana          # restart a single service
./scripts/validate.sh                   # full health check
./scripts/backup.sh                     # on-demand backup
```

## 29. Future Scaling

This architecture is intentionally single-node. If requirements grow beyond
what one VM's Prometheus can hold or beyond one team's dashboards, natural
next steps (not implemented here, and not needed today) include: remote-write
to a managed long-term-storage backend, splitting Prometheus per environment
with Grafana as a shared visualization layer, or moving to a Kubernetes-based
deployment if the workloads themselves move to Kubernetes. None of the
configuration in this package blocks any of those paths — scrape configs,
alert rules, and dashboards are all portable.

## 30. Architecture Decisions

| Decision | Rationale |
|---|---|
| Docker Compose over Kubernetes | Single VM; Kubernetes would add cluster-management overhead with no corresponding benefit here. |
| No Loki/Tempo/OTel Collector | Not requested and not needed for a metrics-only monitoring baseline; log/trace aggregation can be added later without restructuring this stack. |
| Static scrape configs by default, Docker SD optional | Static configs need no extra container privileges; Docker SD is offered but opt-in because it requires Docker socket access. |
| Prometheus bound to loopback by default | Prometheus has no built-in auth; the safest default is "not reachable from outside the VM at all." |
| Alertmanager config as a template | Alertmanager doesn't support `${VAR}` substitution natively, so credentials are kept out of the checked-in file and rendered at install/update time. |
| No `latest` image tags | Pinned versions make upgrades and rollbacks deliberate and reproducible instead of accidental. |
| cAdvisor without `privileged: true` | The specific mounts and one device it needs are enumerated explicitly instead of granting broad container privileges. |

---

## Implementation Checklist

- [ ] Docker verified
- [ ] Docker Compose verified
- [ ] Monitoring directory created
- [ ] Environment configured (`.env` created from `.env.example`, real `GRAFANA_ADMIN_PASSWORD` set)
- [ ] Prometheus deployed
- [ ] Grafana deployed
- [ ] Node Exporter deployed
- [ ] cAdvisor deployed
- [ ] Alertmanager deployed
- [ ] Persistent volumes verified
- [ ] Prometheus datasource configured (automatic)
- [ ] Grafana dashboards configured (automatic)
- [ ] Alert rules loaded
- [ ] Prometheus targets UP
- [ ] Firewall configured
- [ ] Reverse proxy configured
- [ ] HTTPS configured
- [ ] Backup tested (`./scripts/backup.sh` run at least once, archive copied off-host)
- [ ] Restore procedure documented and understood by the team
- [ ] Monitoring validation passed (`./scripts/validate.sh` reports overall PASS)
