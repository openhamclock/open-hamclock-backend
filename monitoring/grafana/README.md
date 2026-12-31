# OHB Monitoring Stack (Grafana + Prometheus + Loki + Vector)

Optional Docker Compose stack for monitoring an Open HamClock Backend instance:
- **Prometheus** scrapes `lighttpd-exporter` (`:9117`), `node-exporter` (`:9100`), and `vector` (`:9598`).
- **Vector** parses nginx `access.log`, emits Prometheus counters (`nginx_requests_total`, `nginx_ip_requests_total` with IPv6 bucketed to `/64`), and forwards parsed logs to **Loki**.
- **Grafana** serves on `127.0.0.1:3000` / `[::1]:3000` with auto-provisioned datasources and the dashboard in `dashboards/`.

## Quick Start

1. Make sure the `ohb` Docker network already exists (created by OHB).
2. Create the external volumes once:
   ```sh
   docker volume create prometheus_data
   docker volume create grafana_data
   docker volume create vector_data
   ```
3. Configure environment variables (`.env` is gitignored):
   ```sh
   cp .env.example .env
   # Edit HOST_NAME, SERVICE_NAME, NGINX_LOG_DIR, NODE_EXPORTER_TEXTFILE_DIR,
   # VECTOR_METRICS_BIND, and GRAFANA_ADMIN_PASSWORD
   ```
4. Optionally customize:
   - `vector.yaml` — adjust `bad_ips` / `is_bad_subnet` (defaults use RFC docs ranges as examples).
   - `prometheus.yml` — add remote Vector targets if scraping multiple OHB hosts.
5. Start the stack:
   ```sh
   docker compose -f stats-monitor-loki.yml up -d
   ```

## Files

| File | Purpose |
|---|---|
| `stats-monitor-loki.yml` | Docker Compose definition |
| `.env.example` | Per-host settings template |
| `prometheus.yml` | Scrape targets and rule loading |
| `rules.yml` | 1h / 24h active serial and IP recording rules |
| `vector.yaml` | Access log parser, IPv6 `/64` bucketing, metrics & Loki sink |
| `grafana-datasources.yml` | Provisioned Prometheus (`uid: prometheus`) and Loki (`uid: loki`) datasources |
| `grafana-dashboards.yml` | Dashboard file provider config |
| `dashboards/ohb-web-stats.json` | Exported `OHB Web stats` dashboard |

## Notes

- **IPv6:** Vector keeps the raw `.ip` field in Loki logs while bucketing IPv6 addresses to `/64` in `nginx_ip_requests_total` so SLAAC privacy rotation counts as one site.
- **Textfile metrics:** The `Usage history` panel references `count_24_hours` and `count_1_hour` from `node-exporter`'s textfile collector (`NODE_EXPORTER_TEXTFILE_DIR`). If nothing writes those metrics, those two series simply remain empty.
- **Existing servers:** If migrating an existing `grafana_data` volume whose Prometheus datasource has a different UID, provisioning `grafana-datasources.yml` will add a second Prometheus datasource alongside the old one.
