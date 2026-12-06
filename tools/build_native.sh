#!/bin/sh
# 交叉编译 book.koplugin/native/<lib>/ 下的 C 库到各平台产物。
# 用法：
#   tools/build_native.sh              # 编全部库、全部能编的目标
#   tools/build_native.sh glyph        # 只编指定库
#   tools/build_native.sh --require-all glyph  # 任一目标失败则退出非 0
#
# 产物：native/<lib>/libmoon_<lib>_<tag>_v1.<ext>
# tag 与 native/load.lua 的 Native.tag() 对齐。
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NATIVE="$ROOT/book.koplugin/native"
REQUIRE_ALL=0
LIBS=""

for arg in "$@"; do
    case "$arg" in
        --require-all) REQUIRE_ALL=1 ;;
        -*) echo "未知参数: $arg" >&2; exit 2 ;;
        *) LIBS="$LIBS $arg" ;;
    esac
done
if [ -z "$(echo "$LIBS" | tr -d ' ')" ]; then
    LIBS=""
    for d in "$NATIVE"/*; do
        [ -d "$d" ] || continue
        name="$(basename "$d")"
        [ -f "$d/$name.c" ] || continue
        LIBS="$LIBS $name"
    done
fi

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
if [ -z "${ANDROID_NDK_HOME:-}" ]; then
    ANDROID_NDK_HOME="$(ls -d "$SDK"/ndk/* 2>/dev/null | tail -n 1 || true)"
fi
NDK_BIN=""
if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME" ]; then
    NDK_HOST="$(ls "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" | tail -n 1)"
    NDK_BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$NDK_HOST/bin"
fi

BUILT=0
SKIPPED=0
FAILED=0

log() { printf '%s\n' "$*"; }
ok() { log "  ok  $*"; BUILT=$((BUILT + 1)); }
skip() { log "  skip $*"; SKIPPED=$((SKIPPED + 1)); }
fail() { log "  FAIL $*"; FAILED=$((FAILED + 1)); }

have() { command -v "$1" >/dev/null 2>&1; }

strip_out() {
    out="$1"
    if [ -n "$NDK_BIN" ] && [ -x "$NDK_BIN/llvm-strip" ]; then
        "$NDK_BIN/llvm-strip" --strip-unneeded "$out" 2>/dev/null || true
    elif have strip; then
        strip -S "$out" 2>/dev/null || strip "$out" 2>/dev/null || true
    fi
}

# $1=tag $2=ext $3=outpath ; remaining = compiler cmdline without -o
compile() {
    tag="$1"; ext="$2"; out="$3"; shift 3
    if "$@" -O2 -fno-fast-math -fPIC -shared -o "$out" "$SRC"; then
        strip_out "$out"
        ok "$tag ($out)"
    else
        rm -f "$out"
        fail "$tag"
    fi
}

build_lib() {
    name="$1"
    dir="$NATIVE/$name"
    SRC="$dir/$name.c"
    if [ ! -f "$SRC" ]; then
        log "无源码: $SRC"
        return
    fi
    mkdir -p "$dir"
    log "== $name =="

    # —— Android（正式 NDK 链接，走 Bionic；只要 arm / arm64）——
    if [ -n "$NDK_BIN" ]; then
        compile android-arm so "$dir/libmoon_${name}_android-arm_v1.so" \
            "$NDK_BIN/armv7a-linux-androideabi21-clang" -Wl,-z,max-page-size=16384
        compile android-arm64 so "$dir/libmoon_${name}_android-arm64_v1.so" \
            "$NDK_BIN/aarch64-linux-android21-clang" -Wl,-z,max-page-size=16384
    else
        skip "android-* (无 ANDROID_NDK_HOME)"
    fi

    # —— Linux 电纸书 / 桌面：nostdlib 自包含，无 libc/libm 依赖 ——
    # Kindle softfp → linux-armel；Kindle HF / Kobo → linux-armhf
    if [ -n "$NDK_BIN" ] && [ -x "$NDK_BIN/clang" ]; then
        CL="$NDK_BIN/clang"
        # 无 sysroot：freestanding，不碰宿主/目标 libc 头文件。
        LF="-ffreestanding -nostdinc -fuse-ld=lld -nostdlib -nodefaultlibs"
        # shellcheck disable=SC2086
        compile linux-armel so "$dir/libmoon_${name}_linux-armel_v1.so" \
            "$CL" --target=armv7-linux-gnueabi -mfloat-abi=softfp -mfpu=neon $LF
        # shellcheck disable=SC2086
        compile linux-armhf so "$dir/libmoon_${name}_linux-armhf_v1.so" \
            "$CL" --target=armv7-linux-gnueabihf -mfloat-abi=hard -mfpu=neon $LF
        # shellcheck disable=SC2086
        compile linux-arm64 so "$dir/libmoon_${name}_linux-arm64_v1.so" \
            "$CL" --target=aarch64-linux-gnu $LF
        # shellcheck disable=SC2086
        compile linux-x64 so "$dir/libmoon_${name}_linux-x64_v1.so" \
            "$CL" --target=x86_64-linux-gnu $LF
        # shellcheck disable=SC2086
        compile linux-x86 so "$dir/libmoon_${name}_linux-x86_v1.so" \
            "$CL" --target=i686-linux-gnu $LF
    else
        skip "linux-* (需要 NDK clang 做无 sysroot 交叉)"
    fi

    # —— macOS ——
    if have clang && [ "$(uname -s)" = Darwin ]; then
        compile osx-arm64 dylib "$dir/libmoon_${name}_osx-arm64_v1.dylib" \
            clang -arch arm64 -mmacosx-version-min=10.15
        compile osx-x64 dylib "$dir/libmoon_${name}_osx-x64_v1.dylib" \
            clang -arch x86_64 -mmacosx-version-min=10.15
    else
        skip "osx-* (需要 Darwin + clang)"
    fi

    # —— iOS ——
    if have xcrun && xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
        compile ios-arm64 dylib "$dir/libmoon_${name}_ios-arm64_v1.dylib" \
            xcrun -sdk iphoneos clang -arch arm64 -mios-version-min=11.0
    else
        skip "ios-arm64 (需要 Xcode iphoneos SDK)"
    fi

    # —— Windows ——
    if have x86_64-w64-mingw32-gcc; then
        compile windows-x64 dll "$dir/libmoon_${name}_windows-x64_v1.dll" \
            x86_64-w64-mingw32-gcc
    else
        skip "windows-x64 (需要 x86_64-w64-mingw32-gcc)"
    fi
    if have i686-w64-mingw32-gcc; then
        compile windows-x86 dll "$dir/libmoon_${name}_windows-x86_v1.dll" \
            i686-w64-mingw32-gcc
    else
        skip "windows-x86 (需要 i686-w64-mingw32-gcc)"
    fi
}

for name in $LIBS; do
    build_lib "$name"
done

log ""
log "built=$BUILT skipped=$SKIPPED failed=$FAILED"
if [ "$FAILED" -gt 0 ]; then
    exit 1
fi
if [ "$REQUIRE_ALL" -eq 1 ] && [ "$SKIPPED" -gt 0 ]; then
    log "--require-all：仍有跳过的目标"
    exit 1
fi
