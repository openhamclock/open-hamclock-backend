# Privacy Policy

Open HamClock Backend (OHB) has no user accounts, no advertising, and no cross-app tracking. It only processes the minimum data needed to serve HamClock requests, prevent abuse, and keep aggregate operational statistics.

## Raw Log Retention

Default Docker deployments rotate and expire raw logs automatically:

| Data | Retention | Contents |
|---|---|---|
| nginx `access.log` & `error.log` | 15 days | Client IP, request path/query, status, HamClock `User-Agent` |
| `ohb-proxy-daemon.log` & cron logs | 15 days | Upstream error messages (may include proxied query strings) |
| lighttpd `access.log` & `error.log` | 5 days | Client IP (via `X-Forwarded-For`), request path/query, `User-Agent` |
| Uploaded diagnostic logs (`upload-diags/dl-*.txt`) | 7 days (tmpfs) | Filename contains IP and `chipid`; body contains client diagnostics |

Supporting containers (`pskr-mqtt-cache`, `voacap-service`, `wspr-live-cache-service`) do not receive the real client IP; their stdout/stderr logs are bounded by Docker log size limits rather than age.

## Scrubbed Long-Term Access Logs (`.anon.gz`)

When nginx rotates `access.log`, `logrotate/nginx.logrotate` produces a scrubbed `.anon.gz` archive using `anonip` and `sed -E`:

- **IP addresses:** masked with `anonip --ipv4mask 12 --ipv6mask 84` (`/20` IPv4, `/44` IPv6).
- **Callsigns** (`call`, `ofcall`, `bycall`, `spotter`): replaced with `N0CALL`.
- **Maidenhead grids** (`grid`, `ofgrid`, `bygrid`): 8-char truncated to `<4-char>aa00`, 6-char truncated to `<4-char>aa`; 4-char regional grids (~110 km × 160–220 km) are kept.
- **Coordinates** (`lat`, `lng`, `lon`, `TX_LAT`, `TX_LNG`, `RX_LAT`, `RX_LNG`): fractional digits zeroed (preserving whole-degree region and requested precision).
- **Free-text comments** (`comment`): replaced with `REDACTED`.
- **Diagnostic upload paths** (`diagnostic-logs/dl-<ts>-<ip>-<chip>.txt`): scrubbed to `dl-<ts>-anon-0.txt`.

**Pseudonymized usage statistics:** The `User-Agent` `chipid` and opt-in extended configuration string (`LV...`) are intentionally kept in `.anon.gz` so `scripts/utility/hamclock_logparse.py` can compute unique-install, platform, version, and feature-adoption statistics. Because `chipid` is a persistent device identifier, `.anon.gz` files are pseudonymized rather than strictly anonymous.

Existing `.anon.gz` archives created before this policy can be updated with `scripts/utility/rescrub_anon_logs.sh`.

## Public Amateur Radio Spot Caches

`pskr-mqtt-cache` and `wspr-live-cache-service` maintain short rolling SQLite caches of publicly broadcast amateur radio reception reports (callsigns, grids, frequencies, SNR). These are not visitor usage logs and are pruned automatically.

## Third-Party Upstream Services

Some requests are forwarded to external services to fulfill the requested data:

- `fetchIPGeoloc.pl` sends the requesting client IP to `api.ipgeolocation.io`.
- `wx.pl` sends coordinates to upstream weather/timezone providers (`weather.gov`, `api.met.no`, Open-Meteo, or OpenWeatherMap). Weather cache files on disk are rounded to `0.2°` and not tied to an IP or callsign.

## Self-Hosted Instances

OHB is open-source software intended to be self-hosted. Operators of independent OHB instances control their own logging, retention, and TLS configuration; see [DISCLAIMER.md](DISCLAIMER.md).
