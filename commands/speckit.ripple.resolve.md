---
description: "Interactively resolve ripple findings one by one — review cause, choose a fix strategy, and record a fix plan"
scripts:
  sh: ../../scripts/bash/check-prerequisites.sh --json --paths-only
  ps: ../../scripts/powershell/check-prerequisites.ps1 -Json -PathsOnly
  py: ../../scripts/python/check_prerequisites.py --json --paths-only
---

# Ripple Resolve

## Why This Exists

`/speckit.ripple.scan` surfaces side effects. But a list of problems is not a list of solutions. Each finding may have multiple valid resolution strategies with different tradeoffs — quick patch vs. structural fix, defensive guard vs. root cause elimination, accept risk vs. redesign.

This command walks through each finding interactively, presents resolution options with tradeoffs, and records the decision. It turns "here's what's broken" into "here's what we decided to do about it."

## User Input

```text
$ARGUMENTS
```

You **MUST** consider the user input before proceeding (if not empty).

Parse the user's input for optional filters:

| Keyword | Behavior |
|---------|----------|
| _(default)_ | Resolve all findings needing a plan (`OPEN` or `WORSENED`), CRITICAL first |
| `critical` | Resolve only CRITICAL findings |
| `R-{NNN}` | Resolve specific finding(s) by ID — any status |
| `--dry-run` | Show resolution options without recording anything |

Examples:
- `/speckit.ripple.resolve` — walk through all findings needing a plan
- `/speckit.ripple.resolve critical` — critical findings only
- `/speckit.ripple.resolve R-001 R-003` — resolve specific findings
- `/speckit.ripple.resolve --dry-run` — preview options without recording decisions

## Workflow

### Step 1: Load Context

Run `{SCRIPT}` from the repository root and parse `FEATURE_DIR` from the JSON output. (If the command above is still a placeholder in curly braces instead of a script path — older Spec Kit CLIs don't substitute it for extension commands — or the script it names does not exist, run `.specify/scripts/bash/check-prerequisites.sh --json --paths-only`, or on Windows `.specify/scripts/powershell/check-prerequisites.ps1 -Json -PathsOnly`.) Then load:

- **Required**: `ripple-report.md` (from a previous scan)
- **Required**: `tasks.md`, `spec.md` — planned fixes are added to `tasks.md` as tasks (Step 3g)
- **Optional**: `plan.md`
- **Optional**: `blueprint.md` (produced by the spec-kit-blueprint companion extension, if installed)
- **Optional**: `ripple-fixes.md` (prior fix plans — their entries are carried over in Step 3f)

If `ripple-report.md` is missing, abort with: "Run `/speckit.ripple.scan` first."

### Step 2: Build Resolution Queue

1. Parse `ripple-report.md` and extract all findings with status `OPEN` or `WORSENED` — the statuses that need a fix plan. Include a `MITIGATED` finding only when the user names it by ID (to strengthen a partial fix). `RESOLUTION_PLANNED` (already planned), `RESOLVED`, `ACCEPTED_RISK`, and `STALE` findings are excluded unless named explicitly by ID.
2. Apply the user's filter if provided (severity or specific IDs)
3. Order the queue: CRITICAL → WARNING → INFO (within each severity, by finding ID)
4. Count total findings in scope

If no findings match the filter, report: "No open findings to resolve." and suggest running `/speckit.ripple.scan` if the report is outdated, or `/speckit.ripple.check` if fixes are awaiting verification.

Report the queue:

```
Found {N} findings to resolve: {count} CRITICAL, {count} WARNING, {count} INFO
Starting with R-{NNN}...
```

### Step 3: Sequential Resolution Loop

Present **EXACTLY ONE finding at a time**. Never reveal future findings in advance.

**`--dry-run` guard**: if `--dry-run` is set, execute only the sub-steps that read code or present output to the user; skip every sub-step that writes a file (currently 3d, 3f and 3g) and skip Step 4 entirely. Prefix each echoed decision with "(dry-run — not recorded)".

For each finding:

#### 3a: Present the Finding

Display a concise summary:

```markdown
## R-{NNN}: {Title} [{SEVERITY}]

**Category**: {category}

**What changed**: {Cause — the specific diff that introduced this}

**Before**: {behavior before the change}

**After**: {behavior after — and why it's a problem}

**Why tests miss it**: {explanation}
```

If the finding is `WORSENED` (a previous fix attempt backfired), also present the prior Resolution Strategy and what the check found — the new options must account for the failed attempt.

#### 3b: Analyze and Present Resolution Options

Read the affected code — locate each file and symbol from the finding's `Affected` anchors — and its dependents, and read the `Cause` as well: the fix may belong at either end. For a `non-code` or `external` entry in `Affected` there is no code to open at that end: read the `Cause` and the code that reads or writes the data or contract in question, and build the options from what can be done on this side — a compatibility reader, a migration or backfill, a versioned or additive contract, an ordering constraint on the deploy. An anchor inside a `Consumers Read` directory (listed in the report header) is code in another repository: read it, but offer only options that change this repository, and say in the tradeoff when the better fix belongs in the consumer — once it is made there, `/speckit.ripple.check` re-reads that directory. Based on the actual codebase state, generate 2–4 resolution options. Each option must be:

- **Concrete** — specific enough to implement, not vague advice
- **Distinct** — each option represents a genuinely different strategy, not variations of the same fix
- **Honest about tradeoffs** — effort, risk, scope of change, what it does NOT solve

Present your **recommended option** prominently with reasoning, then show all options:

```markdown
**Recommended: Option {X}** — {1-2 sentence reasoning why this is the best balance of effort, safety, and correctness}

| Option | Strategy | Tradeoff |
|--------|----------|----------|
| A | {description} | {effort / risk / limitation} |
| B | {description} | {effort / risk / limitation} |
| C | {description} | {effort / risk / limitation} |
| Skip | Accept risk — document as known limitation | No code change; risk remains |

Reply with the option letter (e.g., "A"), accept the recommendation ("yes"), "skip" to accept the risk, "later" to leave this finding undecided, or describe your own approach.
```

When `Affected` has a `non-code` or `external` entry, the risk may already be taken care of somewhere this repository does not show — the consuming team has shipped a compatible client, the deploy runbook orders the steps. Add to the reply line: `or "handled" plus where, if this is already dealt with outside this repository`.

**Option design rules:**
- Always include at least one **minimal fix** (smallest change that addresses the immediate risk)
- Always include at least one **structural fix** (addresses the root cause, may touch more files)
- Always include **Skip** — the user may intentionally accept the risk
- If the finding is INFO severity, bias toward lightweight options
- Never include options that require changes outside the project's control (e.g., "wait for library update")

#### 3c: Process the User's Response

| User says | Action |
|-----------|--------|
| Option letter ("A", "B", etc.) | Record that option as the chosen resolution |
| "yes" / "recommended" | Use the recommended option |
| "skip" | Mark as ACCEPTED_RISK with user's acknowledgment — this is a decision, and it is terminal |
| "handled" + where | Only for a finding whose `Affected` has a `non-code` or `external` entry (alone or next to code anchors): test the statement against the finding as described under **Testing a "handled" answer** below, and record RESOLVED, MITIGATED or nothing accordingly. For a finding anchored only in code, do not accept it — the code can be checked, so tell the user to run `/speckit.ripple.check` instead |
| "later" / "defer" | Record nothing; the finding keeps its current status and is counted as Deferred in Step 4. Move to the next finding |
| Free-form text | Interpret as a custom resolution strategy — confirm understanding before recording |
| "stop" / "done" | End the loop early; remaining findings keep their current status |

If the response is ambiguous, ask for a quick clarification (does not count as a new finding).

**Testing a "handled" answer.** Do not decide by matching words against `Verify by` (a client that reads the new field handles an API finding; it says nothing about a stale cache). Take the worked case in the finding's `Before` / `After` (if a report written by an earlier version holds none, build one from those two fields and state it to the user first) and walk it through with the user's statement applied. A finding can hold several cases — one per `non-code` / `external` entry, one per rollout direction; walk each one through. Then, in this order:

1. The statement is about something else, gives no "where", leaves every case intact, or is itself what produces one of them (an order that closes one direction by opening the other) → say what this finding would need and ask again. Record nothing.
2. The bad outcome is gone in every case → RESOLVED on the user's statement (3d).
3. It is gone in some cases, and the statement does nothing to the others (it handles the stale entries but not the rollback) → `MITIGATED`, with the same `Resolution` line plus what remains.

#### 3d: Record the Resolution Decision

_Skipped in `--dry-run`, and for a finding the user deferred ("later")._ After each accepted answer, immediately update `ripple-report.md`:

1. Update the finding's status:

```markdown
- **Status**: RESOLUTION_PLANNED
- **Resolution Strategy**: {Option X}: {description} — chosen on {date}
```

   For a finding that was `WORSENED`, the status also becomes `RESOLUTION_PLANNED`; reference the failed prior attempt in the strategy text.

2. If the user chose "Skip":

```markdown
- **Status**: ACCEPTED_RISK
- **Resolution Strategy**: Risk accepted — {user's reasoning if provided} ({date})
```

3. If the user answered "handled":

```markdown
- **Status**: RESOLVED
- **Resolution**: Handled outside this repository — {where and how, in the user's words} (stated by the user, not verified in code; {date})
```

   When the statement covers only part of the finding (3c), the status is `MITIGATED` and the line ends with `; remaining: {what is not covered}`.

4. Save `ripple-report.md` after each decision (atomic write — don't batch).

#### 3e: Generate Implementation Guidance

_Skipped for "later" (nothing was decided), and for "skip" and "handled" (no code change follows)._ After recording the decision, output a brief implementation note for the chosen strategy:

```markdown
### Implementation for R-{NNN}

**Files to modify**:
- `{path/to/file}` — {what to change}
- `{path/to/file}` — {what to change}

**Key steps**:
1. {step}
2. {step}
3. {step}

**Verification**: {how to confirm the fix works}
```

#### 3f: Refresh the Fix-Plan File

_Skipped in `--dry-run`, for a deferred finding, and for "skip" or "handled" when no `ripple-fixes.md` exists yet (there is no plan to list or drop)._ After each recorded decision, regenerate `ripple-fixes.md` in `FEATURE_DIR` (typically `specs/{feature}/ripple-fixes.md`) as a **derived view of the report**: one entry per finding that has a recorded plan and whose report status is `OPEN` or `RESOLUTION_PLANNED`. The file carries no status of its own — `ripple-report.md` is the sole status authority.

```markdown
# Ripple Fixes — regenerated {date}

> Derived from ripple-report.md — fix plans still awaiting application. Status lives in the report, not here.

## R-{NNN}: {Title} [{SEVERITY}]

**Strategy**: {Option X} — {description}

**Files to modify**:
- `{path/to/file}` — {what to change}

**Key steps**:
1. {step}
2. {step}

**Verification**: {how to confirm the fix works}

---
```

- Write the plan for the finding just decided, replacing any previous plan for the same `R-{NNN}`
- Carry over entries from the prior `ripple-fixes.md` (loaded in Step 1) for other findings whose status is still `OPEN` or `RESOLUTION_PLANNED`; drop all others — their plans are finished, failed, or accepted
- If no entries remain after regeneration, keep the header and write: "No fix plans awaiting application — see ripple-report.md for current finding status."

#### 3g: Add the Fix to tasks.md

_Skipped in `--dry-run`. For "later" nothing is done; for "skip" and "handled" only the paragraph below that deletes an `[R-{NNN}]` task no longer needed applies._ `/speckit.implement` executes the unchecked tasks of `tasks.md` and reads nothing else, so a planned fix reaches it only as a task. After 3f, update `tasks.md` in `FEATURE_DIR`:

1. Find the section whose heading ends in `Ripple Fixes`. If there is none, create it at the end of the file: `## Phase {N}: Ripple Fixes` with N one higher than the last phase number, or plain `## Ripple Fixes` when the file does not number its phases or has none.
2. Add one unchecked task for the finding, in the format the file already uses, numbered after the highest task ID in the file:

```markdown
- [ ] T{NNN} [R-{NNN}] {the fix in one imperative sentence} in {file path(s)}; {how it is verified — the test to add or the check to run, with its path} (plan: ripple-fixes.md › R-{NNN})
```

   `/speckit.implement` does not open `ripple-fixes.md` on its own, so the task line must be enough to do the work: name every file to change and the verification, not only the first file. For the verification, use what this project already runs — the test command in `plan.md` or the way the existing tests are invoked — not a tool you have not seen in the repository.

3. If a task tagged `[R-{NNN}]` already exists — the finding was planned before — rewrite that task for the new plan and uncheck it; never add a second task for the same finding.
4. Touch nothing else in `tasks.md`: no renumbering, no changes to existing tasks or their checkboxes.

When a finding that already has an unchecked `[R-{NNN}]` task is now answered "skip" or "handled", delete that task — there is no longer anything to implement.

Then proceed to the next finding: "Next: R-{NNN} — {title} [{severity}]"

### Step 4: Update Report Summary

_Skipped entirely in `--dry-run`._ After all findings are processed (or the user stops early):

1. Update the `**Status**:` line in the ripple-report.md header to reflect new statuses. Do NOT alter the severity `**Findings**:` counts — they are cumulative.
2. **Update Resolution History** — append a row to the existing table, never create a duplicate section:

   - **If `## Resolution History` section already exists**: Find the existing table and append a new row at the bottom. Do NOT create a second `## Resolution History` heading.
   - **If `## Resolution History` section does not exist**: Create it once at the bottom of the report (before `## Check History` if that exists) with the table header and the first row.
   - Add a `### Session detail ({date})` sub-section below the table with per-finding option choices. If prior session details exist, leave them intact and append the new one after them.

```markdown
## Resolution History

| Date | Scope | Planned | Accepted Risk | Deferred | Still Open |
|------|-------|---------|---------------|----------|------------|
| {prior rows unchanged} | | | | | |
| {datetime} | {all/critical/R-NNN} | {count} | {count} | {count} | {count} |
```

A finding answered "handled" (set to `RESOLVED`, or `MITIGATED` when partly covered, on the user's statement) has no column: list it in the session detail. Column meanings, per session: **Planned** = findings set to `RESOLUTION_PLANNED`; **Accepted Risk** = findings set to `ACCEPTED_RISK`; **Deferred** = findings the user answered "later" (status unchanged); **Still Open** = findings in scope whose status is `OPEN` or `WORSENED` when the session ends — including deferred ones in that status and any not reached before "stop". Deferred and Still Open can overlap: a deferred `OPEN` finding counts in both, a deferred finding named by ID in another status (e.g. `MITIGATED`) only in Deferred.

**Legacy header**: a table created before 1.1.1 is headed `Resolved | Accepted Risk | Skipped`. Rewrite that header row to the names above — the columns keep their positions and the existing rows stay as they are — and add this line directly under the table, once: `> Rows dated before {today} were written by Ripple 1.1.0 or earlier: "Planned" was then headed "Resolved" (it always counted planned fixes), and the "Deferred" column holds that version's "Skipped" count, which had no fixed definition.`

**Deduplication rule**: Before writing, scan the report for existing `## Resolution History` headings. If more than one exists (from a prior bug), merge all rows into a single table under one heading and remove the duplicate.

3. Rewrite the `## Next Steps` section from the current statuses — one line per group, leaving out a group with no findings:

   ```markdown
   ## Next Steps

   - [ ] Decide — {IDs of `OPEN` and `WORSENED` findings not listed on the next line, CRITICAL first}: run `/speckit.ripple.resolve`
   - [ ] Apply planned fixes — {IDs of `RESOLUTION_PLANNED` findings, and of `OPEN` findings that still have an unchecked `[R-NNN]` task in `tasks.md` — a fix was planned and has not been applied}: run `/speckit.implement` (the fixes are unchecked tasks under "Ripple Fixes" in `tasks.md`; the plans are in `ripple-fixes.md`), then `/speckit.ripple.check`
   - [ ] Partial fixes to finish or accept — {IDs of `MITIGATED` findings}
   ```

   When no line is left, write "Nothing awaits action — every finding is RESOLVED, ACCEPTED_RISK or STALE."

### Step 5: Report

Output a completion summary:

- Findings addressed in this session
- Decisions made: {N} resolution planned, {N} risk accepted, {N} handled outside the repository, {N} deferred, {N} still open
- If all CRITICAL findings have a resolution: "All critical findings have resolution strategies. Implement fixes, then run `/speckit.ripple.check` to verify."
- If CRITICAL findings remain OPEN: "{N} critical findings still need resolution."
- If at least one fix plan was recorded in this session — using the actual paths of the files in `FEATURE_DIR`: "{N} fix tasks added to `{path to tasks.md}` under "Ripple Fixes"; the plans are in `{path to ripple-fixes.md}`. Run `/speckit.implement` to apply them, then `/speckit.ripple.check` to verify."
- Otherwise suggest the next step that fits: `/speckit.ripple.check` when fixes are awaiting verification, nothing when every finding was deferred
- In `--dry-run`, end with: "Dry run — no files were modified. Re-run without `--dry-run` to record decisions."

## Rules

- **One at a time**: Present exactly one finding per turn. Never batch findings or reveal the queue.
- **`--dry-run` is read-only**: In dry-run mode, never write `ripple-report.md`, `ripple-fixes.md` or `tasks.md` — present findings and options only.
- **Read before suggesting**: Always read the current state of the affected file before generating options. Options must be based on actual code, not the report's description alone.
- **Options must be implementable**: Every option (except Skip) must be specific enough that a developer (or `/speckit.implement`) can act on it without further design decisions.
- **Respect user decisions**: If the user chooses an option you didn't recommend, do not argue. Record it and move on.
- **No auto-fixing**: This command records decisions and provides guidance. It does NOT modify source code; in `tasks.md` it touches only its own `[R-{NNN}]` tasks. Code changes happen in a separate implementation step.
- **Atomic saves**: Write `ripple-report.md` after each decision, not at the end. This prevents loss if the session is interrupted.
- **Severity-appropriate depth**: CRITICAL findings get detailed multi-option analysis. INFO findings can have simpler 2-option choices (fix / skip).
- **Never exceed the report**: Only resolve findings that exist in `ripple-report.md`. Do not surface new issues — that's what `/speckit.ripple.scan` is for.
- **Language of the session**: Follow the language used in the existing `ripple-report.md`.
