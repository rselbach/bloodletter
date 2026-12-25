#!/usr/bin/env bash
# Sign the built app and package the tagged release on a macOS Actions runner.
set -euo pipefail

: "${RUNNER_TEMP:?}" "${GITHUB_REF_NAME:?}" "${GITHUB_RUN_NUMBER:?}"
: "${MACOS_CERTIFICATE_P12_BASE64:?}" "${MACOS_CERTIFICATE_PASSWORD:?}"
: "${APPLE_TEAM_ID:?}"
: "${APPLE_ID:?}" "${APPLE_APP_SPECIFIC_PASSWORD:?}"

readonly version="${GITHUB_REF_NAME#v}"
readonly bundle_version="${version%%-*}"
readonly bundle="Blood Letter.app"
# Existing updaters require these exact asset names and ZIP root.
readonly filename="Bloodletter-${version}-macos-arm64.dmg"
readonly zip_bundle="Bloodletter.app"
readonly output="${RUNNER_TEMP}/release"
staging="$(mktemp -d "${RUNNER_TEMP}/bloodletter.XXXXXX")"
readonly staging
readonly keychain="${staging}/signing.keychain-db"
readonly root="${staging}/image"
readonly dmg="${staging}/${filename}"
readonly mount="${staging}/mount"
mounted=false
signing_identity=''

cleanup() {
  if [[ -f "${keychain}" ]]; then
    security delete-keychain "${keychain}" || true
  fi
  if [[ "${mounted}" == true ]]; then
    hdiutil detach -quiet "${mount}" \
      || hdiutil detach -quiet -force "${mount}" || return 1
  fi
  rm -rf "${staging}"
}
trap cleanup EXIT

import_certificate() {
  local password certificate="${staging}/certificate.p12"
  password="$(openssl rand -hex 32)"
  security create-keychain -p "${password}" "${keychain}"
  security set-keychain-settings -lut 3600 "${keychain}"
  security unlock-keychain -p "${password}" "${keychain}"
  printf '%s' "${MACOS_CERTIFICATE_P12_BASE64}" | tr -d '[:space:]' \
    | base64 --decode > "${certificate}"
  security import "${certificate}" -k "${keychain}" -f pkcs12 \
    -P "${MACOS_CERTIFICATE_PASSWORD}" -T /usr/bin/codesign
  rm -f "${certificate}"
  security set-key-partition-list -S apple-tool:,apple:,codesign: \
    -s -k "${password}" "${keychain}" >/dev/null
  security list-keychains -d user -s "${keychain}" login.keychain-db
  signing_identity="$(security find-identity -v -p codesigning "${keychain}" \
    | awk -v team="${APPLE_TEAM_ID}" \
      '/"Developer ID Application:/ && $NF == "(" team ")\"" { print $2 }')"
  if [[ ! "${signing_identity}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo "::error::Expected one valid Developer ID Application identity for the configured team" >&2
    return 1
  fi
}

sign() {
  codesign --force --timestamp --keychain "${keychain}" \
    --sign "${signing_identity}" "$@"
}

notarize() {
  local result="${staging}/submission.json" id status
  local auth=(--apple-id "${APPLE_ID}" --team-id "${APPLE_TEAM_ID}"
              --password "${APPLE_APP_SPECIFIC_PASSWORD}")

  # The notary service checks the signed app inside the submitted DMG too.
  if ! xcrun notarytool submit "${dmg}" "${auth[@]}" --wait --timeout 30m \
      --output-format json > "${result}" ||
      ! jq -e '.status == "Accepted"' "${result}" >/dev/null; then
    id="$(jq -r '.id // empty' "${result}")"
    status="$(jq -r '.status // "unknown"' "${result}")"
    echo "Notarization failed (${status}, submission ${id})" >&2
    if [[ -n "${id}" ]]; then
      xcrun notarytool log "${id}" "${auth[@]}" | jq '.issues' >&2 || true
    fi
    return 1
  fi

  staple "${dmg}"
}

staple() {
  local delay
  for delay in 0 5 10 20 40; do
    sleep "${delay}"
    if xcrun stapler staple "$1"; then
      xcrun stapler validate "$1"
      return
    fi
  done
  return 1
}

verify_image() {
  local app="${mount}/${bundle}"
  local plist="${app}/Contents/Info.plist"
  hdiutil verify -quiet "${dmg}"
  spctl --assess --type open --context context:primary-signature "${dmg}"
  mkdir "${mount}"
  hdiutil attach -quiet -readonly -nobrowse -noautoopen \
    -mountpoint "${mount}" "${dmg}"
  mounted=true
  [[ "$(readlink "${mount}/Applications")" == /Applications ]]
  [[ "$(plutil -extract CFBundleShortVersionString raw "${plist}")" == "${bundle_version}" ]]
  [[ "$(plutil -extract CFBundleVersion raw "${plist}")" == "${GITHUB_RUN_NUMBER}" ]]
  codesign --verify --deep --strict "${app}"
  spctl --assess --type execute "${app}"
  hdiutil detach -quiet "${mount}"
  mounted=false
}

main() {
  local app="${root}/${bundle}"
  local checked="${staging}/check/${zip_bundle}"
  local plist="${app}/Contents/Info.plist"
  local zip="${filename%.dmg}.zip"
  mkdir "${root}"
  ditto "${bundle}" "${app}"
  ln -s /Applications "${root}/Applications"
  plutil -replace CFBundleShortVersionString -string "${bundle_version}" "${plist}"
  plutil -replace CFBundleVersion -string "${GITHUB_RUN_NUMBER}" "${plist}"
  if [[ "${version}" != *-* ]]; then
    plutil -insert BLRelease -bool true "${plist}"
  fi
  lipo "${app}/Contents/MacOS/Bloodletter" -verify_arch arm64

  import_certificate
  sign --options runtime "${app}/Contents/PlugIns/Updates.bundle"
  sign --options runtime "${app}"
  codesign --verify --deep --strict "${app}"
  hdiutil create -quiet -volname "Blood Letter" -srcfolder "${root}" \
    -format ULFO "${dmg}"
  sign "${dmg}"
  codesign --verify --strict "${dmg}"
  notarize
  verify_image

  mkdir "${output}"
  mv "${dmg}" "${output}/"
  # The DMG submission also notarizes the nested app. Staple its ticket
  # separately so the ZIP can be installed and verified offline.
  staple "${app}"
  mv "${app}" "${staging}/${zip_bundle}"
  ditto -c -k --keepParent "${staging}/${zip_bundle}" "${output}/${zip}"
  ditto -x -k "${output}/${zip}" "${staging}/check"
  codesign --verify --deep --strict "${checked}"
  xcrun stapler validate "${checked}"
  spctl --assess --type execute "${checked}"
  cd "${output}"
  shasum -a 256 "${filename}" > "${filename}.sha256"
  shasum -a 256 "${zip}" > "${zip}.sha256"
}

main "$@"
