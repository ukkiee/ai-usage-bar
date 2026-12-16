#!/bin/bash
# Builds, signs and publishes release v<version> from this Mac.
#
#   scripts/release.sh <version> <private-key-file>     e.g. scripts/release.sh 1.3.0 <key>
#
# The disk image is built and signed in one run, so the signature vouches for
# bytes this Mac made. Never sign a disk image downloaded from a release or
# built by CI: whoever can change those bytes would get them signed
# (docs/adr/0009). CI builds no disk image.
#
# Stops before uploading anything when a check fails, and never replaces an
# existing release. The key file is only read by scripts/release-sign.swift;
# its path is not printed.
set -euo pipefail

fail() { echo "release: $*" >&2; exit 1; }

[ "$#" -eq 2 ] || { echo "usage: scripts/release.sh <version> <private-key-file>" >&2; exit 2; }
version="$1"
key="$2"

# The numbers ReleaseVersion accepts: one to three parts of one to nine ASCII digits.
LC_ALL=C
[[ "$version" =~ ^[0-9]{1,9}(\.[0-9]{1,9}){0,2}$ ]] || fail "the version is the dotted numbers alone, such as 1.3.0 (no \"v\")"
[ -f "$key" ] && [ -r "$key" ] || fail "the private key file does not read"
case "$key" in /*) ;; *) key="$PWD/$key" ;; esac
for tool in git gh swift hdiutil; do
    command -v "$tool" > /dev/null || fail "$tool is not installed"
done

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
tag="v$version"
# UpdatePackage.diskImageName(tag:) is the name the app looks for; SelfUpdateTests checks this line.
dmg_name="AI-Usage-Bar-$tag.dmg"

# 1. The build is exactly the tagged commit, here and on GitHub.
[ -z "$(git status --porcelain)" ] || fail "the work tree has changes or untracked files"
head="$(git rev-parse HEAD)"
here="$(git rev-parse -q --verify "refs/tags/$tag^{commit}")" || fail "there is no tag $tag here"
[ "$here" = "$head" ] || fail "HEAD is not the commit of $tag"
# All tags: a ref pattern would leave out the "^{}" line that names an
# annotated tag's commit.
listed="$(git ls-remote --tags origin)" || fail "could not list the tags on origin"
# An annotated tag is listed twice; the "^{}" line names its commit.
there="$(awk -v ref="refs/tags/$tag" '$2 == ref "^{}" { peeled = $1 } $2 == ref { plain = $1 } END { print (peeled != "" ? peeled : plain) }' <<< "$listed")"
[ -n "$there" ] || fail "origin has no tag $tag; push it first"
[ "$there" = "$head" ] || fail "$tag on origin is a different commit"
# Saves a build when the release is already there. gh release create below
# refuses an existing release too, so this is not the only guard.
if gh release view "$tag" > /dev/null 2>&1; then fail "release $tag already exists"; fi

work="$(mktemp -d "${TMPDIR:-/tmp}/ai-usage-bar-release.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# 2. The disk image.
stage="$work/stage"
VERSION="$version" scripts/bundle.sh "$stage"
ln -s /Applications "$stage/Applications"
dmg="$work/$dmg_name"
# hdiutil sometimes fails with "Resource busy"; a retry clears it.
for attempt in 1 2 3; do
    hdiutil create -volname "AI Usage Bar" -srcfolder "$stage" -format UDZO "$dmg" && break
    [ "$attempt" = 3 ] && fail "hdiutil could not make the disk image"
    rm -f "$dmg"
    sleep 5
done

# 3. The signature, checked the way the app checks it.
swift scripts/release-sign.swift sign "$key" "$dmg"
swift scripts/release-sign.swift verify "$dmg"

# 4. Publish. Fails rather than replaces when the release exists.
gh release create "$tag" "$dmg" "$dmg.sig" --verify-tag --title "$tag" --generate-notes
