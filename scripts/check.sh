#!/bin/bash
# Checks definitions the way a pull request is checked (CONTRIBUTING.md, step 4):
#   - every definition must load and pass validation;
#   - one marked community or verified must also pass with its fixtures (re-encoded byte for byte);
#   - with --screenshots <folder>, its editor is drawn there too.
#
#   scripts/check.sh [--screenshots <folder>] [<definition.yaml> ...]   (none: every definition)
#
# Writes a summary in Markdown to summary.md (and to the job's summary on GitHub). Exit status 0 when
# everything passes.

set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
shots=""
if [[ "${1:-}" == "--screenshots" ]]; then
    shots="$2"
    shift 2
fi
defs=("$@")
if [[ ${#defs[@]} -eq 0 ]]; then
    defs=(*/*.yaml)
fi

tools="$(scripts/get-tools.sh)" || { echo "check: couldn't get the definition tools" >&2; exit 2; }
validate="$tools/patchscribe-validate"
screenshots="$tools/patchscribe-screenshots"

empty="$(mktemp -d)"
trap 'rmdir "$empty"' EXIT

summary="$root/summary.md"
{
    echo "## Definitions"
    echo
    echo "| Definition | Status | Loads | Captures re-encode | Result |"
    echo "|---|---|---|---|---|"
} > "$summary"

failed=0
for def in "${defs[@]}"; do
    if [[ ! -f "$def" ]]; then
        echo "| \`$def\` | | | | removed |" >> "$summary"
        continue
    fi
    status="$(sed -n 's/^status:[[:space:]]*\([a-z]*\).*/\1/p' "$def" | head -1)"
    # Its own captures only: given none, the validator would also look in fixtures/ itself, which
    # here holds every model's folder.
    fixtures="$(dirname "$def")/fixtures/$(basename "$def" .yaml)"
    [[ -d "$fixtures" ]] || fixtures="$empty"
    output="$("$validate" "$def" "$fixtures" 2>&1)"
    code=$?
    echo "$output"
    echo
    loads=no
    grep -q '^  \[x\] 1\. ' <<< "$output" && loads=yes
    usable=no
    [[ $code -eq 0 ]] && usable=yes
    result=pass
    if [[ $loads != yes ]]; then
        result="**fails: doesn't load**"
    elif [[ $usable != yes && ( "$status" == community || "$status" == verified ) ]]; then
        result="**fails: $status needs its captures to pass**"
    elif [[ $usable != yes ]]; then
        result="pass (experimental: captures not proven yet)"
    fi
    [[ $result == pass* ]] || failed=1
    echo "| \`$def\` | ${status:-none} | $loads | $usable | $result |" >> "$summary"

    if [[ -n "$shots" && $loads == yes ]]; then
        if ! "$screenshots" --out "$shots" "$def" > /dev/null; then
            echo "check: $def: the editor couldn't be drawn" >&2
            failed=1
        fi
    fi
done

if [[ -n "$shots" && -d "$shots" ]]; then
    {
        echo
        echo "## Editor images"
        echo
        for dir in "$shots"/*/; do
            echo "- \`$(basename "$dir")\`: $(ls "$dir" | wc -l | tr -d ' ') images"
        done
    } >> "$summary"
fi

[[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && cat "$summary" >> "$GITHUB_STEP_SUMMARY"
cat "$summary"
exit $failed
