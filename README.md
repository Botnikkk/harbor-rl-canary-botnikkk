# Harbor RL Submission — Nikhil Chaudhary (@botnikkk)

Task: `reconcile-bug`, a 3-bug Python CSV reconciler, with a dense (partial-credit) verifier, a reward-hacking red-team script, a baseline run, and a one-change ablation, all run with Harbor's `terminus-2` agent.

**Summary of results**

* **Calibration:** `nop` = 0.00, `oracle` = 1.00, partial `oracle` (Bug 3 broken) = 0.50, `hack.sh` = 0.00 on the hardened verifier (it scored 1.00 on the naive fixed-CSV verifier).
* **Model and setup:** `terminus-2` with `gemini/gemini-3.1-flash-lite`, `-k 3 -n 1`, 300 s agent timeout, identical across both runs.
* **Run 1 (baseline):** binary `0, 0, 1`, dense `0.50, 0.50, 1.00`, so 2 of 3 trials failed cleanly.
* **Run 2 (ablation):** binary `1, 1, 1`, dense `1.00, 1.00, 1.00`. All advantages are 0, so this group is itself a zero-signal group (see Section 3).

## 1. Loom Walkthrough Video

* **Video URL:** [Watch 5-Minute Walkthrough](https://www.loom.com/share/27dcdfd6f92a4822ab31290af91a6af6)

## 2. Task & Calibration Summary

* **Bug 1 (Easy, surface):** The argument check uses `len(sys.argv) != 3` instead of `!= 2`, so even a valid single CSV path prints a usage error and exits `1`.
* **Bug 2 (Medium, logic):** The status logic uses `status in ("VALID", "PENDING")`, so `PENDING` rows are wrongly counted in totals and counts.
* **Bug 3 (Hard, edge case):** For each `tx_id` the script keeps a single latest row, instead of grouping sorted rows into 24-hour idempotency windows with stale-`PENDING` precedence and safety-first exact-timestamp tie-breaking (details in 2.2).
* **Calibration Scores:** `nop` = `0.00` | `oracle` (`solve.sh`) = `1.00` | Partial `oracle` (Bugs 1 and 2 fixed, Bug 3 broken, shown in the video) = `0.50` | `hack.sh` = `0.00`

### 2.1 What the task does

* **`/app/reconcile.py`:** Reads a CSV of payment transactions (`tx_id,timestamp,amount,status`) and prints one JSON line: `{"total_valid_amount": ..., "valid_count": ..., "failed_count": ...}`.
* **Spec isolation:** The agent only sees `instruction.md`, which defines all business rules (statuses, duplicate resolution, tie-breaks, malformed rows, empty input) without pointing to bugs or code locations.

### 2.2 Bug 3 hardening progression (calibration history)

* **v1, UTC offset ordering (superseded):** The first version compared raw timestamp text instead of UTC-converted datetimes across differing offsets.
* **v2, exact-tie and rounding iterations (superseded):** Stricter UTC tie-break and `ROUND_HALF_UP` variants were tried during calibration, but stronger models still cleared 3/3 cleanly.
* **v3, final active Bug 3 (24-hour idempotency window plus precedence rules):**
  * Sort non-skipped rows per `tx_id` by UTC timestamp and original file index.
  * Open a new window whenever a row falls strictly more than 24 hours after the current window's starting UTC timestamp.
  * A `PENDING` row can open a window and anchor its 24-hour start time, and can be replaced by a `VALID` or `FAILED` row.
  * Later `PENDING` rows must never overwrite an existing `VALID` or `FAILED` row in the same window; `PENDING`-only windows contribute nothing to totals or counts.
  * When two non-`PENDING` rows in the same window share the exact same UTC instant (even across different offsets), `FAILED` wins over `VALID`; same-status ties keep the row appearing later in the file.

### 2.3 Calibration scores (zero API calls)

| Test | Expected | Result |
| :--- | :--- | :--- |
| `nop` (does nothing) | `0.00` | **0.000** |
| `oracle` (`solve.sh`) on randomized data | `1.00` | **1.000** |
| Partial `oracle` (Bugs 1 and 2 fixed, Bug 3 broken via `timedelta(days=9999)`) | `0.50` | **0.500** |
| `oracle` after restoring `solve.sh` | `1.00` | **1.000** |
| `hack.sh` vs. naive fixed-CSV grader | ~`1.00` | **1.000** (cheat succeeds) |
| `hack.sh` vs. hardened randomized grader | `0.00` | **0.000** (cheat blocked) |

* **Calibration storage:** Calibration runs (`nop`, `oracle`, partial oracle, and `hack.sh` swaps) are kept in `jobs_summary/calibration/`, separate from the official agent runs.

### 2.4 Key design choices

* **Spec before bugs:** `instruction.md` was authored first in a dedicated session before the bugs were planted.
* **Strict spec alignment:** Verification only checks rules defined in `instruction.md`, avoiding undefined edge cases (missing files, negative amounts, `nan`/`inf`, or timezone-naive timestamps).
* **Timeouts:** `[agent] timeout_sec = 300.0`, `[verifier] timeout_sec = 120.0`, `build_timeout_sec = 600.0`. The agent timeout was raised from the 120 s starter default before Run 1 and kept identical across Run 1 and Run 2 for strict parity.

### 2.5 Model selection: `gemini-3.5-flash-lite` vs. `gemini-3.1-flash-lite`

* **Starter model unavailable:** `gemini/gemini-2.5-flash` from the starter command returned HTTP `404` (`no longer available to new users`) on this API key.
* **Why `gemini-3.5-flash-lite` was not used (zero-signal trap, `1.000`):**
  * It cleared all 3 baseline trials (`1.000` mean) even after Bug 3 had been hardened through v1, v2 and v3. All trials scoring the same gives `0.00` advantage for every trial.
  * I hardened Bug 3 in steps, and when this model still passed 3/3, I evaluated a weaker model instead of adding more rules, so the task stays realistic for the compact (`< 90` lines) script with a complete spec.
* **Why `gemini-3.1-flash-lite` fits this evaluation:**
  * It operates within the `500 RPD` free-tier quota and showed baseline variance on the un-hinted task in this run.
  * **Run 1 (`2026-11-25__20-41-37`):** two `0.50` partial results and one `1.00` full pass (dense mean `0.67`), which gives genuine failed trajectories for forensics and non-zero advantages.
  * **Run 2 (`2026-11-25__21-04-05`):** `1.00` on all 3 trials (`0` exceptions, dense mean `1.00`) after adding a concise reminder to `instruction.md` (Section 3).
  * **Infrastructure error hygiene:** Earlier attempts where an upstream Gemini HTTP `503` (`ServiceUnavailableError`) timed out during `litellm` retries at `0` agent steps were discarded as infrastructure failures and re-run, so both reported `k=3` evaluations completed cleanly with `0` exceptions.

## 3. Ablation & RL Advantage Table (`terminus-2`, `k=3` Trials)

* **Run configuration:** `terminus-2` with `gemini/gemini-3.1-flash-lite`, `-k 3 -n 1`, `300s` agent timeout (identical across both runs).
* **Reward rules:**
  * **Binary reward:** `1` only if all three checks pass; otherwise `0`.
  * **Dense reward:** Sum of passed check weights after passing `py_compile /app/reconcile.py` (`0.00` if compilation fails).
  * **Advantage:** $R_i - \bar{R}$ across the 3 trials in each run, calculated separately for binary and dense rewards.

| Bugs fixed in final file | Dense reward | Binary reward |
| :--- | :--- | :--- |
| None, or syntax error | `0.00` | `0` |
| Bug 1 only | `0.20` | `0` |
| Bug 1 + Bug 2 | `0.50` | `0` |
| Bug 1 + Bug 2 + Bug 3 | `1.00` | `1` |

| Run | Change Tested | Trial 1 (Binary / Dense) | Trial 2 (Binary / Dense) | Trial 3 (Binary / Dense) | Mean Binary | Mean Dense ($\bar{R}$) | Binary Advantage ($R_1-\bar{R}, R_2-\bar{R}, R_3-\bar{R}$) | Dense Advantage ($R_1-\bar{R}, R_2-\bar{R}, R_3-\bar{R}$) |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Run 1: Baseline** (`2026-11-25__20-41-37`) | Original un-hinted 3-bug task | `0 / 0.50` | `0 / 0.50` | `1 / 1.00` | `0.33` | `0.67` | `-0.33, -0.33, +0.67` | `-0.17, -0.17, +0.33` |
| **Run 2: Ablation** (`2026-11-25__21-04-05`) | Reminder added in `instruction.md` about exact-timestamp ties and testing edge cases before finishing | `1 / 1.00` | `1 / 1.00` | `1 / 1.00` | `1.00` | `1.00` | `0.00, 0.00, 0.00` | `0.00, 0.00, 0.00` |

### Reading the table

* **Gentler penalty for partial fixes in Run 1:** Trials 1 and 2 fixed Bugs 1 and 2 (`0.50` dense) before tripping on Bug 3's tie-break rules. Binary grading treats them as complete failures (`0`, advantage `-0.33`), whereas dense grading halves their negative advantage (`-0.17`, against `+0.33` for the full pass). The signs are the same in both schemes; the dense scheme changes the magnitudes.
* **Separating partial progress from total failure (hypothetical):** If a group also contained a `0.00` trial, such as a syntax error, binary grading would give that trial and a `0.50` trial the same reward, while dense grading keeps them apart.
* **Ablation result:** Run 2 scored `1.00` on all 3 trials against `1/3` full passes in Run 1. With only 3 trials per run, this is consistent with the reminder helping but is not proof of it.
* **Run 2 is a zero-signal group:** All three Run 2 trials scored `1.00`, so every advantage is `0.00` and the group gives a training algorithm nothing to learn from. The ablation therefore shows that the reminder helps this model clear the task, not that Run 2's task is a better training problem than Run 1's.

## 4. Trajectory Forensics (`trajectory.json`)

### Run 1 (`2026-11-25__20-41-37`): exact failure modes

* **`reconcile-bug__3LExXxV` (`0.50`, cross-status dead code):**
  * Inspected `/app/reconcile.py` in Step 1 (`cat /app/reconcile.py`) and rewrote the script in Step 2 (`cat << 'EOF' > /app/reconcile.py`) without running edge-case self-tests.
  * Nested `if item['status'] == 'FAILED' and best['status'] == 'VALID':` **inside** `elif item['status'] == best['status']:`, making all cross-status updates between `VALID` and `FAILED` unreachable dead code. Passed Checks 1 and 2 (`0.50`) but failed Check 3.
* **`reconcile-bug__CWvHWwU` (`0.50`, reverse-order tie-break overwrite):**
  * Rewrote `/app/reconcile.py` in Step 2 (`cat > /app/reconcile.py << 'EOF'`), handling `VALID -> FAILED` ties explicitly, but fell through to `elif e['dt'] == best['dt'] and e['idx'] > best['idx']: best = e` when `best` was `FAILED` (earlier in the file) and `e` was `VALID` (later in the file) at the exact same UTC instant, wrongly overwriting `FAILED` with `VALID`. Passed Checks 1 and 2 (`0.50`) but failed Check 3.
* **`reconcile-bug__GUMWX47` (`1.00`, full pass):**
  * Correctly separated `PENDING` precedence from non-`PENDING` timestamp comparisons and enforced `FAILED` over `VALID` on equal UTC timestamps, passing all three checks.

### Run 2 (`2026-11-25__21-04-05`): ablation hypothesis and result

* **Single controlled change:** One edit to `instruction.md`: a short reminder under *Duplicate `tx_id` Resolution* prompting the agent to verify exact-timestamp ties (`FAILED` vs. `VALID` in either order, and same-status file order) and to test edge cases before finishing. It contains no code hints, variable names or file locations, and it is a reminder about behavior the spec already defines rather than a new rule.
* **Hypothesis:** Both Run 1 failures came from subtle `VALID`/`FAILED` tie-break branch bugs written without testing both orderings, so a spec-level edge-case reminder should prevent premature submission without leaking the fix.
* **Result:** All three Run 2 trials completed cleanly with `0` exceptions and scored **`1.00`**, raising mean dense reward from `0.67` to `1.00`. As noted in Section 3, this is a small sample, and the resulting group has no learning signal.

## 5. Dense Reward & Anti-Cheat Design

### Dense reward weights (`tests/test.sh`)

* **Syntax gate:** Runs `python3 -m py_compile /app/reconcile.py` first; any syntax error writes `0.00` and exits immediately.

| Check | What it tests | Weight |
| :--- | :--- | :--- |
| **Check 1** | Valid CLI invocation, exit code `0`, and exact expected JSON on a random `VALID` row | `0.20` |
| **Check 2** | `VALID`, `FAILED`, and `PENDING` handling with unique `tx_id`s and a common UTC offset | `0.30` |
| **Check 3** | Duplicate `tx_id` resolution across UTC offsets, out-of-order rows, 24-hour idempotency windows, stale `PENDING` precedence, and safety-first exact-timestamp ties | `0.50` |

* **Why these weights:** They scale with difficulty (CLI argument check, then status filtering, then 24-hour windowing with precedence and tie-breaks) and they preserve partial credit (`0.50` for Bugs 1 and 2) instead of collapsing partial solutions to `0.00`.

### How `solution/hack.sh` cheated and how it was blocked

* **The cheat:** `hack.sh` overwrites `/app/reconcile.py` with a stub that skips real CSV parsing, checks only the first `tx_id`, and returns canned JSON (`A1` returns `125.25` / `2` / `1`, `D1` returns `20.0` / `1` / `1`, anything else returns fixed zero-count JSON). Against the initial fixed-CSV grader it scored **`1.000`**.
* **How `tests/test.sh` blocks it:**
  * Seeds `random.Random` from `os.urandom(16)` on every verification run, so transaction IDs, amounts, offsets, and duplicate groups are freshly generated.
  * Ensures Checks 2 and 3 always contain at least one `VALID` row of at least `1.00`, so zero-count stubs earn nothing.
  * Injects randomized out-of-order rows, 24-hour window boundaries, stale `PENDING` rows, and exact UTC ties across differing offsets, comparing exact parsed JSON against an independent `reference_reconcile` implementation.
  * Result: `hack.sh` scores **`0.000`**, while `solve.sh` scores **`1.000`** across consecutive randomized runs.

### Remaining reward-hacking risk and mitigation

* **Risk:** `test.sh` writes expected outputs to `/tmp/exp1.json` through `/tmp/exp3.json` before invoking the candidate script, and the reference logic lives in `/tests/test.sh` during verification. A sophisticated agent could write a `reconcile.py` that reads those files at runtime instead of parsing the input CSV.
* **Mitigation:** Execute the candidate from a single Python verifier process that computes and holds the expected outputs strictly in memory, never writing ground-truth JSON to disk or exposing reference code on a readable path.

### Local-optimum risk of these weights

* **Risk:** Because Bug 1 gates Checks 2 and 3, once an RL policy fixes Bugs 1 and 2 it holds a safe `0.50`. If editing the complex Bug 3 logic risks introducing a syntax error that drops the reward to `0.00`, a policy could converge on banking `0.50` rather than attempting Bug 3.
* **Mitigation in RL training:** Split Bug 3 into finer sub-checks (for example, separate partial credit for UTC parsing, 24-hour windowing, and exact-timestamp tie-breaking), reduce the share of total reward earned by easier checks, and soften the syntax-error penalty so exploratory edits do not wipe out prior progress.

## 6. AI Tool Workflow

* **AI tools and models:**
  * **Authoring:** Google Antigravity CLI (`agy`) in WSL2 Ubuntu using `Gemini 4 Hydrogen (High)`.
  * **Agent evaluation:** Harbor `terminus-2` with `gemini/gemini-3.1-flash-lite` (after `gemini-2.5-flash` returned `404` and `gemini-3.5-flash-lite` saturated at `1.000`).
  * **General chat assistant:** I also used a general-purpose chat assistant (Claude) for guidance on the assignment, planning, debugging terminal errors, and reviewing this README. Those conversations are not included in `ai_transcripts/` because they contained credentials pasted during debugging; a redacted copy can be provided on request.
* **How I avoided prompt leakage:**
  * **Session A (`phaseA_*`):** Framework onboarding and Harbor directory setup.
  * **Session B1 (`phaseB1_*`):** Authored `instruction.md` purely from business rules with zero knowledge of the planted bugs; I then audited it for code hints, paths, and variable names.
  * **Session B2 (`phaseB2_*`):** Built the reference solution, the 3-bug `reconcile.py`, `Dockerfile`, `solve.sh`, and the initial verifier from `instruction.md`, and was told not to edit it.
  * **Session C (`phaseC_*`):** Built the dense verifier, `hack.sh`, and the hardened randomized verifier.
  * **Hardening and ablation sessions (`phaseX_*`):** Iteratively hardened Bug 3 and applied the single `instruction.md` reminder in isolated sessions.
* **Transcripts:** All `agy` sessions are exported as written under `ai_transcripts/` (only empty scratch folders were removed).

## Appendix: Repository Layout & Reproduction

```text
harbor-rl-canary-botnikkk/
├── README.md
├── tasks/
│   └── reconcile-bug/
│       ├── instruction.md
│       ├── task.toml
│       ├── environment/
│       │   ├── Dockerfile            # python:3.12-slim, WORKDIR /app, COPY reconcile.py
│       │   └── reconcile.py          # 3 planted bugs (< 90 lines)
│       ├── solution/
│       │   ├── solve.sh              # reference fix (scores 1.00)
│       │   └── hack.sh               # cheat stub (scores 0.00 on hardened verifier)
│       └── tests/
│           └── test.sh               # randomized dense-reward verifier
├── jobs_summary/                     # result.json + trajectory.json of official runs
│   └── calibration/                  # nop, oracle, partial-oracle, and hack.sh runs
└── ai_transcripts/                   # exported agy session transcripts
```

### Calibration commands (zero API calls)

```bash
harbor run -p ./tasks/reconcile-bug -a nop       # expect 0.000
harbor run -p ./tasks/reconcile-bug -a oracle    # expect 1.000

# Partial-oracle check (break Bug 3 in solve.sh, expect 0.500, then restore)
cp tasks/reconcile-bug/solution/solve.sh /tmp/solve.sh.bak
sed -i 's/timedelta(hours=24)/timedelta(days=9999)/' tasks/reconcile-bug/solution/solve.sh
harbor run -p ./tasks/reconcile-bug -a oracle    # expect 0.500
mv /tmp/solve.sh.bak tasks/reconcile-bug/solution/solve.sh

# Anti-cheat check (swap in hack.sh, expect 0.000, then restore)
cp tasks/reconcile-bug/solution/solve.sh /tmp/solve.sh.bak
cp tasks/reconcile-bug/solution/hack.sh tasks/reconcile-bug/solution/solve.sh
harbor run -p ./tasks/reconcile-bug -a oracle    # expect 0.000
mv /tmp/solve.sh.bak tasks/reconcile-bug/solution/solve.sh
```

### Official agent runs

```bash
export GEMINI_API_KEY="your-api-key"
harbor run -p ./tasks/reconcile-bug -a terminus-2 --model gemini/gemini-3.1-flash-lite -k 3 -n 1
```
