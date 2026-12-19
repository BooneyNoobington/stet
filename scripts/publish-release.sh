#!/bin/bash
# Puts the release that scripts/release.sh built on GitHub, with gh (docs/RELEASING.md).
#
#   scripts/publish-release.sh check      only checks what's in build/release
#   scripts/publish-release.sh draft      checks it and saves it as a draft (nobody else sees it)
#   scripts/publish-release.sh publish    publishes the draft, after asking; --yes doesn't ask
#   scripts/publish-release.sh feed       does the newest release reach the installed copies?
#
# The release notes come from docs/releases/<version>.md; the checksums are added below them.
# Nothing goes out if a file is missing, isn't signed and notarized, or doesn't fit the others:
# 1.1.0 was published without appcast.xml, and no installed copy found an update any more.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

REPO="BooneyNoobington/stet"
OUT="build/release"
APP="$OUT/Zadur.app"
LATEST="https://github.com/$REPO/releases/latest/download/appcast.xml"

fail() { echo "✗ $*" >&2; exit 1; }
ok() { echo "✓ $*"; }
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }
feed() { sed -n "s|.*<sparkle:$2>\(.*\)</sparkle:$2>.*|\1|p" "$1"; }
attribute() { sed -n "s|.*<enclosure.* $2=\"\([^\"]*\)\".*|\1|p" "$1"; }

# What installed copies find when they look for an update.
check_feed() {
  local expected="${1:-}" file url length found
  file="$(mktemp)"
  for _ in 1 2 3 4 5 6; do  # GitHub can take a moment
    if curl -fsSL "$LATEST" -o "$file" && [[ -z "$expected" || "$(feed "$file" shortVersionString)" == "$expected" ]]; then found=1; break; fi
    [[ -n "$expected" ]] || break
    sleep 5
  done
  [[ -n "${found:-}" ]] || fail "No update feed${expected:+ for $expected} at $LATEST: installed copies find no update."
  url="$(sed -n 's|.*<enclosure url="\([^"]*\)".*|\1|p' "$file")"
  length="$(curl -fsSLI "$url" | tr -d '\r' | awk 'tolower($1)=="content-length:"{n=$2} END{print n}')" || fail "The feed names $url, which isn't there."
  [[ "$length" == "$(attribute "$file" length)" ]] || fail "$url has $length bytes, the feed says $(attribute "$file" length): Sparkle would refuse it."
  ok "Installed copies find Zadur $(feed "$file" shortVersionString) (build $(feed "$file" version)), and its ZIP is there"
  rm -f "$file"
}

if [[ "${1:-}" == "feed" ]]; then check_feed; exit; fi
case "${1:-}" in check|draft|publish) ;; *) sed -n '2,8s/^# \{0,1\}//p' "$0"; exit 1 ;; esac

# ---------------------------------------------------------------------------- the build

[[ -d "$APP" ]] || fail "No release in $OUT: run scripts/release.sh first."
VERSION="$(plist "$APP" CFBundleShortVersionString)"
BUILD="$(plist "$APP" CFBundleVersion)"
TAG="v$VERSION"
NAME="Zadur-$VERSION"
DMG="$OUT/$NAME.dmg"; ZIP="$OUT/$NAME.zip"; FEED="$OUT/appcast.xml"; SUMS="$OUT/$NAME.sha256"
NOTES="docs/releases/$VERSION.md"
echo "▸ Zadur $VERSION (build $BUILD)"

for file in "$DMG" "$ZIP" "$FEED" "$SUMS"; do [[ -s "$file" ]] || fail "$file is missing."; done
[[ -s "$NOTES" ]] || fail "No release notes: write $NOTES."
[[ -s "$OUT/commit" ]] || fail "The build matches no commit (it was made with uncommitted changes): commit, then run scripts/release.sh."
COMMIT="$(cat "$OUT/commit")"
[[ "$BUILD" == "$(git rev-list --count "$COMMIT")" ]] || fail "Build $BUILD isn't commit ${COMMIT:0:7}."
(cd "$OUT" && shasum -a 256 --check --status "$NAME.sha256") || fail "The checksums in $SUMS don't fit the files."
ok "Every file is there, with the right checksums, built from ${COMMIT:0:7}"

# As a writer's Mac will judge it, also the copy inside the ZIP, which updates use.
UNZIPPED="$(mktemp -d)"
trap 'rm -rf "$UNZIPPED"' EXIT
ditto -x -k "$ZIP" "$UNZIPPED"
for app in "$APP" "$UNZIPPED/Zadur.app"; do
  codesign --verify --deep --strict "$app" || fail "$app: the signature is broken."
  # (Read whole first: with pipefail, grep -q ending early would count as a failure.)
  signature="$(codesign -dvv "$app" 2>&1)"
  grep -q "^Authority=Developer ID Application" <<< "$signature" || fail "$app isn't signed with the Developer ID: run scripts/release.sh with ZADUR_SIGN_IDENTITY and ZADUR_NOTARY_PROFILE."
  xcrun stapler validate -q "$app" || fail "$app isn't notarized."
  spctl --assess --type execute "$app" || fail "macOS would block $app."
  [[ "$(plist "$app" CFBundleVersion)" == "$BUILD" ]] || fail "$app is another build."
done
xcrun stapler validate -q "$DMG" || fail "$DMG isn't notarized."
spctl --assess --type open --context context:primary-signature "$DMG" || fail "macOS would block $DMG."
ok "Signed, notarized, and macOS opens it without a warning"

[[ "$(feed "$FEED" shortVersionString)" == "$VERSION" && "$(feed "$FEED" version)" == "$BUILD" ]] || fail "$FEED is for another build: run scripts/appcast.sh."
grep -q "url=\"https://github.com/$REPO/releases/download/$TAG/$NAME.zip\"" "$FEED" || fail "$FEED names another address."
[[ "$(attribute "$FEED" length)" == "$(stat -f %z "$ZIP")" ]] || fail "$FEED is for another ZIP: run scripts/appcast.sh."
# With the public key the app itself carries, as Sparkle does.
/usr/bin/xcrun swift - "$ZIP" "$(attribute "$FEED" 'sparkle:edSignature')" "$(plist "$APP" SUPublicEDKey)" <<'SWIFT' || fail "The update's signature in $FEED is wrong: run scripts/appcast.sh."
import CryptoKit
import Foundation
let arguments = CommandLine.arguments.suffix(3).map { $0 }
guard let zip = FileManager.default.contents(atPath: arguments[0]), let signature = Data(base64Encoded: arguments[1]),
      let raw = Data(base64Encoded: arguments[2]), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
      key.isValidSignature(signature, for: zip) else { exit(1) }
SWIFT
ok "The update feed fits the ZIP, and installed copies will accept its signature"

if [[ "$1" == "check" ]]; then exit; fi

# ---------------------------------------------------------------------------- GitHub

command -v gh > /dev/null || fail "gh is missing: brew install gh, then gh auth login."
on_main="$(gh api "repos/$REPO/compare/main...$COMMIT" --jq .status 2>/dev/null || true)"
[[ "$on_main" == "identical" || "$on_main" == "behind" ]] || fail "${COMMIT:0:7} isn't on GitHub's main yet: git push origin main."
tests="$(gh run list --repo "$REPO" --workflow Tests --commit "$COMMIT" --limit 1 --json status,conclusion --jq '.[0] | .status + " " + .conclusion')"
[[ "$tests" == "completed success" ]] || fail "GitHub's tests for ${COMMIT:0:7} haven't passed (${tests:-none found})."
ok "The commit is on GitHub and its tests passed"

state() { gh release list --repo "$REPO" --limit 100 --json tagName,isDraft --jq ".[] | select(.tagName == \"$TAG\") | if .isDraft then \"draft\" else \"published\" end"; }
STATE="$(state)"
[[ "$STATE" != "published" ]] || fail "$VERSION is published already. Installed copies may have it: make a new version instead of changing it."

# GitHub's own checksums of the draft's files against ours.
check_draft() {
  local remote file
  remote="$(gh release view "$TAG" --repo "$REPO" --json assets --jq '.assets[] | .name + " " + .digest')"
  for file in "$DMG" "$ZIP" "$FEED"; do
    grep -qxF "$(basename "$file") sha256:$(shasum -a 256 "$file" | cut -d' ' -f1)" <<< "$remote" || fail "$(basename "$file") is missing in the draft or differs: scripts/publish-release.sh draft."
  done
  [[ "$(wc -l <<< "$remote" | tr -d ' ')" == 3 ]] || fail "The draft has files that don't belong there."
  [[ "$(gh release view "$TAG" --repo "$REPO" --json targetCommitish --jq .targetCommitish)" == "$COMMIT" ]] || fail "The draft is for another commit: scripts/publish-release.sh draft."
}

if [[ "$1" == "draft" ]]; then
  body="$(mktemp)"
  { cat "$NOTES"; printf '\n---\n\nPrüfsummen (SHA-256):\n\n```\n'; cat "$SUMS"; printf '```\n'; } > "$body"
  if [[ "$STATE" == "draft" ]]; then
    echo "▸ Renewing the draft"
    gh release edit "$TAG" --repo "$REPO" --draft --target "$COMMIT" --title "Zadur $VERSION" --notes-file "$body" > /dev/null
  else
    echo "▸ Saving the draft"
    gh release create "$TAG" --repo "$REPO" --draft --target "$COMMIT" --title "Zadur $VERSION" --notes-file "$body" > /dev/null
  fi
  rm -f "$body"
  gh release upload "$TAG" "$DMG" "$ZIP" "$FEED" --repo "$REPO" --clobber
  check_draft
  ok "The draft has all three files, unchanged. Only you can see it: $(gh release view "$TAG" --repo "$REPO" --json url --jq .url)"
  echo "  To publish it: scripts/publish-release.sh publish"
  exit
fi

[[ "$STATE" == "draft" ]] || fail "No draft for $VERSION: scripts/publish-release.sh draft."
check_draft
ok "The draft is complete"
if [[ "${2:-}" != "--yes" ]]; then
  read -r -p "Publish Zadur $VERSION for everyone? Installed copies will offer it. Type $VERSION: " answer
  [[ "$answer" == "$VERSION" ]] || fail "Not published."
fi
# Publishing also makes the tag, at the commit the release was built from.
gh release edit "$TAG" --repo "$REPO" --draft=false --prerelease=false --latest > /dev/null
ok "Published: https://github.com/$REPO/releases/tag/$TAG"
check_feed "$VERSION"
