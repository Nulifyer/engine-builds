#!/bin/bash
# Copies upstream release assets unmodified into the current directory.
#
#   copy-assets.sh <owner/repo> <tag> <regex>...
#
# For each regex, the assets that match it come from release <tag>. With EARLIER=1 they come
# from the newest release at or before <tag> that has one, so a component published on an
# earlier release (as Strata's are) still comes along. Each download is checked against the
# digest GitHub records for it.
set -euo pipefail

upstream=$1
tag=$2
shift 2

releases=$(gh api "repos/$upstream/releases?per_page=60" --jq \
    '[.[] | select(.draft | not) | {tag: .tag_name, assets: [.assets[] | {name, url: .browser_download_url, digest}]}]')
start=$(jq -r --arg tag "$tag" 'map(.tag) | index($tag) // empty' <<<"$releases")
[ -n "$start" ] || { echo "upstream release $tag is not among the newest 60" >&2; exit 1; }

for pattern in "$@"; do
    found=$(jq -c --argjson start "$start" --argjson end "$([ "${EARLIER:-0}" = 1 ] && echo null || echo "$((start + 1))")" \
        --arg pattern "$pattern" \
        '.[$start:$end] | map(.assets | map(select(.name | test($pattern)))) | map(select(length > 0)) | .[0] // empty' \
        <<<"$releases")
    [ -n "$found" ] || { echo "no upstream asset matches $pattern" >&2; exit 1; }
    jq -c '.[]' <<<"$found" | while read -r asset; do
        name=$(jq -r .name <<<"$asset")
        [[ "$name" =~ ^[A-Za-z0-9._+-]+$ ]] || { echo "unexpected asset name $name" >&2; exit 1; }
        curl --fail --location --retry 3 --silent --show-error -o "$name" "$(jq -r .url <<<"$asset")"
        digest=$(jq -r '.digest // empty' <<<"$asset")
        if [ -n "$digest" ]; then
            echo "${digest#sha256:}  $name" | sha256sum -c -
        else
            echo "$name: upstream records no digest"
        fi
    done
done
ls -l
