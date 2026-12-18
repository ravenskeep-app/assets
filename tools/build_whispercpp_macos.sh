#!/usr/bin/env bash
# Build whisper.cpp's whisper-server for macOS, RavensKeep's transcription engine on a Mac:
# Metal on Apple Silicon, the processor on Intel.
#
# whisper.cpp's own releases have no Mac whisper-server, so it's built here. The result is one
# universal program, statically linked, so it needs nothing next to it:
#   * arm64 with Metal, its shaders embedded in the program (GGML_METAL_EMBED_LIBRARY), so no
#     .metallib travels with it and Xcode's Metal compiler isn't needed;
#   * x86_64 with Metal off: Metal on Intel graphics is often slow or unreliable.
# GGML_NATIVE is off, so it doesn't depend on the build machine's processor. The x86_64 half
# then needs AVX2, FMA and F16C, which every Intel Mac that runs macOS 14 has.
# It's signed ad hoc after lipo, because Apple Silicon won't run unsigned code.
#
# Needs git, CMake, and Xcode's command line tools (xcode-select --install). Full Xcode isn't
# needed.
#
# Usage:
#   tools/build_whispercpp_macos.sh
#       builds into the "whispercpp" folder in RavensKeep's data folder, where
#       Settings > AI > Transcription Model looks for it.
#   tools/build_whispercpp_macos.sh --dest out/whispercpp --zip out/whispercpp-metal-macos-universal.zip
#       what the release workflow in ravenskeep-app/assets runs (it keeps a copy of this
#       script; change both together): also zip the build for the app's Install button, and
#       write the zip's SHA-256 next to it.
#
# Options: --tag v1.9.5 (whisper.cpp's version), --dest DIR, --zip FILE, --work DIR (where the
# source and the builds go, by default $TMPDIR/rkwc).
set -euo pipefail

tag="v1.9.5"
dest=""
zip=""
work="${TMPDIR:-/tmp}/rkwc"
while [ $# -gt 0 ]; do
  case "$1" in
    --tag) tag="$2"; shift 2 ;;
    --dest) dest="$2"; shift 2 ;;
    --zip) zip="$2"; shift 2 ;;
    --work) work="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then echo "This builds the macOS whisper-server; run it on a Mac." >&2; exit 1; fi
for tool in git cmake lipo codesign; do
  command -v "$tool" >/dev/null || { echo "$tool isn't on PATH." >&2; exit 1; }
done
if [ -z "$dest" ]; then
  dest="${RAVENSKEEP_HOME:-$HOME/Library/Application Support/RavensKeep}/whispercpp"
fi

src="$work/w"
if [ -d "$src/.git" ]; then
  git -C "$src" fetch --depth 1 origin tag "$tag"
  git -C "$src" checkout --force "$tag"
else
  mkdir -p "$work"
  git clone --depth 1 --branch "$tag" https://github.com/ggml-org/whisper.cpp.git "$src"
fi

jobs="$(sysctl -n hw.ncpu)"
for arch in arm64 x86_64; do
  metal=OFF
  [ "$arch" = arm64 ] && metal=ON
  build="$work/b-$arch"
  cmake -S "$src" -B "$build" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.4 \
    -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF \
    -DGGML_METAL="$metal" -DGGML_METAL_EMBED_LIBRARY="$metal" \
    -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_TESTS=OFF -DWHISPER_SDL2=OFF
  cmake --build "$build" --config Release --target whisper-server -j "$jobs"
  if [ "$(lipo -archs "$build/bin/whisper-server")" != "$arch" ]; then
    echo "The $arch build of whisper-server is $(lipo -archs "$build/bin/whisper-server")." >&2
    exit 1
  fi
done

mkdir -p "$dest"
lipo -create "$work/b-arm64/bin/whisper-server" "$work/b-x86_64/bin/whisper-server" -output "$dest/whisper-server"
chmod 755 "$dest/whisper-server"
codesign --force -s - "$dest/whisper-server"
# Statically linked: only system libraries and frameworks may be left to load, in either half.
# otool heads each half's list with a line ending in ":".
if otool -L -arch all "$dest/whisper-server" | grep -v -e ':$' -e '^[[:space:]]*/usr/lib/' -e '^[[:space:]]*/System/Library/'; then
  echo "whisper-server links a library that isn't part of macOS (above)." >&2
  exit 1
fi
# whisper.cpp and ggml are MIT licensed: the notice travels with the program.
cp "$src/LICENSE" "$dest/LICENSE-whisper.cpp.txt"

if [ -n "$zip" ]; then
  mkdir -p "$(dirname "$zip")"
  zip="$(cd "$(dirname "$zip")" && pwd)/$(basename "$zip")"
  rm -f "$zip"
  # zip takes options from $ZIP and $ZIPOPT, which a caller may have set for its own use.
  (cd "$dest" && env -u ZIP -u ZIPOPT zip -X -q "$zip" whisper-server LICENSE-whisper.cpp.txt)
  hash="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
  echo "$hash  $(basename "$zip")" > "$zip.sha256"
  echo "Zipped to $zip (sha256 $hash, $(stat -f %z "$zip") bytes)"
fi
echo "whisper.cpp $tag for macOS ($(lipo -archs "$dest/whisper-server")) is in $dest"
echo "RavensKeep uses it from there: Settings > AI > Transcription Model shows the build it found."
