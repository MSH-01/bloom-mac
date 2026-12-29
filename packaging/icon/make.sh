#!/bin/sh
# Redraws the icon and compiles it into ../compiled (Assets.car for current macOS, AppIcon.icns for older ones).
set -eu
cd "$(dirname "$0")"
mkdir -p AppIcon.icon/Assets ../compiled
swift draw.swift
mv film.png lens.png AppIcon.icon/Assets/
xcrun actool AppIcon.icon --compile ../compiled --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon \
  --output-partial-info-plist ../compiled/icon.plist --errors --warnings
