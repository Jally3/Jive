#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"

fvm flutter build ios --release --no-codesign

app_path=build/ios/iphoneos/Runner.app
if [ ! -f "$app_path/Info.plist" ] || [ ! -x "$app_path/Runner" ]; then
  printf 'Missing built iOS app: %s\n' "$repo_root/$app_path" >&2
  exit 1
fi

output_dir="$repo_root/build/ios/ipa"
ipa_path="$output_dir/Jive-unsigned.ipa"
mkdir -p "$output_dir"
staging=$(mktemp -d "$output_dir/.unsigned-ipa.XXXXXX")
trap 'rm -rf "$staging"' EXIT
trap 'exit 1' HUP INT TERM

payload="$staging/Payload"
staged_app="$payload/Runner.app"
mkdir -p "$payload"
ditto --norsrc "$app_path" "$staged_app"

# Prebuilt frameworks can carry their own signatures even with --no-codesign.
find "$staged_app" -depth \
  \( -name '*.app' -o -name '*.appex' -o -name '*.framework' -o -name '*.dylib' \) \
  -exec sh -ec '
    for component do
      if codesign -d "$component" >/dev/null 2>&1; then
        codesign --remove-signature "$component"
      fi
    done
  ' sh {} +
find "$staged_app" \( -name '_CodeSignature' -o -name 'embedded.mobileprovision' \) \
  -prune -exec rm -rf '{}' +

ditto -c -k --norsrc --keepParent "$payload" "$staging/Jive-unsigned.ipa"
mv -f "$staging/Jive-unsigned.ipa" "$ipa_path"
printf 'Unsigned IPA: %s\n' "$ipa_path"
