---
description: "Analyze implementation for untested side effects and generate ripple-report.md"
scripts:
  sh: ../../scripts/bash/check-prerequisites.sh --json --require-tasks --include-tasks
  ps: ../../scripts/powershell/check-prerequisites.ps1 -Json -RequireTasks -IncludeTasks
  py: ../../scripts/python/check_prerequisites.py --json --require-tasks --include-tasks
---

# Ripple Scan

## Why This Exists

Tests verify that code does what it should. But they rarely catch what code does *besides* what it should. After implementation, changes ripple outward — affecting data flows, breaking implicit contracts, shifting timing assumptions, or introducing resource pressure that no test was designed to detect.

This command is **NOT a general code review**. It answers one specific question: **"What did this implementation break or put at risk that wasn't broken before?"** Every finding must be causally linked to a specific change made during implementation. Pre-existing issues that weren't affected by the changes are out of scope.

## User Input

```text
$ARGUMENTS
```

You **MUST** consider the user input before proceeding (if not empty).

Parse the user's input for optional arguments:

| Keyword | Behavior |
|---------|----------|
| _(default)_ | Report all findings (critical, warning, info) |
| `critical` | Only report critical-severity findings |
| `--diff` | Incremental scan — only files changed since the last scan |
| `--base <ref>` | Compare against `<ref>` instead of the auto-detected base branch |
| `--consumers <dir>[,<dir>...]` | Also read these directories — other repositories that consume this one (a client app, another service). They are searched for dependents; they are never diffed and never part of the change set |

Examples:
- `/speckit.ripple.scan` — full scan, all severities
- `/speckit.ripple.scan critical` — critical issues only
- `/speckit.ripple.scan --diff` — incremental scan on changed files
- `/speckit.ripple.scan --base develop` — feature was branched off `develop`
- `/speckit.ripple.scan --consumers ../web-app` — the API's web client is checked out next to this repository

## Workflow

### Step 1: Load Context

Run `{SCRIPT}` from the repository root and parse `FEATURE_DIR` and `AVAILABLE_DOCS` from its JSON output. (If the command above is still a placeholder in curly braces instead of a script path — older Spec Kit CLIs don't substitute it for extension commands — or the script it names does not exist, run `.specify/scripts/bash/check-prerequisites.sh --json --require-tasks --include-tasks`, or on Windows `.specify/scripts/powershell/check-prerequisites.ps1 -Json -RequireTasks -IncludeTasks`.) The script validates that `tasks.md` exists — if the script itself reports an error, surface it and stop.

Then load from `FEATURE_DIR`:

- **Required**: `tasks.md`, `spec.md`, `plan.md`
- **Optional** (when listed in `AVAILABLE_DOCS`): `data-model.md`, `contracts/`, `checklists/`
- **Optional**: `blueprint.md` (produced by the spec-kit-blueprint companion extension, if installed)
- **Optional**: `ripple-report.md` (previous scan — merged into, never overwritten; see Step 5)

**Planned fixes not yet verified.** If the previous report has findings in `RESOLUTION_PLANNED`, stop here before doing anything else and tell the user:

> Planned fixes not yet verified: {IDs}. `/speckit.ripple.check` verifies them against the snapshot of the last scan, and also analyzes what the fixes themselves changed. A new scan replaces that snapshot, so `check` could no longer diff the fixes and would have to judge them from the current code alone. Run `/speckit.ripple.check` now; scan again afterwards only if code unrelated to the fixes changed as well. Or reply "scan anyway" to scan now.

Continue only when the user replies "scan anyway". This applies to every mode, `--diff` included, and matters most when the scan was offered by the `after_implement` hook right after `/speckit.implement` applied Ripple's fix tasks.

### Step 2: Establish Baseline and Identify Changes

**This is the most critical step.** Ripple analysis is delta-anchored — it compares "before" vs. "after" to find side effects introduced by the implementation. Without a clear baseline, the analysis degenerates into a general code review.

#### 2a: Baseline, Snapshot and Change Set

These are facts about the repository, so a script computes them — do not reconstruct them by reading git output yourself. From the repository root run:

```bash
bash .specify/extensions/ripple/scripts/bash/ripple-snapshot.sh --feature-dir "{FEATURE_DIR}"
```

On Windows:

```powershell
pwsh -NoProfile -File .specify/extensions/ripple/scripts/powershell/ripple-snapshot.ps1 -FeatureDir "{FEATURE_DIR}"
```

(`powershell` in place of `pwsh` when PowerShell 7 is not installed.) Add `--base <ref>` / `-Base <ref>` when the user passed `--base`. In `--diff` mode add the arguments described in 2b to this same command — run the script **once**, so that `change_set`, `since.changed` and `snapshot` all describe the same tree.

The script prints one JSON object:

| Field | Meaning |
|-------|---------|
| `base_ref`, `base` | The base branch it resolved — the remote's default branch, else the first of `origin/main`, `origin/master`, `origin/develop`, `main`, `master` that exists — and the merge-base commit, referred to as **BASE** below. BASE is the state of the codebase **before** implementation |
| `snapshot` | A git tree object holding the working tree exactly as it is now, untracked files included — **SNAPSHOT** below. The after-state is the working tree, not HEAD: `/speckit.implement` typically leaves changes uncommitted |
| `change_set` | Every file that differs between BASE and SNAPSHOT. `status` is `A` added, `M` modified, `D` deleted, `T` type change, or `R`/`C` rename/copy (with `old_path`) |
| `binary` | Changed files git treats as binary |
| `excluded` | Paths left out of every listing: the feature directory and `.specify/` |
| `since` | Present only with `--since` — see `--diff` mode below |

The feature directory (`spec.md`, `plan.md`, `tasks.md` — and `ripple-report.md` / `ripple-fixes.md`, which Ripple itself writes) and `.specify/` are excluded because they describe or tool the implementation; they are not the implementation.

`change_set` is the **change set** — the files changed by the implementation. They are the **cause** of potential ripple effects. For an `R`/`C` entry, analyze the new `path`, and treat the move itself as a potential Interface Contract ripple for anything that still references `old_path`.

**Guards**:

- The script exits with code 2 (no baseline): ABORT with its message — "could not determine a baseline … Re-run with `--base <ref>`." Never analyze without a before-state.
- The script exits with any other non-zero code (1 bad argument, 3 not a git repository, 4 git could not snapshot or diff): show its error message, then take the manual path below. An exit code is never an empty change set.
- `change_set` is empty: STOP and report: "No changes detected relative to {BASE}. Confirm you are on the feature branch and the implementation exists on disk." Do NOT generate a report from an empty diff. When the script's `base` equals its `head`, HEAD is itself the baseline — the implementation was committed straight onto the base branch, or there is no remote branch to measure against — so add: "Re-run with `--base <the commit or branch from before the implementation>`."

Cross-reference the change set with `tasks.md` to understand the **intent** behind each change.

**If the script cannot run** — it is not installed at that path, neither bash nor PowerShell is available, PowerShell refuses to run scripts (execution policy), or it failed as described above — establish the same facts by hand and say so in the report:

1. **FEATURE_REL** = `FEATURE_DIR` as a path relative to the repository root (e.g. `specs/001-photo-upload`).
2. Base ref: `--base <ref>` if given; else `git symbolic-ref --quiet --short refs/remotes/origin/HEAD`; else the first of `origin/main`, `origin/master`, `origin/develop`, `main`, `master` that `git rev-parse --verify --quiet <ref>` confirms. BASE = `git merge-base HEAD <ref>`. No ref, or no merge base: ABORT as above.
3. Change set:

   ```bash
   git diff --name-status -M -C {BASE} -- ':(top)' ':(top,exclude,literal){FEATURE_REL}' ':(top,exclude,literal).specify'
   git ls-files --others --exclude-standard -- ':(top)' ':(top,exclude,literal){FEATURE_REL}' ':(top,exclude,literal).specify'   # untracked — status A
   ```

   (`top` anchors each pathspec at the repository root whatever the current directory; `literal` stops a feature directory name containing `*` or `[` from being read as a pattern.)

4. There is no SNAPSHOT. Write `**Scanned-Tree**: unavailable` in the report header, read diffs with `git diff -M -C {BASE} -- {path}` (an untracked file: read the whole file as added content), and run `--diff` as a full scan.
5. If these git commands fail as well, ABORT with the error. Never analyze a change set you could not establish.

#### 2b: `--diff` (Incremental) Mode

An incremental scan anchors on the snapshot the previous scan recorded, not on a commit: the implementation is usually uncommitted, so HEAD does not move between scans and a commit cannot tell what changed since the last one.

1. Take the **anchor** from the previous report: its `**Scanned-Tree**` value when that is a SHA; otherwise its `**Scanned-Commit**` (a report written by Ripple 1.1.x has only this, and a scan that could not snapshot records `Scanned-Tree: unavailable`) — a commit anchor over-reports, since everything that was uncommitted at that scan counts as changed, which is safe. If there is no previous report, or it has neither header, run a full scan and note why in the report.
2. Add `--since {anchor}` (`-Since {anchor}`) to the command in 2a. Unless the user passed `--base`, also add `--base {ref}` (`-Base {ref}`) with the value of the previous report's `**Base-Ref**` line, so this scan measures against the same branch as the last one. Pass the branch name from `Base-Ref`, never the SHA from `Baseline`: the name follows the branch when it moves or the feature is rebased, a SHA does not. A report without a `Base-Ref` line was written by an earlier version — add nothing and let the script detect the base.
3. If `since.valid` is `false`, the anchor object no longer exists (pruned, or rebased away): continue as a full scan and note why in the report.
4. The incremental set is `since.changed` — the files whose content differs between that snapshot and now.
5. Analyze only files present in BOTH `change_set` AND `since.changed`. If that intersection is empty — nothing changed, or everything that changed has gone back to its baseline state — report: "No changes to analyze since last scan ({short anchor}). Run without `--diff` for a full re-scan." and stop. Never merge an empty analysis into the report.
6. Carry over all other findings from the previous report unchanged.

#### 2c: Identify the Blast Radius

For each file in the change set, find its **dependents** — the code that consumes what changed. A dependent is defined by the code, not by the file: a function in another file, and equally an unchanged function in a file that is itself in the change set. A large file with one changed function still has every other function in it as a candidate dependent.

1. From each diff hunk, collect the changed exported symbols (function/class/constant names) and the module's import path or basename.
2. Search the repository for those symbols and import paths using language-appropriate patterns (`import`, `require`, `from`, `use`, `#include`, configuration references). Exclude only the changed hunks themselves — search the unchanged code of a changed file like any other file.
3. **Read each candidate file.** A Blast Radius entry is valid only if you opened the dependent and confirmed it consumes the changed behavior. Never list a file you did not read.

The blast radius also includes two kinds of dependent that are not code you can open in this repository:

- **Non-code dependents** the diff puts at risk: data persisted by the prior version that the new code must still read, caches holding old-format values across a deploy, in-flight queue messages, and old-version instances running during a rolling deploy.
- **External consumers** of a contract the diff changes — an HTTP request or response, an event, a file or message format, the public API of a published package — whose code lives in another repository.

When `--consumers` is given, each of those directories is readable: search it for what crosses the boundary (endpoint paths, field names, event names, enum values — not this repository's internal symbols) and read what you find, exactly as for a dependent inside the repository. A consumer you read this way is an ordinary code dependent. Only consumers outside the repository **and** outside every `--consumers` directory are "external".

**Which version of a consumer.** A `--consumers` directory is read as it is checked out; record its branch and commit in the `Consumers Read` header line. When that checkout is itself on a branch made for the same work, it shows the consumer *after* its own adaptation — but the consumer that meets this change first is the one already released. The tip of the consumer's default branch is the closest thing to it that you can read: find the branch with `git -C {dir} symbolic-ref --short refs/remotes/origin/HEAD` (if that fails, try `origin/main`, `origin/master`, then local `main`, `master`), then `git -C {dir} show {default branch}:{path}`. Record that commit in `Consumers Read` too. If the directory is not a git repository or none of those refs exists, write `released version not read` for it in `Consumers Read`, and give any finding about the released consumer `Confidence: low`. Then check both directions of the rollout, each with a worked case:

- the **released consumer against the new contract** (this repository deployed first), and
- the **adapted consumer against the old contract** — the BASE version of this repository (the consumer deployed first, or this repository rolled back).

Where a direction goes wrong, the dependent at risk is `non-code — the released {consumer}, until {its change} is deployed` (or the adapted consumer against the previous release of this repository). Under `Verify by`, write what actually closes the window: a deploy order when exactly one direction is safe, and otherwise the compatibility code that makes either order safe — never a deploy order that you have not checked from both sides.

The header's dependent count is the number of code dependents you read, counted by symbol, in this repository and in the `--consumers` directories (a symbol read in two versions of a consumer counts once). Non-code and external dependents add nothing to the count.

These dependents are where ripple effects manifest. Read them to understand what assumptions they make about the changed code. Trace at least one level of dependents for every changed file; when a finding looks CRITICAL, trace a second level (the dependents of the dependents).

#### 2d: Read the Diffs

For each changed file, read the actual diff to understand **what specifically changed**:

```bash
git diff -M -C {BASE} {SNAPSHOT} -- {path}
```

SNAPSHOT contains untracked files, so they appear here as added content like any other new file. For a rename or copy, pass both paths (`-- {old_path} {path}`) so git can pair them. For files listed in `binary`, record the add/modify/delete at file granularity and state that hunk-level tracing is not possible — never fabricate line-level causes. Report a submodule pointer change as a Configuration & Environment concern (coordinated-deploy risk), not as hunk analysis.

Understanding the specific change is essential. A finding must trace back to a specific change — a diff hunk for line-level edits, or the file-level add/modify/delete/rename/submodule change where no hunks exist (binary files, pure renames, submodule bumps) — not just "this file was modified."

### Step 3: Analyze Across 9 Categories

For each change in the diff, trace its impact on the blast radius files. The analysis follows a strict causal chain:

```
Specific change (diff hunk) → Affected dependent (blast radius file) → Side effect (what breaks or becomes risky)
```

**Causation test**: Before reporting a finding, ask: *Would this problem exist in its current form and severity if the change had not been made?* If it existed and the change did not affect it — it is pre-existing, do NOT report it. If the change introduced it OR measurably worsened it — report it, stating the before/after severity delta.

**Unit of a finding**: a finding is one *cause* (a change) producing one *consequence* (what goes wrong). A consequence is the outcome someone would observe, not the mechanism behind it: "cents read as dollars" is a mechanism and can have several consequences. The same consequence reaching several places — the invoice and the receipt both print $22.00 as $2200.00 — is **one** finding, and its `Affected` lists every place. Different consequences of the same change (an amount printed 100 times too large; a large-order flag that now fires at $5) are separate findings, and so is the same consequence arising from different changes. Before writing the report, merge candidates that share a cause and a consequence; never split one to raise a count. The category is the one that names how the consequence fails — exactly one per finding, even when several could be argued.

Work through all 9 categories for each change. Finding nothing in a category is the normal outcome for most diffs — move on; never invent a finding to fill a category. **Zero findings overall is a valid, successful result.**

---

#### Category 1: Data Flow

Trace how the change altered the way data enters, transforms, and exits the code.

**Look for changes that:**
- Altered the shape, type, or encoding of data that downstream consumers still expect in the old format
- Added/removed fields in a serialization path without updating the deserialization counterpart
- Changed a persisted format or schema so that data written **before** this change no longer round-trips (deserializes to null/defaults, or throws)
- Introduced implicit type coercion or precision loss that didn't exist before
- Changed what happens to invalid/missing data (e.g., previously rejected, now silently default-filled)
- Broke an assumption a dependent module had about data ordering, nullability, or completeness
- Exposed sensitive data (credentials, PII, tokens) to a new output path — logs, responses, or external services — that didn't receive it before

---

#### Category 2: State & Lifecycle

Examine how the change introduced new state mutations or altered object lifetimes.

**Look for changes that:**
- Introduced new shared/global state mutation that outlives the operation's intended scope
- Added resource acquisition (handles, connections, locks) on a code path introduced or changed by this diff without a corresponding release — only if the leak is new or worsened; do not flag pre-existing leaks in touched files
- Created a new initialization order dependency that didn't exist before
- Removed or reordered lifecycle hooks/teardown logic that dependents relied on
- Changed the data a specific cache or memo is derived from, leaving its entries stale — name the cache

---

#### Category 3: Interface Contract

Check whether the change altered — explicitly or implicitly — the contract that other modules depend on. (Boundary with Data Flow: Interface Contract = the call-site contract changed — signature, pre/postconditions, return semantics; Data Flow = the shape/content/validity of the data itself changed.)

**Look for changes that:**
- Modified a method/function signature in a way that compiles but shifts semantics for callers
- Changed the meaning of a return value (same type, different interpretation now)
- Altered preconditions/postconditions that callers were relying on without updating them
- Broke an implicit contract (e.g., "this always returned sorted results" but now it doesn't)
- Changed event/callback emission — different order, different payloads, or stopped emitting entirely
- Weakened an access control contract — operations that previously required authorization now don't, or permission checks that were bypassed or downgraded

---

#### Category 4: Resource & Performance

Assess whether the change altered resource consumption or performance characteristics compared to before.

**Look for changes that:**
- Increased loop/recursion depth or changed scaling behavior with input size
- Added allocations inside hot paths that didn't exist before (per-request, per-item, per-tick)
- Moved I/O operations into a tighter loop or increased call frequency
- Changed algorithmic complexity (e.g., was O(n), now O(n^2) due to a newly nested lookup)
- Broke a batch/bulk operation into individual calls, or vice versa, affecting throughput

---

#### Category 5: Concurrency

Analyze whether the change introduced new thread-safety, async, or parallel execution risks within a single process.

**Look for changes that:**
- Exposed shared mutable state to concurrent access that was previously single-threaded or protected
- Broke an atomicity assumption (e.g., a read-then-write that was safe before but now races)
- Introduced new lock acquisition that conflicts with existing lock ordering
- Made async operations depend on completion order without enforcing it
- Moved a callback or handler to run on a different thread/context than before

---

#### Category 6: Distributed Coordination

Evaluate whether the change introduced new cross-process, cross-service, or cross-node risks.

**Look for changes that:**
- Added new network calls that assume success or instant response where there were none before
- Removed or omitted idempotency on operations that can now be retried (message redelivery, API retry)
- Introduced new ordering assumptions across service boundaries that aren't enforced
- Created a consistency gap — updated one side of a service boundary without the other
- Changed behavior when a downstream dependency is unreachable (previously handled, now not)
- Extended a transaction boundary to span multiple services without compensation/rollback logic

---

#### Category 7: Configuration & Environment

Check whether the change introduced new configuration or deployment requirements.

**Look for changes that:**
- Added new environment variables, config keys, or feature flags without documenting or defaulting them
- Introduced environment-specific behavior (dev vs. staging vs. production) that isn't accounted for
- Changed dependency versions that require coordinated deployment — or that silently change the behavior of unmodified code that calls them
- Added new files or modules not included in build/package configuration
- Created new migration or deployment ordering requirements not captured anywhere
- Made the deploy non-rollback-safe or created a mixed-version window — new-format data the prior version can't read, or old/new instances exchanging incompatible data during rollout
- Relaxed security-related configuration (access controls, trust boundaries, encryption settings, rate limits) that was stricter before

---

#### Category 8: Error Propagation

Trace how the change altered error flows compared to the previous behavior.

**Look for changes that:**
- Introduced new failure modes without corresponding error handling in callers
- Changed error types or codes that upstream catch/match logic depends on
- Added catch blocks that swallow errors silently where errors previously propagated
- Created new partial failure states where the operation can half-complete, leaving inconsistent state
- Added retry logic on operations that aren't idempotent
- Changed error messages or codes that other components parse programmatically
- Altered error responses to include implementation internals (debug details, query information, system paths) that weren't exposed before

---

#### Category 9: Observability

Assess whether the change degraded the ability to monitor, debug, or diagnose issues compared to before.

**Look for changes that:**
- Removed or downgraded log statements for operations that previously had them
- Added new code paths with no logging, metrics, or tracing where parallel paths had them
- Failed to propagate correlation/trace IDs through newly introduced call chains
- Changed metric labels or dimensions, breaking existing dashboards/alerts
- Didn't update health check or readiness probe logic to reflect newly added dependencies
- Lost debug information (stack traces, context) by wrapping errors differently than before

---

### Step 4: Assign Severity

For each finding, assign a severity:

| Severity | Criteria |
|----------|----------|
| **CRITICAL** | Could cause data loss, data corruption, security breach, or system outage in production. Data corruption includes a value that is silently wrong — an amount, a balance, an identifier, a permission — once it is stored, or leaves the system in a response, an event or a payment |
| **WARNING** | Likely to cause bugs, degraded performance, or operational issues — including a wrong value that stays inside the process and is neither stored nor sent anywhere |
| **INFO** | A real side effect whose blast radius is trivial or already guarded — worth knowing, may be intentional |

Severity reflects worst-case impact **if the side effect is real**; confidence is tracked separately. If you cannot confirm a suspected side effect actually fires, do not drop it and do not downgrade it — assign severity by impact-if-real and add a `Confidence: low` line to the finding stating what evidence you could not obtain. INFO is for confirmed side effects whose blast radius is trivial or already guarded — never a stand-in for uncertainty.

**Consumers you cannot read.** For an external consumer you cannot verify anything on the consuming side, so do not guess at its code and do not write a finding per imagined consumer: all the unread consumers of one changed contract are a single `external` anchor. The unit rule still decides how many findings there are — one per consequence. Judge each on the contract change itself, which you can read in the diff:

| Contract change | Finding |
|---|---|
| **Breaking** — a field or value removed, renamed, retyped, or given a new meaning or unit; a new required input; a different status code or error shape for a case that already existed | Severity by impact-if-real, with `Confidence: low — consumer not read: {which consumer to check}` |
| **Additive** — a new optional field, a new endpoint, a new value produced only on new code paths | No finding, unless you can give a worked case in which an existing consumer receives something it did not before (a new enum value in a list it already reads, a new event type on a stream it already subscribes to); then severity by the table as usual, with `Confidence: low` |

Every finding, at any confidence, needs a concrete before and after that you read in the diff or the code. The test for both is one worked case: name an input, a stored state or a sequence of events that this system can plausibly meet, and say what the old code did with it and what the new code does.

- You can name the case and the two outcomes differ → the side effect is **confirmed**. Write the case in `Before` / `After`. Do not dismiss it as hypothetical because you have not seen such an input in the repository — a price with two decimals, a retry, a deploy with a warm cache are ordinary.
- You can name the case, but whether the outcomes differ depends on something you cannot read (a consumer's code, production data, a runtime setting) → `Confidence: low`, stating what you could not read.
- You cannot name a case → it is a hypothetical, out of scope. Do not report it.

A change that adds a new path has no old code for that path, so "before" is not what the path used to do. It is what the rest of the system could rely on until now: every sibling path logs its outcome, every success leaves a record, every caller gets an error it can act on. The worked case is the one in which the new path breaks that — it succeeds and leaves no record, it fails and only a log line says so. That is a difference in outcome, and such a gap is a finding, not a comment on the quality of new code.

### Step 5: Generate ripple-report.md

Create `ripple-report.md` in `FEATURE_DIR` (typically `specs/{feature}/ripple-report.md`) — or **merge into it** if it already exists:

- Preserve every existing finding, its ID, its current status, and all Resolution History / Check History sections.
- Before appending anything, compare each candidate with every finding already in the report, whatever its status. Same cause and same consequence → it is that finding: no new ID, and a status other than OPEN stays as it was decided (a finding accepted as a risk, or handled outside the repository, still has its cause in the code — that is expected, not a new finding). Two exceptions, both appended as a new finding that names the old one and leaves it untouched: a finding `/speckit.ripple.check` marked RESOLVED from the code, whose side effect a worked case shows is present again ("Regression of R-{NNN}: …"); and a `STALE` finding whose code turns out to have moved rather than gone, so the side effect is still there at a new place ("R-{NNN} at its new location: …").
- A full re-scan re-evaluates existing OPEN findings (update them in place) and **appends** newly discovered findings. It MUST NOT reset any non-OPEN finding back to OPEN, renumber anything, or drop history.
- The header lines `Scanned`, `Baseline`, `Base-Ref`, `Scanned-Commit`, `Scanned-Tree`, `Change Set` and `Blast Radius` always describe the latest scan — overwrite them. `Consumers Read` accumulates instead: keep every directory an earlier scan listed, update the branch and commit of those read again now, add new ones; a scan without `--consumers` leaves the line as it is. Findings anchored in those directories stay in the report, and `/speckit.ripple.check` needs the line to recognize them. `Scanned-Tree` is what the next `--diff` scan and `/speckit.ripple.check` compare against; record the SNAPSHOT from Step 2a, taken before this report was written.
- Finding IDs are globally monotonic across all commands and modes: next ID = highest `R-{NNN}` present in the report + 1, never reused. Start at `R-001` only when no previous report exists.
- If the scan ran with the `critical` filter, add a header note: `> critical-only scan — WARNING/INFO not analyzed; run a full scan to complete the matrix.`
- Inversely, when a full scan (no `critical` filter) merges into a report carrying that note, remove the note and replace every "—" matrix cell with a real count now that WARNING/INFO have been analyzed.

For the header's `**Branch**` field, use `git rev-parse --abbrev-ref HEAD`; if it returns `HEAD` (detached), use the short commit SHA (`git rev-parse --short HEAD`).

````markdown
# Ripple Report: {Feature Name}

**Branch**: `{branch}` | **Scanned**: {datetime}
**Baseline**: `{BASE — full SHA}`
**Base-Ref**: `{base_ref — the branch the baseline was measured against}`
**Scanned-Commit**: `{full HEAD SHA at scan time}`
**Scanned-Tree**: `{SNAPSHOT — the full tree SHA from Step 2a, or "unavailable"}`
**Change Set**: {N} files changed | **Blast Radius**: {M} dependents checked
**Consumers Read**: {each `--consumers` directory as given, with the branch and short commit checked out and of the default branch read — `../web-app (feat/x @ 1a2b3c4; main @ 5d6e7f8)` — or "none — consumers outside this repository were not read"}
**Findings**: {critical} critical, {warning} warning, {info} info (cumulative — never decremented)
**Status**: {open} open, {planned} planned, {accepted} accepted-risk, {resolved} resolved, {mitigated} mitigated, {worsened} worsened, {stale} stale

## Summary

{2-3 sentence overview of the most significant findings}

## Findings

### CRITICAL

#### R-{NNN}: {Brief title}

- **Category**: {exactly one primary category}
- **Cause**: {What specific change (file + diff hunk) introduced this side effect}
- **Affected**: `{path/to/affected/file}` › `{symbol}` (≈line {N}) — the code that is now at risk; one `path › symbol` per place, separated by `;`, when the same consequence reaches several. A place inside a `--consumers` directory is written with the directory as it was given (`../web-app/src/api.ts › fetchOrder`). For a dependent that is not code here, write `non-code — {what exactly: rows written before this change in table X; instances of the previous release during a rolling deploy}` or `external — consumers of {the contract}`. When code in this repository hands that data or contract over unchecked (the function that reads the cache, the handler that builds the response), list it as well, first: it is where a fix on this side would go
- **Verify by**: {the artifact that would show the risk is handled, and where it would appear — a migration or backfill, a compatibility branch in the reader, a contract test, a deploy-order note in a named runbook} _(include this line whenever `Affected` has a `non-code` or `external` entry, alone or next to code anchors: for that entry there is no code to re-read, so `/speckit.ripple.check` looks for this instead)_
- **Blast Radius**: {dependents further downstream that inherit the consequence, if any — `path › symbol`}
- **Before**: {How this behaved before the change — grounded in the removed hunk lines or the BASE version}
- **After**: {How this behaves now — and why that's a problem}
- **Why Tests Miss It**: {The concrete test gap — checked against the actual test suite}
- **Confidence**: low — {what could not be verified} _(include this line only when you could not confirm the effect fires)_
- **Recommendation**: {Concrete action to mitigate}
- **Status**: OPEN

---

### WARNING

#### R-{NNN}: {Brief title}

{same structure as above}

---

### INFO

#### R-{NNN}: {Brief title}

{same structure as above}

---

## Coverage Gap Matrix

| Category | Critical | Warning | Info | Not Applicable |
|----------|----------|---------|------|----------------|
| Data Flow | {count} | {count} | {count} | |
| State & Lifecycle | {count} | {count} | {count} | |
| Interface Contract | {count} | {count} | {count} | |
| Resource & Performance | {count} | {count} | {count} | |
| Concurrency | {count} | {count} | {count} | |
| Distributed Coordination | {count} | {count} | {count} | |
| Configuration & Environment | {count} | {count} | {count} | |
| Error Propagation | {count} | {count} | {count} | |
| Observability | {count} | {count} | {count} | |

> The matrix counts all findings by severity regardless of status. Mark a category "N/A" only after confirming the system has no such surface at all (e.g. no cross-process or cross-service boundary anywhere in the project), and state the specific reason. In a `critical`-filtered scan, fill WARNING/INFO cells with "—" (not analyzed), never 0.

## Next Steps

- [ ] Decide — {IDs of `OPEN` and `WORSENED` findings not listed on the next line, CRITICAL first}: run `/speckit.ripple.resolve`
- [ ] Apply planned fixes — {IDs of `RESOLUTION_PLANNED` findings, and of `OPEN` findings that still have an unchecked `[R-NNN]` task in `tasks.md` — a fix was planned and has not been applied}: run `/speckit.implement` (the fixes are unchecked tasks under "Ripple Fixes" in `tasks.md`; the plans are in `ripple-fixes.md`), then `/speckit.ripple.check`
- [ ] Partial fixes to finish or accept — {IDs of `MITIGATED` findings}
````

`## Next Steps` is derived from the finding statuses, never edited by hand: every command that changes a status rewrites the whole section from the current statuses, in the form above. Leave out a line that has no findings; when no line is left, write "Nothing awaits action — every finding is RESOLVED, ACCEPTED_RISK or STALE."

As a finding moves through its lifecycle, `resolve` appends a `**Resolution Strategy**` line and `check` appends a `**Resolution**` line to the finding block (`resolve` writes the `**Resolution**` line itself when the user reports a risk handled outside the repository) — a mature finding carries the base fields above plus these.

### Step 6: Report

Output a summary:
- Path to the generated `ripple-report.md`
- Finding counts by severity
- Up to 3 highest-risk findings highlighted
- Suggested next step (e.g., "Address 2 CRITICAL findings, then run `/speckit.ripple.check`")

## Rules

- **Delta-anchored (MOST IMPORTANT)**: Every finding MUST be causally linked to a specific change in the implementation diff. If a problem existed before the change and the change did not affect it, do NOT report it; if the change introduced or measurably worsened it, report it. Pre-existing issues, general code smells, and hypothetical future problems are out of scope. This is not a code review.
- **Before/After grounded in evidence**: Each finding must describe behavior BEFORE and AFTER the change, and the before-state must be grounded in code you actually read — the removed (`-`) hunk lines or the baseline version via `git show {BASE}:{path}`. For a path the change adds, the before-state is what the code around it did at BASE — the sibling paths and callers you read (Step 4). If you cannot ground both states, it is a general observation, not a side effect — do not report it.
- **Evidence-based**: Every finding must reference both the causing change (diff hunk — or the file-level add/delete/rename/submodule bump where no hunks exist) AND the affected code (file, symbol, approximate line). No vague warnings.
- **Why Tests Miss It, concretely**: Before writing this field, search the test suite for the changed symbols. Drop a finding only when a test would **fail if the side effect occurred** — it exercises the dependent and asserts the consequence does not happen. A test that asserts the changed behavior itself ("the error is swallowed", "the function returns cents") is not coverage of the side effect: it pins the cause in place and says nothing about what that behavior does downstream. Keep the finding and say so in this field — the goal is to find what tests *miss*. Otherwise name the concrete gap (fixture too small, dependency mocked away, boundary not exercised, timing/order not reproduced) — never just "untested".
- **One primary category per finding**: Assign exactly one category — the *mechanism* of the side effect; mention secondary lenses in prose only (for the Data Flow / Interface Contract boundary, see Category 3).
- **Zero findings ≠ empty scan**: A zero-finding report is valid only when the diff was non-empty and fully analyzed. An empty or failed diff aborts with an explanation — never a clean report.
- **Status vocabulary (one state machine; each command owns its transitions)**: Non-terminal = `OPEN`, `RESOLUTION_PLANNED`, `MITIGATED`, `WORSENED` (check re-verifies all of these; resolve queues `OPEN`/`WORSENED` by default); terminal = `RESOLVED`, `ACCEPTED_RISK`, `STALE` (skipped unless explicitly named by ID). scan creates findings as OPEN; resolve sets RESOLUTION_PLANNED or ACCEPTED_RISK — and RESOLVED or MITIGATED only for a `non-code` / `external` risk the user states is handled outside the repository; check sets RESOLVED, MITIGATED, WORSENED, STALE — or back to OPEN.
- **Merge, never overwrite**: When a previous `ripple-report.md` exists, merge as described in Step 5 — preserve IDs, statuses, and history sections; never renumber or silently drop findings.
- **No false confidence**: If a category cannot be fully analyzed (e.g., no access to runtime behavior), state the limitation explicitly in the report.
- **Project-agnostic categories**: Apply categories based on what the code actually does, not what domain it belongs to. A CLI tool can have concurrency issues; an embedded system can have interface contract problems.
- **Severity honesty**: Severity is the worst-case impact *if the side effect is real* (Step 4) — CRITICAL only for data loss, data corruption, security breach, or outage. Never raise severity to draw attention, and never lower it to express doubt; doubt goes in the `Confidence` line.
- **Read before judging**: Before flagging a side effect, read the actual implementation of the affected code AND its dependents. Do not assume behavior from names or signatures alone.
- **Blast radius completeness**: Trace dependents to the depth specified in Step 2c — one level for every changed file, two for CRITICAL findings.
- **Scale-aware analysis**: For large change sets (16+ files), prioritize depth over breadth — focus blast radius tracing on the most structurally significant changes (shared modules, interfaces, configuration) rather than trying to trace every file equally. When the `critical` filter is active, skip WARNING/INFO analysis entirely to conserve context, fill their matrix cells with "—", and add the header note from Step 5.
- **Language of the report**: Follow the language used in existing spec/plan/tasks documents.
