#!/bin/bash
# Builds App/Resources/droidbar-icons.dex from Helper/AppIcons.java. The dex is committed, so this
# only needs running after the Java source changes. Needs a JDK and the Android SDK
# (ANDROID_HOME, default ~/Library/Android/sdk) with a platform and build-tools installed.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
platform="$(ls -d "$sdk"/platforms/android-* | sort -V | tail -1)"
tools="$(ls -d "$sdk"/build-tools/* | sort -V | tail -1)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
javac -source 8 -target 8 -Xlint:-options -cp "$platform/android.jar" -d "$work/classes" Helper/AppIcons.java
"$tools/d8" --release --min-api 26 --lib "$platform/android.jar" --output "$work" $(find "$work/classes" -name '*.class')
mkdir -p App/Resources
cp "$work/classes.dex" App/Resources/droidbar-icons.dex
ls -l App/Resources/droidbar-icons.dex
