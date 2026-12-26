#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# On an immutable Linux workstation, use an already-installed toolchain
# image if Swift isn't on PATH. No pull, network, host mounts or settings.
if [[ "$(uname -s)" == Linux ]] && ! command -v swift >/dev/null; then
    image=docker.io/library/swift:6.2
    if ! command -v podman >/dev/null || ! podman image exists "$image"; then
        echo "Install Swift or cache $image locally with Podman first." >&2
        exit 1
    fi
    tar -cf - Package.swift Sources Tests scripts/verify.sh |
        podman run --rm --pull=never --network=none -i "$image" \
            bash -ec 'mkdir /src; cd /src; tar -xf -; exec bash scripts/verify.sh'
    exit
fi

# No packaging, signing, production settings or physical cameras. The macOS
# integration fixtures use ephemeral loopback ports and a synthetic stage.
swift build -j 2
swift test -j 2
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
