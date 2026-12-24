#!/bin/bash
# Builds Frameworks/FFmpeg.xcframework for iPad and the Apple silicon simulator.
# You only need this to change FFmpeg. The finished framework is already in the repository.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
work="${1:-$(mktemp -d)}"
minimum=17.0

ffmpeg_url=https://github.com/FFmpeg/FFmpeg/archive/refs/tags/n9.1.tar.gz
ffmpeg_sha=0ac7c9b9806b58eda00a528dcba316a2f33d291d949438900efa811d04b051bd
zimg_tag=release-3.0.6
zimg_commit=f819b14e8f39d1282400b0d9543e8ef73c1b2bbd

mkdir -p "$work"
cd "$work"
curl -fsSL "$ffmpeg_url" -o ffmpeg.tar.gz
echo "$ffmpeg_sha  ffmpeg.tar.gz" | shasum -a 256 -c -
rm -rf source zimg frameworks
mkdir source
tar xzf ffmpeg.tar.gz --strip-components 1 -C source
patch -d source -p1 < "$here/embed.patch"
git clone -q --depth 1 -b "$zimg_tag" https://github.com/sekrit-twc/zimg zimg
test "$(git -C zimg rev-parse HEAD)" = "$zimg_commit"

build() {
  local sdk="$1" target="arm64-apple-ios$minimum$2"
  local sysroot out flags
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  out="$work/$sdk"
  flags="-target $target -isysroot $sysroot"
  rm -rf "$out"
  mkdir -p "$out/zimg" "$out/ffmpeg" "$out/pkgconfig"

  # zimg converts HDR to SDR.
  ( cd "$out/zimg"
    find "$work/zimg/src/zimg" -name '*.cpp' -not -path '*/x86/*' -print0 |
      xargs -0 -P "$(sysctl -n hw.ncpu)" -n 1 sh -c \
        'xcrun clang++ '"$flags"' -std=c++14 -stdlib=libc++ -O2 -DNDEBUG -DZIMG_ARM -fvisibility=hidden -I"'"$work"'/zimg/src/zimg" -c "$1" -o "$(basename "$1" .cpp).o"' _
    xcrun ar rcs libzimg.a ./*.o )
  cat > "$out/pkgconfig/zimg.pc" <<PC
Name: zimg
Description: zimg
Version: 3.0.6
Libs: -L$out/zimg -lzimg -lc++
Cflags: -I$work/zimg/src/zimg/api
PC

  ( cd "$out/ffmpeg"
    options=()
    while IFS= read -r line; do options+=("$line"); done < "$here/configure.txt"
    PKG_CONFIG_PATH="$out/pkgconfig" PKG_CONFIG_LIBDIR="$out/pkgconfig" "$work/source/configure" \
      --enable-cross-compile --target-os=darwin --arch=arm64 --cc="xcrun clang" --cxx="xcrun clang++" --host-cc="xcrun -sdk macosx clang" \
      --pkg-config=pkg-config --sysroot="$sysroot" --extra-cflags="-target $target" --extra-cxxflags="-target $target" --extra-ldflags="-target $target" \
      "${options[@]}" > configure.log 2>&1 || { tail -40 ffbuild/config.log; exit 1; }
    make -j"$(sysctl -n hw.ncpu)" ffmpeg > make.log 2>&1 || true
    # The program has no main function now, so only its last link step fails. Link the same objects as a library.
    objects="$(make -n ffmpeg_g V=1 | tr ' ' '\n' | grep -E '^(fftools|compat)/.*\.o$' | sort -u)"
    for object in $objects; do test -f "$object" || { tail -40 make.log; exit 1; }; done
    framework="$work/frameworks/$sdk/FFmpeg.framework"
    mkdir -p "$framework/Headers" "$framework/Modules"
    xcrun clang $flags -dynamiclib -install_name @rpath/FFmpeg.framework/FFmpeg -Wl,-dead_strip \
      -Wl,-exported_symbol,_ffmpeg_embed_run $objects \
      libavfilter/libavfilter.a libavformat/libavformat.a libavcodec/libavcodec.a \
      libswresample/libswresample.a libswscale/libswscale.a libavutil/libavutil.a \
      "$out/zimg/libzimg.a" -lc++ -lz -liconv -framework VideoToolbox -framework CoreMedia -framework CoreVideo \
      -framework CoreFoundation -framework Foundation -framework Security -o "$framework/FFmpeg"
    xcrun strip -x "$framework/FFmpeg"
    cp "$work/source/fftools/embed.h" "$framework/Headers/FFmpeg.h"
    printf 'framework module FFmpeg {\n  umbrella header "FFmpeg.h"\n  export *\n}\n' > "$framework/Modules/module.modulemap"
    platform=iPhoneOS; test "$sdk" = iphoneos || platform=iPhoneSimulator
    cat > "$framework/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>FFmpeg</string>
<key>CFBundleIdentifier</key><string>org.ffmpeg.FFmpeg</string>
<key>CFBundleName</key><string>FFmpeg</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>9.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
<key>MinimumOSVersion</key><string>$minimum</string>
</dict></plist>
PLIST
    xcrun codesign --force --sign - "$framework"
    ls -l "$framework/FFmpeg" )
}

build iphoneos ""
build iphonesimulator "-simulator"

rm -rf "$root/Frameworks/FFmpeg.xcframework"
mkdir -p "$root/Frameworks"
xcodebuild -create-xcframework -framework "$work/frameworks/iphoneos/FFmpeg.framework" \
  -framework "$work/frameworks/iphonesimulator/FFmpeg.framework" -output "$root/Frameworks/FFmpeg.xcframework"
