#!/bin/bash
# Fetch everything the source build needs and write it as an orig tarball plus
# two components, so dpkg-buildpackage builds offline:
#
#   lazyjira_<v>.orig.tar.gz         upstream's source, as a Go module
#   lazyjira_<v>.orig-vendor.tar.gz  every dependency, from "go mod vendor"
#
# BUILT FROM SOURCE, NOT REPACKAGED, because upstream's 2.19.2 binary was built
# with Go 1.25.8 against x/net 0.55.0 and x/text 0.38.0, which carry 52
# published vulnerabilities between them, two of them HIGH. The scan in
# .forgejo/build-check refuses that, and rightly. The dependencies are raised by
# debian/patches/raise-x-net.patch; the standard library needs a newer Go than
# either Ubuntu series carries, so the toolchain is an apt package from this
# estate's own registry, built by the golang-toolchain repository, which
# carries 1.27.5 - the advisories against 1.27.4 having followed two days
# behind it.
#
# THE SOURCE AND THE DEPENDENCIES ARE VERIFIED BY GO'S CHECKSUM DATABASE,
# sum.golang.org, which is an append-only public log - a much stronger check
# than a sum fetched from the same place as the file it covers.
#
# THE TOOLCHAIN IS VERIFIED THE SAME WAY, SOMEWHERE ELSE. It used to be
# fetched here as the golang.org/toolchain module and checked against that
# same log. It is now an apt package from this estate's own registry, built by
# the golang-toolchain repository, which fetches that very module and checks
# it against that very log before packaging it. So the transparency log still
# covers these bytes; the verification happens once, there, instead of during
# every build here, and this build needs no network for it.
#
# AN EXTERNAL REPOSITORY WAS TRIED FIRST, which is the standing preference and
# was the right order. ppa:longsleep/golang-backports carried 1.27.4 for both
# series on 2026-12-09, against an archive on 1.27.1, and this package was
# converted to take it from there. Six advisories landed against 1.27.4 two
# days later - CVE-2026-97044, -97047, -97048, -97049, -97050 and -97053, all
# fixed in 1.27.5 - that PPA still carried 1.27.4 for every suite it serves,
# and nothing reachable from apt could build this package into something
# publishable. That is the whole argument for an in-house toolchain, and it
# took two days to make itself.
#
# WHAT IT COSTS, named here rather than discovered later: a Go security
# release now has to be packaged and published in golang-toolchain before this
# package can be rebuilt against it. A build-time fetch needed only a version
# bump in this file. The weekly build and debian/watch in that repository
# exist so the lag is a red run rather than silence.
#
# The vendor/ component is made from the PATCHED go.mod, so it matches what
# the build sees once dpkg-source has applied debian/patches.
set -euo pipefail

version="${1:?usage: $0 <upstream-version>}"
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../.."
module="github.com/textfuel/lazyjira/v2"
work="$(mktemp -d)"
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT

# WHICH GO, read from debian/control rather than written out here, so the
# toolchain is declared in one place only: apt installs what Build-Depends
# names, this uses what apt installed, and debian/rules reads the same line the
# same way. Ubuntu's versioned golang packages install outside PATH, under
# /usr/lib/go-<x.y>/bin, so the directory has to be named rather than found.
golang_pkg="$(grep -oE '\bgolang-1\.[0-9]+' "$here/control" | head -1 || true)"
if [ -z "$golang_pkg" ]; then
    echo "FATAL: debian/control's Build-Depends names no golang-1.<x>, so this" >&2
    echo "script cannot tell which toolchain apt was asked for." >&2
    exit 1
fi
GOROOT="/usr/lib/go-${golang_pkg#golang-}"
if [ ! -x "$GOROOT/bin/go" ]; then
    echo "FATAL: ${golang_pkg} is not installed - no ${GOROOT}/bin/go." >&2
    echo "Install this package's build dependencies first." >&2
    exit 1
fi
export GOROOT
export PATH="$GOROOT/bin:$PATH"
go version >&2

export GOPATH="$work/gopath" GOMODCACHE="$work/gopath/pkg/mod"
export GOFLAGS=-modcacherw GOTOOLCHAIN=local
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
echo "fetching ${module}@v${version}" >&2
src="lazyjira-${version}"
cp -r "$(moddir "${module}@v${version}")" "$work/$src"
chmod -R u+w "$work/$src"
go mod download -json "${module}@v${version}" |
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
