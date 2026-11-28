#!/usr/bin/env bash
# Usage: .github/build-repository.sh <version> <release-dir> <site-dir>
#
# Builds the apt repository for one open-java-format release into <site-dir>, which must not exist yet.
# <release-dir> holds the release's open-java-format_<version>_amd64.deb, open-java-format_<version>_arm64.deb
# and checksums_sha256.txt; a package that does not match its checksum fails the script. The release workflow of
# openjavaformat/open-java-format builds and tests the packages; here they are only checked and indexed.
#
# The indexes are written by apt-ftparchive, and Release is signed, as InRelease and Release.gpg, with the only
# secret key in the gpg keyring, whose public key is published as key.asc.
#
# Needs dpkg-deb, apt-ftparchive, gpg and sha256sum: GitHub's Ubuntu runners lack only apt-ftparchive, which is
# in apt-utils.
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

pool=$site/pool/main/o/open-java-format
mkdir -p "$pool"
for arch in amd64 arm64; do
  deb=open-java-format_${version}_$arch.deb
  (cd "$release" && grep -E "^[0-9a-f]{64}[ *]+$deb\$" checksums_sha256.txt | sha256sum --check --strict -)
  # The package must be what its name says.
  for field in Package:open-java-format Version:"$version" Architecture:"$arch"; do
    actual=$(dpkg-deb --field "$release/$deb" "${field%%:*}")
    if [ "$actual" != "${field#*:}" ]; then
      echo "$deb has ${field%%:*} $actual, not ${field#*:}" >&2
      exit 1
    fi
  done
  cp "$release/$deb" "$pool/$deb"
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
