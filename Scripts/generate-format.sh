#!/bin/bash
#
# generate-format.sh
# LispSheets
#
# Generates LispSheets/Workbook/WorkbookFormat.pb.swift from Format/WorkbookFormat.proto. Run it
# after changing the latter. This needs protoc and its plugin for Swift:
#
#   brew install protobuf swift-protobuf
#
# The version of the plugin must not be newer than the version of the package SwiftProtobuf
# that the project uses.
#

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

for tool in protoc protoc-gen-swift; do
  if ! command -v "$tool" > /dev/null; then
    echo "error: $tool is not installed (brew install protobuf swift-protobuf)" >&2
    exit 1
  fi
done

protoc --proto_path=Format --swift_out=LispSheets/Workbook Format/WorkbookFormat.proto
