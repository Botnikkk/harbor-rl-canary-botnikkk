You need to update `/app/reconcile.py` so that it follows the exact specification below.

## Task Overview

Modify `/app/reconcile.py` to read a CSV file of transaction records, resolve duplicate transaction IDs, ignore malformed rows, aggregate totals and counts by status, and print a single JSON line to standard output.

## Specification

### How to Run
- Command: `python /app/reconcile.py <csv_path>`
- On success, print exactly one line of JSON to stdout and exit with code `0`.
- If the number of arguments is wrong (anything other than a single `<csv_path>` argument), print a usage message to stderr and exit with code `1`.

### Input CSV
- The first line is a header: `tx_id,timestamp,amount,status`
- `timestamp` is in ISO 8601 format and always includes a UTC offset (for example, `2026-01-01T14:00:00+05:30`).
- `amount` is a decimal number (for example, `100.00`).
- `status` is one of `VALID`, `FAILED`, or `PENDING` (uppercase).

### Output JSON
Print one line of JSON with keys in this exact order:
`{"total_valid_amount": 120.0, "valid_count": 2, "failed_count": 1}`

- `total_valid_amount`: sum of the amounts of `VALID` transactions, rounded to 2 decimal places.
- `valid_count`: number of `VALID` transactions.
- `failed_count`: number of `FAILED` transactions.

### Malformed Rows
- Skip a row entirely if it has:
  - the wrong number of fields (not equal to 4),
  - a non-numeric `amount`,
  - an unparseable `timestamp`, or
  - a `status` that is not `VALID`, `FAILED`, or `PENDING`.
- A skipped row does not take part in duplicate resolution and counts toward nothing.

### Duplicate `tx_id` Resolution
- Input rows are not guaranteed to be sorted by timestamp.
- For each `tx_id`, group non-skipped rows chronologically by UTC timestamp into 24-hour idempotency windows: the earliest row opens a window anchored at its UTC timestamp, all rows within 24 hours (inclusive) of that window's start belong to the same window, and the first row strictly more than 24 hours after that start opens a new window anchored at its own UTC timestamp (repeating for subsequent rows).
- Within each window, keep at most one settled transaction:
  - A `PENDING` row can open a window (anchoring its 24-hour start time) and can be replaced by a later `VALID` or `FAILED` row in the same window, but a later `PENDING` row must never overwrite an earlier `VALID` or `FAILED` row in the same window (and at the same UTC timestamp, `VALID` or `FAILED` takes precedence over `PENDING`).
  - Among `VALID` and `FAILED` rows in the same window, keep the row with the latest UTC timestamp.
  - If two non-`PENDING` rows in the same window have the exact same UTC timestamp (including across different offsets), `FAILED` takes precedence over `VALID` regardless of file order; if they have the same status, keep the row appearing later in the file.
  - If a window contains only `PENDING` rows, it contributes nothing to the totals or counts.
- **Note:** Carefully verify exact-timestamp ties within a window—both when a `FAILED` row and a `VALID` row share the exact same UTC instant and when two rows with the same status tie on UTC instant (preserving file order)—and test edge cases before finishing.

### Status Rules
- `VALID`: adds to `total_valid_amount` and `valid_count`.
- `FAILED`: adds to `failed_count` only.
- `PENDING`: contributes nothing to totals or counts. A `PENDING` row still participates in duplicate resolution by opening a 24-hour idempotency window (anchoring its start time) and can be replaced by a later `VALID` or `FAILED` row in that window, but it must never overwrite an earlier `VALID` or `FAILED` row in the same window; a window containing only `PENDING` rows contributes nothing.

### Empty Case
- If there are no usable rows (for example, an empty file after the header, or all rows were skipped), output:
  `{"total_valid_amount": 0.0, "valid_count": 0, "failed_count": 0}`
  and exit with code `0`.
