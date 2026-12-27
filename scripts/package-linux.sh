#!/usr/bin/env bash
# Package the already tested release tree in the release script's scratch directory.
set -euo pipefail
umask 022

package_deb() {
  mkdir -p deb/DEBIAN
  cp -a root/usr deb/
  cat >deb/DEBIAN/control <<EOF
Package: bloodletter
Version: ${package_version}-1
Architecture: ${deb_arch}
Maintainer: ${maintainer}
Homepage: ${url}
Description: ${description}
Depends: libc6 (>= 2.38), libglib2.0-0t64, libssl3t64, libsqlite3-0,
 libwayland-client0, libxkbcommon0, libxcb1, libxcb-randr0, libharfbuzz0b,
 libfreetype6, libfontconfig1, libvulkan1, curl, xdg-utils, xdg-desktop-portal
EOF
  dpkg-deb --root-owner-group --build deb "${output}.deb"
  dpkg-deb --extract "${output}.deb" check-deb
  check_install check-deb/usr
}

package_rpm() {
  # Keep the private renderer out of the system's automatic ELF dependencies.
  cat >bloodletter.spec <<EOF
%global _build_id_links none
%global __os_install_post %{nil}
%global __requires_exclude ^libwgpu_native
%global __provides_exclude ^libwgpu_native
Name: bloodletter
Version: ${package_version}
Release: 1
Summary: ${description}
License: LicenseRef-Unknown
URL: ${url}
Requires: vulkan-loader, curl, xdg-utils, xdg-desktop-portal

%description
%{summary}

%install
cp -a "${PWD}/root/usr" "%{buildroot}/"

%files
/usr/bin/bloodletter
/usr/lib/bloodletter
/usr/share/applications/blood-letter.desktop
/usr/share/pixmaps/blood-letter.png
EOF
  rpmbuild -bb --define "_topdir ${PWD}/rpm" bloodletter.spec
  mv rpm/RPMS/"${arch}"/*.rpm "${output}.rpm"
  mkdir check-rpm
  bsdtar -xf "${output}.rpm" -C check-rpm
  check_install check-rpm/usr
}

package_arch() {
  # pacman requires a numeric pkgrel. Keep prereleases below the stable -1.
  local release=1
  if [[ "${version}" == *-* ]]; then release="0.${GITHUB_RUN_NUMBER}"; fi
  cat >PKGBUILD <<EOF
pkgname=bloodletter
pkgver=${version%%-*}
pkgrel=${release}
pkgdesc='${description}'
arch=('${arch}')
url='${url}'
license=('LicenseRef-Unknown')
depends=(glibc glib2 libcrypto.so=3-64 sqlite wayland libxkbcommon libxcb
         harfbuzz freetype2 fontconfig vulkan-icd-loader curl xdg-utils
         xdg-desktop-portal)
options=(!strip !debug)
package() {
  cp -a "\$startdir/root/usr" "\$pkgdir/"
}
EOF
  PKGEXT=.pkg.tar.zst PACKAGER="${maintainer}" makepkg --nodeps
  mv ./bloodletter-*.pkg.tar.zst "${output}.pkg.tar.zst"
  mkdir check-arch
  bsdtar -xf "${output}.pkg.tar.zst" -C check-arch
  check_install check-arch/usr
}

package_appimage() {
  cp -a root AppDir
  cp "${bundle}/blood-letter.desktop" AppDir/usr/share/applications/
  ln -s usr/share/applications/blood-letter.desktop AppDir/blood-letter.desktop
  ln -s usr/share/pixmaps/blood-letter.png AppDir/blood-letter.png
  ln -s blood-letter.png AppDir/.DirIcon
  ln -s usr/bin/bloodletter AppDir/AppRun
  mksquashfs AppDir app.squashfs -root-owned -noappend -no-progress
  cat "${RUNNER_TEMP}/runtime" app.squashfs >"${output}.AppImage"
  chmod +x "${output}.AppImage"
  [[ "$("${output}.AppImage" --appimage-extract-and-run --version)" == "${expected}" ]]
}

package_flatpak() {
  # Match the GApplication bus name so subsequent launches can open files.
  local id=local.bloodletter.editor commit
  local files=flatpak/files
  mkdir -p "${files}/share/applications" "${files}/share/app-info/xmls"
  cp -a root/usr/{bin,lib} "${files}/"
  install -Dm644 "${icon}" "${files}/share/icons/hicolor/256x256/apps/${id}.png"
  sed "s/^Icon=.*/Icon=${id}/" "${bundle}/blood-letter.desktop" \
    >"${files}/share/applications/${id}.desktop"
  # Flatpak reads the application's display name and version from AppStream.
  gzip -n >"${files}/share/app-info/xmls/${id}.xml.gz" <<EOF
<components version="0.15">
  <component type="desktop-application">
    <id>${id}</id>
    <name>Blood Letter</name>
    <summary>${description}</summary>
    <launchable type="desktop-id">${id}.desktop</launchable>
    <releases><release version="${version}" timestamp="$(date +%s)"/></releases>
  </component>
</components>
EOF
  cat >flatpak/metadata <<EOF
[Application]
name=${id}
runtime=org.freedesktop.Platform/${arch}/25.08
EOF
  flatpak build-finish --no-inherit-permissions --command=bloodletter \
    --share=ipc --share=network --socket=wayland --socket=fallback-x11 \
    --device=dri flatpak
  # Only the icon validator needs to run outside bwrap on restricted runners.
  flatpak build-export --disable-sandbox repo flatpak stable
  flatpak build-bundle --runtime-repo=https://flathub.org/repo/flathub.flatpakrepo \
    repo "${output}.flatpak" "${id}" stable
  commit="$(ostree --repo=repo rev-parse "app/${id}/${arch}/stable")"
  ostree --repo=imported init --mode=archive
  ostree --repo=imported static-delta apply-offline "${output}.flatpak"
  ostree --repo=imported checkout --user-mode "${commit}" check-flatpak
  desktop-file-validate "check-flatpak/export/share/applications/${id}.desktop"
  check_install check-flatpak/files
}

package_snap() {
  # A sideloaded classic snap uses the host's desktop libraries and GPU drivers.
  local snap_version="${version}"
  # Snap caps the display version at 32 bytes and disallows a trailing hyphen.
  if (( ${#version} > 32 )) || [[ "${version}" == *- ]]; then
    snap_version="build-${GITHUB_RUN_NUMBER}"
  fi
  mkdir -p snap/meta/gui snap/usr
  cp -a root/usr/{bin,lib} snap/usr/
  cp "${icon}" snap/meta/gui/icon.png
  sed "s|^Icon=.*|Icon=\${SNAP}/meta/gui/icon.png|" "${bundle}/blood-letter.desktop" \
    >snap/meta/gui/bloodletter.desktop
  cat >snap/meta/snap.yaml <<EOF
name: bloodletter
version: '${snap_version}'
summary: ${description}
description: ${description}
architectures: [${deb_arch}]
base: core24
confinement: classic
apps:
  bloodletter:
    command: usr/bin/bloodletter
EOF
  snap pack --filename="${output}.snap" snap
  unsquashfs -no-progress -d check-snap "${output}.snap"
  check_install check-snap/usr
}

check_install() {
  local prefix="$1"
  cmp "${bundle}/libwgpu_native.so" "${prefix}/lib/bloodletter/libwgpu_native.so"
  cmp "${bundle}/bloodletter" "${prefix}/lib/bloodletter/bloodletter"
  [[ "$("${prefix}/bin/bloodletter" --version)" == "${expected}" ]]
}

main() {
  local bundle="$1" output="$2"
  local version="${GITHUB_REF_NAME#v}" arch deb_arch package_version
  local expected="Blood Letter ${version} (build ${GITHUB_RUN_NUMBER})"
  local maintainer='Roberto Selbach <rselbach@rselbach.com>'
  local url=https://github.com/rselbach/bloodletter
  local description='Markdown editor and reader'
  local icon=root/usr/share/pixmaps/blood-letter.png
  arch="$(uname -m)"
  deb_arch="$(dpkg --print-architecture)"
  package_version="${version/-/\~}"
  package_version="${package_version//-/.}"

  cd "$(dirname "${bundle}")"
  DESTDIR="${PWD}/root" PREFIX=/usr "${bundle}/install"
  # Only the per-user installer can safely offer the optional short alias.
  rm root/usr/bin/bl
  convert "${icon}" -resize 256x256 "${icon}"
  desktop-file-validate root/usr/share/applications/blood-letter.desktop
  package_deb
  package_rpm
  package_arch
  package_appimage
  package_flatpak
  package_snap
}

main "$@"
