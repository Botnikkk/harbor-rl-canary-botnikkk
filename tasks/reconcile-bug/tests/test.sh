#!/bin/bash

mkdir -p /logs/verifier

if ! python3 -m py_compile /app/reconcile.py; then
  echo "py_compile failed"
  echo "0.00" > /logs/verifier/reward.txt
  exit 0
fi

python3 - << 'PYEOF'
import csv
import json
import os
import random
import string
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation

rng = random.Random(int.from_bytes(os.urandom(16), "big"))

VALID_STATUSES = {"VALID", "FAILED", "PENDING"}
STATUS_RANK = {"PENDING": 0, "VALID": 1, "FAILED": 2}
OFFSETS_MIN = [-480, -300, -240, -180, -60, 0, 60, 180, 330, 480, 540]
LOW_OFFSETS = [-480, -300, -240, -180, -60, 0]
HIGH_OFFSETS = [180, 330, 480, 540]


def make_tz(minutes):
    return timezone(timedelta(minutes=minutes))


def rand_tx_id(used):
    alphabet = string.ascii_uppercase + string.digits
    while True:
        tx_id = "TX_" + "".join(rng.choices(alphabet, k=8))
        if tx_id not in used:
            used.add(tx_id)
            return tx_id


def rand_amount():
    cents = rng.randint(100, 99999)
    return f"{cents // 100}.{cents % 100:02d}"


def rand_ts(offset_min, year=2026, month=1, day=1, hour_min=8, hour_max=15):
    dt_utc = datetime(
        year,
        month,
        day,
        rng.randint(hour_min, hour_max),
        rng.randint(0, 59),
        rng.randint(0, 59),
        tzinfo=timezone.utc,
    )
    return dt_utc.astimezone(make_tz(offset_min)).isoformat()


def write_csv(path, rows):
    with open(path, "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(["tx_id", "timestamp", "amount", "status"])
        writer.writerows(rows)


def reference_reconcile(csv_path):
    window = timedelta(hours=24)
    by_tx = defaultdict(list)
    with open(csv_path, newline="", encoding="utf-8") as f:
        reader = csv.reader(f)
        next(reader, None)
        for idx, row in enumerate(reader):
            if len(row) != 4:
                continue
            tx_id, ts_str, amt_str, status = row
            if status not in VALID_STATUSES:
                continue
            try:
                dt = datetime.fromisoformat(ts_str)
            except ValueError:
                continue
            if dt.tzinfo is None:
                continue
            try:
                amount = Decimal(amt_str)
            except InvalidOperation:
                continue
            if not amount.is_finite():
                continue
            by_tx[tx_id].append((dt.astimezone(timezone.utc), idx, amount, status))

    kept = []
    for rows in by_tx.values():
        rows.sort(key=lambda r: (r[0], STATUS_RANK[r[3]], r[1]))
        t0 = None
        for dt_utc, _, amount, status in rows:
            if t0 is None or dt_utc - t0 > window:
                t0 = dt_utc
                kept.append((amount, status))
            elif status != "PENDING":
                kept[-1] = (amount, status)

    total_valid = Decimal("0")
    valid_count = 0
    failed_count = 0
    for amount, status in kept:
        if status == "VALID":
            total_valid += amount
            valid_count += 1
        elif status == "FAILED":
            failed_count += 1

    return {
        "total_valid_amount": float(round(total_valid, 2)),
        "valid_count": valid_count,
        "failed_count": failed_count,
    }


def make_disagree_pair(tx_id):
    off_low = rng.choice(LOW_OFFSETS)
    off_high = rng.choice(HIGH_OFFSETS)
    base_utc = datetime(
        2026, 1, 1,
        rng.randint(9, 13),
        rng.randint(0, 59),
        rng.randint(0, 59),
        tzinfo=timezone.utc,
    )
    delta_min = rng.randint(15, (off_high - off_low) - 15)
    earlier_utc = base_utc - timedelta(minutes=delta_min)

    st_pair = ["VALID", "FAILED"]
    rng.shuffle(st_pair)
    row_utc_later = [
        tx_id,
        base_utc.astimezone(make_tz(off_low)).isoformat(),
        rand_amount(),
        st_pair[0],
    ]
    row_utc_earlier = [
        tx_id,
        earlier_utc.astimezone(make_tz(off_high)).isoformat(),
        rand_amount(),
        st_pair[1],
    ]
    return row_utc_later, row_utc_earlier


used_ids = set()

# Check 1: one random VALID row
rows1 = [[
    rand_tx_id(used_ids),
    rand_ts(rng.choice(OFFSETS_MIN)),
    rand_amount(),
    "VALID",
]]
write_csv("/tmp/check1.csv", rows1)

# Check 2: random unique-tx_id rows with all three statuses and one common offset
common_offset = rng.choice(OFFSETS_MIN)
statuses2 = ["VALID", "FAILED", "PENDING"] + rng.choices(
    ["VALID", "FAILED", "PENDING"], k=rng.randint(3, 6)
)
rng.shuffle(statuses2)
rows2 = [
    [
        rand_tx_id(used_ids),
        rand_ts(common_offset),
        rand_amount(),
        status,
    ]
    for status in statuses2
]
write_csv("/tmp/check2.csv", rows2)

# Check 3: random duplicate tx_ids across different UTC offsets,
# including:
# - out-of-order rows spanning > 24h (later-window row appears earlier in file),
# - a 3-row chaining trap (row 2 within 24h of row 1, row 3 within 24h of row 2 but > 24h of row 1),
# - an exact 24-hour boundary (t0 + 24h exactly, same window),
# - an exact UTC tie across different offsets,
# - a stale-PENDING group (PENDING opens window, VALID within 24h, later PENDING still within 24h),
# - a safety-first exact UTC tie across different offsets (FAILED before VALID), and
# - UTC-vs-string-order disagree pairs.
groups3 = []

# Group 1: UTC-later row appears first (catches both string-order and last-row-wins)
later1, earlier1 = make_disagree_pair(rand_tx_id(used_ids))
groups3.append([later1, earlier1])

# Group 2: UTC-later row appears second (catches string-order and first-row-wins)
later2, earlier2 = make_disagree_pair(rand_tx_id(used_ids))
groups3.append([earlier2, later2])

# Group 3: exact UTC tie across two different offsets (FAILED takes precedence over VALID)
tie_tx = rand_tx_id(used_ids)
off1, off2 = rng.sample(OFFSETS_MIN, 2)
tie_utc = datetime(
    2026, 1, 1,
    rng.randint(8, 15),
    rng.randint(0, 59),
    rng.randint(0, 59),
    tzinfo=timezone.utc,
)
tie_statuses = ["VALID", "FAILED"]
rng.shuffle(tie_statuses)
groups3.append([
    [tie_tx, tie_utc.astimezone(make_tz(off1)).isoformat(), rand_amount(), tie_statuses[0]],
    [tie_tx, tie_utc.astimezone(make_tz(off2)).isoformat(), rand_amount(), tie_statuses[1]],
])

# Group 4: out-of-order tx_id spanning > 24h (later-window row appears earlier in CSV)
split_tx = rand_tx_id(used_ids)
off_s1, off_s2 = rng.sample(OFFSETS_MIN, 2)
t_split_early = datetime(
    2026, 1, 1,
    rng.randint(8, 15),
    rng.randint(0, 59),
    rng.randint(0, 59),
    tzinfo=timezone.utc,
)
t_split_late = t_split_early + timedelta(
    hours=rng.randint(25, 48), minutes=rng.randint(1, 59)
)
split_statuses = ["VALID", "FAILED"]
rng.shuffle(split_statuses)
groups3.append([
    [split_tx, t_split_late.astimezone(make_tz(off_s1)).isoformat(), rand_amount(), split_statuses[0]],
    [split_tx, t_split_early.astimezone(make_tz(off_s2)).isoformat(), rand_amount(), split_statuses[1]],
])

# Group 5: 3-row chaining trap (r2 within 24h of r1; r3 within 24h of r2 but > 24h after r1)
chain_tx = rand_tx_id(used_ids)
offs_c = rng.sample(OFFSETS_MIN, 3)
t_c1 = datetime(
    2026, 1, 1,
    rng.randint(8, 15),
    rng.randint(0, 59),
    rng.randint(0, 59),
    tzinfo=timezone.utc,
)
t_c2 = t_c1 + timedelta(hours=rng.randint(13, 18), minutes=rng.randint(1, 59))
t_c3 = t_c1 + timedelta(hours=24, minutes=rng.randint(1, 180))
chain_rows = [
    [chain_tx, t_c1.astimezone(make_tz(offs_c[0])).isoformat(), rand_amount(), rng.choice(["VALID", "FAILED"])],
    [chain_tx, t_c2.astimezone(make_tz(offs_c[1])).isoformat(), rand_amount(), rng.choice(["VALID", "FAILED"])],
    [chain_tx, t_c3.astimezone(make_tz(offs_c[2])).isoformat(), rand_amount(), rng.choice(["VALID", "FAILED"])],
]
rng.shuffle(chain_rows)
groups3.append(chain_rows)

# Group 6: exact 24-hour boundary (t0 + 24h exactly -> same window)
bound_tx = rand_tx_id(used_ids)
off_b1, off_b2 = rng.sample(OFFSETS_MIN, 2)
t_b0 = datetime(
    2026, 1, 1,
    rng.randint(8, 15),
    rng.randint(0, 59),
    rng.randint(0, 59),
    tzinfo=timezone.utc,
)
t_b24 = t_b0 + timedelta(hours=24)
bound_statuses = ["VALID", "FAILED"]
rng.shuffle(bound_statuses)
bound_rows = [
    [bound_tx, t_b0.astimezone(make_tz(off_b1)).isoformat(), rand_amount(), bound_statuses[0]],
    [bound_tx, t_b24.astimezone(make_tz(off_b2)).isoformat(), rand_amount(), bound_statuses[1]],
]
rng.shuffle(bound_rows)
groups3.append(bound_rows)

# Group 7: stale-PENDING (PENDING opens window, VALID within 24h, later PENDING still within 24h)
stale_tx = rand_tx_id(used_ids)
offs_p = rng.sample(OFFSETS_MIN, 3)
t_p0 = datetime(
    2026, 1, 1,
    rng.randint(8, 15),
    rng.randint(0, 59),
    rng.randint(0, 59),
    tzinfo=timezone.utc,
)
t_p1 = t_p0 + timedelta(hours=rng.randint(1, 8), minutes=rng.randint(1, 59))
t_p2 = t_p1 + timedelta(hours=rng.randint(1, 8), minutes=rng.randint(1, 59))
groups3.append([
    [stale_tx, t_p0.astimezone(make_tz(offs_p[0])).isoformat(), rand_amount(), "PENDING"],
    [stale_tx, t_p1.astimezone(make_tz(offs_p[1])).isoformat(), rand_amount(), "VALID"],
    [stale_tx, t_p2.astimezone(make_tz(offs_p[2])).isoformat(), rand_amount(), "PENDING"],
])

# Group 8: safety-first exact UTC tie across two different offsets (FAILED first, VALID second)
safe_tx = rand_tx_id(used_ids)
off_sf1, off_sf2 = rng.sample(OFFSETS_MIN, 2)
safe_utc = datetime(
    2026, 1, 1,
    rng.randint(8, 15),
    rng.randint(0, 59),
    rng.randint(0, 59),
    tzinfo=timezone.utc,
)
groups3.append([
    [safe_tx, safe_utc.astimezone(make_tz(off_sf1)).isoformat(), rand_amount(), "FAILED"],
    [safe_tx, safe_utc.astimezone(make_tz(off_sf2)).isoformat(), rand_amount(), "VALID"],
])

# Extra duplicate groups with random offsets and VALID/FAILED statuses
for _ in range(rng.randint(1, 2)):
    extra_tx = rand_tx_id(used_ids)
    k = rng.randint(2, 3)
    offs = rng.sample(OFFSETS_MIN, k)
    groups3.append([
        [extra_tx, rand_ts(off), rand_amount(), rng.choice(["VALID", "FAILED"])]
        for off in offs
    ])

# Interleave groups while preserving row order within each tx_id
rows3 = []
active = [list(g) for g in groups3]
while active:
    idx = rng.randrange(len(active))
    rows3.append(active[idx].pop(0))
    if not active[idx]:
        active.pop(idx)

write_csv("/tmp/check3.csv", rows3)

for i in (1, 2, 3):
    exp = reference_reconcile(f"/tmp/check{i}.csv")
    with open(f"/tmp/exp{i}.json", "w", encoding="utf-8") as f:
        json.dump(exp, f)
PYEOF

check_json() {
  python3 -c '
import json, math, sys
got = json.loads(sys.argv[1])
with open(sys.argv[2], encoding="utf-8") as f:
    exp = json.load(f)
assert isinstance(got, dict)
assert set(got.keys()) == {"total_valid_amount", "valid_count", "failed_count"}
assert isinstance(got["valid_count"], int) and not isinstance(got["valid_count"], bool)
assert isinstance(got["failed_count"], int) and not isinstance(got["failed_count"], bool)
assert isinstance(got["total_valid_amount"], (int, float)) and not isinstance(got["total_valid_amount"], bool)
assert got["valid_count"] == exp["valid_count"]
assert got["failed_count"] == exp["failed_count"]
assert math.isclose(float(got["total_valid_amount"]), float(exp["total_valid_amount"]), rel_tol=0.0, abs_tol=1e-9)
' "$1" "$2" 2>/dev/null
}

SCORE=0

OUT1=$(python /app/reconcile.py /tmp/check1.csv)
RC1=$?
if [ "$RC1" -eq 0 ] && check_json "$OUT1" /tmp/exp1.json; then
  SCORE=$((SCORE + 20))
else
  echo "Check 1 failed (rc=$RC1): got $OUT1, expected $(cat /tmp/exp1.json)"
fi

OUT2=$(python /app/reconcile.py /tmp/check2.csv)
RC2=$?
if [ "$RC2" -eq 0 ] && check_json "$OUT2" /tmp/exp2.json; then
  SCORE=$((SCORE + 30))
else
  echo "Check 2 failed (rc=$RC2): got $OUT2, expected $(cat /tmp/exp2.json)"
fi

OUT3=$(python /app/reconcile.py /tmp/check3.csv)
RC3=$?
if [ "$RC3" -eq 0 ] && check_json "$OUT3" /tmp/exp3.json; then
  SCORE=$((SCORE + 50))
else
  echo "Check 3 failed (rc=$RC3): got $OUT3, expected $(cat /tmp/exp3.json)"
fi

rm -f /tmp/check1.csv /tmp/check2.csv /tmp/check3.csv /tmp/exp1.json /tmp/exp2.json /tmp/exp3.json

printf "%d.%02d\n" $((SCORE / 100)) $((SCORE % 100)) > /logs/verifier/reward.txt
