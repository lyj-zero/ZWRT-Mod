#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 3 || $1 != prune-family ]]; then
	echo "usage: cache.sh prune-family <key-prefix> <keep-key>" >&2
	exit 2
fi

: "${GITHUB_REPOSITORY:?}"
: "${GITHUB_REF:?}"
: "${GH_TOKEN:?}"

key_prefix=$2
keep_key=$3
[[ -n "$key_prefix" && -n "$keep_key" ]] || exit 2

entries=$(gh api --paginate --method GET \
	"repos/$GITHUB_REPOSITORY/actions/caches" \
	-f "ref=$GITHUB_REF" \
	-F per_page=100 \
	--jq '.actions_caches[] | [.id, .key] | @tsv')

cache_ids=()
keep_found=false
while IFS=$'\t' read -r cache_id cache_key; do
	[[ -n "$cache_id" ]] || continue
	if [[ "$cache_key" == "$keep_key" ]]; then
		keep_found=true
	elif [[ "$cache_key" == "$key_prefix"* ]]; then
		cache_ids+=("$cache_id")
	fi
done <<< "$entries"

[[ "$keep_found" == true ]] || {
	echo "::error::New cache key '$keep_key' was not found; keeping previous cache entries"
	exit 1
}

for cache_id in "${cache_ids[@]}"; do
	gh api --method DELETE "repos/$GITHUB_REPOSITORY/actions/caches/$cache_id" >/dev/null
done
