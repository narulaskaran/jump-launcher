#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 Conformance/check.py
python3 -m unittest discover -s Conformance

# Build an isolated package from unmodified production files. Keep #filePath
# relative to the same Tests and Conformance directories as in the full suite.
docker run --rm --network none -v "$PWD:/repo:ro" -i swift:6.2 bash -eu <<'SWIFT_PACKAGE'
cd "$(mktemp -d)"
mkdir -p Sources/JumpCore Tests/JumpCoreTests Conformance
cp /repo/Sources/JumpCore/{Matching/FuzzyMatcher,Matching/FrecencyScorer,Math/MathEngine,Models/CoreModels}.swift Sources/JumpCore/
cp /repo/Tests/JumpCoreTests/ConformanceTests.swift Tests/JumpCoreTests/
cp /repo/Conformance/cases.json Conformance/
cat > Package.swift <<'MANIFEST'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(name: "JumpConformance", targets: [
    .target(name: "JumpCore"),
    .testTarget(name: "JumpCoreTests", dependencies: ["JumpCore"])
])
MANIFEST
swift --version
swift test -j 2 -Xswiftc -warnings-as-errors
SWIFT_PACKAGE
