#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=13.0
mkdir -p dist
if [[ -e dist/Matoi.app || -L dist/Matoi.app ]]; then
    echo "Move the previous dist/Matoi.app aside before rebuilding." >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Positive list. No package plugins, dependency resolution, shell, helper or installer.
sources=(Sources/UpdateSources/{AppStoreResolver,BoundedFile,MatoiCatalog,ElectronResolver,HomebrewResolver,HTTPFetching,MajorUpgrade,Models,RealStateTripwire,SparkleResolver,UpdateChecker,UserCatalogue,VersionComparator}.swift)
inventory=(Sources/PatchedClient/{InstalledVendorMetadata,LocalInstalledIcon,LocalInventoryObservation,LocalApplicationInventory}.swift)
compiler=(xcrun swiftc -target "$(uname -m)-apple-macosx$MACOSX_DEPLOYMENT_TARGET" -swift-version 6 -D MATOI -parse-as-library)
"${compiler[@]}" -O -whole-module-optimization -emit-library -static -module-name UpdateSources \
    -emit-module-path "$tmp/UpdateSources.swiftmodule" "${sources[@]}" -o "$tmp/libUpdateSources.a"

compile_app=("${compiler[@]}" -I "$tmp" -L "$tmp" -lUpdateSources)
"${compile_app[@]}" Tests/MatoiNetworkChecks.swift -o "$tmp/network-checks"
"$tmp/network-checks"
"${compile_app[@]}" "${inventory[@]}" Matoi/Model.swift Tests/MatoiChecks.swift -o "$tmp/checks"
"$tmp/checks"
"${compiler[@]}" "${sources[@]}" Tests/MatoiCatalogChecks.swift -o "$tmp/catalog-checks"
"$tmp/catalog-checks" Matoi/catalog.signed
echo "Offline checks passed."

app="$tmp/Matoi.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
"${compile_app[@]}" -O -whole-module-optimization -Xlinker -dead_strip \
    "${inventory[@]}" Matoi/Model.swift Matoi/App.swift -o "$app/Contents/MacOS/Matoi"
# Guard the shipped executable as well as the source list.
nm "$app/Contents/MacOS/Matoi" > "$tmp/symbols"
if grep -Eq 'UpdateInstaller|PatchedHelper|CuratedCatalogueProvider|VendorPackages|SMAppService|AuthorizationCreate|NSTask' "$tmp/symbols"; then
    echo "Unexpected installation, helper or remote catalogue symbols." >&2
    exit 1
fi
if strings "$app/Contents/MacOS/Matoi" | grep -Fx 'https://formulae.brew.sh/api/cask/' >/dev/null; then
    echo "Unexpected per-app Cask endpoint." >&2
    exit 1
fi
cp Matoi/Info.plist "$app/Contents/"
cp Matoi/catalog.signed Matoi/Catalog-LICENSE "$app/Contents/Resources/"
cp LICENSE NOTICE "$app/Contents/Resources/"
cp ThirdParty/Installomator/LICENSE "$app/Contents/Resources/Installomator-LICENSE"
mkdir "$tmp/Matoi.iconset"
xcrun swift Matoi/Icon.swift "$tmp/Matoi.iconset"
iconutil -c icns "$tmp/Matoi.iconset" -o "$app/Contents/Resources/Matoi.icns"
codesign --force --sign - --options runtime --entitlements Matoi/Matoi.entitlements "$app"
codesign --verify --strict "$app"
codesign -d --entitlements - --xml "$app" > "$tmp/signed.plist"
xcrun swift Tests/MatoiEntitlements.swift "$tmp/signed.plist"
mv "$app" dist/Matoi.app
echo "Built dist/Matoi.app"
