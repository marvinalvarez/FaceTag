#!/bin/bash
# Builds FaceTag.app into ~/Applications (or the folder given). Needs only the Command Line Tools.
set -e; cd "$(dirname "$0")"; OUT=${1:-$HOME/Applications}; A="$OUT/FaceTag.app"
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
B=${FACETAG_BUILD:-"$PWD/.build"}
S="$HOME/Library/Application Support/FaceTag"
[ -d "$S/FaceEmbedding.mlpackage" ] || { echo "FaceEmbedding model missing in $S: see README.md"; exit 1; }
swift build -c release --product FaceTagApp --scratch-path "$B"; swift build -c release --product facetag --scratch-path "$B"
T=$(mktemp -d); mkdir -p "$T/FaceTag.app/Contents/MacOS" "$T/FaceTag.app/Contents/Resources" "$OUT"
cp "$B/release/FaceTagApp" "$T/FaceTag.app/Contents/MacOS/FaceTag"; cp Info.plist "$T/FaceTag.app/Contents/"; cp -R "$S/FaceEmbedding.mlpackage" "$T/FaceTag.app/Contents/Resources/"; if [ -d "$S/CatEmbedding.mlpackage" ]; then cp -R "$S/CatEmbedding.mlpackage" "$T/FaceTag.app/Contents/Resources/"; fi; cp LICENSES.md AppIcon.icns "$T/FaceTag.app/Contents/Resources/"
codesign --force --sign - "$T/FaceTag.app"; codesign --verify --strict "$T/FaceTag.app"
rm -rf "$A"; mv "$T/FaceTag.app" "$A"; echo "Built $A"
