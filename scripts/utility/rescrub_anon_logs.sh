#!/bin/bash
# Re-scrub existing nginx *.anon.gz access logs with the current anonymization policy.
# Usage: rescrub_anon_logs.sh <file.anon.gz|dir> [...]
set -euo pipefail

if [ "$#" -eq 0 ]; then
    echo "Usage: $0 <file.anon.gz|dir> [...]" >&2
    exit 1
fi

files=()
for arg in "$@"; do
    if [ -d "$arg" ]; then
        while IFS= read -r -d '' f; do
            files+=("$f")
        done < <(find "$arg" -maxdepth 1 -type f -name '*.anon.gz' -print0 | sort -z)
    elif [ -f "$arg" ]; then
        files+=("$arg")
    else
        echo "Skipping missing path: $arg" >&2
    fi
done

if [ "${#files[@]}" -eq 0 ]; then
    echo "No .anon.gz files found." >&2
    exit 0
fi

# Idempotent if already masked; keeps script runnable on hosts without anonip.
ip_filter=(cat)
if command -v anonip >/dev/null 2>&1; then
    ip_filter=(anonip --ipv4mask 12 --ipv6mask 84)
else
    echo "Warning: anonip not found; keeping existing IP masking as-is." >&2
fi

tmp=""
failed=0
cleanup() {
    [ -n "$tmp" ] && rm -f "$tmp" || true
}
trap cleanup EXIT

for f in "${files[@]}"; do
    dir=$(dirname "$f")
    tmp=$(mktemp "$dir/.rescrub.XXXXXX")

    # Keep rules in sync with logrotate/nginx.logrotate.
    # User-Agent chipid is intentionally retained (pseudonymized) for hamclock_logparse.py.
    if ! gzip -dc "$f" \
        | "${ip_filter[@]}" \
        | sed -E \
            -e 's/([?&]((of|by)?call|spotter)=)[^& "]+/\1N0CALL/gi' \
            -e 's/([?&](of|by)?grid=[A-Ra-r]{2}[0-9]{2})[A-Xa-x]{2}[0-9]{2}/\1aa00/gi' \
            -e 's/([?&](of|by)?grid=[A-Ra-r]{2}[0-9]{2})[A-Xa-x]{2}/\1aa/gi' \
            -e 's/([?&](comment|ip)=)[^& "]+/\1REDACTED/gi' \
            -e 's|(diagnostic-logs/dl-[0-9]+-)[^/[:space:]"]+-[0-9]+(\.txt)|\1anon-0\2|gi' \
            -e ':frac' \
            -e 's/([?&]((tx|rx)_?)?(lat|lng|lon)=[+-]?[0-9]+\.0*)[1-9]/\10/gi' \
            -e 't frac' \
        | gzip > "$tmp"; then
        echo "Warning: failed to rescrub corrupt archive, skipping: $f" >&2
        rm -f "$tmp"
        tmp=""
        failed=$((failed + 1))
        continue
    fi

    chmod --reference="$f" "$tmp"
    chown --reference="$f" "$tmp" 2>/dev/null || true
    touch -r "$f" "$tmp"
    mv -f "$tmp" "$f"
    tmp=""
    echo "Rescrubbed: $f"
done

if [ "$failed" -gt 0 ]; then
    echo "Done with $failed skipped archive(s)." >&2
    exit 1
fi
