#!/bin/bash
# Writes index.json: the newest $KEEP releases of every engine in engines/, newest first, in
# the shape of GitHub's releases API (tag_name, published_at, html_url, prerelease, draft,
# assets with name, size and digest). Juiced reads this one file instead of the releases
# API, whose first page would hold only the busiest engines.
#
#   index.sh <owner/repo> <output>
set -euo pipefail

repo=$1
out=$2
keep=${KEEP:-5}

engines=$(for config in engines/*.json; do basename "$config" .json; done | jq -R . | jq -s .)
gh api --paginate "repos/$repo/releases?per_page=100" --jq \
    '.[] | select(.draft | not) | {tag_name, published_at, html_url, prerelease, draft, assets: [.assets[] | {name, size, digest}]}' \
    | jq -s --argjson engines "$engines" --argjson keep "$keep" '
        [ $engines[] as $engine
          | [ .[] | select(.tag_name | startswith($engine + "-")) ]
          | sort_by(.published_at) | reverse | .[:$keep] ]
        | add // [] | sort_by(.published_at) | reverse' >"$out"
jq -r '"\(length) releases indexed"' "$out"
