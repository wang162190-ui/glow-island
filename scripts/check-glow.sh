#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
swiftc -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX15.5.sdk -target arm64-apple-macosx14.0 -module-cache-path out/cache15 -parse-as-library -I out -j 5 -package-name OpenIsland -swift-version 6 -L out -lOpenIslandCore src/Sources/OpenIslandApp/GlowLayout.swift src/scripts/GlowChecks.swift -o out/check-glow
out/check-glow
git -C src diff --check
shasum -a 256 -c original/checks
cmp '/Applications/Open Island.app/Contents/Helpers/OpenIslandHooks' "$HOME/Library/Application Support/OpenIsland/bin/OpenIslandHooks"
(cd original && shasum -a 256 -c backup.sha256)
unzip -tq original/Glow-before-V3-polish.zip
