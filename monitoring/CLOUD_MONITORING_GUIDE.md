# Guide: Showing Google Cloud Monitoring (Ops Agent) data in Grafana

## 1. The requirement (what the senior asked)

> Grafana is already set up to monitor 5 VMs running Java, React and Node.js
> services. There are 10 VMs in total, and the **Google Cloud Ops Agent** is
> installed on all of them. The agent collects data and sends it to **Cloud
> Monitoring**. We want to show that data on our deployed Grafana dashboard.
> How do we show it from Cloud Monitoring?

In short: the 10 VMs already push their metrics to Cloud Monitoring. Grafana
must **read** from Cloud Monitoring instead of scraping every VM itself.

## 2. Is it possible?

Yes. Grafana ships with a built-in **Google Cloud Monitoring** data source
(plugin type `stackdriver`). No extra plugin and no extra agent are needed.

## 3. How the pieces fit together

```
 10 VMs (Java / React / Node.js)
   |  Ops Agent collects CPU, memory, disk, network, JVM, ...
   v
 Google Cloud Monitoring   <-- metrics are stored here
   ^
   |  Grafana queries over the Monitoring API (read-only)
 Grafana (this repo's docker-compose)  -->  dashboards
```

This is different from the existing stack in this repo, where **Prometheus
scrapes Node Exporter / cAdvisor** and Grafana reads from Prometheus. Both
data sources can live side by side in the same Grafana:

| Data source               | Where the data comes from            | Use it for                    |
|---------------------------|--------------------------------------|-------------------------------|
| Prometheus                | Node Exporter / cAdvisor on this VM  | The single VM running the stack |
| Google Cloud Monitoring   | Ops Agent on the 10 GCP VMs          | The fleet of 10 VMs           |

## 4. What was added in this repo

- `grafana/provisioning/datasources/cloud-monitoring.yml` - a Grafana
  provisioning file. Grafana reads it on startup and creates the
  "Google Cloud Monitoring" data source automatically (no manual clicking).
- `.gitignore` - now ignores `secrets/`, `*.pem` and `*sa*.json` so a GCP key
  can never be committed by mistake.

Authentication has two options:

- **Option A (default): GCE service account.** Grafana runs on a GCP VM and
  uses that VM's attached service account. No key file at all (most secure).
- **Option B: service account key.** Grafana runs outside GCP (on-prem or
  another cloud). A commented block in the YAML shows how to use a key file.

## 5. How to use it - step by step

1. **Enable the API.** In the GCP project, enable the *Cloud Monitoring API*.
2. **Check the agents.** In the GCP console open
   *Monitoring > Metrics Explorer* and confirm `agent.googleapis.com/...`
   metrics exist for all 10 VMs. On a VM, `systemctl status
   google-cloud-ops-agent` should be active.
3. **Create read-only access.** Give a service account the role
   **Monitoring Viewer** (`roles/monitoring.viewer`).
   - Option A: attach that service account to the Grafana VM.
   - Option B: create a key for it, store the private key in `./secrets/`
     (git-ignored) and mount it into the grafana container.
4. **Set the project ID.** Edit `cloud-monitoring.yml` and replace
   `YOUR_GCP_PROJECT_ID` with the real project ID.
5. **Restart Grafana.**
   ```bash
   docker compose up -d grafana
   ```
6. **Test.** In Grafana go to *Connections > Data sources > Google Cloud
   Monitoring > Save & test*. It should report success.
7. **Build panels.** Create a dashboard, choose the Google Cloud Monitoring
   data source and pick a metric, for example:
   - `agent.googleapis.com/cpu/utilization`
   - `agent.googleapis.com/memory/percent_used`
   - `agent.googleapis.com/disk/percent_used`
   - `agent.googleapis.com/interface/traffic`

   Use *Group by* `instance_name` to show all 10 VMs on one graph.
8. **Make one dashboard for all VMs.** Add dashboard variables (project,
   instance) so a dropdown switches between VMs.
9. **Java / Node.js application metrics (optional).** Enable the JVM and
   other receivers in `/etc/google-cloud-ops-agent/config.yaml` on each VM
   and restart the agent. Those metrics appear as `workload.googleapis.com/...`.

## 6. Troubleshooting

| Symptom                              | Likely cause                                                    |
|--------------------------------------|-----------------------------------------------------------------|
| "Save & test" fails with 403         | Service account lacks `roles/monitoring.viewer`, or API disabled |
| Test fails with timeout              | Grafana has no outbound access to `monitoring.googleapis.com`   |
| Metric list is empty                 | Wrong project ID, or Ops Agent not running on the VMs           |
| Only some VMs appear                 | Ops Agent missing or stopped on those VMs                       |

## 7. Notes

- The reverse-proxy snippet in the senior's screenshot (`proxy_pass`,
  `X-Forwarded-*` headers) is only how Grafana is exposed behind nginx. It
  does not change the Cloud Monitoring setup.
- Cloud Monitoring API reads are billed per request on large volumes; keep
  dashboard refresh intervals reasonable (e.g. 1 min or more).
- This was not tested against a live GCP project. Verify with "Save & test".

## 8. Ready-made dashboard: GCE VM Instance Monitoring

`dashboards/gce-vm-cloud-monitoring.json` is provisioned automatically into
the Grafana folder "Monitoring". It was converted from an exported dashboard
(`json.md`, which had every line commented out with `//`, so it could not be
imported as-is). It has 10 charts: CPU utilization, uptime, disk read/write
operations and bytes, received packets, NAT sent packets, network received
and sent bytes.

Changes made during conversion:
- Removed the fixed time range (now last 24h, refresh 1m) and the hard-coded
  datasource/project selections, so it works with whatever datasource and
  project you pick in the dropdowns at the top.
- Uptime panel used a `$Instance` variable that did not exist; it now shows
  all instances like the other panels.
- CPU panel was hiding every VM except one (`eh-google-viewer-001`); removed.
- Removed the unused `query0` variable (a list of service names, not VMs).
- Converted the old-style `metrics` queries to the current query format and
  set proper units (percent, ops, bytes/s).

Note: these are Compute Engine metrics (`compute.googleapis.com/...`), which
exist for every GCE VM without the Ops Agent. Ops Agent metrics
(`agent.googleapis.com/...`, memory and disk usage) are not in this dashboard.

Not verified against live data: it needs a real GCP project and credentials,
which were not available here.
