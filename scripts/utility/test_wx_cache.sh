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

# fake upstream: $OWM and $OM hold the 200 reply body, unset means 429
cat > "$W/HTTP/Tiny.pm" <<'PM'
package HTTP::Tiny;
sub new { bless {}, shift }
sub get {
    my $body = $_[1] =~ /openweathermap/ ? $ENV{OWM} : $_[1] =~ /open-meteo/ ? $ENV{OM} : undef;
    return defined $body ? { success => 1, status => 200, content => $body }
                         : { success => 0, status => 429, reason => 'Too Many Requests' };
}
1;
PM

GOOD='{"name":"T","main":{"temp":21.5,"humidity":50,"sea_level":1013},"wind":{"speed":2,"deg":10},"clouds":{"all":5},"weather":[{"description":"clear"}],"timezone":0}'
temp() {    # temp [OWM=body] [OM=body]
    env -u OWM -u OM "$@" QUERY_STRING='lat=41.7&lng=-72.7' perl -I"$W" "$W/wx.pl" 2>/dev/null |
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
exit $FAIL
