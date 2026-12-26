#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# No packaging, signing, production settings or physical cameras. The macOS
# integration fixtures use ephemeral loopback ports and a synthetic stage.
swift build -j 4
swift test -j 4
case "$(uname -s)" in
    Darwin)
        "$(swift build --show-bin-path)/StageTrack" --smoke-test
        ;;
    Linux)
        # Syntax only for Apple-only files. The package above type-checks
        # and exercises the portable core; this is not a SwiftUI build.
        swiftc -frontend -parse -target arm64-apple-macosx14.0 \
            Sources/StageTrackApp/*.swift Sources/StageTrackCore/{Control,Tracking,Video}/*.swift \
            Tests/StageTrack{App,Core}Tests/*.swift
        ;;
esac
