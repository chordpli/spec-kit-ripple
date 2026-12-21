#!/usr/bin/env bash
#
# ripple-snapshot.sh — the git facts Ripple needs, computed instead of inferred.
#
# Resolves the baseline, snapshots the working tree as a git tree object, and
# lists what changed: against the baseline, and optionally against an earlier
# snapshot. Prints one JSON object on stdout.
#
# It does not touch the working tree, the index, or any ref. The snapshot is
# built in a temporary index, so the only thing written to the repository is
# unreferenced objects in the object database (git prunes those on its own
# schedule; a pruned snapshot is reported as "valid": false, never silently).
# If the working tree cannot be snapshotted the script fails; it does not guess.
#
# Usage:
#   ripple-snapshot.sh [--base <ref>] [--since <tree-ish>]
#                      [--feature-dir <dir>] [--exclude <path>]...
#
#   --base <ref>         Compare against <ref> instead of the detected base branch
#   --since <tree-ish>   Also list what changed since an earlier snapshot
#                        (a "snapshot" value from a previous run, or a commit)
#   --feature-dir <dir>  Spec Kit feature directory — excluded from every listing
#   --exclude <path>     Extra repo-relative path to exclude (repeatable)
#   --json               Accepted for symmetry with Spec Kit scripts; output is
#                        always JSON
#
# Exit codes: 0 ok · 1 usage · 2 no baseline · 3 not a git repository ·
#             4 working tree could not be snapshotted
#
# Output:
#   {
#     "repo_root": "...", "branch": "...", "head": "<sha>",
#     "base_ref": "origin/main", "base": "<sha>",
#     "snapshot": "<tree sha>",
#     "excluded": ["specs/001-x", ".specify"],
#     "change_set": [{"status": "M", "path": "..."},
#                    {"status": "R", "path": "new", "old_path": "old"}],
#     "binary": ["path", ...],
#     "since": null | {"ref": "...", "valid": true|false, "changed": [...]}
#   }

set -u

die() {
    printf 'ERROR: %s\n' "$1" >&2
    exit "${2:-1}"
}

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
}

base_arg=""
since_arg=""
feature_dir=""
excludes=(".specify")

while [ $# -gt 0 ]; do
    case $1 in
        --json) ;;
        --base) [ $# -ge 2 ] || die "--base needs a ref"; base_arg=$2; shift ;;
        --since) [ $# -ge 2 ] || die "--since needs a tree-ish"; since_arg=$2; shift ;;
        --feature-dir) [ $# -ge 2 ] || die "--feature-dir needs a path"; feature_dir=$2; shift ;;
        --exclude) [ $# -ge 2 ] || die "--exclude needs a path"; excludes+=("$2"); shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
    shift
done

json_escape() {
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    s=${s//$'\t'/\\t}
    printf '%s' "$s"
}

repo_root=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository" 3
cd "$repo_root" || die "cannot enter $repo_root" 3

head=$(git rev-parse --verify --quiet 'HEAD^{commit}') || die "the repository has no commits yet" 2

branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
if [ -z "$branch" ] || [ "$branch" = "HEAD" ]; then
    branch=$(git rev-parse --short HEAD)
fi

# --- feature directory -> repo-relative exclude ------------------------------
# A relative --feature-dir is taken as repo-relative, wherever the script runs.
if [ -n "$feature_dir" ]; then
    case $feature_dir in
        /*|[A-Za-z]:[\\/]*)
            # Let git say where the directory sits in the repository: it resolves
            # symlinks and drive-letter spellings the same way it resolved the root.
            feature_top=$(git -C "$feature_dir" rev-parse --show-toplevel 2>/dev/null) || feature_top=""
            [ "$feature_top" = "$repo_root" ] || die "--feature-dir is outside the repository: $feature_dir"
            feature_dir=$(git -C "$feature_dir" rev-parse --show-prefix)
            ;;
    esac
    feature_dir=${feature_dir%/}
    feature_dir=${feature_dir#./}
    [ -n "$feature_dir" ] && excludes+=("$feature_dir")
fi

pathspec=(".")
for e in "${excludes[@]}"; do
    pathspec+=(":(exclude,literal)$e")
done

# --- baseline ----------------------------------------------------------------
base_ref=""
commit_exists() {
    git rev-parse --verify --quiet "$1^{commit}" >/dev/null 2>&1
}

if [ -n "$base_arg" ]; then
    commit_exists "$base_arg" || die "--base ref '$base_arg' does not exist" 2
    base_ref=$base_arg
else
    candidate=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) || candidate=""
    if [ -n "$candidate" ] && commit_exists "$candidate"; then
        base_ref=$candidate
    else
        for candidate in origin/main origin/master origin/develop main master; do
            if commit_exists "$candidate"; then
                base_ref=$candidate
                break
            fi
        done
    fi
fi
[ -n "$base_ref" ] || die "could not determine a baseline (no main/master/develop found and no --base given). Re-run with --base <ref>." 2

base=$(git merge-base HEAD "$base_ref" 2>/dev/null) || base=""
[ -n "$base" ] || die "no merge base between HEAD and '$base_ref'. Re-run with --base <ref>." 2

# --- snapshot of the working tree --------------------------------------------
# A copy of the real index keeps git's stat cache, so only files that actually
# changed are re-hashed. `git add -A` honours .gitignore, exactly like
# `git ls-files --others --exclude-standard`.
tmpdir=$(mktemp -d 2>/dev/null || mktemp -d -t ripple-snapshot) || die "cannot create a temporary directory" 4
trap 'rm -rf "$tmpdir"' EXIT

real_index=$(git rev-parse --git-path index)
[ -f "$real_index" ] && cp "$real_index" "$tmpdir/index"
add_error=$(GIT_INDEX_FILE="$tmpdir/index" git add -A -- . 2>&1 >/dev/null) \
    || die "could not snapshot the working tree: $add_error" 4
snapshot=$(GIT_INDEX_FILE="$tmpdir/index" git write-tree 2>&1) \
    || die "could not snapshot the working tree: $snapshot" 4

# --- listings ----------------------------------------------------------------
# Reads NUL-separated `--name-status -z` records on stdin and prints JSON
# objects. Rename/copy records carry two paths (old, new).
emit_changes() {
    local first=1 status path old
    while IFS= read -r -d '' status; do
        old=""
        case $status in
            R*|C*)
                IFS= read -r -d '' old || break
                IFS= read -r -d '' path || break
                ;;
            *)
                IFS= read -r -d '' path || break
                ;;
        esac
        if [ "$first" -eq 1 ]; then first=0; else printf ','; fi
        printf '{"status":"%s","path":"%s"' "${status:0:1}" "$(json_escape "$path")"
        [ -n "$old" ] && printf ',"old_path":"%s"' "$(json_escape "$old")"
        printf '}'
    done
    return 0
}

# Prints the JSON array body for "everything in the snapshot that differs
# from <from>". Tree-to-tree, so untracked files are included.
list_changes() {
    git diff --name-status -z -M -C "$1" "$snapshot" -- "${pathspec[@]}" | emit_changes
}

list_binary() {
    local first=1 record
    while IFS= read -r -d '' record; do
        case $record in
            $'-\t-\t'*)
                if [ "$first" -eq 1 ]; then first=0; else printf ','; fi
                printf '"%s"' "$(json_escape "${record#$'-\t-\t'}")"
                ;;
        esac
    done < <(git diff --numstat -z --no-renames "$base" "$snapshot" -- "${pathspec[@]}")
    return 0
}

# --- output ------------------------------------------------------------------
printf '{'
printf '"repo_root":"%s",' "$(json_escape "$repo_root")"
printf '"branch":"%s",' "$(json_escape "$branch")"
printf '"head":"%s",' "$head"
printf '"base_ref":"%s",' "$(json_escape "$base_ref")"
printf '"base":"%s",' "$base"
printf '"snapshot":"%s",' "$snapshot"

printf '"excluded":['
first=1
for e in "${excludes[@]}"; do
    if [ "$first" -eq 1 ]; then first=0; else printf ','; fi
    printf '"%s"' "$(json_escape "$e")"
done
printf '],'

printf '"change_set":[%s],' "$(list_changes "$base")"
printf '"binary":[%s],' "$(list_binary)"

if [ -z "$since_arg" ]; then
    printf '"since":null'
else
    since_tree=$(git rev-parse --verify --quiet "$since_arg^{tree}" 2>/dev/null) || since_tree=""
    printf '"since":{"ref":"%s",' "$(json_escape "$since_arg")"
    if [ -n "$since_tree" ]; then
        printf '"valid":true,"changed":[%s]}' "$(list_changes "$since_tree")"
    else
        printf '"valid":false,"changed":[]}'
    fi
fi
printf '}\n'
