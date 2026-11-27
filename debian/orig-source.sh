#!/bin/bash
# Fetch the upstream tarball, verify it against upstream's published checksums,
# and put it where dpkg-buildpackage expects the orig tarball.
#
# THE TARBALL, NOT THE .deb, AND THAT IS THE WHOLE POINT OF THIS PACKAGE.
# Upstream publishes lazyjira_<version>_linux_amd64.deb beside the tarball, and
# mirroring it would be less work - but it contains one file, /usr/bin/lazyjira,
# with no copyright file, which Debian policy 12.5 requires of every package,
# and a Maintainer field holding a URL where an address belongs. The tarball
# carries the LICENSE, README and CHANGELOG that package omits, so this builds
# from it instead. See debian/control.
set -euo pipefail

version="${1:?usage: $0 <upstream-version>}"
here="$(cd "$(dirname "$0")" && pwd)"
target="lazyjira_linux_amd64.tar.gz"
sums="lazyjira_${version}_checksums.txt"
base="https://github.com/textfuel/lazyjira/releases/download/v${version}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cd "$work"
for asset in "$target" "$sums"; do
    echo "fetching $asset" >&2
    curl -fsSL -o "$asset" "${base}/${asset}"
done

echo "verifying against upstream's published checksums" >&2
grep -E " ${target}\$" "$sums" > wanted.sha256
sha256sum --check --strict wanted.sha256

cp wanted.sha256 "$here/upstream/checksums"
cp "$target" "$here/../../lazyjira_${version}.orig.tar.gz"
echo "wrote ../lazyjira_${version}.orig.tar.gz" >&2

echo "NOTE: debian/upstream/binary-sha256 is NOT updated by this script." >&2
echo "After unpacking the new orig, refresh it with:" >&2
echo "  sha256sum lazyjira > debian/upstream/binary-sha256" >&2
