#!/usr/bin/env python3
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
#  omm2tle.py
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
"""
omm2tle.py - Convert CelesTrak OMM/JSON general-perturbations records to
             classic 3-line TLE blocks (name, line 1, line 2).

Why: the 5-digit NORAD catalog ran out on 2026-07-11.  Objects catalogued
since then (e.g. SO-131 / UNNE-1B = 101101) have 6-digit numbers, which the
TLE format cannot hold, so CelesTrak serves them only as OMM (JSON/CSV/XML).
HamClock still wants TLEs, so this writes them with the catalog number in the
standard Alpha-5 form used by Space-Track: 100000-339999 become a letter plus
four digits (A=10 ... Z=33, skipping I and O), e.g. 101101 -> A1101.
The standard TLE checksum counts letters as 0, so the lines stay valid.

Input : CelesTrak gp.php?CATNR=<id>&FORMAT=json (a JSON array of records),
        from the files named on the command line, or stdin.
Output: one 3-line block per record on stdout.
Exit  : 0 if at least one record was converted, 1 otherwise.

Standard library only.
"""

import json
import sys
from datetime import datetime

ALPHA5 = "ABCDEFGHJKLMNPQRSTUVWXYZ"   # no I, no O


def catnum_field(n: int) -> str:
    """5-char TLE catalog field: zero-padded digits, or Alpha-5 above 99999."""
    if 0 <= n <= 99999:
        return f"{n:05d}"
    if n <= 339999:
        return ALPHA5[n // 10000 - 10] + f"{n % 10000:04d}"
    raise ValueError(f"catalog number {n} cannot be written as a TLE (max 339999)")


def checksum(line: str) -> int:
    """Digits count their value, '-' counts 1, everything else (letters too) 0."""
    return sum(int(c) if c.isdigit() else (c == "-") for c in line[:68]) % 10


def exp_field(v: float) -> str:
    """8-char assumed-decimal exponent field, e.g. 0.00034123 -> ' 34123-3'."""
    if v != 0.0:
        m, e = abs(v), 0
        while m >= 1.0:
            m /= 10.0
            e += 1
        while m < 0.1:
            m *= 10.0
            e -= 1
        mant = int(round(m * 100000))
        if mant >= 100000:              # 0.999996 rounds up to 1.00000
            mant, e = 10000, e + 1
        if -9 <= e <= 9:
            return f"{'-' if v < 0 else ' '}{mant:05d}{'-' if e < 0 else '+'}{abs(e)}"
    return " 00000+0"                   # zero, or too small to represent


def ndot_field(v: float) -> str:
    """10-char first-derivative field, e.g. 0.00001234 -> ' .00001234'."""
    s = f"{min(abs(v), 0.99999999):.8f}"   # '0.00001234'
    return ("-" if v < 0 else " ") + s[1:]


def parse_epoch(s: str) -> datetime:
    s = s.strip().rstrip("Z")
    if "." in s:                        # fromisoformat wants <= 6 fractional digits
        head, frac = s.split(".", 1)
        s = f"{head}.{frac[:6]:0<6}"
    return datetime.fromisoformat(s)


def to_tle(r: dict):
    norad = int(r["NORAD_CAT_ID"])
    cat = catnum_field(norad)
    name = str(r.get("OBJECT_NAME") or norad).strip()

    ep = parse_epoch(str(r["EPOCH"]))
    doy = ep.timetuple().tm_yday + (ep.hour * 3600 + ep.minute * 60 + ep.second
                                    + ep.microsecond / 1e6) / 86400.0
    epoch = f"{ep.year % 100:02d}{doy:012.8f}"

    oid = str(r.get("OBJECT_ID") or "")                 # '2026-227CP' -> '26227CP'
    intl = (oid[2:4] + oid[5:]) if len(oid) > 5 and oid[4] == "-" else ""

    cls = (str(r.get("CLASSIFICATION_TYPE") or "U").strip() or "U")[0]
    ephtype = int(r.get("EPHEMERIS_TYPE") or 0) % 10
    elset = int(r.get("ELEMENT_SET_NO") or 0) % 10000
    rev = int(r.get("REV_AT_EPOCH") or 0) % 100000

    ecc = f"{float(r['ECCENTRICITY']):.7f}"
    if not ecc.startswith("0."):
        raise ValueError(f"eccentricity {ecc} out of range")

    l1 = (f"1 {cat}{cls} {intl:<8} {epoch} "
          f"{ndot_field(float(r['MEAN_MOTION_DOT']))} "
          f"{exp_field(float(r.get('MEAN_MOTION_DDOT') or 0))} "
          f"{exp_field(float(r['BSTAR']))} {ephtype} {elset:4d}")
    l2 = (f"2 {cat} {float(r['INCLINATION']):8.4f} "
          f"{float(r['RA_OF_ASC_NODE']) % 360:8.4f} {ecc[2:9]} "
          f"{float(r['ARG_OF_PERICENTER']) % 360:8.4f} "
          f"{float(r['MEAN_ANOMALY']) % 360:8.4f} "
          f"{float(r['MEAN_MOTION']):11.8f}{rev:5d}")
    l1 += str(checksum(l1))
    l2 += str(checksum(l2))
    if len(l1) != 69 or len(l2) != 69:
        raise ValueError(f"bad line length {len(l1)}/{len(l2)}")
    return name, l1, l2


def main(argv):
    texts = [open(p, encoding="utf-8").read() for p in argv[1:]] or [sys.stdin.read()]
    n = 0
    for text in texts:
        try:
            data = json.loads(text)
        except ValueError:
            print(f"omm2tle: not JSON: {text.strip()[:80]!r}", file=sys.stderr)
            continue
        for r in data if isinstance(data, list) else [data]:
            try:
                name, l1, l2 = to_tle(r)
            except (KeyError, TypeError, ValueError) as e:
                print(f"omm2tle: skipping {r.get('NORAD_CAT_ID', '?') if isinstance(r, dict) else '?'}: {e}",
                      file=sys.stderr)
                continue
            print(f"{name}\n{l1}\n{l2}")
            n += 1
    return 0 if n else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
