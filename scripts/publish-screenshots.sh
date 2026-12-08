#!/bin/bash
# Puts a pull request's editor images where its comment can show them, and writes that part of the
# comment. comment.yml runs it, from main's copy, with the images the check drew for the pull request.
#
#   scripts/publish-screenshots.sh <pull request number> <run id> <images folder> > images.md
#
# The images go on the `screenshots` branch, in pr-<number>/<run id>/<definition>/, kept as a single
# commit that's replaced each time, so the repository doesn't grow with them. The branch keeps the
# latest images of every open pull request, and of one closed in the last 30 days; older ones go.
#
# The images come from a pull request, so they're checked first: only PNG files, named the way the
# screenshot tool names them, a few MB each at most. Anything else is left out (and counted).
#
# Needs GH_TOKEN (contents: write) and REPO (owner/name). REMOTE overrides where the branch is pushed,
# for trying it on a scratch repository.

set -euo pipefail

pr="$1"
run="$2"
images="$(cd "$3" && pwd)"
[[ "$pr" =~ ^[0-9]+$ && "$run" =~ ^[0-9]+$ ]] || { echo "publish-screenshots: bad pull request or run" >&2; exit 2; }

branch=screenshots
remote="${REMOTE:-https://x-access-token:${GH_TOKEN}@github.com/${REPO}.git}"
raw="https://raw.githubusercontent.com/${REPO}/${branch}"
max_files=300
max_bytes=$((3 * 1024 * 1024))
keep_days=30

# The images worth publishing, as <definition>/<file> paths.
accepted=()
rejected=0
while IFS= read -r -d '' file; do
    path="${file#"$images"/}"
    size="$(wc -c < "$file" | tr -d ' ')"
    if [[ "$path" =~ ^[a-z0-9][a-z0-9._-]{0,99}/[a-z0-9][a-z0-9._-]{0,150}\.png$ && "$path" != *..* ]] \
        && (( size > 8 && size <= max_bytes )) \
        && [[ "$(head -c 8 "$file" | od -An -tx1 | tr -d ' \n')" == 89504e470d0a1a0a ]] \
        && (( ${#accepted[@]} < max_files )); then
        accepted+=("$path")
    else
        rejected=$((rejected + 1))
    fi
done < <(find "$images" -type f -print0 | sort -z)

if [[ ${#accepted[@]} -eq 0 ]]; then
    (( rejected == 0 )) || echo "_${rejected} files from the check weren't images the screenshot tool makes, so they aren't shown._"
    exit 0
fi

# Whether pr-<n> stays on the branch: open, or closed in the last 30 days.
keep() {
    local state closed
    state="$(gh api "repos/$REPO/pulls/$1" --jq '.state + " " + (.closed_at // "")' 2>/dev/null)" || return 1
    closed="${state#* }"
    [[ "${state%% *}" == open ]] && return 0
    [[ -n "$closed" ]] || return 1
    local when
    when="$(date -u -d "$closed" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$closed" +%s)"
    (( $(date -u +%s) - when < keep_days * 86400 ))
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git -C "$work" init -q
git -C "$work" config user.name "github-actions[bot]"
git -C "$work" config user.email "41898299+github-actions[bot]@users.noreply.github.com"

# Pushed with a lease on the commit it replaces, so two pull requests' runs at once can't drop each
# other's images: the loser fetches again and redoes it.
pushed=no
for attempt in 1 2 3 4 5; do
    rm -rf "$work/tree"
    mkdir "$work/tree"
    old=""
    if git -C "$work" fetch -q --depth 1 "$remote" "refs/heads/$branch" 2>/dev/null; then
        old="$(git -C "$work" rev-parse FETCH_HEAD)"
        git -C "$work" --work-tree="$work/tree" checkout -q "$old" -- . 2>/dev/null || true
    fi
    # Drop this pull request's earlier images, and those of pull requests no longer kept.
    for dir in "$work/tree"/pr-*/; do
        [[ -d "$dir" ]] || continue
        n="$(basename "$dir")"
        n="${n#pr-}"
        if [[ "$n" == "$pr" ]] || ! [[ "$n" =~ ^[0-9]+$ ]] || ! keep "$n"; then
            rm -rf "$dir"
        fi
    done
    for path in "${accepted[@]}"; do
        mkdir -p "$work/tree/pr-$pr/$run/$(dirname "$path")"
        cp "$images/$path" "$work/tree/pr-$pr/$run/$path"
    done
    cat > "$work/tree/README.md" <<'EOF'
# Editor images for pull requests

Drawn by the definition check and shown in each pull request's comment. This branch is replaced on
every run (one commit), keeping the latest images of each open pull request and of those closed in the
last 30 days. Don't base work on it.
EOF
    tree="$(git -C "$work" --work-tree="$work/tree" add -A . >/dev/null && git -C "$work" --work-tree="$work/tree" write-tree)"
    commit="$(git -C "$work" commit-tree "$tree" -m "Editor images for pull request #$pr (run $run)")"
    if git -C "$work" push -q --force-with-lease="refs/heads/$branch:$old" "$remote" "$commit:refs/heads/$branch" 2>/dev/null; then
        pushed=yes
        break
    fi
    rm -f "$work/.git/index"
    sleep $((attempt * 3))
done
if [[ $pushed != yes ]]; then
    echo "publish-screenshots: couldn't push the images" >&2
    exit 1
fi

# The comment's images, a section per definition: each image links to its full size.
definitions=()
while IFS= read -r d; do definitions+=("$d"); done < <(printf '%s\n' "${accepted[@]}" | cut -d/ -f1 | uniq)
for definition in "${definitions[@]}"; do
    count=0
    for path in "${accepted[@]}"; do [[ "${path%%/*}" == "$definition" ]] && count=$((count + 1)); done
    open=""
    (( ${#definitions[@]} <= 3 )) && open=" open"
    echo "<details$open><summary><code>$definition</code>: $count images</summary>"
    echo
    for path in "${accepted[@]}"; do
        [[ "${path%%/*}" == "$definition" ]] || continue
        url="$raw/pr-$pr/$run/$path"
        name="$(basename "$path" .png)"
        echo "<a href=\"$url\"><img src=\"$url\" width=\"410\" alt=\"$name\" title=\"$name\"></a>"
    done
    echo
    echo "</details>"
    echo
done
(( rejected == 0 )) || echo "_${rejected} files from the check weren't images the screenshot tool makes, so they aren't shown._"
