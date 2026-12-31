# Open HamClock Backend Release Notes

## Unreleased
- add `Cache-Control: no-cache`, `ETag`, and `If-None-Match` (`304 Not Modified`) handling for User Guide PDFs in `ESPHamClock.pl` so browsers revalidate on open
- add optional Grafana/Prometheus/Loki/Vector monitoring stack under `monitoring/grafana/`

## v2.1.2
- tighten log anonymization and align retention to 15 days:
  - pin `anonip --ipv4mask 12 --ipv6mask 84` and fix `nginx.logrotate` `sed -E` scrubbing (`N0CALL`, `aa`/`aa00` grids, zeroed coordinate decimals including `TXLAT`/`TXLNG`/`RXLAT`/`RXLNG`, `REDACTED` comments and `IP=` params, `dl-<ts>-anon-0.txt`)
  - prune oldest `access.log-*.anon.gz` files when free disk drops below 10% or 2 GB (always keeping at least the 30 newest; optional `MAX_ANON_MB` cap commented out)
  - reduce `/opt/hamclock-backend/logs/*.log` rotation from weekly x 12 to daily x 15, and switch `logrotate` configs to `ifempty` so quiet servers still expire old logs
  - strip query strings and `User-Agent`/filter-value details from supporting container logs (`voacap-service`, `wspr-live-cache-service`, `pskr-mqtt-cache`)
  - add `scripts/utility/rescrub_anon_logs.sh` to re-scrub existing `.anon.gz` archives (skips corrupt files and exits non-zero if any fail)
  - update `scripts/utility/hamclock_logparse.py` docs/labels for nginx `combined` format
  - add `PRIVACY.md` and link it from `README.md`

## v2.1.1
- improve `wx.pl` weather/timezone caching and upstream rate-limit resilience:
  - cache IANA timezone names (30-day TTL with local DST calculation) and refresh `tz` cache from OWM responses
  - add US `weather.gov` fallback and `MET Norway` (3h cache TTL, preferred before Open-Meteo) to reserve Open-Meteo for `update_world_wx.py` and TZ lookups
  - add Open-Meteo `429` backoff, optional `OPEN_METEO_API_KEY`, and guard against empty `200` replies overwriting cached weather
  - raise default `WX_CACHE_TTL` to 60m, coarsen `cache_key()` to `0.2°`, track daily OWM calls (`owm_daily.dat`), and prune stale `hamclock-wx-cache` files on upgrade
  - run `update_world_wx.py` hourly with default `OPEN_METEO_BATCHES_PER_RUN=6` (300 pts/run, ~5h full refresh)
- raise nginx `wx_per_ip` DoS ceiling to `120r/m` (`burst=40`) for shared NAT/CGNAT
- prune diagnostic logs older than 7 days via crontab

## v2.1.0
- add combined server load percentage to status page
- add Trivy container scanning and pip-audit CI workflows (including wspr, pskr, and voacap)
- harden Docker images and strip unused `sondehub` venv `pip`/`setuptools` and duplicate `global_land_mask`
- update pskr-mqtt-cache:
  - allow hyphens in callsign validation (e.g., SSIDs like `KC4AAA-2`)
  - replace `orjson` with `jiter` and raise `fastapi`/`starlette`/`h11` dependency floors
- new bounded VOACAP wait queue (smooths brief overlaps before falling back to watermarked maps)
- add `-q` option in `manage-ohb-docker.sh` to configure `VOACAP_QUEUE_WAIT_SECS`
- increased docker logs retention
- switch version numbering to use commonly accepted third digit for bug-only changes

## v2.0.27
- tolerate in-flight file changes when archiving carryover paths during upgrade
- raise lighttpd server.max-fds to 8192 to prevent 504 connection-limit stalls under load
- cache upstream DNS and raise FD/client limits in ohb-proxy-daemon to prevent event-loop stalls
- raise PSKR proxy timeouts in ohb-proxy-daemon below nginx's 30s timeout
- move internal /server-status monitoring to unpublished port 8090
- write swind, drap, xray, and Bz files atomically
- gate OWM cache misses in wx.pl (20/min) and raise default weather cache TTL to 30m
- raise nginx wx_global DoS ceiling to 1000r/m (burst 100)
- update pskr-mqtt-cache to 1.22:
  - add 4-char grid index
  - fix WAL checkpoint and stale-cache handling
  - add singleflight /spots coalescing
  - format CSV responses in SQLite

## v2.0.26
- update all docker images with latest base images
- support Alpha-5 satellite catalog numbers
- add SO-131
- flag MUF-RT when stale correctly in status
- DoS hardening
- more logging to analyze huge pskr loads
- use -w to whitelist IPs (e.g., proxy) for rate limits
- ohb-proxy-daemon logs in container at /opt/hamclock-backend/logs
- preserve selected container paths (such as `hamclock-wx-cache`) across upgrades
- restore pulling updated images before container removal

## v2.0.25
- probe dynamic endpoints more frequently since it's become lightweight
- log info/debug clean up
- report GOES x-ray upstream status

## v2.0.24
- change source of TLEs to amsat from celestrak

## v2.0.23
- fix removing NASA on nighttime Physical map
- more efficient count of unique HamClocks (24h)
- compabitility matrix shared in json for publishing
- make VOACAP concurrent cores configurable and reduce for ohb.hamclock.app

## v2.0.22
- Physical maps incorrectly marked as stale on status
- support POTA schedules
- manage upstream TZ lookup throttling with better cache management

## v2.0.21
- make nighttime darker on maps to accent grayline
- bring back city lights on terrain map
- fix grayline on MUF-RT
- generate physical maps for future HC features

## v2.0.20
- swap primary SDO source images to suntoday, fallback to nasa
- fix tropo areas turned dark gray for failing calculations
- fix nighttime on some maps

## v2.0.19
- more improvements to address weather api free-tier rate limits

## v2.0.18
- tighten voacap rate limits a little more to trigger black watermark maps
- fix TOA parameter ignored on de/dx maps
- improve error handling in load situations

## v2.0.17
- switch ONTA source of SOTA to spothole
- add TOWERS and WWBOTA spots
- userguide opens inline

## v2.0.16
- support for new fire weather feature
- support for new marine warnings feature
- support for new earthquakes feature
- support for fires on maps
- support for all wspr bands

## v2.0.15
- support for new HAB (balloons) feed
- support for more ONTAs
- support for band activity panel
- warn if external log folder permissions aren't right
- one-time-run scripts should run every time container is recreated
- fix .env file missing on upgrade
- fix settings file broken on add-env-file command
- untagged builds default to an image tag of 'edge' rather than 'latest'

## v2.0.14
- support for new IOTA features - ONTA and DXCluster
- sort lightining newest first for HamClock's cap
- address rare PSKR HTTP 502 errors
- version in-use statistics

## v2.0.13
- fix upload of diagnostic logs
- support for new WEFAX feature on weather map
- update the status's unique users more frequently (depends on grafana)
- support configurable docker subnets
- voacap map rate limiting sends static, watermarked images
- rate limit wx requests to conform with free-tier API

## v2.0.12
- fix an upgrade-me bug associated with the new github organization
- added ability to run scripts once at upgrade to prime new features
- pskr query improvements for maxage=86400
- support vector rendering of countries and states on HamClock
- fix new-log permissions and log rotation logic for nginx
- update usage in docker utility

## v2.0.11
- support for new proton plots
- reduce CPU load from many lightning queries
- open-hamclock-backend is now in the github openhamclock organization
- reduce pskr memory on loaded systems
- fix P-IP issue showing as 127.0.0.1
- spotting support in POTA
- correlate POTA parks to states
- add storm ids to storm endpoint for HC features

## v2.0.10
- support for new barometric trends feature
- more reliable source for lightning
- ngnix RP front end for better rate limiting control
- tropo map changes and flyover info
- amsat updates
- HamQSL HF/VHF band conditions
- add uncompressed kc2g maps and monitoring

## v2.0.9
- address memory leak in voacap and pskr

## v2.0.8
- better handling of bursts of requests on PSKR and voacap
- weather caching to reduce queries to the free-tier weather service
- fix proxying maps to another server
- better linking of status badges on status page

## v2.0.7
- add lightning and nets to status page
- dramatically increase performance for PSKR and voacap

## v2.0.6
- remove count query limit on wspr live spots - managing the source feed
- change SOTA feed from parksnpeaks to sota.org.uk
- improve summary on status page
- netlogger support for upcoming HamClock feature
- serve latest, stable userguide at /ham/HamClock/HamClockUserGuide.pdf
- fix tropo night maps
- fix muf-rt night maps
- fix weather night maps
- support for new rocket launch schedule feature
- support for satellite frequencies and modes
- voacap stops after 15s to align with client timeout
- fix status page ages could be negative

## v2.0.5
- minor bug fixes
- improve muf-rt observation station filtering
- prepare for new tropo map support
- sysmsg sits in a folder for easier management
- maps are created in a tmp folder in same fs for atomic mv
- retry download ESPHamClock versions on 404 from github
- update tropical cyclone coverage

## v2.0.4
- support moving map generation to a separate server
- support new server message feature coming to HamClock
- utility to verify firmware download integrity against github
- fix wspr spots by caching data
- support HamClocks before 4.13 with uncompressed voacap maps

## v2.0.3
- reduced system load due to big pskr feed
- add getting OHB version via GET request
- add OHB server IP address to status page
- improvements to RBN and WSPR reliability
- support for tropical cyclones
- improvements to satellite reliability
- add satellites include Hubble

## v2.0.2
- better performance under load
- rate limiting with helpful message for VOACAP
- fix various issues with the status page
- improve fetching from RBN
- improve fetching from WSPR
- support limited maps sizes for standalone OHB users
- aggregate standalone OHB WWFF requests to ohb.hamclock.app

## v2.0.1
- address cascading jobs in cron when they are slow
- address voacap maps using compute when HamClock has timed out
- improve day/night colors on voacap maps

## v2.0.0
- unify varied licensing terms to AGPLv3
- more # endpoints monitored in status page
- support for the backend to bake its hostname into HC upgrades
- improved log anonymization
- prelim support for upcoming HC feature to show lightning strikes
- prelim support for upcoming HC feature for directional antennas in VOACAP maps
- improvements to drap maps

## v1.0.12
- better ssn freshness status
- better aurora freshness status
- better dxped freshness status
- remove old dashboard in favor of status page
- better Mac install support
- put hostname into new status page
- better support for old HC 3.10 binaries

## v1.0.11
- ESP8266-based device support with old endpoints
- offer ESP8266 software upgrades to v3.10
- status page shows data freshness on OHB (https://ohb.hamclock.app/ham/HamClock/status.html)

## v1.0.10
- moon supported in satellites for EME folks
- refresh of latest active satellites
- more frequent updates of drap map for smoother refreshes
- initial support for old ESP-based devices that can't run 4.22

## v1.0.9
- WWFF was dropping spots without modes, now included
- DRAP map colors were a little aggressive, tuned in more accurately
- dxpeditions are hard since there's no clean API, improved processing for better accuracy
- wx map rendering accuracy improved

## v1.0.8
- voacap map generates faster; address highest resolution then selecting 3x zoom could timeout
- pskr dropping spots when very long call prefix/suffix - HamClock crashes its processing of calls

## v1.0.7
- switch Bz to use new NOAA endpoint
- switch solar wind to use new NOAA endpoint
- increase the rate at which auora maps are refreshed
- change drap maximum based on extremes we saw today
- aurora had slight artifact at equator which is resolved
- NASA's SDO images and movies came back. We use suntoday as backups
- increase docker timeouts when installing for slow systems
- visiting ohb.hamclock.app redirects to https://ohb.works

## v1.0.6
- P-IP now displays your remote IP instead of "No Network"
- fixed upgrade-me when the filename has version in it, if you run your own OHB
- Kp was broken by NASA changing their json - adapted to new json
- drap source is down. to be like CSI, the data repeats and generates a flat line
  - if you run your own OHB: rm -f /opt/hamclock-backend/htdocs/ham/HamClock/drap/*

## v1.0.5
- bug with by- and of- calls in pskr
- additional fine-tuning of aurora maps
- new provider for map fly-over temps
- fix rbn for rotating API keys
- fix recently broken remote IP display

## v1.0.4
- improvements to aurora map display
- firmware download fixes and alignment with CSI
- offer stable to beta upgrades and fix beta/stable same-base logic

## v1.0.3
- fix DST display
- adjustments to aurora map
- version endpoints and voacap-service 1.10

## v1.0.2
- remove archive.org references
- fix equator blob on maps
- dashboard content and link fixes
- build refactor and bump resources for voacap-service 1.9

## v1.0.1
- ensure ONTA CSV data exists at container creation
- address aurora map color range
- fix missing old SDO source

## v1.0.0
- fix typo in call query
- update logrotate and compression settings
- bump versions
