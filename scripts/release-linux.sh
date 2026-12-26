#!/usr/bin/env bash
# Test the Linux workspace and stage a verified archive for the tagged release.
set -euo pipefail

: "${RUNNER_TEMP:?}" "${GITHUB_REF_NAME:?}"
arch="$(uname -m)"
archive="bloodletter-linux-${arch}"
filename="Bloodletter-${GITHUB_REF_NAME#v}-linux-${arch}.tar.gz"
output="${RUNNER_TEMP}/release"
staging="$(mktemp -d "${RUNNER_TEMP}/bloodletter.XXXXXXXX")"
trap 'rm -rf -- "${staging}"' EXIT

# Avoid Blood's default AVX2 and ARMv8.2 requirements for distributed binaries.
export BLOOD_CPU=generic
make reader/pkg/ui/package.blood
(
  cd reader
  blood check
  blood test app/
)
make dist

tar -xzf "${archive}.tar.gz" -C "${staging}"
prefix="${staging}/install"
PREFIX="${prefix}" "${staging}/${archive}/install"
desktop-file-validate "${prefix}/share/applications/blood-letter.desktop"
# Catch a missing renderer or a runpath that still uses the build machine's copy.
renderer="$(
  ldd "${prefix}/bin/bloodletter" \
    | awk '$1 == "libwgpu_native.so" {print $3}'
)"
if [[ ! "${renderer}" -ef "${prefix}/lib/bloodletter/libwgpu_native.so" ]]; then
  echo "Installed app did not load its bundled wgpu-native library" >&2
  exit 1
fi
"${prefix}/bin/bl" --help

mkdir "${output}"
mv "${archive}.tar.gz" "${output}/${filename}"
cd "${output}"
sha256sum "${filename}" > "${filename}.sha256"
