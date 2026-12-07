#!/bin/bash
# Fetch everything the source build needs and write it as an orig tarball plus
# two components, so dpkg-buildpackage builds offline:
#
#   lazyjira_<v>.orig.tar.gz         upstream's source, as a Go module
#   lazyjira_<v>.orig-vendor.tar.gz  every dependency, from "go mod vendor"
#   lazyjira_<v>.orig-go.tar.gz      the Go toolchain the build uses
#
# BUILT FROM SOURCE, NOT REPACKAGED, because upstream's 2.19.2 binary was built
# with Go 1.25.8 against x/net 0.55.0 and x/text 0.38.0, which carry 52
# published vulnerabilities between them, two of them HIGH. The scan in
# .forgejo/build-check refuses that, and rightly. The dependencies are raised by
# debian/patches/raise-x-net.patch; the standard library needs a newer Go than
# either Ubuntu series carries, so the toolchain is Go's own release.
#
# THE SOURCE, THE DEPENDENCIES AND THE TOOLCHAIN ARE ALL VERIFIED BY GO'S
# CHECKSUM DATABASE, sum.golang.org, which is an append-only public log - a
# much stronger check than a sum fetched from the same place as the file it
# covers. The toolchain is published there as the module golang.org/toolchain,
# which is how "go" itself switches versions. That is why the host running this
# needs a "go" (golang-go, in Build-Depends for that reason): any version from
# 1.21 on can fetch and verify a newer one.
#
# The vendor/ component is made from the PATCHED go.mod, so it matches what
# the build sees once dpkg-source has applied debian/patches.
set -euo pipefail

# Raise this when Go publishes a fix the scan asks for; it is independent of
# the lazyjira version.
GO_VERSION=1.27.4

version="${1:?usage: $0 <upstream-version>}"
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../.."
module="github.com/textfuel/lazyjira/v2"
work="$(mktemp -d)"
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT

export GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod"
export GOFLAGS=-modcacherw GOTOOLCHAIN="go${GO_VERSION}"
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
export SOURCE_DATE_EPOCH
SOURCE_DATE_EPOCH="$(dpkg-parsechangelog -l "$here/changelog" -STimestamp)"

# Reproducible archives, dated from debian/changelog rather than 1970.
pack() { # <directory under $work> <output>
    tar -C "$work" --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@$SOURCE_DATE_EPOCH" -cf - "$1" | gzip -n > "$2"
    echo "wrote $(basename "$2")" >&2
}
moddir() { # <module@version> -> its verified directory in the module cache
    go mod download -json "$1" | sed -n 's/^\t"Dir": "\(.*\)",$/\1/p'
}

mkdir -p "$here/upstream"
echo "fetching ${module}@v${version} and Go ${GO_VERSION}" >&2
src="lazyjira-${version}"
cp -r "$(moddir "${module}@v${version}")" "$work/$src"
cp -r "$(moddir "golang.org/toolchain@v0.0.1-go${GO_VERSION}.linux-amd64")" \
    "$work/go"
chmod -R u+w "$work/$src" "$work/go"
go mod download -json "${module}@v${version}" \
    "golang.org/toolchain@v0.0.1-go${GO_VERSION}.linux-amd64" |
    sed -n 's/^\t"\(Path\|Version\|Sum\)": "\(.*\)",$/\2/p' |
    paste - - - > "$here/upstream/go-sums"

echo "vendoring dependencies against the patched go.mod" >&2
cp -r "$work/$src" "$work/patched"
while read -r patch; do
    case "$patch" in ''|'#'*) continue ;; esac
    patch -d "$work/patched" -p1 --quiet < "$here/patches/$patch"
done < "$here/patches/series"
(cd "$work/patched" && go mod verify && go mod vendor && mv vendor "$work/vendor")

pack "$src" "$out/lazyjira_${version}.orig.tar.gz"
pack vendor "$out/lazyjira_${version}.orig-vendor.tar.gz"
pack go "$out/lazyjira_${version}.orig-go.tar.gz"
