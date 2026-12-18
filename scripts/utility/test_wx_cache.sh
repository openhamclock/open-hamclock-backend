#!/usr/bin/env bash
# Offline check that wx.pl never replaces good cached weather with -999.
# Usage: test_wx_cache.sh [/path/to/wx.pl]
set -eu
WX="${1:-$(dirname "$0")/../../ham/HamClock/wx.pl}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/cache" "$W/HTTP"
sed "s#/opt/hamclock-backend/cache/hamclock-wx-cache/#$W/cache/#" "$WX" > "$W/wx.pl"
grep -q "$W/cache/" "$W/wx.pl" || { echo "CACHE_DIR not found in $WX" >&2; exit 2; }

# fake upstream: $OWM, $OM and $MET hold the 200 reply body, unset means 429. MET is sent gzipped if $GZ
cat > "$W/HTTP/Tiny.pm" <<'PM'
package HTTP::Tiny;
use IO::Compress::Gzip qw(gzip);
sub new { bless {}, shift }
sub get {
    my $body = $_[1] =~ /openweathermap/ ? $ENV{OWM} : $_[1] =~ /open-meteo/ ? $ENV{OM}
             : $_[1] =~ /api\.met\.no/ ? $ENV{MET} : undef;
    if (defined $body && $ENV{GZ}) { gzip(\(my $in = $body) => \$body) }
    return defined $body ? { success => 1, status => 200, content => $body }
                         : { success => 0, status => 429, reason => 'Too Many Requests' };
}
1;
PM

GOOD='{"name":"T","main":{"temp":21.5,"humidity":50,"sea_level":1013},"wind":{"speed":2,"deg":10},"clouds":{"all":5},"weather":[{"description":"clear"}],"timezone":0}'
temp() {    # temp [OWM=body] [OM=body]
    env -u OWM -u OM -u MET -u GZ "$@" QUERY_STRING='lat=41.7&lng=-72.7' perl -I"$W" "$W/wx.pl" 2>/dev/null |
        sed -n 's/^temperature_c=//p'
}
expire() { touch -d '3 hours ago' "$W"/cache/wx_*; }

FAIL=0
check() {   # check NAME GOT
    if [[ "$2" == 21.50 ]]; then echo "PASS: $1"; else echo "FAIL: $1: got '$2'"; FAIL=1; fi
}

check "good report" "$(temp OWM="$GOOD")"
expire
check "stale cache served on 429" "$(temp)"
for src in OWM OM; do
    for body in '{}' '[]' '<html>busy</html>'; do
        rm -f "$W"/cache/*
        temp OWM="$GOOD" >/dev/null
        expire
        check "$src replies 200 '$body'" "$(temp "$src=$body")"
        expire
        check "  then 429, good cache still there" "$(temp)"
    done
done

MET='{"properties":{"timeseries":[{"data":{"instant":{"details":{"air_temperature":21.5,"relative_humidity":25,"wind_speed":6.5,"wind_from_direction":150,"cloud_area_fraction":0,"air_pressure_at_sea_level":1016.4}},"next_1_hours":{"summary":{"symbol_code":"clearsky_day"}}}}]}}'
rm -f "$W"/cache/*
check "never cached, only MET Norway answers" "$(temp MET="$MET")"
check "  and that was cached" "$(temp)"
rm -f "$W"/cache/*
check "never cached, MET Norway gzipped" "$(temp MET="$MET" GZ=1)"
expire
for body in '{}' '[]' '<html>busy</html>'; do
    check "MET Norway replies 200 '$body'" "$(temp MET="$body")"
done
exit $FAIL
