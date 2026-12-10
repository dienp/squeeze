#!/bin/zsh
# Builds an unsigned Squeeze IPA and publishes it as a GitHub release, with the
# sideloading source (source.json) attached. Sideloading apps that have the source
# added see the new version and offer the update; Squeeze checks the same file.
#
# usage: scripts/release.sh 1.1.0 [--notes "What changed"] [--dry-run]
#
# --dry-run builds the IPA and source.json into build/release and publishes nothing.
set -euo pipefail

cd "${0:A:h}/.."
version="${1:-}"
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "usage: scripts/release.sh VERSION [--notes TEXT] [--dry-run]" >&2; exit 64; }
shift
notes=""
dry_run=false
while (( $# )); do
  case "$1" in
    --notes) notes="$2"; shift 2 ;;
    --dry-run) dry_run=true; shift ;;
    *) echo "Unknown option: $1" >&2; exit 64 ;;
  esac
done

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
repo=$(gh repo view --json nameWithOwner -q .nameWithOwner)
tag="v$version"
build=$(git rev-list --count HEAD)
out="build/release"
rm -rf "$out" && mkdir -p "$out"

if ! $dry_run; then
  [[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
  [[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || { echo "Release from main." >&2; exit 1; }
  git fetch -q origin main
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "Push main first, so the release matches GitHub." >&2; exit 1; }
  if gh release view "$tag" >/dev/null 2>&1; then echo "$tag is already released." >&2; exit 1; fi
fi

echo "Building Squeeze $version ($build)…"
xcodebuild archive -quiet \
  -project Squeeze.xcodeproj -scheme Squeeze -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$out/Squeeze.xcarchive" -derivedDataPath "$out/dd" \
  MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""

app="$out/Squeeze.xcarchive/Products/Applications/Squeeze.app"
mkdir -p "$out/ipa/Payload"
cp -R "$app" "$out/ipa/Payload/"

# Xcode stores the app's icon files in Apple's own PNG variant (CgBI) and only at @2x.
# Sideloading apps read these files to show the app, and several can't decode CgBI, so
# they show no icon. Write standard PNGs, with the @3x size too. The IPA is unsigned, so
# changing files here breaks nothing; the sideloading app signs it as it is.
icon_source="Squeeze/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
bundle="$out/ipa/Payload/Squeeze.app"
for spec in "AppIcon60x60@2x.png 120" "AppIcon60x60@3x.png 180" "AppIcon76x76@2x~ipad.png 152"; do
  name=${spec% *}; size=${spec#* }
  sips -s format png -z "$size" "$size" "$icon_source" --out "$bundle/$name" >/dev/null
done
(cd "$out/ipa" && zip -qry ../Squeeze.ipa Payload)

[[ -n "$notes" ]] || notes="Squeeze $version"
print -r -- "$notes" > "$out/notes.txt"
# Carry earlier versions over from the current source, if there is one.
curl -fsSL "https://github.com/$repo/releases/latest/download/source.json" -o "$out/previous.json" 2>/dev/null || rm -f "$out/previous.json"
python3 -I scripts/make_source.py "$app" "$out/Squeeze.ipa" "$version" "$build" \
  "https://github.com/$repo/releases/download/$tag/Squeeze.ipa" "$repo" "$out/notes.txt" "$out/previous.json" > "$out/source.json"

echo "IPA: $out/Squeeze.ipa ($(du -h "$out/Squeeze.ipa" | cut -f1))"
if $dry_run; then
  echo "Dry run: nothing published. Source: $out/source.json"
  exit 0
fi

gh release create "$tag" "$out/Squeeze.ipa" "$out/source.json" \
  --target "$(git rev-parse HEAD)" --title "Squeeze $version" --notes-file "$out/notes.txt" --latest
echo "Released $tag."
echo "Source for sideloading apps: https://github.com/$repo/releases/latest/download/source.json"
