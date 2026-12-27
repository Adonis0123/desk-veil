#!/bin/sh
# Builds and runs the core invariant tests. The runner is a plain executable, so this works with the
# Command Line Tools alone: no Xcode, no XCTest, no Testing macro plugin.
set -eu
cd "$(dirname "$0")/.."

swift build --product VeilCoreTests
"$(swift build --show-bin-path)/VeilCoreTests"
