#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/common.sh"

verify() {
    local expected="$1" file="$2" result
    result="$(/usr/bin/shasum -a 256 < "$file")"
    [[ "${result%% *}" == "$expected" ]]
}

while IFS='|' read -r component version archive sha256 url; do
    [[ -n "$component" && "$component" != \#* ]] || continue
    [[ "$url" == https://* && "$sha256" =~ ^[0-9a-f]{64}$ ]] || die "Invalid lock entry for $component"
    target="$cache/$archive"
    if [[ -f "$target" ]] && verify "$sha256" "$target"; then
        continue
    fi
    echo "Fetching $component $version"
    pending="$(mktemp "$cache/$archive.XXXXXXXX")"
    trap 'rm -f "$pending"' EXIT
    curl -q --proto '=https' --proto-redir '=https' -fLsS --retry 3 -o "$pending" "$url"
    verify "$sha256" "$pending" || die "SHA-256 mismatch for $archive"
    mv -f "$pending" "$target"
    trap - EXIT
done < "$lock"
