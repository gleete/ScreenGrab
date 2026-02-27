#!/usr/bin/env bash
# build.sh — build ScreenGrab from the command line
#
# Usage:
#   ./build.sh              # debug build (fast, active arch only)
#   ./build.sh release      # release build (universal, optimised)
#   ./build.sh open         # open the project in Xcode
#   ./build.sh regen        # regenerate the Xcode project from project.yml

set -euo pipefail

SCHEME="ScreenGrab"
DESTINATION="platform=macOS"

case "${1:-debug}" in
  debug)
    echo "Building debug…"
    xcodebuild \
      -scheme "$SCHEME" \
      -configuration Debug \
      -destination "$DESTINATION" \
      build
    ;;

  release)
    echo "Building release…"
    xcodebuild \
      -scheme "$SCHEME" \
      -configuration Release \
      -destination "$DESTINATION" \
      build
    ;;

  open)
    open ScreenGrab.xcodeproj
    ;;

  regen)
    if ! command -v xcodegen &>/dev/null; then
      echo "xcodegen not found — install with: brew install xcodegen" >&2
      exit 1
    fi
    xcodegen generate
    echo "Project regenerated."
    ;;

  *)
    echo "Usage: $0 [debug|release|open|regen]" >&2
    exit 1
    ;;
esac
