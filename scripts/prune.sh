#!/bin/bash
# Deletes releases that no Juiced release installs and that are not among the newest $KEEP of
# their engine. Lists them only, unless APPLY=1.
#
#   prune.sh <owner/repo> <juiced clone with tags>
set -euo pipefail

repo=$1
juiced=$2
keep=${KEEP:-5}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

gh api --paginate "repos/$repo/releases?per_page=100" --jq \
    '.[] | select(.draft | not) | {tag_name, published_at, bytes: ([.assets[].size] | add // 0)}' >"$work/releases"

versions=$(git -C "$juiced" tag -l 'v*')
[ "$(wc -l <<<"$versions")" -ge 20 ] || { echo "The Juiced clone has too few version tags." >&2; exit 1; }
jq -r .tag_name "$work/releases" >"$work/tags"
for version in $versions origin/HEAD; do
    git -C "$juiced" grep -hoFf "$work/tags" "$version" -- juiced/rewrite/service/src || [ $? = 1 ]
done | sort -u >"$work/pinned"
[ "$(wc -l <"$work/pinned")" -ge 15 ] || { echo "Too few pinned builds were found in Juiced." >&2; exit 1; }

engines=$(for config in engines/*.json; do basename "$config" .json; done | jq -R . | jq -s .)
jq -rs --argjson engines "$engines" --argjson keep "$keep" --rawfile pinned "$work/pinned" '
    ($pinned | split("\n")) as $pinned
    | [ .[] as $release
        | ($engines | map(select(. as $engine | $release.tag_name | startswith($engine + "-"))) | first) as $engine
        | select($engine != null) | $release + {engine: $engine} ]
    | group_by(.engine)
    | map(sort_by(.published_at) | reverse | .[$keep:]) | add // []
    | .[] | select(.tag_name as $tag | $pinned | index($tag) | not)
    | "\(.tag_name)\t\(.bytes)"' "$work/releases" >"$work/drop"

awk -F'\t' '{ bytes += $2 } END { printf "%d releases to delete, %.1f GB\n", NR, bytes / 1e9 }' "$work/drop"
while IFS=$'\t' read -r tag _; do
    echo "$tag"
    if [ "${APPLY:-}" = 1 ]; then
        gh release delete "$tag" --repo "$repo" --cleanup-tag --yes
    fi
done <"$work/drop"
