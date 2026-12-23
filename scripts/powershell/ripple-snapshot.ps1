#!/usr/bin/env pwsh
<#
.SYNOPSIS
    The git facts Ripple needs, computed instead of inferred.

.DESCRIPTION
    Resolves the baseline, snapshots the working tree as a git tree object, and
    lists what changed: against the baseline, and optionally against an earlier
    snapshot. Prints one JSON object on stdout.

    It does not touch the working tree, the index, or any ref. The snapshot is
    built in a temporary index, so the only thing written to the repository is
    unreferenced objects in the object database (git prunes those on its own
    schedule; a pruned snapshot is reported as "valid": false, never silently).
    If anything git is asked to do fails, the script fails; it does not guess.

    The snapshot is what `git add -A` would stage: ignored files are left out,
    files marked assume-unchanged or skip-worktree keep their indexed content,
    and a submodule is recorded as the commit it has checked out.

    Same contract as scripts/bash/ripple-snapshot.sh — see that file for the
    output shape. tests/test_snapshot.py runs one suite against both.

.PARAMETER Base
    Compare against this ref instead of the detected base branch.

.PARAMETER Since
    Also list what changed since an earlier snapshot (a "snapshot" value from a
    previous run, or a commit).

.PARAMETER FeatureDir
    Spec Kit feature directory — excluded from every listing. Absolute, or
    relative to the repository root.

.PARAMETER Exclude
    Extra repo-relative paths to exclude. Pass several as one comma-separated
    value (-Exclude a,b); PowerShell does not accept a repeated parameter.

    A path that names the repository root, or climbs out of it, is refused:
    excluding the root would report "nothing changed" for any change.

.PARAMETER Json
    Accepted for symmetry with Spec Kit scripts; output is always JSON.

.NOTES
    Exit codes: 0 ok, 1 usage, 2 no baseline, 3 not a git repository,
    4 git could not snapshot or diff the working tree.
#>
[CmdletBinding()]
param(
    [string]$Base,
    [string]$Since,
    [string]$FeatureDir,
    [string[]]$Exclude = @(),
    [switch]$Json
)

# Native stderr must not become a terminating error (Windows PowerShell 5.1
# wraps it in ErrorRecords); every git call is checked through $LASTEXITCODE.
$ErrorActionPreference = 'Continue'

# git writes UTF-8. Read it as UTF-8 (without a byte-order mark, which Windows
# PowerShell would otherwise put in front of the output), and put the console
# back the way it was on the way out: the code page is shared with the caller.
$script:PreviousConsoleEncoding = $null
try {
    $script:PreviousConsoleEncoding = [Console]::OutputEncoding
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
}
catch { $script:PreviousConsoleEncoding = $null }

function Restore-Console {
    if ($null -ne $script:PreviousConsoleEncoding) {
        try { [Console]::OutputEncoding = $script:PreviousConsoleEncoding } catch { }
    }
}

function Stop-Script {
    param([string]$Message, [int]$Code = 1)
    [Console]::Error.WriteLine("ERROR: $Message")
    Restore-Console
    exit $Code
}

# Runs git and returns stdout as one string (lines re-joined, so NUL-separated
# output survives). Sets $script:GitExit.
function Invoke-Git {
    param([string[]]$Arguments)
    $lines = & git @Arguments 2>$null
    $script:GitExit = $LASTEXITCODE
    if ($null -eq $lines) { return '' }
    return (@($lines) -join "`n")
}

# Normalizes a repo-relative path given to <Option>. The repository root (which
# would exclude everything) and anything outside the repository are refused.
function ConvertTo-ExcludePath {
    param([string]$Option, [string]$Path)
    $clean = ($Path -replace '\\', '/').TrimEnd('/')
    while ($clean.StartsWith('./', [System.StringComparison]::Ordinal)) { $clean = $clean.Substring(2).TrimStart('/') }
    if (-not $clean -or $clean -eq '.') {
        Stop-Script "$Option names the repository root, which would hide every change: '$Path'"
    }
    if (@($clean.Split('/')) -contains '..') { Stop-Script "$Option is outside the repository: $Path" }
    return $clean
}

function Test-Commit {
    param([string]$Ref)
    $null = Invoke-Git @('rev-parse', '--verify', '--quiet', "$Ref^{commit}")
    return ($script:GitExit -eq 0)
}

$repoRoot = Invoke-Git @('rev-parse', '--show-toplevel')
if ($script:GitExit -ne 0 -or -not $repoRoot) { Stop-Script 'not inside a git repository' 3 }
Set-Location -LiteralPath $repoRoot

$head = Invoke-Git @('rev-parse', '--verify', '--quiet', 'HEAD^{commit}')
if ($script:GitExit -ne 0) { Stop-Script 'the repository has no commits yet' 2 }

$branch = Invoke-Git @('rev-parse', '--abbrev-ref', 'HEAD')
if (-not $branch -or $branch -eq 'HEAD') {
    $branch = Invoke-Git @('rev-parse', '--short', 'HEAD')
}

# --- excludes ----------------------------------------------------------------
# Started with -File, PowerShell hands over `-Exclude a,b` as the single string
# "a,b"; called from a PowerShell session it is an array. Both are split here.
$excludes = New-Object System.Collections.Generic.List[string]
$excludes.Add('.specify')
foreach ($entry in $Exclude) {
    foreach ($part in ($entry -split ',')) { $excludes.Add((ConvertTo-ExcludePath '--exclude' $part)) }
}

# A relative -FeatureDir is taken as repo-relative, wherever the script runs.

if ($FeatureDir) {
    $feature = $FeatureDir -replace '\\', '/'
    if ([System.IO.Path]::IsPathRooted($FeatureDir)) {
        # Let git say where the directory sits in the repository: it resolves
        # symlinks and drive-letter spellings the same way it resolved the root.
        $featureTop = Invoke-Git @('-C', $FeatureDir, 'rev-parse', '--show-toplevel')
        if ($script:GitExit -ne 0 -or $featureTop -ne $repoRoot) {
            Stop-Script "--feature-dir is outside the repository: $FeatureDir"
        }
        $feature = Invoke-Git @('-C', $FeatureDir, 'rev-parse', '--show-prefix')
    }
    $excludes.Add((ConvertTo-ExcludePath '--feature-dir' $feature))
}

$pathspec = New-Object System.Collections.Generic.List[string]
$pathspec.Add('.')
foreach ($entry in $excludes) { $pathspec.Add(":(exclude,literal)$entry") }

# --- baseline ----------------------------------------------------------------
$baseRef = ''
if ($Base) {
    if (-not (Test-Commit $Base)) { Stop-Script "--base ref '$Base' does not exist" 2 }
    $baseRef = $Base
}
else {
    $candidate = Invoke-Git @('symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD')
    if ($script:GitExit -eq 0 -and $candidate -and (Test-Commit $candidate)) {
        $baseRef = $candidate
    }
    else {
        foreach ($candidate in @('origin/main', 'origin/master', 'origin/develop', 'main', 'master')) {
            if (Test-Commit $candidate) { $baseRef = $candidate; break }
        }
    }
}
if (-not $baseRef) {
    Stop-Script 'could not determine a baseline (no main/master/develop found and no --base given). Re-run with --base <ref>.' 2
}

$baseSha = Invoke-Git @('merge-base', 'HEAD', $baseRef)
if ($script:GitExit -ne 0 -or -not $baseSha) {
    Stop-Script "no merge base between HEAD and '$baseRef'. Re-run with --base <ref>." 2
}

# --- snapshot of the working tree --------------------------------------------
# A copy of the real index keeps git's stat cache, so only files that actually
# changed are re-hashed. core.splitIndex is switched off for the copy: with it
# on, git would drop a new shared-index file into the real .git directory.
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('ripple-snapshot-' + [System.Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $tempDir -Force
$tempIndex = Join-Path $tempDir 'index'
$snapshot = ''
$snapshotError = ''
$previousIndex = $env:GIT_INDEX_FILE
try {
    $realIndex = Invoke-Git @('rev-parse', '--git-path', 'index')
    if ($realIndex -and (Test-Path -LiteralPath $realIndex)) {
        Copy-Item -LiteralPath $realIndex -Destination $tempIndex
    }
    $env:GIT_INDEX_FILE = $tempIndex
    $addOutput = & git -c core.splitIndex=false add -A -- . 2>&1
    if ($LASTEXITCODE -ne 0) {
        $snapshotError = (@($addOutput) | ForEach-Object { "$_" }) -join ' '
    }
    else {
        $snapshot = Invoke-Git @('-c', 'core.splitIndex=false', 'write-tree')
        if ($script:GitExit -ne 0 -or -not $snapshot) {
            $snapshot = ''
            $snapshotError = 'git write-tree failed'
        }
    }
}
finally {
    if ($null -eq $previousIndex) { Remove-Item Env:GIT_INDEX_FILE -ErrorAction SilentlyContinue }
    else { $env:GIT_INDEX_FILE = $previousIndex }
    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
if (-not $snapshot) { Stop-Script "could not snapshot the working tree: $snapshotError" 4 }

# --- listings ----------------------------------------------------------------
# Every git call here is checked, so a git failure can never be read as
# "nothing changed".
#
# "Everything in the snapshot that differs from <From>". Tree-to-tree, so
# untracked files are included. Rename/copy records carry two paths (old, new).
function Get-Changes {
    param([string]$From)
    $arguments = @('-c', 'core.quotePath=false', 'diff', '--name-status', '-z', '-M', '-C', $From, $snapshot, '--') + $pathspec
    $raw = Invoke-Git $arguments
    if ($script:GitExit -ne 0) { Stop-Script "git could not diff $From against the snapshot" 4 }
    $tokens = @()
    if ($raw) { $tokens = @($raw.Split([char]0)) }
    $changes = New-Object System.Collections.Generic.List[object]
    $index = 0
    while ($index -lt $tokens.Count) {
        $status = $tokens[$index]
        if (-not $status) { break }
        $letter = $status.Substring(0, 1)
        if ($letter -eq 'R' -or $letter -eq 'C') {
            if ($index + 2 -ge $tokens.Count) { break }
            $changes.Add([ordered]@{ status = $letter; path = $tokens[$index + 2]; old_path = $tokens[$index + 1] })
            $index += 3
        }
        else {
            if ($index + 1 -ge $tokens.Count) { break }
            $changes.Add([ordered]@{ status = $letter; path = $tokens[$index + 1] })
            $index += 2
        }
    }
    return $changes.ToArray()
}

function Get-Binary {
    $arguments = @('-c', 'core.quotePath=false', 'diff', '--numstat', '-z', '--no-renames', $baseSha, $snapshot, '--') + $pathspec
    $raw = Invoke-Git $arguments
    if ($script:GitExit -ne 0) { Stop-Script "git could not diff $baseSha against the snapshot" 4 }
    $binary = New-Object System.Collections.Generic.List[string]
    if ($raw) {
        foreach ($record in $raw.Split([char]0)) {
            if ($record.StartsWith("-`t-`t", [System.StringComparison]::Ordinal)) { $binary.Add($record.Substring(4)) }
        }
    }
    return $binary.ToArray()
}

$sinceResult = $null
if ($Since) {
    $sinceTree = Invoke-Git @('rev-parse', '--verify', '--quiet', "$Since^{tree}")
    if ($script:GitExit -eq 0 -and $sinceTree) {
        $sinceResult = [ordered]@{ ref = $Since; valid = $true; changed = @(Get-Changes $sinceTree) }
    }
    else {
        $sinceResult = [ordered]@{ ref = $Since; valid = $false; changed = @() }
    }
}

$result = [ordered]@{
    repo_root  = $repoRoot
    branch     = $branch
    head       = $head
    base_ref   = $baseRef
    base       = $baseSha
    snapshot   = $snapshot
    excluded   = @($excludes.ToArray())
    change_set = @(Get-Changes $baseSha)
    binary     = @(Get-Binary)
    since      = $sinceResult
}

# Escape everything outside ASCII so the bytes on stdout mean the same thing
# whatever code page the caller reads them with.
# (Not named $json: PowerShell variables are case-insensitive, and that is the
# -Json switch parameter.)
$payload = $result | ConvertTo-Json -Depth 6 -Compress
$payload = [regex]::Replace($payload, '[^\x00-\x7F]', { param($match) '\u{0:x4}' -f [int][char]$match.Value })
[Console]::Out.Write($payload + "`n")
Restore-Console
