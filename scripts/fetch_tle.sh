#!/usr/bin/env bash
# ============================================================
#
#   ██████╗ ██╗  ██╗██████╗
#  ██╔═══██╗██║  ██║██╔══██╗
#  ██║   ██║███████║██████╔╝
#  ██║   ██║██╔══██║██╔══██╗
#  ╚██████╔╝██║  ██║██████╔╝
#   ╚═════╝ ╚═╝  ╚═╝╚═════╝
#
#  Open HamClock Backend
#  fetch_tle.sh  (AMSAT daily Keplerian source)
#
#  Copyright (C) 2026 Open HamClock Backend (OHB) Contributors
#
#  This program is free software: you can redistribute it and/or modify
#  it under the terms of the GNU Affero General Public License as published by
#  the Free Software Foundation, either version 3 of the License, or
#  (at your option) any later version.
#
#  This program is distributed in the hope that it will be useful,
#  but WITHOUT ANY WARRANTY; without even the implied warranty of
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#  GNU Affero General Public License for more details.
#
#  You should have received a copy of the GNU Affero General Public License
#  along with this program.  If not, see <https://www.gnu.org/licenses/>.
#
# ============================================================
set -euo pipefail

TLEDIR="${TLEDIR:-/opt/hamclock-backend/tle}"
TLEFILE="$TLEDIR/amsat-latest.txt"   # last good AMSAT download (validated); nothing else is kept
TMPFILE="$TLEDIR/amsat-latest.new"
META="$TLEDIR/amsat-latest.meta"     # provenance for the status dashboard (publish date, bulletin id, ...)
STAMPDIR="$TLEDIR/.stamps"
ESATS_OUT="${ESATS_OUT:-/opt/hamclock-backend/htdocs/ham/HamClock/esats/esats.txt}"
ESATS_NEW="${ESATS_OUT}.new"

FILTER="${FILTER:-/opt/hamclock-backend/scripts/filter_amsat_active.pl}"

MOONTLE_SCRIPT="${MOONTLE_SCRIPT:-/opt/hamclock-backend/scripts/moontle.py}"
PYTHON_BIN="${PYTHON_BIN-/opt/hamclock-backend/venv/bin/python3}"
if [ ! -x "$PYTHON_BIN" ]; then
    PYTHON_BIN="/usr/bin/python3"
fi

# AMSAT publishes one file per day.  Sources are tried in order; the first
# that returns a plausible TLE file wins.  A 304 (not modified) is not an error.
AMSAT_URLS=(
  "https://www.amsat.org/tle/dailytle.txt"
  "https://www.amsat.org/tle/daily-bulletin.txt"
)
MIN_OBJECTS="${MIN_OBJECTS:-20}"            # reject truncated / error-page downloads
STALE_WARN_HOURS="${STALE_WARN_HOURS:-72}"  # AMSAT is daily; warn if newest epoch is older

# Extra objects that AMSAT's file does not carry, fetched from CelesTrak by
# NORAD id.  Anything catalogued after 2026-07-11 has a 6-digit number
# (100000+), which the classic TLE format cannot hold, so CelesTrak serves
# those only as OMM/JSON; omm2tle.py turns them back into TLEs using the
# Alpha-5 catalog field (101101 -> A1101).  Give each one an entry in
# filter_amsat_active.pl's @SATS as well, or the filter will ignore it.
#   101101  SO-131 (UNNE-1B)
EXTRA_NORAD="${EXTRA_NORAD-101101}"         # space-separated NORAD ids; "" disables
EXTRA_URL="${EXTRA_URL:-https://celestrak.org/NORAD/elements/gp.php}"
EXTRAFILE="$TLEDIR/extra-latest.txt"        # last good converted extras
MERGED="$TLEDIR/merged-latest.txt"          # AMSAT + extras: what the filter reads
OMM2TLE="${OMM2TLE:-/opt/hamclock-backend/scripts/omm2tle.py}"

mkdir -p "$TLEDIR" "$STAMPDIR" "$(dirname "$ESATS_OUT")"

ts() { date -u +"%Y%m%dT%H%M%SZ"; }
CURL=(curl -A "HamClock-Backend/1.0" -sSL --connect-timeout 20 --max-time 90)

# stdin: any text.  stdout: only structurally valid 3-line TLE blocks (69-char
# lines, good checksums), one block per NORAD id, newest epoch wins.
# The catalog field is 5 digits, or Alpha-5 (a letter other than I/O + 4 digits).
tle_clean() {
    perl -e '
        sub ck { my $s=0; for my $c (split //, substr($_[0],0,68)) { $s+= ($c eq "-") ? 1 : ($c =~ /\d/ ? $c : 0) } $s%10 }
        my @L = map { s/\r?\n$//r } <STDIN>;
        my (%best, @order);
        for (my $i=0; $i+2 <= $#L; $i++) {
            my ($n,$a,$b) = @L[$i,$i+1,$i+2];
            next unless $a =~ /^1 / && $b =~ /^2 / && $n !~ /^[12] /;
            next unless length($a)==69 && length($b)==69;
            next unless ck($a)==substr($a,68,1) && ck($b)==substr($b,68,1);
            my ($id) = $a =~ /^1 ([0-9A-HJ-NP-Z]\d{4})/ or next;
            my $yy = substr($a,18,2); my $d = substr($a,20,12);
            next unless $d =~ /^\s*\d+\.\d+$/;
            my $ep = ($yy<57 ? 2000+$yy : 1900+$yy)*1000 + $d;
            $n =~ s/^\s+|\s+$//g;
            push @order, $id unless exists $best{$id};
            $best{$id} = [$ep,$n,$a,$b] if !exists $best{$id} || $ep >= $best{$id}[0];
            $i += 2;
        }
        print "$best{$_}[1]\n$best{$_}[2]\n$best{$_}[3]\n" for @order;
    '
}

# Provenance file read by generate_status_json.sh (key=value lines).
meta_set() {
    local k="$1" v="$2"
    { [[ -f "$META" ]] && grep -v "^${k}=" "$META" || true; echo "${k}=${v}"; } > "$META.tmp"
    mv "$META.tmp" "$META"
}

echo "[$(date -u)] Fetching AMSAT keps..."

NEWDATA="$(mktemp)"; EXTRA_NEW="$(mktemp)"
trap 'rm -f "$NEWDATA" "$EXTRA_NEW" "$TMPFILE" "$ESATS_NEW" "$MERGED.tmp" "$EXTRAFILE.tmp"' EXIT
GOT_NEW=0; UNCHANGED=0; SRC_URL=""; SRC_PUB=""

for url in "${AMSAT_URLS[@]}"; do
    name="$(basename "$url")"; stamp="$STAMPDIR/$name"; resp="$(mktemp)"; hdr="$(mktemp)"
    # conditional GET only if we also still hold the file it would refer to
    zopt=(); [[ -f "$stamp" && -s "$TLEFILE" ]] && zopt=(-z "$stamp")
    code="$("${CURL[@]}" ${zopt[@]+"${zopt[@]}"} -D "$hdr" -o "$resp" -w '%{http_code}' "$url" 2>/dev/null)" || code=000
    if [[ "$code" == "304" ]]; then
        echo "  $name: not modified since last download"
        UNCHANGED=1; rm -f "$resp" "$hdr"; break
    fi
    n="$(tle_clean < "$resp" | grep -c '^1 ' || true)"
    if [[ "$code" == "200" && "$n" -ge "$MIN_OBJECTS" ]]; then
        cp "$resp" "$NEWDATA"; touch "$stamp"; GOT_NEW=1
        SRC_URL="$url"
        # when AMSAT published the file (last Last-Modified header, if the server sends one)
        lm="$(grep -i '^last-modified:' "$hdr" | tail -n1 | cut -d: -f2- | tr -d '\r' || true)"
        [[ -n "$lm" ]] && SRC_PUB="$(date -u -d "$lm" +%s 2>/dev/null || true)"
        echo "  $name: $n valid objects"
        rm -f "$resp" "$hdr"; break
    fi
    echo "  $name: HTTP $code, $n valid objects — trying next source" >&2
    rm -f "$resp" "$hdr"
done

if [[ $GOT_NEW -eq 1 ]]; then
    # store only the validated blocks, replacing the previous file outright
    tle_clean < "$NEWDATA" > "$TMPFILE"
    mv "$TMPFILE" "$TLEFILE"
    echo "Saved $(grep -c '^1 ' "$TLEFILE") objects to $TLEFILE"
    # bulletin header details exist only in daily-bulletin.txt; blank for dailytle.txt
    bid="$(grep -m1 -o 'ORB[0-9]\{5\}\.[0-9]' "$NEWDATA" || true)"
    bdate="$(grep -m1 -E -o '(January|February|March|April|May|June|July|August|September|October|November|December) [0-9]{1,2}, [0-9]{4}' "$NEWDATA" || true)"
    [[ -n "$bdate" ]] && bdate="$(date -u -d "$bdate" +%F 2>/dev/null || true)"
    {
        echo "source_url=$SRC_URL"
        echo "published_epoch=$SRC_PUB"
        echo "downloaded_epoch=$(date -u +%s)"
        echo "bulletin_id=$bid"
        echo "bulletin_date=$bdate"
    } > "$META.tmp"
    mv "$META.tmp" "$META"
elif [[ $UNCHANGED -eq 0 ]]; then
    echo "WARNING: could not fetch AMSAT keps from any source — using last good download"
fi

if [[ ! -s "$TLEFILE" ]]; then
    echo "ERROR: no AMSAT data available — esats.txt left untouched"
    exit 1
fi

# --- Extra objects from CelesTrak (OMM/JSON -> TLE) -------------------------
if [[ -n "${EXTRA_NORAD// /}" ]]; then
    echo "[$(ts)] Fetching extra objects from CelesTrak: $EXTRA_NORAD"
    for id in $EXTRA_NORAD; do
        [[ "$id" =~ ^[0-9]+$ ]] || { echo "  skipping bad NORAD id '$id'" >&2; continue; }
        resp="$(mktemp)"; blk="$(mktemp)"
        code="$("${CURL[@]}" -o "$resp" -w '%{http_code}' "${EXTRA_URL}?CATNR=${id}&FORMAT=json" 2>/dev/null)" || code=000
        if [[ "$code" == "200" ]] && "$PYTHON_BIN" -I "$OMM2TLE" "$resp" > "$blk"; then
            echo "  $id: $(head -n1 "$blk")"
            cat "$blk" >> "$EXTRA_NEW"
        else
            echo "  $id: HTTP $code, no usable elements — keeping last good copy" >&2
        fi
        rm -f "$resp" "$blk"
        sleep 1                                  # be polite to CelesTrak
    done
    # newest epoch per object wins, so an object whose fetch failed keeps its old block
    { [[ -s "$EXTRAFILE" ]] && cat "$EXTRAFILE" || true; cat "$EXTRA_NEW"; } | tle_clean > "$EXTRAFILE.tmp"
    mv "$EXTRAFILE.tmp" "$EXTRAFILE"
fi

# Filter input = AMSAT + extras.  Extras are left out of the staleness checks
# at the end, which are about whether AMSAT itself is still updating.
SKIP_IDS=""
if [[ -n "${EXTRA_NORAD// /}" && -s "$EXTRAFILE" ]]; then
    SKIP_IDS="$(sed -n 's/^1 \(.....\).*/\1/p' "$EXTRAFILE" | tr '\n' ' ')"
    cat "$TLEFILE" "$EXTRAFILE" | tle_clean > "$MERGED.tmp"
else
    cp "$TLEFILE" "$MERGED.tmp"
fi
mv "$MERGED.tmp" "$MERGED"
export SKIP_IDS

# --- Build esats.txt in a temp file, append Moon, then swap atomically -----
echo "[$(ts)] Running satellite filter..."
if ! env ESATS_TLE_CACHE="$MERGED" ESATS_OUT="$ESATS_NEW" perl "$FILTER"; then
    echo "WARNING: filter failed — esats.txt left untouched"
    exit 1
fi

echo "[$(ts)] Generating Moon TLE..."
MOON_TLE=""
if [[ -f "$MOONTLE_SCRIPT" ]]; then
    MOON_TLE=$("$PYTHON_BIN" -W ignore "$MOONTLE_SCRIPT" -q 2>/dev/null) || MOON_TLE=""
fi
if [[ "$(grep -c '^1 ' <<<"$MOON_TLE")" -eq 1 ]]; then
    echo "$MOON_TLE" >> "$ESATS_NEW"
    echo "[$(ts)] Moon TLE appended"
elif [[ -f "$ESATS_OUT" ]] && grep -q '^Moon$' "$ESATS_OUT"; then
    echo "WARNING: moontle.py failed — carrying over previous Moon block (valid ~24h)"
    grep -A2 '^Moon$' "$ESATS_OUT" >> "$ESATS_NEW"
else
    echo "WARNING: moontle.py failed — Moon TLE not added"
fi

chmod --reference="$ESATS_OUT" "$ESATS_NEW" 2>/dev/null || chmod 644 "$ESATS_NEW"
mv -f "$ESATS_NEW" "$ESATS_OUT"          # atomic: readers never see a partial file
echo "[$(ts)] esats.txt installed ($(grep -c '^1 ' "$ESATS_OUT") objects)"

# --- Record the newest satellite epoch for the dashboard --------------------
NEWEST_EPOCH="$(perl -MTime::Local -e '
    my @L=<STDIN>; chomp @L; my $max=0; my %skip=map {$_=>1} split " ", ($ENV{SKIP_IDS}//"");
    for (my $i=0;$i<$#L;$i++){ next unless $L[$i+1] =~ /^1 /; next if $L[$i] eq "Moon" || $skip{substr($L[$i+1],2,5)};
        my ($yy,$d)=(substr($L[$i+1],18,2),substr($L[$i+1],20,12));
        my $e=Time::Local::timegm(0,0,0,1,0,2000+$yy)+($d-1)*86400; $max=$e if $e>$max; }
    print int($max);' < "$ESATS_OUT")"
meta_set newest_epoch "$NEWEST_EPOCH"

# --- Report real data age (esats.txt mtime is meaningless: we rewrite it) ---
perl -MTime::Local -e '
    my ($now,$warn)=(time,$ARGV[0]*3600); my ($new,$old,$nn,$on);
    my @L=<STDIN>; chomp @L; my %skip=map {$_=>1} split " ", ($ENV{SKIP_IDS}//"");
    for (my $i=0;$i<$#L;$i++){ next unless $L[$i+1] =~ /^1 /; my $n=$L[$i]; next if $n eq "Moon" || $skip{substr($L[$i+1],2,5)};
        my ($yy,$d)=(substr($L[$i+1],18,2),substr($L[$i+1],20,12));
        my $e=Time::Local::timegm(0,0,0,1,0,2000+$yy)+($d-1)*86400;
        my $age=$now-$e; ($new,$nn)=($age,$n) if !defined $new||$age<$new; ($old,$on)=($age,$n) if !defined $old||$age>$old; }
    printf "Data age: newest %.1fh (%s), oldest %.1fh (%s)\n",$new/3600,$nn,$old/3600,$on if defined $new;
    print "WARNING: newest satellite epoch is older than $ARGV[0]h — AMSAT data is NOT updating\n" if defined $new && $new>$warn;
' "$STALE_WARN_HOURS" < "$ESATS_OUT"
