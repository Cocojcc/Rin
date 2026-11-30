#!/bin/bash
# Points the Homebrew cask (github.com/Cocojcc/homebrew-tap) at a published release.
# Run it once the GitHub release has its disk image: scripts/update-cask.sh [version]
# Without a version it takes MARKETING_VERSION from project.yml.
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"/\1/p' project.yml)}"
dmg="Rin-${version}.dmg"

# The checksum GitHub computed for the uploaded disk image.
digest=$(gh release view "v${version}" -R Cocojcc/Rin --json assets \
    -q ".assets[] | select(.name == \"${dmg}\") | .digest")
sha="${digest#sha256:}"
if [ -z "$digest" ] || [ "$sha" = "$digest" ]; then
    echo "v${version} has no ${dmg} yet; publish the release first." >&2
    exit 1
fi
# When this Mac built it, the release must be the same file.
if [ -f "build/release/${dmg}" ]; then
    built=$(shasum -a 256 "build/release/${dmg}" | cut -d' ' -f1)
    if [ "$built" != "$sha" ]; then
        echo "build/release/${dmg} doesn't match the release (${built} vs ${sha})." >&2
        exit 1
    fi
fi

tap=$(mktemp -d)
trap 'rm -rf "$tap"' EXIT
gh repo clone Cocojcc/homebrew-tap "$tap" -- --quiet --depth 1
cask="$tap/Casks/rin.rb"
sed -i '' -e "s/^  version \".*\"/  version \"${version}\"/" -e "s/^  sha256 \".*\"/  sha256 \"${sha}\"/" "$cask"
if git -C "$tap" diff --quiet; then
    echo "The cask is already at ${version}."
    exit 0
fi
git -C "$tap" commit --quiet -am "rin ${version}"
git -C "$tap" push --quiet
echo "The cask is at ${version}: brew install --cask cocojcc/tap/rin"
