#!/usr/bin/env bash
# Usage: .github/build-repository.sh <version> <release-dir> <site-dir>
#
# Builds the apt repository for one open-java-format release into <site-dir>, which must not exist yet.
# <release-dir> holds the release's open-java-format-linux-glibc_x86-64, open-java-format-linux-glibc_aarch64
# and checksums_sha256.txt; a binary that does not match its checksum fails the script.
#
# Each binary becomes a .deb that installs /usr/bin/open-java-format. Its libc6 dependency is the newest
# GLIBC_ symbol version that the binary asks for, read off the binary itself, so a build on a newer image
# cannot slip past older systems: apt refuses the package there instead of installing a binary that does not
# start. The indexes are written by apt-ftparchive, and Release is signed, as InRelease and Release.gpg, with
# the only secret key in the gpg keyring, whose public key is published as key.asc.
#
# SOURCE_DATE_EPOCH, when set, is the modification time of every file in the packages, which makes them the
# same bytes on every run.
#
# Needs dpkg-deb, apt-ftparchive, readelf, gpg and sha256sum: GitHub's Ubuntu runners lack only apt-ftparchive,
# which is in apt-utils.
set -euo pipefail

if [ $# -ne 3 ]; then
  echo "Usage: $0 <version> <release-dir> <site-dir>" >&2
  exit 2
fi
version=$1
release=$2
site=$3
here=$(cd "$(dirname "$0")/.." && pwd)

if ! [[ $version =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
  echo "Not a release version: $version" >&2
  exit 1
fi
if [ -e "$site" ]; then
  echo "$site exists already" >&2
  exit 1
fi

secret_keys=$(gpg --batch --list-secret-keys --with-colons)
if [ "$(grep -c '^sec:' <<< "$secret_keys")" -ne 1 ]; then
  echo "The gpg keyring must hold exactly one secret key, the one that signs the repository" >&2
  exit 1
fi
# The primary key's fingerprint: the first fpr record, which follows the sec record.
key=$(awk -F: '$1 == "fpr" { print $10; exit }' <<< "$secret_keys")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir -p "$site/pool/main/o/open-java-format"
epoch=${SOURCE_DATE_EPOCH:-$(date +%s)}

for arch in amd64 arm64; do
  case $arch in
    amd64) binary=open-java-format-linux-glibc_x86-64 ;;
    arm64) binary=open-java-format-linux-glibc_aarch64 ;;
  esac

  (cd "$release" && grep -E "^[0-9a-f]{64}[ *]+$binary\$" checksums_sha256.txt | sha256sum --check --strict -)

  glibc=$(readelf --version-info --wide "$release/$binary" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' \
    | sort -uV | tail -n 1)
  if [ -z "$glibc" ]; then
    echo "$binary asks for no GLIBC_ symbol version: not a glibc binary?" >&2
    exit 1
  fi

  root=$work/$arch
  install -D --mode 0755 "$release/$binary" "$root/usr/bin/open-java-format"
  install -D --mode 0644 "$here/debian/copyright" "$root/usr/share/doc/open-java-format/copyright"
  mkdir -p "$root/DEBIAN"
  cat > "$root/DEBIAN/control" <<CONTROL
Package: open-java-format
Version: $version
Architecture: $arch
Maintainer: Alexey Abashev <alexey@openjavaformat.dev>
Installed-Size: $(du -sk --apparent-size "$root/usr" | cut -f 1)
Depends: libc6 (>= $glibc), zlib1g
Section: devel
Priority: optional
Homepage: https://openjavaformat.dev
Description: modern, lambda-friendly, 120-character Java formatter
 open-java-format reformats Java source files to one consistent style. This
 package is its native command-line binary, which needs no JDK.
CONTROL
  find "$root" -exec touch --no-dereference --date "@$epoch" {} +

  deb=$site/pool/main/o/open-java-format/open-java-format_${version}_$arch.deb
  # xz, which every dpkg reads; dpkg-deb's default, zstd, needs dpkg 1.21.18 or later.
  SOURCE_DATE_EPOCH=$epoch dpkg-deb --root-owner-group -Zxz --build "$root" "$deb"
  dpkg-deb --info "$deb" control
done

dists=$site/dists/stable
for arch in amd64 arm64; do
  mkdir -p "$dists/main/binary-$arch"
  (cd "$site" && apt-ftparchive --arch "$arch" packages pool) > "$dists/main/binary-$arch/Packages"
  gzip -9 --no-name --keep "$dists/main/binary-$arch/Packages"
done

apt-ftparchive \
  -o APT::FTPArchive::Release::Origin=open-java-format \
  -o APT::FTPArchive::Release::Label=open-java-format \
  -o APT::FTPArchive::Release::Suite=stable \
  -o APT::FTPArchive::Release::Codename=stable \
  -o APT::FTPArchive::Release::Architectures='amd64 arm64' \
  -o APT::FTPArchive::Release::Components=main \
  -o APT::FTPArchive::Release::Description="open-java-format $version" \
  release "$dists" > "$work/Release"
mv "$work/Release" "$dists/Release"

gpg --batch --yes --local-user "$key" --clearsign --output "$dists/InRelease" "$dists/Release"
gpg --batch --yes --local-user "$key" --armor --detach-sign --output "$dists/Release.gpg" "$dists/Release"
gpg --batch --armor --export "$key" > "$site/key.asc"
# What apt does with the published key: gpgv takes it as a keyring of its own.
gpg --batch --dearmor < "$site/key.asc" > "$work/key.gpg"
gpgv --keyring "$work/key.gpg" "$dists/InRelease"
gpgv --keyring "$work/key.gpg" "$dists/Release.gpg" "$dists/Release"

cp "$here/site/index.html" "$site/index.html"
