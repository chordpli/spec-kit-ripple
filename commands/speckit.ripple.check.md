---
description: "Re-verify ripple report items and update resolution status"
scripts:
  sh: ../../scripts/bash/check-prerequisites.sh --json --paths-only
  ps: ../../scripts/powershell/check-prerequisites.ps1 -Json -PathsOnly
  py: ../../scripts/python/check_prerequisites.py --json --paths-only
---

# Ripple Check

## Why This Exists

After `/speckit.ripple.scan` generates a report, the developer addresses findings — fixing code, adding safeguards, or accepting risks. This command re-verifies each finding against the current codebase to confirm whether issues have actually been resolved, or if new side effects have been introduced by the fixes themselves.

## User Input

```text
$ARGUMENTS
```

You **MUST** consider the user input before proceeding (if not empty).

Parse the user's input for optional filters:

| Keyword | Behavior |
|---------|----------|
| _(default)_ | Re-check all findings awaiting verification (`OPEN`, `RESOLUTION_PLANNED`, `MITIGATED`, `WORSENED`) |
| `critical` | Re-check only CRITICAL findings |
| `R-{NNN}` | Re-check specific finding(s) by ID — including terminal ones |

Examples:
- `/speckit.ripple.check` — re-check all non-terminal findings
- `/speckit.ripple.check critical` — re-check critical findings only
- `/speckit.ripple.check R-001 R-005` — re-check specific findings

## Workflow

### Step 1: Load Context

Run `{SCRIPT}` from the repository root and parse `FEATURE_DIR` from the JSON output. (If the command above is still a placeholder in curly braces instead of a script path — older Spec Kit CLIs don't substitute it for extension commands — or the script it names does not exist, run `.specify/scripts/bash/check-prerequisites.sh --json --paths-only`, or on Windows `.specify/scripts/powershell/check-prerequisites.ps1 -Json -PathsOnly`.) Then load:

- **Required**: `ripple-report.md` (from a previous scan)
- **Required**: `tasks.md`, `spec.md`
- **Optional**: `plan.md`
- **Optional**: `blueprint.md` (produced by the spec-kit-blueprint companion extension, if installed)
- **Optional**: `ripple-fixes.md` (fix plans from `/speckit.ripple.resolve` — refreshed in Step 5)

If `ripple-report.md` is missing, abort with: "Run `/speckit.ripple.scan` first."

Then establish **what changed since the scan**. Take the **anchor** from the report header: its `**Scanned-Tree**` value when that is a SHA; otherwise its `**Scanned-Commit**` (a report written by Ripple 1.1.x has only this, and a scan that could not snapshot records `Scanned-Tree: unavailable`) — a commit anchor over-reports, since everything that was uncommitted at that scan counts as changed, which is safe. Take **BASE** from the header's `**Baseline**` line — passing it means the script does not have to detect a base branch again. From the repository root run:

```bash
bash .specify/extensions/ripple/scripts/bash/ripple-snapshot.sh --feature-dir "{FEATURE_DIR}" --since {anchor} --base {BASE}
```

On Windows:

```powershell
pwsh -NoProfile -File .specify/extensions/ripple/scripts/powershell/ripple-snapshot.ps1 -FeatureDir "{FEATURE_DIR}" -Since {anchor} -Base {BASE}
```

(`powershell` in place of `pwsh` when PowerShell 7 is not installed.) If it exits with code 2 — the recorded baseline no longer exists in this clone, or shares no history with HEAD — run it once more without `--base` / `-Base`: this command needs only `since.changed`, not the baseline. From its JSON output keep `snapshot` — the working tree as it is now, **NOW** below — and `since.changed`, the files whose content differs between the scan and now.

The diff since the scan is **unavailable** when the report has no anchor (a pre-1.1.0 scan), when `since.valid` is `false` (the object was pruned or rebased away), or when the script cannot run or exits with a non-zero code (show its error message). In that case skip the steps below that depend on it — they say so — and state in the report that verdicts were judged from the current code alone.

This command never rewrites `Scanned-Tree`: a later `/speckit.ripple.scan --diff` must still see every change made since the last scan.

### Step 2: Parse Existing Findings

Parse `ripple-report.md` and extract all findings whose status is **non-terminal**: `OPEN`, `RESOLUTION_PLANNED`, `MITIGATED`, or `WORSENED`. Terminal statuses (`RESOLVED`, `ACCEPTED_RISK`, `STALE`) are skipped unless the user names them explicitly via an `R-{NNN}` filter.

For each finding, capture:

- Finding ID (R-{NNN})
- Category
- Severity
- The `Affected` anchor (file path, symbol, approximate line)
- Description of the side effect
- Recommendation
- Resolution Strategy (present on `RESOLUTION_PLANNED` findings)

Apply the user's filter if provided (severity or specific IDs).

### Step 3: Re-verify Each Finding

For each finding in scope:

1. **Read the current code at both ends of the finding**: the `Affected` anchor (the code at risk) and the `Cause` (the change that put it at risk). A fix can land at either end or between them — a guard at the consumer, a correction at the source, a new test — and the two are usually different symbols, often different files. Locate each by **symbol**: line numbers may have drifted since the scan; the symbol anchor is authoritative. When the finding carries a `Resolution Strategy`, it names where the fix was planned: read that too.
   - **Several `Affected` anchors**: verify each one. The finding is RESOLVED only when the consequence is gone at every anchor; gone at some → MITIGATED, naming the anchors that remain.
   - **An anchor inside a `Consumers Read` directory** (the report header lists them, and the anchor's path starts with one of them — such a path is never a path in this repository): the snapshot covers this repository only, so `since.changed` never shows a change made there. Read the current code at that path and judge from what it does now; in the `Resolution` line say which branch and commit of that directory you read, and whether the change is uncommitted — a fix that exists only in a working copy is not yet a fix that ships, so count that anchor as not yet handled: the finding is MITIGATED at most until the change is committed there. If the directory is not available, that anchor is unverified: the status stays, and the check detail says which directory to check out.
   - **A `non-code` or `external` entry in `Affected`** (alone or next to code anchors): for that entry there is nothing to re-read. Read the `Cause`, then look for the artifact the finding names under `Verify by` — in `since.changed`, or in the current code of a `Consumers Read` directory when that is where it would live. Present and adequate → that entry is handled; absent → it is not. Combine it with the code anchors by the rule above: every entry handled → RESOLVED, some → MITIGATED, none → the status stays as it is. Never mark such a finding STALE because "the file does not exist". When the handling can only live outside this repository (another team's code, a deploy procedure), say so in the check detail: "cannot be verified from this repository — if it is handled, record that with `/speckit.ripple.resolve R-{NNN}` and answer \"handled\"."
2. **See what changed since the scan**: go through `since.changed` as a whole, not only the finding's own paths, and pick the files whose change bears on this finding — it touches the `Cause` or `Affected` symbol, the path between them, or a test of either. For each, `git diff {anchor} {NOW} -- {path}` shows exactly how it evolved since the scan — the fix, without the original implementation mixed in. A finding is "unchanged" only when nothing in `since.changed` bears on it; an empty diff on the `Affected` file alone proves nothing. A file renamed since the scan appears there under its new `path` with the finding's path as `old_path`; follow it: `git diff -M {anchor} {NOW} -- {old_path} {path}`. If the diff since the scan is unavailable (Step 1), skip this and judge from the current code and the finding's description. Judge from the current code, not the diff alone.
3. **Evaluate resolution**:

| Verdict | Condition | New Status |
|---------|-----------|------------|
| **RESOLVED** | The side effect is no longer present — code was fixed or safeguard was added | RESOLVED |
| **MITIGATED** | Risk reduced but not eliminated — partial fix or documented acceptance | MITIGATED |
| **OPEN** | The side effect still exists unchanged | OPEN |
| **WORSENED** | The fix attempt introduced additional problems or the original issue expanded | WORSENED |
| **STALE** | The referenced file/line no longer exists (deleted or heavily refactored) | STALE |

For findings entering as `RESOLUTION_PLANNED`, this paragraph decides instead of the table above: if the referenced code no longer exists → handle it as STALE (step 5 below: look for the code at its new location first); if the planned fix was implemented and eliminates the side effect → RESOLVED; implemented and reduces the risk without eliminating it → MITIGATED (state what remains); implemented but harmful, or the side effect grew → WORSENED (describe what happened); implemented with no effect on the side effect → OPEN with the note "planned fix applied, side effect unchanged"; not implemented at all → it stays `RESOLUTION_PLANNED`, with the note "planned fix not yet implemented" (the plan and its task still stand; nothing has to be decided again). A fix applied only in part counts as implemented and is judged by its effect — decide this from the current code at the planned location, not from an empty diff alone: when a scan was run after the fix, `since.changed` no longer shows it, yet the code already does what the `Resolution Strategy` describes, and the fix counts as implemented (keep the recorded strategy).

4. **For WORSENED findings**: Describe what changed and what new risk was introduced
5. **For STALE findings**: Attempt to locate the code in its new location; if found, re-evaluate; if not found, mark as STALE with a note

### Step 4: Scan for Fix-Induced Side Effects

The fixes themselves can introduce new ripple effects. For each finding whose status moved to RESOLVED or MITIGATED (from any non-terminal status — OPEN, RESOLUTION_PLANNED, MITIGATED, or WORSENED):

1. Identify what code was changed to address the finding — the hunks of `git diff {anchor} {NOW}` in the files of `since.changed` that the fix touched; when the diff since the scan is unavailable, compare the current code with the finding's `Before`/`After` description
2. Run the fix through the 9 ripple categories, scoped narrowly to the changed lines. Compact rubric (see `/speckit.ripple.scan` for the full expansions):
   - **Data Flow** — shape/type/encoding/validity of data in motion changed; persisted data no longer round-trips
   - **State & Lifecycle** — new shared-state mutation, acquisition without release, init-order dependency, stale cache
   - **Interface Contract** — call-site contract changed: signature semantics, return meaning, pre/postconditions, events, access control
   - **Resource & Performance** — complexity, hot-path allocations, I/O frequency, or batching changed
   - **Concurrency** — new races, broken atomicity, lock ordering, async completion-order assumptions
   - **Distributed Coordination** — new network-call assumptions, lost idempotency, cross-service ordering/consistency gaps
   - **Configuration & Environment** — new config keys, deploy ordering, rollback safety, relaxed security config
   - **Error Propagation** — new failure modes, changed error types, swallowed errors, partial-failure states
   - **Observability** — lost logs/metrics/trace context, broken dashboards, stale health checks
3. If new side effects are found, add them as new findings with `**Status**: OPEN` and the note: "Introduced while resolving R-{original}". New IDs continue the report's monotonic sequence (highest existing R-{NNN} + 1)

### Step 5: Update ripple-report.md

Update the existing `ripple-report.md` in place:

1. **Update finding statuses** — change each finding's non-terminal status (`OPEN`, `RESOLUTION_PLANNED`, `MITIGATED`, `WORSENED`) to `RESOLVED`, `MITIGATED`, `WORSENED`, or `STALE` as determined (or `OPEN` when a planned fix was applied without effect; a fix not yet applied stays `RESOLUTION_PLANNED`)
2. **Add resolution notes** — for each status change, append:

```markdown
- **Status**: RESOLVED
- **Resolution**: {What was done to fix it} ({date})
```

3. **Append new findings** — if fix-induced side effects were found, add them to the appropriate severity section with new monotonic IDs and status OPEN
4. **Update header lines** — update only the `**Status**:` line to reflect new statuses. The severity `**Findings**:` counts are cumulative: add new fix-induced findings to their severity counts, never decrement for resolved items
5. **Coverage Gap Matrix** — the matrix counts findings by severity regardless of status: do not remove resolved items; add new fix-induced findings to their category cells
6. **Update Check History** — append a row to the existing table, never create a duplicate section:

   - **If `## Check History` section already exists**: Find the existing table and append a new row at the bottom. Do NOT create a second `## Check History` heading.
   - **If `## Check History` section does not exist**: Create it once at the bottom of the report with the table header and the first row.
   - If a `### Check detail` or `### Implementation detail` sub-section exists from a prior check, leave it intact. Add a new sub-section for this check session below it.

```markdown
## Check History

| Date | Scope | Resolved | Mitigated | Worsened | Stale | New | Still Open |
|------|-------|----------|-----------|----------|-------|-----|------------|
| {prior rows unchanged} | | | | | | | |
| {datetime} | {all/critical/R-NNN} | {count} | {count} | {count} | {count} | {count} | {count} |
```

**Deduplication rule**: Before writing, scan the report for existing `## Check History` headings. If more than one exists (from a prior bug), merge all rows into a single table under one heading and remove the duplicate.

7. **Rewrite `## Next Steps`** from the updated statuses, so it never points at work that is finished — one line per group, leaving out a group with no findings:

```markdown
## Next Steps

- [ ] Decide — {IDs of `OPEN` and `WORSENED` findings, CRITICAL first}: run `/speckit.ripple.resolve`
- [ ] Apply planned fixes — {IDs of `RESOLUTION_PLANNED` findings}: run `/speckit.implement` (the fixes are unchecked tasks under "Ripple Fixes" in `tasks.md`; the plans are in `ripple-fixes.md`), then `/speckit.ripple.check`
- [ ] Partial fixes to finish or accept — {IDs of `MITIGATED` findings}
```

   When no line is left, write "Nothing awaits action — every finding is RESOLVED, ACCEPTED_RISK or STALE."

8. **Sync the fix tasks in `tasks.md`** (if it exists): `/speckit.ripple.resolve` adds one `[R-{NNN}]` task per planned fix. Bring each in line with what this check found, touching no other task:

   | Finding is now | Its `[R-{NNN}]` task |
   |---|---|
   | RESOLVED, MITIGATED or STALE | checked `[X]` — the planned work is done or moot, however it was applied; what remains of a MITIGATED finding is tracked in the report |
   | Still RESOLUTION_PLANNED — planned fix not implemented | unchecked `[ ]`, so `/speckit.implement` still sees it |
   | OPEN again — planned fix applied without effect | leave it checked: the plan was carried out and did not work, and running it again would change nothing. `/speckit.ripple.resolve` reopens the task when a new plan is chosen |
   | WORSENED | leave as it is — `/speckit.ripple.resolve` rewrites it when a new plan is chosen |

9. **Refresh `ripple-fixes.md`** (if it exists): regenerate it as a derived view of the updated report — keep only the plan entries for findings whose status is still `OPEN` or `RESOLUTION_PLANNED`; drop all others (their plans are finished, failed, or accepted). Update the header to `# Ripple Fixes — regenerated {date}` (this run's date) and keep the note `> Derived from ripple-report.md — fix plans still awaiting application. Status lives in the report, not here.` The file carries no status of its own — `ripple-report.md` is the sole status authority. If no plans remain, keep the header and write: "No fix plans awaiting application — see ripple-report.md for current finding status."

### Step 6: Report

Output a summary:
- Total findings checked
- Status changes: {N} resolved, {N} mitigated, {N} worsened, {N} stale, {N} still open
- New findings introduced by fixes (if any)
- **Convergence verdict**, computed over the full updated report — including fix-induced findings added in Step 4 — from the findings that still demand action (`OPEN` + `RESOLUTION_PLANNED` + `WORSENED`):
  - Zero → "CONVERGED — no findings awaiting action; the report is stable." (List MITIGATED findings separately, as accepted partial fixes.)
  - Otherwise → "NOT CONVERGED — {N} findings awaiting action ({breakdown by severity and status}). Continue the loop: resolve → implement → check."
- Critical-path line, keyed on the same action set as the verdict and clearly scoped so it is never read as full convergence: "All CRITICAL findings resolved or accepted — critical path clear." or "{N} critical findings still awaiting action. Address before merging." Leave the line out when the report has never had a CRITICAL finding — there was no critical path to clear.
- If WORSENED findings exist: highlight them prominently and suggest `/speckit.ripple.resolve` to plan a new fix
- **Coverage warning**: compare `since.changed` — the files changed since the scan, with the feature directory and `.specify/` already left out — against the files examined in Steps 3–4. If some were not covered: "{N} changed files were not covered by fix-induced analysis — run `/speckit.ripple.scan --diff` to scan them." When findings outside this check's scope are still `RESOLUTION_PLANNED` (a `critical` or by-ID check), recommend `/speckit.ripple.check` without a filter first instead: `scan` does not run while planned fixes are unverified. If the diff since the scan is unavailable (Step 1), skip this warning — the change set since the scan cannot be reconstructed.

## Rules

- **Never delete findings**: Findings change status but are never removed from the report. This preserves audit history.
- **Evidence for every verdict**: Each status change must reference what specifically changed in the code. No status changes based on assumptions.
- **Fix-induced analysis is mandatory**: Skipping Step 4 defeats the purpose. Fixes that introduce new problems are common — always check.
- **WORSENED is serious**: If a fix made things worse, flag it prominently. Do not bury it in the report.
- **ACCEPTED_RISK is respected**: The user explicitly accepted these risks — do not re-check or re-litigate them unless named by ID.
- **Preserve finding IDs**: Never renumber existing findings. New findings get the next monotonic ID (highest R-{NNN} in the report + 1).
- **Read before judging**: Always read the current state of the file before changing a finding's status. Do not rely on git diff alone — the full context matters.
- **Scope honesty**: If the check was filtered (e.g., `critical` only), state clearly in the report that unchecked findings retain their previous status.
- **Language of the report**: Follow the language used in the existing `ripple-report.md`.
