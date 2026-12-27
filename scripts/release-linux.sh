#!/usr/bin/env bash
# Test the Linux workspace and stage the downloads for a tagged release.
set -euo pipefail
umask 022

: "${RUNNER_TEMP:?}" "${GITHUB_REF_NAME:?}" "${GITHUB_RUN_NUMBER:?}"
[[ "${GITHUB_REF_NAME}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]
[[ "${GITHUB_RUN_NUMBER}" =~ ^[1-9][0-9]*$ ]]
arch="$(uname -m)"
archive="bloodletter-linux-${arch}"
filename="Bloodletter-${GITHUB_REF_NAME#v}-linux-${arch}"
output="${RUNNER_TEMP}/release"
staging="$(mktemp -d "${RUNNER_TEMP}/bloodletter.XXXXXXXX")"
metadata="${PWD}/reader/app/version.blood"
cp "${metadata}" "${staging}/version.blood"
trap 'cp "${staging}/version.blood" "${metadata}"; rm -rf -- "${staging}"' EXIT
version="${GITHUB_REF_NAME#v}"
sed -i -e "s/\"development\"/\"${version}\"/" \
  -e "s/BUILD: u64 = 0/BUILD: u64 = ${GITHUB_RUN_NUMBER}/" "${metadata}"

# Avoid Blood's default AVX2 and ARMv8.2 requirements for distributed binaries.
export BLOOD_CPU=generic
make reader-deps
(
  cd reader
  blood pkg fetch
  blood check
  blood test core/
  blood test app/
)
make dist

tar -xzf "${archive}.tar.gz" -C "${staging}"
prefix="${staging}/install"
PREFIX="${prefix}" "${staging}/${archive}/install"
desktop-file-validate "${prefix}/share/applications/blood-letter.desktop"
# Catch a missing renderer or a runpath that still uses the build machine's copy.
renderer="$(
  ldd "${prefix}/lib/bloodletter/bloodletter" \
    | awk '$1 == "libwgpu_native.so" {print $3}'
)"
if [[ ! "${renderer}" -ef "${prefix}/lib/bloodletter/libwgpu_native.so" ]]; then
  echo "Installed app did not load its bundled wgpu-native library" >&2
  exit 1
fi
"${prefix}/bin/bl" --help
expected="Blood Letter ${version} (build ${GITHUB_RUN_NUMBER})"
[[ "$("${prefix}/bin/bl" --version)" == "${expected}" ]]

# Exercise the same atomic replacement as a user-local upgrade before publishing.
home="${staging}/home"
runtime="${home}/.local/lib/bloodletter"
mkdir -p "${runtime}"
read -r -a gio <<<"$(pkg-config --cflags --libs gio-2.0)"
clang -std=c23 -Wall -Wextra linux/update_tests.c -o "${runtime}/bloodletter" \
  "${gio[@]}" -lcrypto
HOME="${home}" "${runtime}/bloodletter" "${archive}.tar.gz" "${expected}"$'\n'
[[ "$("${runtime}/bloodletter" --version)" == "${expected}" ]]

mkdir "${output}"
mv "${archive}.tar.gz" "${output}/${filename}.tar.gz"
scripts/package-linux.sh "${staging}/${archive}" "${output}/${filename}"
cd "${output}"
for file in "${filename}".*; do
  sha256sum "${file}" > "${file}.sha256"
done
