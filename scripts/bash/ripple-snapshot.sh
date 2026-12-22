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
# If anything git is asked to do fails, the script fails; it does not guess.
#
# The snapshot is what `git add -A` would stage: ignored files are left out,
# files marked assume-unchanged or skip-worktree keep their indexed content,
# and a submodule is recorded as the commit it has checked out.
#
# Usage:
#   ripple-snapshot.sh [--base <ref>] [--since <tree-ish>]
#                      [--feature-dir <dir>] [--exclude <path>]...
#
#   --base <ref>         Compare against <ref> instead of the detected base branch
#   --since <tree-ish>   Also list what changed since an earlier snapshot
#                        (a "snapshot" value from a previous run, or a commit)
#   --feature-dir <dir>  Spec Kit feature directory — excluded from every listing.
#                        Absolute, or relative to the repository root
#   --exclude <path>     Extra repo-relative path to exclude (repeatable)
#
#   A path that names the repository root, or climbs out of it, is refused:
#   excluding the root would report "nothing changed" for any change.
#   --json               Accepted for symmetry with Spec Kit scripts; output is
#                        always JSON
#
# Exit codes: 0 ok · 1 usage · 2 no baseline · 3 not a git repository ·
#             4 git could not snapshot or diff the working tree
#
# Output:
#   {
#     "repo_root": "...", "branch": "...", "head": "<sha>",
#     "base_ref": "origin/main", "base": "<sha>",
#     "snapshot": "<tree sha>",
#     "excluded": [".specify", "specs/001-x"],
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

# JSON string body. Backslash, quote and every control character are escaped,
# so any path git can report survives the round trip.
json_escape() {
    local s=$1 code char
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    if [[ $s == *[[:cntrl:]]* ]]; then
        s=${s//$'\n'/\\n}
        s=${s//$'\r'/\\r}
        s=${s//$'\t'/\\t}
        for code in 1 2 3 4 5 6 7 8 11 12 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31; do
            printf -v char "\\$(printf '%03o' "$code")"
            s=${s//"$char"/$(printf '\\u%04x' "$code")}
        done
    fi
    printf '%s' "$s"
}

# Normalizes a repo-relative path given to <option>. The repository root (which
# would exclude everything) and anything outside the repository are refused.
exclude_path() {
    local option=$1 given=$2 path=$2
    while [ "${path%/}" != "$path" ]; do path=${path%/}; done
    while [ "${path#./}" != "$path" ]; do path=${path#./}; done
    case $path in
        ''|.) die "$option names the repository root, which would hide every change: '$given'" ;;
        ..|../*|*/..|*/../*) die "$option is outside the repository: $given" ;;
    esac
    printf '%s' "$path"
}

repo_root=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git repository" 3
cd "$repo_root" || die "cannot enter $repo_root" 3

head=$(git rev-parse --verify --quiet 'HEAD^{commit}') || die "the repository has no commits yet" 2

branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)
if [ -z "$branch" ] || [ "$branch" = "HEAD" ]; then
    branch=$(git rev-parse --short HEAD)
fi

# --- excludes ----------------------------------------------------------------
checked=(".specify")
for e in "${excludes[@]:1}"; do
    e=$(exclude_path --exclude "$e") || exit 1
    checked+=("$e")
done
excludes=("${checked[@]}")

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
    feature_dir=$(exclude_path --feature-dir "$feature_dir") || exit 1
    excludes+=("$feature_dir")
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
# changed are re-hashed. core.splitIndex is switched off for the copy: with it
# on, git would drop a new shared-index file into the real .git directory.
tmpdir=$(mktemp -d 2>/dev/null || mktemp -d -t ripple-snapshot) || die "cannot create a temporary directory" 4
trap 'rm -rf "$tmpdir"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

real_index=$(git rev-parse --git-path index)
[ -f "$real_index" ] && cp "$real_index" "$tmpdir/index"
GIT_INDEX_FILE="$tmpdir/index" git -c core.splitIndex=false add -A -- . >/dev/null 2>"$tmpdir/err" \
    || die "could not snapshot the working tree: $(cat "$tmpdir/err")" 4
snapshot=$(GIT_INDEX_FILE="$tmpdir/index" git -c core.splitIndex=false write-tree 2>"$tmpdir/err") \
    || die "could not snapshot the working tree: $(cat "$tmpdir/err")" 4

# --- listings ----------------------------------------------------------------
# Each listing runs git into a file first and checks its exit status, so a git
# failure can never be read as "nothing changed".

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

# JSON array body for "everything in the snapshot that differs from <from>".
# Tree-to-tree, so untracked files are included.
list_changes() {
    git diff --name-status -z -M -C "$1" "$snapshot" -- "${pathspec[@]}" >"$tmpdir/out" 2>"$tmpdir/err" || return 1
    emit_changes <"$tmpdir/out"
}

list_binary() {
    local first=1 record
    git diff --numstat -z --no-renames "$base" "$snapshot" -- "${pathspec[@]}" >"$tmpdir/out" 2>"$tmpdir/err" || return 1
    while IFS= read -r -d '' record; do
        case $record in
            $'-\t-\t'*)
                if [ "$first" -eq 1 ]; then first=0; else printf ','; fi
                printf '"%s"' "$(json_escape "${record#$'-\t-\t'}")"
                ;;
        esac
    done <"$tmpdir/out"
    return 0
}

change_set=$(list_changes "$base") || die "git could not diff $base against the snapshot: $(cat "$tmpdir/err")" 4
binary=$(list_binary) || die "git could not diff $base against the snapshot: $(cat "$tmpdir/err")" 4

since_json="null"
if [ -n "$since_arg" ]; then
    since_tree=$(git rev-parse --verify --quiet "$since_arg^{tree}" 2>/dev/null) || since_tree=""
    if [ -n "$since_tree" ]; then
        changed=$(list_changes "$since_tree") || die "git could not diff $since_arg against the snapshot: $(cat "$tmpdir/err")" 4
        since_json=$(printf '{"ref":"%s","valid":true,"changed":[%s]}' "$(json_escape "$since_arg")" "$changed")
    else
        since_json=$(printf '{"ref":"%s","valid":false,"changed":[]}' "$(json_escape "$since_arg")")
    fi
fi

excluded=""
for e in "${excludes[@]}"; do
    excluded="$excluded${excluded:+,}\"$(json_escape "$e")\""
done

# --- output ------------------------------------------------------------------
printf '{"repo_root":"%s","branch":"%s","head":"%s","base_ref":"%s","base":"%s","snapshot":"%s","excluded":[%s],"change_set":[%s],"binary":[%s],"since":%s}\n' \
    "$(json_escape "$repo_root")" "$(json_escape "$branch")" "$head" \
    "$(json_escape "$base_ref")" "$base" "$snapshot" \
    "$excluded" "$change_set" "$binary" "$since_json"
