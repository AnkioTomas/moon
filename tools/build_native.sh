#!/bin/sh
# 交叉编译 book.koplugin/native/<lib>/ 下的 C 库到各平台产物。
# 产物不入库，由本地或 CI 生成后打进发布包。
#
# 用法：
#   tools/build_native.sh                         # 全部库、本机能编的目标
#   tools/build_native.sh glyph                   # 只编指定库
#   tools/build_native.sh --only=android,linux,windows glyph
#   tools/build_native.sh --require-all --only=osx,ios glyph
#
# 产物：native/<lib>/libmoon_<lib>_<tag>_v1.<ext>
# tag 与 native/load.lua 的 Native.tag() 对齐。
# --only 可选组：android linux windows osx ios
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NATIVE="$ROOT/book.koplugin/native"
REQUIRE_ALL=0
ONLY=""
LIBS=""

for arg in "$@"; do
    case "$arg" in
        --require-all) REQUIRE_ALL=1 ;;
        --only=*) ONLY="${arg#--only=}" ;;
        --only)
            echo "请写成 --only=android,linux,... " >&2
            exit 2
            ;;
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

# ONLY 为空 = 全开；否则逗号分组。
want() {
    group="$1"
    if [ -z "$ONLY" ]; then return 0; fi
    echo ",$ONLY," | grep -q ",$group,"
}

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
if [ -z "${ANDROID_NDK_HOME:-}" ]; then
    for cand in $(ls -d "$SDK"/ndk/* 2>/dev/null | sort -r); do
        if [ -d "$cand/toolchains/llvm/prebuilt" ]; then
            ANDROID_NDK_HOME="$cand"
            break
        fi
    done
fi
NDK_BIN=""
if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" ]; then
    NDK_HOST="$(ls "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" | tail -n 1)"
    if [ -n "$NDK_HOST" ] && [ -x "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$NDK_HOST/bin/clang" ]; then
        NDK_BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$NDK_HOST/bin"
    fi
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
    # -fno-builtin：禁止循环被换成 memcpy / memset；-fno-stack-protector：Apple / MinGW 默认插栈保护，会引入外部符号。
    # -I 让 <lib>.c 能 #include 同目录的 *.h。
    if "$@" -O2 -fno-fast-math -fPIC -shared -fno-builtin -fno-stack-protector -I "$dir" -o "$out" "$SRC"; then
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

    if want android; then
        if [ -n "$NDK_BIN" ]; then
            compile android-arm so "$dir/libmoon_${name}_android-arm_v1.so" \
                "$NDK_BIN/armv7a-linux-androideabi21-clang" -Wl,-z,max-page-size=16384
            compile android-arm64 so "$dir/libmoon_${name}_android-arm64_v1.so" \
                "$NDK_BIN/aarch64-linux-android21-clang" -Wl,-z,max-page-size=16384
        else
            skip "android-* (无 ANDROID_NDK_HOME)"
        fi
    fi

    if want linux; then
        if [ -n "$NDK_BIN" ] && [ -x "$NDK_BIN/clang" ]; then
            CL="$NDK_BIN/clang"
            # -z defs：有未定义符号直接链接失败，否则要到设备上调用时才崩。
            LF="-ffreestanding -nostdinc -fuse-ld=lld -nostdlib -nodefaultlibs -Wl,-z,defs"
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
        elif have cc && [ "$(uname -s)" = Linux ]; then
            # 无 NDK 时只给本机冒烟测试编当前宿主（CI 单测用）。
            case "$(uname -m)" in
                x86_64|amd64)
                    compile linux-x64 so "$dir/libmoon_${name}_linux-x64_v1.so" cc
                    ;;
                aarch64|arm64)
                    compile linux-arm64 so "$dir/libmoon_${name}_linux-arm64_v1.so" cc
                    ;;
                *)
                    skip "linux-* (无 NDK，且宿主架构 $(uname -m) 未适配)"
                    ;;
            esac
        else
            skip "linux-* (需要 NDK clang，或 Linux 上的 cc)"
        fi
    fi

    if want osx; then
        if have clang && [ "$(uname -s)" = Darwin ]; then
            compile osx-arm64 dylib "$dir/libmoon_${name}_osx-arm64_v1.dylib" \
                clang -arch arm64 -mmacosx-version-min=10.15
            compile osx-x64 dylib "$dir/libmoon_${name}_osx-x64_v1.dylib" \
                clang -arch x86_64 -mmacosx-version-min=10.15
        else
            skip "osx-* (需要 Darwin + clang)"
        fi
    fi

    if want ios; then
        if have xcrun && xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
            compile ios-arm64 dylib "$dir/libmoon_${name}_ios-arm64_v1.dylib" \
                xcrun -sdk iphoneos clang -arch arm64 -mios-version-min=11.0
        else
            skip "ios-arm64 (需要 Xcode iphoneos SDK)"
        fi
    fi

    if want windows; then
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
