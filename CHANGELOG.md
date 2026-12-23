# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.2.0] - 2026-12-23

### Added

- `ripple-snapshot` script (bash and PowerShell) — resolves the baseline, snapshots the working tree as a git tree object, and lists the change set, binary files and what changed since an earlier snapshot, as JSON. `scan` and `check` now take these facts from the script instead of having the agent reconstruct them from git output. The script leaves the working tree, index and refs untouched
- `Scanned-Tree` header in `ripple-report.md` — the working-tree snapshot taken by the scan. The `Baseline` line now carries the full SHA and a new `Base-Ref` line names the base branch; `scan --diff` and `check` reuse them instead of detecting the base again
- Test suite (`tests/`) that runs one contract against both script implementations, plus manifest/doc consistency checks; CI on Linux, macOS (including the system bash 3.2) and Windows (PowerShell 7 and Windows PowerShell 5.1)
- `scan --consumers <dir>` — also read other repositories that consume this one (a client app, another service). The released version of a consumer is read as well as the checked-out one, since a consumer branch made for the same work is already adapted; `check` re-reads consumer anchors. Consumers the scan cannot read are one `external` anchor per changed contract — one finding per consequence, judged on the contract change itself (breaking or additive) instead of on guesses about the consumer
- `Verify by` field for findings whose `Affected` is not code in the repository (`non-code — …`, `external — …`): the artifact that would show the risk is handled. `check` looks for it, and `resolve` accepts "handled" plus where for risks dealt with outside the repository — previously such a finding could only leave the loop as an accepted risk
- `resolve` adds each planned fix to `tasks.md` as a `[R-NNN]` task under a "Ripple Fixes" phase, and `check` keeps the checkbox in line with what it verified. `/speckit.implement` reads only `tasks.md`; the earlier advice to pass it the path of `ripple-fixes.md` did nothing
- Unit of a finding: one cause and one consequence. The same consequence in several places is one finding with several `Affected` anchors, so the finding count no longer depends on how an agent happens to slice it

### Fixed

- CRITICAL had no place for values that are silently wrong. Agents guessed, and the same 100x amount error was CRITICAL in some runs and WARNING in others. Data corruption is now named: a wrong value that is stored or leaves the system is CRITICAL; one that stays inside the process is WARNING
- `scan` run while planned fixes were unverified — as the `after_implement` hook offers right after the fixes are applied — replaced the snapshot `check` measures them against. `scan` now stops and points at `/speckit.implement` for fixes still pending and at `check` unless told "scan anyway"
- A side effect counts as confirmed when one worked case shows the old and new outcomes differ; `Confidence: low` is for a case whose outcome depends on something unreadable. Before, the line between low confidence and a hypothetical was left to judgement
- `check` re-read only the finding's `Affected` anchor, while a fix usually lands at the `Cause`, in another symbol or file — a fixed finding could be judged "unchanged". It now reads both ends and goes through everything that changed since the scan
- `scan` left the unchanged functions of a changed file out of the blast radius ("files outside the change set"); a dependent is now defined by the code, not by the file
- `scan` dropped a finding whenever a test touched the changed behavior, including tests that assert that behavior on purpose. A finding is dropped only when a test would fail if the side effect occurred
- `## Next Steps` kept pointing at finished work after `check`. The section is now derived from the finding statuses and rewritten by `scan`, `resolve` and `check` alike
- `check` had no verdict for a planned fix that reduces the risk without removing it (read literally it was WORSENED); it is MITIGATED

### Changed

- `check` leaves a planned fix that has not been applied yet in `RESOLUTION_PLANNED` (it used to go back to `OPEN`). The plan and its task in `tasks.md` still stand, so `Next Steps` keeps saying "apply", `resolve` does not ask again, and `scan` keeps refusing to replace the snapshot
- `scan --diff` anchors on `Scanned-Tree` instead of `Scanned-Commit`. With an uncommitted implementation HEAD does not move between scans, so the commit anchor reported the whole implementation as "changed since the last scan" and an incremental scan was a full scan. Reports written by 1.1.x are still accepted (their commit is used as the anchor, which over-reports)
- `check` diffs each file against the scan snapshot, so it sees the fix on its own rather than mixed with the original implementation; its coverage warning uses the same snapshot. `check` never moves `Scanned-Tree`
- Untracked files are part of the snapshot and appear in diffs as added content — no separate handling

## [1.1.1] - 2026-12-22

### Fixed

- Prerequisite script path: since Spec Kit 0.12.6 a bare `scripts/...` in an extension command's `scripts:` frontmatter resolves to the extension's own directory (`.specify/extensions/ripple/scripts/`), which Ripple does not ship, so `{SCRIPT}` pointed at a missing file in all three commands. Some older CLIs (0.4.0 among them) left the bare path unrewritten, which was just as wrong. The frontmatter now uses `../../scripts/...`, which resolves to Spec Kit's core scripts on old and new CLIs alike; the inline fallback also covers a substituted path that does not exist
- `scan` analyzed Spec Kit's own artifacts as implementation: the feature directory (including `ripple-report.md` and `ripple-fixes.md`, which Ripple writes) and `.specify/` are now excluded from the change set, the `--diff` incremental set, and `check`'s coverage warning. Previously the report's presence kept the incremental set from ever being empty
- `scan` severity rule contradicted Step 4 ("will likely break production" vs. worst-case impact if real); the rule now matches the impact-if-real definition, with doubt expressed only through `Confidence`. The INFO definition no longer reads as a marker of uncertainty
- `scan --diff` stops when nothing is left to analyze after intersecting with the change set, instead of merging an empty analysis
- `resolve` Resolution History: the `Resolved` column is renamed `Planned` (the command never resolves a finding) and the undefined `Skipped` column becomes `Deferred`; a pre-1.1.1 table has its header row rewritten in place, with a note that its older rows carry the old `Skipped` count
- `resolve` no longer announces "Fix plans saved" when the session recorded none, and no longer prints implementation guidance for a finding whose risk was accepted
- README: the fix-induced example showed severity counts falling, contradicting the cumulative `Findings` line; it now shows findings awaiting action per pass. Installation no longer says the catalog listing is pending. Troubleshooting covers the 1.1.0 script-path error

### Added

- `resolve` accepts "later" to leave a finding undecided — previously the only way to pass over a finding was "skip", which records `ACCEPTED_RISK`
- `py:` prerequisite-script variant alongside `sh` and `ps`, for projects initialized with Python scripts
- `extension.yml` declares the `git` tool requirement, matching the community catalog entry

### Changed

- `scan` and `resolve` write the report and the fix plans to `FEATURE_DIR` as reported by Spec Kit, rather than assuming `specs/{feature}/`
- Exclude pathspecs are anchored at the repository root and matched literally

## [1.1.0] - 2026-07-05

### Added

- `--base <ref>` argument for `scan` — override the auto-detected base branch
- Automatic base-branch detection (remote default branch → `origin/main` → `origin/master` → `origin/develop` → local `main`/`master`), with a hard abort when no baseline can be resolved
- `Scanned-Commit` header in `ripple-report.md` — `--diff` incremental scans are now SHA-anchored instead of timestamp-matched (immune to rebase/amend)
- `Status` header line, separate from the cumulative severity counts, so `resolve`/`check` can update status tallies unambiguously
- Canonical finding-status vocabulary shared by all three commands — non-terminal: `OPEN`, `RESOLUTION_PLANNED`, `MITIGATED`, `WORSENED`; terminal: `RESOLVED`, `ACCEPTED_RISK`, `STALE`
- Concrete blast-radius tracing recipe (extract changed symbols → search importers → read before listing), plus non-code dependents: persisted data written by the prior version, caches spanning a deploy, in-flight messages, rolling-deploy version skew
- Rollback-safety / mixed-version-window bullets in Data Flow and Configuration & Environment
- `Confidence: low` annotation for high-impact side effects that could not be fully verified — severity is no longer downgraded for uncertainty
- `ripple-fixes.md` is a derived view of the report — regenerated by `resolve`/`check` to hold only fix plans still awaiting application, with `ripple-report.md` as the sole status authority, so `/speckit.implement` never sees finished, failed, or stale plans
- Convergence verdict in `check` — CONVERGED / NOT CONVERGED computed from findings still awaiting action, kept separate from the critical-path message so an open WARNING can't be mistaken for a clean bill
- Coverage warning in `check` when files changed since the scan weren't covered by fix-induced analysis (points to `scan --diff`)
- Compact 9-category rubric inlined in `check` so fix-induced analysis works in a standalone session
- Cross-platform prerequisite scripts via `scripts:` frontmatter (`sh` + PowerShell) and the `{SCRIPT}` placeholder, with an inline fallback for older Spec Kit CLIs that install extension commands without placeholder substitution

### Changed

- `scan` now diffs the working tree (committed + staged + unstaged + untracked) against the baseline instead of `merge-base..HEAD` — uncommitted `/speckit.implement` output is analyzed
- `check` re-verifies every non-terminal finding — previously it read only `OPEN`, so the documented scan → resolve → implement → check path verified nothing
- `resolve` queues `OPEN` and `WORSENED` findings — previously `WORSENED` findings from `check` were a dead end
- Re-scans merge into the existing report: finding IDs are globally monotonic, statuses and history sections are preserved (previously a re-scan overwrote the report)
- Fix-induced findings created by `check` now carry status `OPEN` and join the monotonic ID sequence
- `resolve --dry-run` is now guaranteed read-only (previously the workflow steps wrote files regardless)
- Coverage Gap Matrix: removed the pre-filled "N/A — single-process" row; `critical`-only scans mark unanalyzed cells "—" instead of implying a clean pass
- `Affected` field anchors on file + symbol (not just a line number) so `check` can relocate findings after fixes shift lines
- Renames/copies (`R`/`C`), type changes (`T`), binary files, and submodule bumps are handled explicitly in the change set
- Optional context now follows Spec Kit artifacts (`AVAILABLE_DOCS`, `checklists/` directory); dropped the non-existent singular `checklist.md`; `blueprint.md` is now labeled as coming from the spec-kit-blueprint companion extension
- `extension.yml` declares catalog metadata: `effect: read-write` and `category: code`; `resolve` description clarified to "record a fix plan" (the command never auto-applies code changes)

### Fixed

- Hardcoded `main` base branch broke scans on `master`/`develop` repositories, silently producing an empty "clean" report
- Empty or failed diffs now abort with an explanation instead of emitting a zero-finding report
- Causation test wording excluded issues the diff *worsened* (only "introduced" was reachable); explicit zero-findings-is-valid guidance removes over-reporting pressure
- Compound category labels (e.g. "Configuration & Environment / Interface Contract") no longer allowed — one primary category per finding keeps matrix and header counts consistent

## [1.0.0] - 2026-04-17

### Added

- `speckit.ripple.scan` command — analyze implementation for untested side effects across 9 categories
- `speckit.ripple.resolve` command — interactively resolve findings with multiple fix strategies and tradeoff analysis; generates `ripple-fixes.md` for `/speckit.implement` integration
- `speckit.ripple.check` command — re-verify findings and track resolution status
- `after_implement` hook — prompt to scan after implementation completes
- 9 analysis categories: Data Flow, State & Lifecycle, Interface Contract, Resource & Performance, Concurrency, Distributed Coordination, Configuration & Environment, Error Propagation, Observability
- Severity levels: CRITICAL, WARNING, INFO
- Incremental scan support (`--diff` flag)
- Fix-induced side effect detection in check command
- Coverage Gap Matrix in report output