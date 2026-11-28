#!/bin/sh
# Usage: .github/test-install.sh <repository-url> <version>
#
# Runs as root in a fresh Ubuntu or Debian container. Installs open-java-format from the repository at
# <repository-url> with the lines that the README and the Command line page give, only with that URL in
# place of https://apt.openjavaformat.dev, then checks that `open-java-format --version` prints <version>.
set -eu

if [ $# -ne 2 ]; then
  echo "Usage: $0 <repository-url> <version>" >&2
  exit 2
fi
repository=$1
version=$2

export DEBIAN_FRONTEND=noninteractive
# What a desktop or server install has and a container image lacks.
apt-get update -qq
apt-get install -qq --no-install-recommends sudo curl ca-certificates > /dev/null

set -x
sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL "$repository/key.asc" | sudo tee /etc/apt/keyrings/open-java-format.asc > /dev/null
echo "deb [signed-by=/etc/apt/keyrings/open-java-format.asc] $repository stable main" \
  | sudo tee /etc/apt/sources.list.d/open-java-format.list
sudo apt update
sudo apt install -y open-java-format

open-java-format --version
# It prints the version on stderr.
test "$(open-java-format --version 2>&1)" = "open-java-format: Version $version"
test "$(command -v open-java-format)" = /usr/bin/open-java-format
dpkg-query --show open-java-format
