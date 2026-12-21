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
    If the working tree cannot be snapshotted the script fails; it does not guess.

    Same contract as scripts/bash/ripple-snapshot.sh — see that file for the
    output shape. tests/test_snapshot.py runs one suite against both.

.PARAMETER Base
    Compare against this ref instead of the detected base branch.

.PARAMETER Since
    Also list what changed since an earlier snapshot (a "snapshot" value from a
    previous run, or a commit).

.PARAMETER FeatureDir
    Spec Kit feature directory — excluded from every listing.

.PARAMETER Exclude
    Extra repo-relative paths to exclude.

.PARAMETER Json
    Accepted for symmetry with Spec Kit scripts; output is always JSON.

.NOTES
    Exit codes: 0 ok, 1 usage, 2 no baseline, 3 not a git repository,
    4 working tree could not be snapshotted.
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
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$OutputEncoding = [System.Text.Encoding]::UTF8

function Stop-Script {
    param([string]$Message, [int]$Code = 1)
    [Console]::Error.WriteLine("ERROR: $Message")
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

# --- feature directory -> repo-relative exclude ------------------------------
# A relative -FeatureDir is taken as repo-relative, wherever the script runs.
$excludes = New-Object System.Collections.Generic.List[string]
$excludes.Add('.specify')
foreach ($entry in $Exclude) { if ($entry) { $excludes.Add(($entry -replace '\\', '/')) } }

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
    $feature = $feature.TrimEnd('/')
    if ($feature.StartsWith('./')) { $feature = $feature.Substring(2) }
    if ($feature) { $excludes.Add($feature) }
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
# changed are re-hashed. `git add -A` honours .gitignore, exactly like
# `git ls-files --others --exclude-standard`.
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
    $addOutput = & git add -A -- . 2>&1
    if ($LASTEXITCODE -ne 0) {
        $snapshotError = (@($addOutput) | ForEach-Object { "$_" }) -join ' '
    }
    else {
        $snapshot = Invoke-Git @('write-tree')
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
# "Everything in the snapshot that differs from <From>". Tree-to-tree, so
# untracked files are included. Rename/copy records carry two paths (old, new).
function Get-Changes {
    param([string]$From)
    $arguments = @('-c', 'core.quotePath=false', 'diff', '--name-status', '-z', '-M', '-C', $From, $snapshot, '--') + $pathspec
    $raw = Invoke-Git $arguments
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
    $binary = New-Object System.Collections.Generic.List[string]
    if ($raw) {
        foreach ($record in $raw.Split([char]0)) {
            if ($record.StartsWith("-`t-`t")) { $binary.Add($record.Substring(4)) }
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

$result | ConvertTo-Json -Depth 6 -Compress
