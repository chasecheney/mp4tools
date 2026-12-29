#!/usr/bin/env bash
#
# build_ffmpeg.sh — build self-contained, LGPL-only ffmpeg & ffprobe for Apple
# silicon from official source, and place them where Xcode embeds them.
#
# Why from source: prebuilt macOS binaries are GPL (x264/x265), which would force
# MP4tools+ to be GPL too, and Homebrew's ffmpeg depends on Homebrew's libraries.
# This build uses Apple's hardware encoders (VideoToolbox) and only links to
# libraries that are part of macOS. libass & friends are included for burn-in,
# and dav1d to decode AV1 (only M3 and later Macs can do that in hardware).
#
# Needs: Xcode command-line tools, and: brew install pkgconf meson ninja
# Usage: scripts/build_ffmpeg.sh
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
[[ "$(uname -m)" == arm64 ]] || { echo "❌ Run this on an Apple silicon Mac." >&2; exit 1; }
for tool in pkg-config meson ninja; do
  command -v "$tool" >/dev/null || { echo "❌ $tool not found: brew install pkgconf meson ninja" >&2; exit 1; }
done

DEST="$REPO/MP4toolsPlus/Vendor/ffmpeg"      # gitignored; embedded by the Xcode target
export MACOSX_DEPLOYMENT_TARGET=14.0
JOBS="$(sysctl -n hw.ncpu)"

# name  version  sha256  url      (to update: change all three and re-run)
SOURCES="
ffmpeg   9.1     1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433 https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
freetype 2.15.0  93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5 https://downloads.sourceforge.net/project/freetype/freetype2/2.15.0/freetype-2.15.0.tar.xz
fribidi  1.0.18  1de5e8073d035388b71d0b2d452b1da1f8caeea8a7702997b401fe1b6250727f https://github.com/fribidi/fribidi/releases/download/v1.0.18/fribidi-1.0.18.tar.xz
harfbuzz 15.2.0  e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb https://github.com/harfbuzz/harfbuzz/releases/download/15.2.0/harfbuzz-15.2.0.tar.xz
libass   0.17.5  2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc https://github.com/libass/libass/releases/download/0.17.5/libass-0.17.5.tar.xz
dav1d    1.6.0   bf6e056c1260cd0de03bacc41a49c738809750c7c3544ec2629070dc512562b7 https://downloads.videolan.org/pub/videolan/dav1d/1.6.0/dav1d-1.6.0.tar.xz
"

WORK="$(mktemp -d)"
trap 'echo "Build log: $WORK/build.log" >&2' ERR
PREFIX="$WORK/prefix"; LOG="$WORK/build.log"
mkdir -p "$WORK/src" "$PREFIX/lib/pkgconfig" "$PREFIX/include"

while read -r name version sha url; do
  [[ -n "$name" ]] || continue
  echo "▶︎ Downloading $name ${version}…"
  curl -sSfL -o "$WORK/$name.tar.xz" "$url"
  echo "$sha  $WORK/$name.tar.xz" | shasum -a 256 -c - >/dev/null \
    || { echo "❌ $name: checksum mismatch" >&2; exit 1; }
  mkdir "$WORK/src/$name"
  tar -xf "$WORK/$name.tar.xz" -C "$WORK/src/$name" --strip-components 1
done <<< "$SOURCES"

# Only our own static libraries may be found, never Homebrew's.
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
unset PKG_CONFIG_PATH CPATH LIBRARY_PATH CFLAGS CXXFLAGS CPPFLAGS LDFLAGS || true
export CC=clang CXX=clang++

echo "▶︎ Building freetype…"
( cd "$WORK/src/freetype"
  ./configure --prefix="$PREFIX" --enable-static --disable-shared --with-zlib=yes \
    --with-bzip2=no --with-png=no --with-harfbuzz=no --with-brotli=no
  make -j"$JOBS" && make install ) >>"$LOG" 2>&1

echo "▶︎ Building fribidi…"
( cd "$WORK/src/fribidi"
  ./configure --prefix="$PREFIX" --enable-static --disable-shared
  make -j"$JOBS" -C lib && make -C lib install && make install-pkgconfigDATA ) >>"$LOG" 2>&1

echo "▶︎ Building harfbuzz…"          # single-file build avoids needing meson
( cd "$WORK/src/harfbuzz"
  clang++ -std=c++17 -O2 -fno-exceptions -fno-rtti -DHAVE_PTHREAD=1 -c src/harfbuzz.cc -o harfbuzz.o
  ar rcs "$PREFIX/lib/libharfbuzz.a" harfbuzz.o
  mkdir -p "$PREFIX/include/harfbuzz" && cp src/hb*.h "$PREFIX/include/harfbuzz/"
  cat > "$PREFIX/lib/pkgconfig/harfbuzz.pc" <<PC
Name: harfbuzz
Description: HarfBuzz text shaping
Version: 15.2.0
Libs: -L$PREFIX/lib -lharfbuzz -lc++
Cflags: -I$PREFIX/include/harfbuzz
PC
) >>"$LOG" 2>&1

echo "▶︎ Building libass…"
( cd "$WORK/src/libass"
  ./configure --prefix="$PREFIX" --enable-static --disable-shared \
    --disable-fontconfig --disable-libunibreak
  make -j"$JOBS" && make install ) >>"$LOG" 2>&1

echo "▶︎ Building dav1d…"
( cd "$WORK/src/dav1d"
  meson setup build --prefix="$PREFIX" --libdir=lib --buildtype=release \
    --default-library=static -Denable_tools=false -Denable_tests=false
  ninja -C build install ) >>"$LOG" 2>&1

echo "▶︎ Building ffmpeg (a few minutes)…"
( cd "$WORK/src/ffmpeg"
  ./configure --prefix=/usr/local --cc=clang --arch=arm64 \
    --pkg-config-flags=--static --disable-autodetect --disable-network \
    --disable-doc --disable-ffplay --disable-debug --enable-static --disable-shared \
    --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-bzlib \
    --enable-iconv --enable-libass --enable-libdav1d
  make -j"$JOBS" ffmpeg ffprobe ) >>"$LOG" 2>&1

mkdir -p "$DEST/licenses"
for t in ffmpeg ffprobe; do
  install -m 755 "$WORK/src/ffmpeg/$t" "$DEST/$t"
  strip -x "$DEST/$t" 2>/dev/null
done
cp "$WORK/src/ffmpeg/COPYING.LGPLv2.1" "$DEST/licenses/FFmpeg-LGPLv2.1.txt"
cp "$WORK/src/fribidi/COPYING"  "$DEST/licenses/FriBidi-LGPLv2.1.txt"
cp "$WORK/src/harfbuzz/COPYING" "$DEST/licenses/HarfBuzz-MIT.txt"
cp "$WORK/src/libass/COPYING"   "$DEST/licenses/libass-ISC.txt"
cp "$WORK/src/dav1d/COPYING"    "$DEST/licenses/dav1d-BSD.txt"
cp "$WORK/src/freetype/docs/FTL.TXT" "$DEST/licenses/FreeType-FTL.txt"
{ echo "Bundled command-line tools: ffmpeg and ffprobe (LGPL v2.1 or later)."
  echo "Corresponding source code, unmodified:"
  while read -r name version sha url; do [[ -n "$name" ]] && echo "  $name $version  $url"; done <<< "$SOURCES"
  echo; echo "Build script: https://github.com/chasecheney/mp4tools/blob/main/scripts/build_ffmpeg.sh"
  echo; echo "ffmpeg build options:"
  "$DEST/ffmpeg" -hide_banner -buildconf | grep -e '--'; } > "$DEST/licenses/SOURCES.txt"

"$SCRIPT_DIR/check_ffmpeg.sh" "$DEST"
rm -rf "$WORK"
echo "✅ ffmpeg and ffprobe are in $DEST"
