#!/bin/zsh
# Renders docs/screenshot.png: a real strip fed with made-up windows (scripts/demo.swift).
# Needs Screen Recording for the terminal that runs it (it captures its own strip window).
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build docs
swiftc -O -swift-version 5 -D DEMO -o build/demo Sources/main.swift scripts/demo.swift
WINDOW_STRIP_SHOT="$PWD/docs/screenshot.png" build/demo
