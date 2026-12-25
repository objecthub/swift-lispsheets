#!/bin/bash
#
# bootstrap.sh
# LispSheets
#
# Checks out and builds the dependencies of LispSheets (LispKitCS and LispKit) with Carthage
# at the versions in Cartfile.resolved. Run it after cloning the repository, after
# `carthage update --no-build`, and after switching to a different Xcode version.
#
# LispKit is built first. The modules of its Swift package dependencies are then copied from
# Carthage's build cache to Carthage/Build/Modules (LispKitCS has a script for this), since
# both LispKitCS and LispSheets need them to import LispKit. LispKitCS is built last.
#

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if ! command -v carthage > /dev/null; then
  echo "error: Carthage is not installed (brew install carthage)" >&2
  exit 1
fi

FLAGS=(--platform "macOS,iOS" --use-xcframeworks --no-use-binaries --cache-builds)

carthage checkout
carthage build swift-lispkit "${FLAGS[@]}"

# Carthage's build cache for the resolved commit of LispKit and the selected Xcode
COMMIT=$(sed -n 's/^github "objecthub\/swift-lispkit" "\(.*\)"$/\1/p' Cartfile.resolved)
XCODE_VERSION=$(xcodebuild -version | sed -n 's/^Xcode \(.*\)$/\1/p')
XCODE_BUILD=$(xcodebuild -version | sed -n 's/^Build version \(.*\)$/\1/p')
CACHE="$HOME/Library/Caches/org.carthage.CarthageKit/DerivedData/${XCODE_VERSION}_${XCODE_BUILD}/swift-lispkit/$COMMIT"

# LispKitCS shares Carthage/Build with this project; Carthage sets up the same link
LISPKITCS="Carthage/Checkouts/swift-lispkit-cs"
mkdir -p "$LISPKITCS/Carthage"
if [ ! -e "$LISPKITCS/Carthage/Build" ]; then
  ln -s ../../../Build "$LISPKITCS/Carthage/Build"
fi
"$LISPKITCS/Scripts/copy-carthage-modules.sh" "$CACHE"

carthage build swift-lispkit-cs "${FLAGS[@]}"
