#!/bin/bash
# Runs on the Mac: archives MatPhoto, signs it (automatic signing through the App Store Connect API key, no certificate by hand) and uploads it to TestFlight.
# Needs once:
#   - the Apple Developer Program, the app "MatPhoto" (info.schmoldt.matphoto) in App Store Connect
#   - an API key of App Store Connect (Users and Access → Integrations → Keys, role Admin or App Manager) in ~/.appstoreconnect/AuthKey_<KEYID>.p8
#   - ~/.appstoreconnect/matmobile.env with ASC_KEY_ID, ASC_ISSUER_ID, TEAM_ID
# BUILD_NUMBER sets the build (default: the time, always rising).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

# shellcheck disable=SC1090
source ~/.appstoreconnect/matmobile.env
key=~/.appstoreconnect/AuthKey_${ASC_KEY_ID}.p8
[ -f "$key" ] || { echo "missing $key" >&2; exit 1; }
build=${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}

icon=Apps/MatPhoto/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
[ -f "$icon" ] || { echo "$icon is missing: it is ThixPhoto's branding/png/thixphoto-ios-1024.png (the mark of the photo family)" >&2; exit 1; }
xcodegen generate --quiet

auth=(-allowProvisioningUpdates -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
rm -rf build/MatPhoto.xcarchive build/export
xcodebuild archive -project MatMobile.xcodeproj -scheme MatPhoto -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/MatPhoto.xcarchive DEVELOPMENT_TEAM="$TEAM_ID" CURRENT_PROJECT_VERSION="$build" "${auth[@]}" | tail -5

sed "s/TEAM_ID/$TEAM_ID/" scripts/ExportOptions.plist > build/ExportOptions.plist
xcodebuild -exportArchive -archivePath build/MatPhoto.xcarchive -exportOptionsPlist build/ExportOptions.plist -exportPath build/export "${auth[@]}" | tail -5
echo "uploaded build $build to TestFlight"
