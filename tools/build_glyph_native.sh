#!/bin/sh
# 兼容旧入口：转调 tools/build_native.sh glyph
exec "$(cd "$(dirname "$0")" && pwd)/build_native.sh" "$@" glyph
