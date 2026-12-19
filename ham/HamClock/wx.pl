#!/usr/bin/perl

# Copyright (C) 2026 Open HamClock Backend (OHB) Contributors
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

use strict;
use warnings;
use HTTP::Tiny;
use JSON::PP;
use Fcntl qw(:flock);
use File::Path qw(make_path);
use File::Basename qw(dirname);
use POSIX qw(tzset strftime);
use Time::Local qw(timegm);
use IO::Uncompress::Gunzip qw(gunzip);

my %weather_apis = (
    'weather.gov' => {
        'func' => \&weather_gov,
        'attrib' => 'weather.gov',
    }, 'open-meteo.com' => {
        'func' => \&open_meteo,
        'attrib' => 'open-meteo.com',
        'apikey' => $ENV{'OPEN_METEO_API_KEY'} // "",
    }, 'openweathermap.org' => {
        'func' => \&open_weather,
        'attrib' => 'openweathermap.org',
        'apikey' => $ENV{'OPEN_WEATHER_API_KEY'} // "",
    }, 'met.no' => {
        'func' => \&met_no,
        'attrib' => 'MET Norway',
    },
);

my $UA = HTTP::Tiny->new(
    timeout => 5,
    agent   => "HamClock-NOAA/1.1"
);

# -------------------------
# Cache config
# -------------------------
# Requests are frequently for the same location within seconds (multiple
# HamClocks in the same house/club, or one HamClock polling DE+DX every
# few seconds), so a coarse, short-TTL disk cache removes almost all
# duplicate upstream calls without needing a DB or daemon.
my $CACHE_DIR = '/opt/hamclock-backend/cache/hamclock-wx-cache/';
my $WX_TTL    = $ENV{'WX_CACHE_TTL'} // 3600;  # 60 min: boosts cache hit rate and reduces upstream load
my $METNO_TTL = $ENV{'METNO_CACHE_TTL'} // 10800; # 3 hr: matches MET Norway rest-of-world polling guideline
my $OWM_MAX_PER_MIN = $ENV{'OWM_MAX_PER_MIN'} // 20; # keep OWM cache-miss calls under 1M/month (~23/min avg)
my $TZ_TTL    = $ENV{'TZ_CACHE_TTL'} // 3600;  # 1 hr fallback TTL when only numeric offset is cached
my $TZ_IANA_TTL = $ENV{'TZ_IANA_CACHE_TTL'} // (30 * 86400); # 30 days when IANA zone + zoneinfo are available
my $TZ_FAIL_BACKOFF = 60;                      # after a failed tz lookup, don't retry upstream for this many seconds
my $OM_FAIL_BACKOFF = $ENV{'OPEN_METEO_FAIL_BACKOFF'} // 120; # after Open-Meteo 429, pause retries so window can reset

# -------------------------
# Barometer trend config
# -------------------------
# Trend is derived from a small local history of pressure_hPa readings we
# already collect for the main WX display -- NOT from an extra upstream API
# call. This is what makes it cheap: it piggybacks on the existing $WX_TTL
# polling instead of querying the weather provider again.
my $TREND_WINDOW_SECS    = $ENV{'WX_TREND_WINDOW_SECS'} // 10800; # 3 hr: standard METAR/aviation pressure-tendency period
my $TREND_STEADY_HPA     = $ENV{'WX_TREND_STEADY_HPA'}  // 1.0;   # +/- this much over the window still reads as "steady"
my $TREND_MIN_SAMPLE_GAP = 300;                                   # don't log more than 1 sample/5 min even if polled harder
# How far off the 3-hour target a stored sample may be and still count as "the"
# 3-hour-old reading. This must be generous relative to real-world polling
# cadence -- the actual HamClock client only re-polls weather every 20 min
# (MAX_WXINFO_AGE in the client source), so consecutive samples land ~1200s
# apart. Matching against a band narrower than that (the old code effectively
# used TREND_MIN_SAMPLE_GAP = 300s here) means most polls simply never land a
# sample inside the acceptance window -- the trend silently reads "steady"
# for hours at a time even with perfectly good history on disk. 45 min gives
# multiple polling cycles of slack on either side of the 3h mark.
my $TREND_MATCH_TOLERANCE = $ENV{'WX_TREND_MATCH_TOLERANCE'} // 2700; # 45 min

eval { make_path($CACHE_DIR) unless -d $CACHE_DIR; };
warn "WX: FATAL: cache dir '$CACHE_DIR' missing/uncreatable ($@) -- ".
     "pressure trend and response caching will silently fail every request\n"
    if $@ || !-d $CACHE_DIR;
warn "WX: cache dir '$CACHE_DIR' exists but is not writable by uid $> -- ".
     "check ownership (a prior 'sudo' run may have created it as root)\n"
    if -d $CACHE_DIR && !-w $CACHE_DIR;

# -------------------------
# Parse QUERY_STRING
# -------------------------
my %q;
if ($ENV{QUERY_STRING}) {
    for (split /&/, $ENV{QUERY_STRING}) {
        my ($k,$v) = split /=/, $_, 2;
        next unless defined $k;
        $v //= '';
        $v =~ tr/+/ /;
        $v =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/eg;
        $q{$k} = $v;
    }
}

my ($lat,$lng) = @q{qw(lat lng)};

# -------------------------
# Defaults
# -------------------------
my %wx = (
    city             => "",
    temperature_c    => -999,
    pressure_hPa     => -999,
    pressure_chg     => -999,
    humidity_percent => -999,
    dewpoint         => -999,
    wind_speed_mps   => 0,
    wind_dir_name    => "N",
    clouds           => "",
    conditions       => "",
    attribution      => "",
    timezone         => 0,
);

# -------------------------
# Get the weather
# -------------------------
if (defined $lat && defined $lng && looks_like_coord($lat) && looks_like_coord($lng)) {

    if ($ENV{HTTP_X_RATE_LIMITED} || $ENV{RATE_LIMITED}) {
        # Rate limited by Nginx: do not call upstream APIs.
        # Use stale cache if available, otherwise serve default values.
        my $file = cache_key('wx', $lat, $lng);
        my $stale = cache_get($file, 2**31);
        if ($stale) {
            %wx = (%wx, %$stale);
            $wx{_cache} = 'rate_limited_stale';
        } else {
            $wx{_cache} = 'rate_limited_default';
        }
    } else {
        # Weather: serve from cache if fresh; otherwise fetch and repopulate cache.
        get_weather_cached($lat, $lng, \%wx);
    }

    # Timezone: run after weather so OWM's DST-aware offset can refresh tz cache for free.
    $wx{timezone} = get_timezone_secs($lat, $lng);

    # Barometer trend: like timezone, this is computed fresh every request
    # (not tied to $WX_TTL) since it's just a local file read/append, not an
    # upstream call.
    $wx{pressure_chg} = get_pressure_trend($lat, $lng, $wx{pressure_hPa});
}

hc_output(%wx);

exit;

# -------------------------
# Weather with caching + stale-on-error fallback
# -------------------------
sub get_weather_cached {
    my ($lat, $lng, $wx) = @_;
    my $file = cache_key('wx', $lat, $lng);

    my $cached = cache_get($file, $WX_TTL);
    if (!$cached) {
        my $metno_cached = cache_get($file, $METNO_TTL);
        $cached = $metno_cached
            if $metno_cached && ($metno_cached->{attribution} // '') eq 'MET Norway';
    }
    if ($cached) {
        %$wx = (%$wx, %$cached);
        $wx->{_cache} = 'hit';
        return;
    }

    # Cache miss/stale: try live sources (gate OWM misses at $OWM_MAX_PER_MIN).
    # For US coordinates, try weather.gov first; prefer MET Norway over Open-Meteo
    # so Open-Meteo quota stays reserved for update_world_wx.py and TZ lookups.
    my $ok = 0;
    $ok = $weather_apis{'openweathermap.org'}->{'func'}->($lat, $lng, $wx)
        if owm_rate_allow();
    $ok = $weather_apis{'weather.gov'}->{'func'}->($lat, $lng, $wx)
        if !$ok && is_us_coord($lat, $lng);
    $ok = $weather_apis{'met.no'}->{'func'}->($lat, $lng, $wx) unless $ok;
    $ok = $weather_apis{'open-meteo.com'}->{'func'}->($lat, $lng, $wx) unless $ok;

    if ($ok) {
        # Cache everything needed to reconstruct the response, but not the
        # timezone or pressure_chg -- those are computed fresh every request
        # from their own local state, not tied to $WX_TTL.
        my %to_cache = %$wx;
        delete $to_cache{timezone};
        delete $to_cache{pressure_chg};
        cache_set($file, \%to_cache);
    } else {
        # All live sources failed -- serve stale cache instead of -999s if we have it.
        my $stale = cache_get($file, 2**31);
        if ($stale) {
            %$wx = (%$wx, %$stale);
            $wx->{_cache} = 'stale';
        }
    }
}

sub owm_rate_allow {
    my $rate_file = "$CACHE_DIR/owm_rate.dat";
    open my $fh, '+>>', $rate_file or return 0;
    flock($fh, LOCK_EX) or do { close $fh; return 0; };
    seek($fh, 0, 0);
    my $line = <$fh> // '';
    my ($cur_bucket, $count) = $line =~ /^(\d+)\s+(\d+)/ ? ($1, $2) : (0, 0);
    my $bucket = int(time() / 60);
    if ($cur_bucket != $bucket) {
        $cur_bucket = $bucket;
        $count = 0;
    }
    if ($count >= $OWM_MAX_PER_MIN) {
        close $fh;
        return 0;
    }
    $count++;
    seek($fh, 0, 0);
    truncate($fh, 0);
    print $fh "$cur_bucket $count\n";
    close $fh;
    return 1;
}

# -------------------------
# Output (HamClock format)
# -------------------------
sub hc_output {
    my (%wx) = @_;
    print <<'HEADER';
HTTP/1.0 200 Ok
Content-Type: text/plain; charset=ISO-8859-1
Connection: close

HEADER

    print <<"BODY";
city=$wx{city}
temperature_c=$wx{temperature_c}
pressure_hPa=$wx{pressure_hPa}
pressure_chg=$wx{pressure_chg}
humidity_percent=$wx{humidity_percent}
dewpoint=$wx{dewpoint}
wind_speed_mps=$wx{wind_speed_mps}
wind_dir_name=$wx{wind_dir_name}
clouds=$wx{clouds}
conditions=$wx{conditions}
attribution=$wx{attribution}
timezone=$wx{timezone}
BODY
}

# -------------------------
# Timezone: DST-aware lookup (cached)
# -------------------------

# Try sources in order until one succeeds.
# Returns UTC offset in seconds, DST-aware where possible.
sub get_timezone_secs {
    my ($lat, $lng) = @_;

    my $file = cache_key('tz', $lat, $lng);
    my $cached = cache_get($file, $TZ_IANA_TTL);
    if ($cached && $cached->{iana}) {
        my $off = _offset_from_iana($cached->{iana});
        return $off if defined $off;
    }
    $cached = cache_get($file, $TZ_TTL);
    return $cached->{offset} if $cached && defined $cached->{offset};

    # Last known good offset, any age. A stale DST-aware offset is far better
    # than the longitude approximation, which is an hour wrong for the whole
    # DST period. Used whenever a live lookup is skipped or fails.
    my $stale_offset = sub {
        my $s = cache_get($file, 2**31);
        if ($s && $s->{iana}) {
            my $off = _offset_from_iana($s->{iana});
            return $off if defined $off;
        }
        return ($s && defined $s->{offset}) ? $s->{offset} : undef;
    };

    if ($ENV{HTTP_X_RATE_LIMITED} || $ENV{RATE_LIMITED}) {
        my $off = $stale_offset->();
        return defined $off ? $off : approx_timezone_seconds($lng);
    }

    # Serialize lookups per location so a burst of requests makes one upstream
    # call instead of many (also keeps us under TimeZoneDB's 1 request/second).
    # Released automatically when $lock goes out of scope.
    my $lock;
    flock($lock, LOCK_EX) if open($lock, '>>', "$file.lock");

    # Another request may have filled the cache while we waited for the lock.
    $cached = cache_get($file, $TZ_IANA_TTL);
    if ($cached && $cached->{iana}) {
        my $off = _offset_from_iana($cached->{iana});
        return $off if defined $off;
    }
    $cached = cache_get($file, $TZ_TTL);
    return $cached->{offset} if $cached && defined $cached->{offset};

    # After a failed lookup, back off briefly instead of hammering upstream.
    my $failfile = cache_key('tzfail', $lat, $lng);
    unless (cache_get($failfile, $TZ_FAIL_BACKOFF)) {
        # 1. Open-Meteo timezone API -- free, no key, returns IANA name + utc_offset_seconds (DST-aware)
        my ($tz, $iana) = _tz_open_meteo($lat, $lng);

        # 2. TimeZoneDB -- free tier, key optional, returns DST-aware offset
        $tz = _tz_timezonedb($lat, $lng) unless defined $tz;

        if (defined $tz) {
            my %entry = (offset => $tz);
            $entry{iana} = $iana if $iana;
            cache_set($file, \%entry);
            return $tz;
        }

        cache_set($failfile, { failed => 1 });
    }

    # 3. Stale offset from an earlier successful lookup, if we have one.
    my $off = $stale_offset->();
    return $off if defined $off;

    # 4. Longitude approximation -- no DST, last resort. Not cached, since it's
    # cheap to compute and we want a real lookup to win as soon as one succeeds.
    warn "WX: tz lookup failed for $lat,$lng, using longitude approximation (no DST)\n";
    return approx_timezone_seconds($lng);
}

sub _offset_from_iana {
    my ($iana) = @_;
    return undef unless $iana && $iana =~ m{^[A-Za-z0-9_/+.-]+$} && -f "/usr/share/zoneinfo/$iana";
    my $now = time();
    my $prev_tz = $ENV{TZ};
    $ENV{TZ} = $iana;
    tzset();
    my @lt = localtime($now);
    if (defined $prev_tz) { $ENV{TZ} = $prev_tz; } else { delete $ENV{TZ}; }
    tzset();
    return timegm($lt[0], $lt[1], $lt[2], $lt[3], $lt[4], $lt[5]) - $now;
}

# Open-Meteo timezone endpoint: completely free, no API key required.
# Returns (utc_offset_seconds, iana_timezone) which is DST-aware.
sub _tz_open_meteo {
    my ($lat, $lng) = @_;
    return () if openmeteo_backed_off();
    my $key = $weather_apis{'open-meteo.com'}->{'apikey'} // '';
    my $url = "https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lng"
            . "&timezone=auto&forecast_days=0&hourly=temperature_2m&forecast_hours=1"
            . ($key ? "&apikey=$key" : "");
    my $resp = $UA->get($url);
    if (!$resp->{success}) {
        openmeteo_note_429() if ($resp->{status} // 0) == 429;
        return ();
    }
    my $data = eval { decode_json($resp->{content}) };
    return () if $@ || ref($data) ne 'HASH';
    return () unless defined $data->{utc_offset_seconds};
    return (int($data->{utc_offset_seconds}), $data->{timezone});
}

# TimeZoneDB free tier: returns DST-aware offset.
# Requires TIMEZONEDB_API_KEY env var; skipped if not set.
sub _tz_timezonedb {
    my ($lat, $lng) = @_;
    my $key = $ENV{'TIMEZONEDB_API_KEY'} // '';
    return undef unless $key;
    my $url = "http://api.timezonedb.com/v2.1/get-time-zone"
            . "?key=$key&format=json&by=position&lat=$lat&lng=$lng";
    my $resp = $UA->get($url);
    return undef unless $resp->{success};
    my $data = eval { decode_json($resp->{content}) };
    return undef if $@ || ref($data) ne 'HASH';
    return undef unless ($data->{status} // '') eq 'OK';
    return undef unless defined $data->{gmtOffset};
    return int($data->{gmtOffset});
}

# -------------------------
# Barometer trend (rising / steady / falling)
# -------------------------
# HamClock's WXInfo.pressure_chg is a signed byte; the client only looks at
# its sign to pick the up/steady/down arrow graphic. So all we owe it is:
#   negative = falling, 0 = steady, positive = rising, -999 = unknown.
#
# We derive this from a small local log of pressure_hPa readings for this
# location (same 0.1-degree bucket as the weather cache) instead of calling
# the weather provider again. Each request appends the current reading
# (throttled to 1 per $TREND_MIN_SAMPLE_GAP) and prunes anything too old to
# ever be useful, then compares "now" to whichever surviving sample's age is
# closest to $TREND_WINDOW_SECS (~3 hours back, the standard aviation
# pressure-tendency period), accepting anything within $TREND_MATCH_TOLERANCE
# of that mark. The tolerance matters: real polling cadence (~20 min for an
# actual HamClock client) won't line up neatly with a fixed 3h boundary, so a
# narrow acceptance window means most polls find no match at all.
sub get_pressure_trend {
    my ($lat, $lng, $pressure_hPa) = @_;
    return -999 unless defined $pressure_hPa && $pressure_hPa != -999;

    my $file = cache_key('ptrend', $lat, $lng);
    my $hist = pressure_history_get($file);
    my $now  = time();

    push @$hist, [$now, $pressure_hPa + 0]
        if !@$hist || ($now - $hist->[-1][0]) >= $TREND_MIN_SAMPLE_GAP;

    # Keep enough history that a candidate near the 3-hour mark always
    # survives to be searched, regardless of how the actual polling cadence
    # happens to line up with that mark.
    my $cutoff = $now - $TREND_WINDOW_SECS - $TREND_MATCH_TOLERANCE - $TREND_MIN_SAMPLE_GAP;
    @$hist = grep { $_->[0] >= $cutoff } @$hist;
    pressure_history_set($file, $hist);

    # Whichever sample's age is CLOSEST to the target window -- not just the
    # most recent one strictly older than it. Real polling cadence rarely
    # lines up exactly with a fixed window boundary, so insisting on a sample
    # from the exact target second (or a narrow band past it) means most
    # polls find nothing even with ample history on disk.
    my $target = $now - $TREND_WINDOW_SECS;
    my $past;
    my $best_diff;
    for my $s (@$hist) {
        my $diff = abs($s->[0] - $target);
        next if $diff > $TREND_MATCH_TOLERANCE;
        if (!defined $best_diff || $diff < $best_diff) {
            $past = $s;
            $best_diff = $diff;
        }
    }
    return 0 unless $past;   # no sample near the 3h mark yet -- call it steady, not a guess

    my $delta = $pressure_hPa - $past->[1];
    return 0 if abs($delta) < $TREND_STEADY_HPA;
    return $delta > 0 ? 1 : -1;
}

sub pressure_history_get {
    my ($file) = @_;
    return [] unless -f $file;
    open(my $fh, '<', $file) or return [];
    flock($fh, LOCK_SH);
    local $/;
    my $json = <$fh>;
    close($fh);
    my $data = eval { decode_json($json) };
    return ($@ || ref($data) ne 'ARRAY') ? [] : $data;
}

sub pressure_history_set {
    my ($file, $hist) = @_;
    my $tmp = "$file.tmp.$$";
    my $ok = eval {
        open(my $fh, '>', $tmp) or die "open: $!";
        flock($fh, LOCK_EX);
        print $fh encode_json($hist);
        close($fh);
        rename($tmp, $file) or die "rename: $!";
        1;
    };
    if (!$ok) {
        warn "WX: pressure trend history write FAILED for '$file': $@ -- ".
             "barometer trend will read as permanently 'steady' until this is fixed ".
             "(check ownership/permissions of ".dirname($file).")\n";
        unlink($tmp) if -f $tmp;
    }
}

# -------------------------
# Alternative weather APIs
# -------------------------
sub weather_gov {
    my ($lat, $lng, $wx) = @_;
    my $p = $UA->get("https://api.weather.gov/points/$lat,$lng");
    return 0 unless $p->{success};
    my $pd = eval { decode_json($p->{content}) };
    return 0 unless $pd && $pd->{properties};

    my $rl = $pd->{properties}->{relativeLocation}->{properties};
    $wx->{city} = $rl->{city} if $rl && $rl->{city};

    my $stations_url = $pd->{properties}->{observationStations} or return 0;
    my $s = $UA->get($stations_url);
    return 0 unless $s->{success};
    my $sd = eval { decode_json($s->{content}) };
    return 0 unless $sd && ref($sd->{features}) eq 'ARRAY';

    for my $station (@{ $sd->{features} }) {
        my $stationIdentifier = $station->{properties}->{stationIdentifier} or next;
        my $o = $UA->get(
            "https://api.weather.gov/stations/$stationIdentifier/observations/latest"
        );
        next unless $o->{success};
        my $od = eval { decode_json($o->{content}) };
        my $obs = $od && $od->{properties} or next;

        my $temp = val($obs->{temperature}->{value});
        next if $temp == -999;

        $wx->{temperature_c}    = $temp;
        $wx->{humidity_percent} = val($obs->{relativeHumidity}->{value});
        $wx->{dewpoint}         = val($obs->{dewpoint}->{value});
        $wx->{dewpoint}         = calculate_dew_point($wx->{temperature_c}, $wx->{humidity_percent})
            if $wx->{dewpoint} == -999;

        my $wspd = $obs->{windSpeed}->{value};
        if (defined $wspd) {
            my $unit = $obs->{windSpeed}->{unitCode} // '';
            $wspd = $wspd / 3.6 if $unit =~ /km_h-1/;
            $wx->{wind_speed_mps} = val($wspd);
        }
        $wx->{wind_dir_name} = deg_to_cardinal(val($obs->{windDirection}->{value}));

        my $pres = $obs->{seaLevelPressure}->{value} // $obs->{barometricPressure}->{value};
        if (defined $pres) {
            $wx->{pressure_hPa} = sprintf("%.0f", $pres / 100);
        }

        my $desc = $obs->{textDescription} // "";
        if ($desc eq "" && ref($obs->{cloudLayers}) eq 'ARRAY' && @{$obs->{cloudLayers}}) {
            my %nws_clouds = (
                CLR => 'Clear', SKC => 'Clear', FEW => 'Few Clouds',
                SCT => 'Partly Cloudy', BKN => 'Mostly Cloudy', OVC => 'Overcast',
            );
            my $amt = $obs->{cloudLayers}[0]{amount} // "";
            $desc = $nws_clouds{$amt} // $amt;
        }
        $wx->{conditions}  = $desc;
        $wx->{clouds}      = $desc;
        $wx->{attribution} = $weather_apis{'weather.gov'}->{'attrib'};
        return 1;
    }
    return 0;
}

sub openmeteo_backed_off {
    return cache_get("$CACHE_DIR/openmeteo_backoff.json", $OM_FAIL_BACKOFF) ? 1 : 0;
}

sub openmeteo_note_429 {
    cache_set("$CACHE_DIR/openmeteo_backoff.json", { ts => time() });
    warn "WX: open-meteo rate limited (429), backing off ${OM_FAIL_BACKOFF}s\n";
}

sub open_meteo {
    my ($lat, $lng, $wx) = @_;
    return 0 if openmeteo_backed_off();

    my $base_url = "https://api.open-meteo.com/v1/forecast";
    my $get_lat_lng = "?latitude=$lat&longitude=$lng";
    my $get_params =
            "&current=temperature_2m"
            .",relative_humidity_2m"
            .",wind_speed_10m"
            .",wind_direction_10m"
            .",pressure_msl"
            .",weather_code"
            .",dew_point_2m"
            .",cloud_cover"
            ;
    my $get_units = "&wind_speed_unit=ms";
    my $key = $weather_apis{'open-meteo.com'}->{'apikey'} // '';
    my $get_key = $key ? "&apikey=$key" : "";

    my $p = $UA->get($base_url.$get_lat_lng.$get_params.$get_units.$get_key);
    if ($p->{success}) {
        my $pd = eval { decode_json($p->{content}) };
        # 200 without data is still a failure, else -999 would replace good cache
        return 0 unless ref($pd) eq 'HASH' && defined $pd->{current}->{temperature_2m};
        $wx->{temperature_c}    = val($pd->{current}->{temperature_2m});
        $wx->{humidity_percent} = val($pd->{current}->{relative_humidity_2m});
        $wx->{dewpoint}         = val($pd->{current}->{dew_point_2m});
        $wx->{wind_speed_mps}   = val($pd->{current}->{wind_speed_10m});
        $wx->{wind_dir_name}    = deg_to_cardinal(val($pd->{current}->{wind_direction_10m}));
        $wx->{clouds}           = val($pd->{current}->{cloud_cover});
        $wx->{conditions}       = get_wmo_description(val($pd->{current}->{weather_code}));
        $wx->{pressure_hPa}     = val($pd->{current}->{pressure_msl});
        $wx->{attribution} = $weather_apis{'open-meteo.com'}->{'attrib'};
        return 1;
    } else {
        openmeteo_note_429() if ($p->{status} // 0) == 429;
        return 0;
    }
}

# MET Norway: worldwide, no key. Terms (https://api.met.no/doc/TermsOfService) require a
# User-Agent with a contact, gzip, at most 4 decimals and under 20 requests/s in total.
sub met_no {
    my ($lat, $lng, $wx) = @_;
    my $backoff = "$CACHE_DIR/metno_backoff.json";
    return 0 if cache_get($backoff, 600);

    my $url = sprintf("https://api.met.no/weatherapi/locationforecast/2.0/compact?lat=%.2f&lon=%.2f", $lat, $lng);
    my $p = $UA->get($url, { headers => {
        'user-agent'      => 'OpenHamClockBackend/1.0 https://github.com/openhamclock/open-hamclock-backend',
        'accept-encoding' => 'gzip',
    } });
    if (!$p->{success}) {
        warn "WX: met.no failed: $p->{status} $p->{reason}\n";
        cache_set($backoff, { ts => time() }) if $p->{status} == 403 || $p->{status} == 429;
        return 0;
    }

    gunzip(\$p->{content} => \my $json) or return 0;    # passes plain text through
    my $now = eval { decode_json($json)->{properties}->{timeseries}->[0]->{data} };
    my $d = eval { $now->{instant}->{details} };
    return 0 unless ref($d) eq 'HASH' && defined $d->{air_temperature};

    $wx->{temperature_c}    = val($d->{air_temperature});
    $wx->{humidity_percent} = val($d->{relative_humidity});
    $wx->{dewpoint}         = calculate_dew_point($wx->{temperature_c}, $wx->{humidity_percent});
    $wx->{wind_speed_mps}   = val($d->{wind_speed});
    $wx->{wind_dir_name}    = deg_to_cardinal($d->{wind_from_direction});
    $wx->{clouds}           = val($d->{cloud_area_fraction});
    $wx->{conditions}       = get_metno_description($now->{next_1_hours}->{summary}->{symbol_code} // "");
    $wx->{pressure_hPa}     = val($d->{air_pressure_at_sea_level});
    $wx->{attribution}      = $weather_apis{'met.no'}->{'attrib'};
    return 1;
}

sub owm_daily_inc {
    my $daily_file = "$CACHE_DIR/owm_daily.dat";
    open my $fh, '+>>', $daily_file or return;
    flock($fh, LOCK_EX) or do { close $fh; return; };
    seek($fh, 0, 0);
    my $line = <$fh> // '';
    my $today = strftime('%Y-%m-%d', gmtime());
    my ($cur_day, $count) = $line =~ /^(\d{4}-\d{2}-\d{2})\s+(\d+)/ ? ($1, $2) : ('', 0);
    $count = 0 if $cur_day ne $today;
    $count++;
    seek($fh, 0, 0);
    truncate($fh, 0);
    print $fh "$today $count\n";
    close $fh;
}

sub open_weather {
    my ($lat, $lng, $wx) = @_;
    my $base_url = "https://api.openweathermap.org/data/2.5/weather";
    my $get_lat_lng = "?lat=$lat&lon=$lng";
    my $get_api = "&appid=$weather_apis{'openweathermap.org'}->{'apikey'}";
    my $get_params = "&units=metric";

    owm_daily_inc();
    my $p = $UA->get($base_url.$get_lat_lng.$get_api.$get_params);
    if ($p->{success}) {
        my $pd = eval { decode_json($p->{content}) };
        # 200 without data is still a failure, else -999 would replace good cache
        return 0 unless ref($pd) eq 'HASH' && defined $pd->{main}->{temp};
        $wx->{city}             = $pd->{name} // "";
        $wx->{temperature_c}    = val($pd->{main}->{temp});
        $wx->{humidity_percent} = val($pd->{main}->{humidity});
        $wx->{dewpoint}         = calculate_dew_point($wx->{temperature_c}, $wx->{humidity_percent});
        $wx->{wind_speed_mps}   = val($pd->{wind}->{speed});
        $wx->{wind_dir_name}    = deg_to_cardinal(val($pd->{wind}->{deg}));
        $wx->{clouds}           = val($pd->{clouds}->{all});
        $wx->{conditions}       = $pd->{weather}[0]->{description};
        $wx->{pressure_hPa}     = val($pd->{main}->{sea_level});
        $wx->{attribution}      = $weather_apis{'openweathermap.org'}->{'attrib'};

        # OWM returns a DST-aware timezone offset -- prefer it and refresh tz cache for free
        if (defined $pd->{timezone}) {
            $wx->{timezone} = int($pd->{timezone});
            my $tz_file = cache_key('tz', $lat, $lng);
            my $prev = cache_get($tz_file, 2**31);
            my %entry = (offset => $wx->{timezone});
            $entry{iana} = $prev->{iana} if $prev && $prev->{iana};
            cache_set($tz_file, \%entry);
        }

        return 1;
    } else {
        warn "WX: openweathermap failed: " . ($p->{status} // '?') . " " . ($p->{reason} // '') . "\n";
        return 0;
    }
}

# -------------------------
# Cache helpers
# -------------------------

# Round lat/lng to 0.2 degree (~22km) so nearby/duplicate requests share a
# cache entry without meaningfully reducing accuracy.
sub cache_key {
    my ($prefix, $lat, $lng) = @_;
    my $round02 = sub {
        my $v = shift() + 0;
        my $r = int($v * 5 + ($v >= 0 ? 0.5 : -0.5)) / 5;
        return sprintf("%.1f", $r + 0);
    };
    my $rlat = $round02->($lat);
    my $rlng = $round02->($lng);
    return "${CACHE_DIR}/${prefix}_${rlat}_${rlng}.json";
}

sub cache_get {
    my ($file, $ttl) = @_;
    return undef unless -f $file;
    my @st = stat($file);
    return undef unless @st;
    my $age = time() - $st[9];
    return undef if $age > $ttl;

    open(my $fh, '<', $file) or return undef;
    flock($fh, LOCK_SH);
    local $/;
    my $json = <$fh>;
    close($fh);

    my $data = eval { decode_json($json) };
    return undef if $@ || ref($data) ne 'HASH';
    return $data;
}

sub cache_set {
    my ($file, $data) = @_;
    my $tmp = "$file.tmp.$$";
    my $ok = eval {
        open(my $fh, '>', $tmp) or die "open: $!";
        flock($fh, LOCK_EX);
        print $fh encode_json($data);
        close($fh);
        rename($tmp, $file) or die "rename: $!";
        1;
    };
    if (!$ok) {
        warn "WX: cache write FAILED for '$file': $@\n";
        unlink($tmp) if -f $tmp;
    }
}

# Basic sanity check so we don't create cache files from garbage query params.
sub looks_like_coord {
    my ($v) = @_;
    return defined($v) && $v =~ /^-?\d+(\.\d+)?$/;
}

# -------------------------
# Helpers
# -------------------------
sub val {
    my ($v) = @_;
    return -999 unless defined $v;
    return sprintf("%.2f",$v);
}

sub deg_to_cardinal {
    my ($deg) = @_;
    return "N" unless defined $deg;
    my @d = qw(N NE E SE S SW W NW);
    return $d[int((($deg % 360)+22.5)/45)%8];
}

# Rough bounding box for US states + territories covered by api.weather.gov.
sub is_us_coord {
    my ($lat, $lng) = @_;
    return 1 if $lat >= 24 && $lat <= 50 && $lng >= -125 && $lng <= -66;   # CONUS
    return 1 if $lat >= 51 && $lat <= 72 && $lng >= -179 && $lng <= -129;  # Alaska
    return 1 if $lat >= 18 && $lat <= 23 && $lng >= -161 && $lng <= -154;  # Hawaii
    return 1 if $lat >= 17 && $lat <= 19 && $lng >= -68  && $lng <= -64;   # PR/USVI
    return 0;
}

sub calculate_dew_point {
    my ($temp_c, $humidity) = @_;
    return -999 if !defined($temp_c) || !defined($humidity) || $temp_c == -999 || $humidity <= 0;
    my $a = 17.27;
    my $b = 237.7;
    my $alpha = (($a * $temp_c) / ($b + $temp_c)) + log($humidity/100.0);
    return ($b * $alpha) / ($a - $alpha);
}

# Last-resort fallback: pure longitude math, no DST awareness.
sub approx_timezone_seconds {
    my ($lng) = @_;
    return 0 unless defined $lng;
    my $hours = int(($lng / 15) + ($lng >= 0 ? 0.5 : -0.5));
    return $hours * 3600;
}

sub get_wmo_description {
    my ($code) = @_;
    return 'Clear'           if $code == 0;
    return 'Partly Cloudy'   if $code >= 1  && $code <= 3;
    return 'Hazy/Dusty'      if $code >= 4  && $code <= 9;
    return 'Foggy'           if $code == 10 || ($code >= 40 && $code <= 49);
    return 'Drizzle'         if $code >= 50 && $code <= 59;
    return 'Rain'            if $code >= 60 && $code <= 65;
    return 'Freezing Rain'   if $code >= 66 && $code <= 67;
    return 'Snow'            if ($code >= 68 && $code <= 69) || ($code >= 70 && $code <= 79);
    return 'Rain Showers'    if $code >= 80 && $code <= 82;
    return 'Snow Showers'    if $code >= 85 && $code <= 86;
    return 'Thunderstorm'    if $code >= 95 && $code <= 99;
    return 'Unknown Code';
}

# met.no symbol codes are compound, e.g. lightrainshowers_day or heavysnowandthunder
sub get_metno_description {
    my ($code) = @_;
    return 'Thunderstorm'    if $code =~ /thunder/;
    return 'Sleet'           if $code =~ /sleet/;
    return 'Snow Showers'    if $code =~ /snowshowers/;
    return 'Snow'            if $code =~ /snow/;
    return 'Rain Showers'    if $code =~ /rainshowers/;
    return 'Rain'            if $code =~ /rain/;
    return 'Foggy'           if $code =~ /fog/;
    return 'Clear'           if $code =~ /^clearsky/;
    return 'Partly Cloudy'   if $code =~ /^(fair|partlycloudy)/;
    return 'Cloudy'          if $code =~ /^cloudy/;
    return '';
}
