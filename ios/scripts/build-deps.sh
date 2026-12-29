#!/usr/bin/env bash
# Build pinned dav1d (AV1) and libvpx (VP8/VP9) static xcframeworks for iOS
# device (arm64) and simulator (arm64 + x86_64).
#
# Requirements (macOS):
#   - Xcode 16+ command line tools (clang, lipo, xcodebuild, xcrun)
#   - Homebrew: `brew install meson ninja nasm`
#
# Outputs (git-ignored):
#   ios/Vendor/dav1d.xcframework
#   ios/Vendor/libvpx.xcframework
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="$IOS_DIR/Vendor"
WORK_DIR="${MINIPLAYER_DEPS_CACHE:-$IOS_DIR/build/deps}"
MIN_IOS="17.0"

# Pinned upstream sources and SHA-256 checksums.
DAV1D_COMMIT="c3c3000b24cf59017a44506624ce7151ba4ec691" # closest release: 1.5.5
DAV1D_URL="https://code.videolan.org/videolan/dav1d/-/archive/${DAV1D_COMMIT}/dav1d-${DAV1D_COMMIT}.tar.gz"
DAV1D_SHA256="1cb68a7fee4ae490eb626bd6286e5f676fb5131db74481c870a8b649ea9657f0"

LIBVPX_COMMIT="412e65ee8101d8aef9a8b3c388c8d2e3ea467618" # v1.17.0-133-g412e65ee8
LIBVPX_URL="https://github.com/webmproject/libvpx/archive/${LIBVPX_COMMIT}.tar.gz"
LIBVPX_SHA256="aa3f8d4a4a50c7c5595da42bb3546613615a5c5e4c5451ff1b31c135cd1c7a31"

log() { printf '\033[1;34m[build-deps]\033[0m %s\n' "$*"; }

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "[build-deps] iOS xcframework builds require macOS with Xcode 16+; current OS is $(uname -s)." >&2
  exit 1
fi

for tool in curl tar shasum xcrun xcodebuild lipo meson ninja nasm make; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "[build-deps] missing required tool: $tool (install Homebrew deps with: brew install meson ninja nasm)" >&2
    exit 1
  }
done

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SIM_SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
IOS_CLANG="$(xcrun --sdk iphoneos --find clang)"
IOS_CLANGXX="$(xcrun --sdk iphoneos --find clang++)"
SIM_CLANG="$(xcrun --sdk iphonesimulator --find clang)"
SIM_CLANGXX="$(xcrun --sdk iphonesimulator --find clang++)"
AR_TOOL="$(xcrun --sdk iphoneos --find ar)"
RANLIB_TOOL="$(xcrun --sdk iphoneos --find ranlib)"
STRIP_TOOL="$(xcrun --sdk iphoneos --find strip)"
NASM_TOOL="$(command -v nasm)"

mkdir -p "$VENDOR_DIR" "$WORK_DIR/downloads"

download_and_verify() {
  local name="$1" url="$2" expected_sha="$3" dest="$4"
  if [[ ! -f "$dest" ]]; then
    log "Downloading $name"
    curl -fSL --retry 3 "$url" -o "$dest.tmp"
    mv "$dest.tmp" "$dest"
  fi
  local actual_sha
  actual_sha="$(shasum -a 256 "$dest" | awk '{print $1}')"
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    echo "[build-deps] SHA-256 mismatch for $name ($dest)" >&2
    echo "  expected: $expected_sha" >&2
    echo "  actual:   $actual_sha" >&2
    rm -f "$dest"
    exit 1
  fi
  log "Verified $name SHA-256: $actual_sha"
}

write_dav1d_cross_file() {
  local out="$1" cc="$2" sdk="$3" cpu_family="$4" cpu="$5" min_flag="$6"
  cat > "$out" <<EOF
[binaries]
c = '$cc'
ar = '$AR_TOOL'
strip = '$STRIP_TOOL'
nasm = '$NASM_TOOL'

[built-in options]
c_args = ['-arch', '$cpu', '-isysroot', '$sdk', '$min_flag']
c_link_args = ['-arch', '$cpu', '-isysroot', '$sdk', '$min_flag']

[properties]
needs_exe_wrapper = true

[host_machine]
system = 'darwin'
cpu_family = '$cpu_family'
cpu = '$cpu'
endian = 'little'
EOF
}

build_dav1d() {
  local tar_path="$WORK_DIR/downloads/dav1d-${DAV1D_COMMIT}.tar.gz"
  local src_dir="$WORK_DIR/dav1d-src"
  download_and_verify "dav1d" "$DAV1D_URL" "$DAV1D_SHA256" "$tar_path"

  rm -rf "$src_dir" "$WORK_DIR/dav1d-build" "$WORK_DIR/dav1d-stage"
  mkdir -p "$src_dir" "$WORK_DIR/dav1d-build" "$WORK_DIR/dav1d-stage"
  tar -xzf "$tar_path" --strip-components=1 -C "$src_dir"

  local meson_opts=(
    --buildtype=release
    -Ddefault_library=static
    -Dbitdepths="['8','16']"
    -Denable_tools=false
    -Denable_tests=false
    -Denable_examples=false
    -Denable_docs=false
    -Dlogging=false
    -Dtrim_dsp=true
  )

  # Device arm64
  write_dav1d_cross_file "$WORK_DIR/dav1d-build/cross-ios-arm64.ini" \
    "$IOS_CLANG" "$IOS_SDK" aarch64 arm64 "-mios-version-min=${MIN_IOS}"
  log "Building dav1d (iphoneos arm64)"
  meson setup "$WORK_DIR/dav1d-build/ios-arm64" "$src_dir" \
    --cross-file "$WORK_DIR/dav1d-build/cross-ios-arm64.ini" \
    --prefix "$WORK_DIR/dav1d-stage/ios-arm64" \
    "${meson_opts[@]}"
  ninja -C "$WORK_DIR/dav1d-build/ios-arm64" -j "$JOBS" install

  # Simulator arm64
  write_dav1d_cross_file "$WORK_DIR/dav1d-build/cross-sim-arm64.ini" \
    "$SIM_CLANG" "$SIM_SDK" aarch64 arm64 "-mios-simulator-version-min=${MIN_IOS}"
  log "Building dav1d (iphonesimulator arm64)"
  meson setup "$WORK_DIR/dav1d-build/sim-arm64" "$src_dir" \
    --cross-file "$WORK_DIR/dav1d-build/cross-sim-arm64.ini" \
    --prefix "$WORK_DIR/dav1d-stage/sim-arm64" \
    "${meson_opts[@]}"
  ninja -C "$WORK_DIR/dav1d-build/sim-arm64" -j "$JOBS" install

  # Simulator x86_64
  write_dav1d_cross_file "$WORK_DIR/dav1d-build/cross-sim-x86_64.ini" \
    "$SIM_CLANG" "$SIM_SDK" x86_64 x86_64 "-mios-simulator-version-min=${MIN_IOS}"
  log "Building dav1d (iphonesimulator x86_64)"
  meson setup "$WORK_DIR/dav1d-build/sim-x86_64" "$src_dir" \
    --cross-file "$WORK_DIR/dav1d-build/cross-sim-x86_64.ini" \
    --prefix "$WORK_DIR/dav1d-stage/sim-x86_64" \
    "${meson_opts[@]}"
  ninja -C "$WORK_DIR/dav1d-build/sim-x86_64" -j "$JOBS" install

  mkdir -p "$WORK_DIR/dav1d-stage/sim-fat"
  lipo -create \
    "$WORK_DIR/dav1d-stage/sim-arm64/lib/libdav1d.a" \
    "$WORK_DIR/dav1d-stage/sim-x86_64/lib/libdav1d.a" \
    -output "$WORK_DIR/dav1d-stage/sim-fat/libdav1d.a"

  rm -rf "$VENDOR_DIR/dav1d.xcframework"
  log "Creating Vendor/dav1d.xcframework"
  xcodebuild -create-xcframework \
    -library "$WORK_DIR/dav1d-stage/ios-arm64/lib/libdav1d.a" \
    -headers "$WORK_DIR/dav1d-stage/ios-arm64/include" \
    -library "$WORK_DIR/dav1d-stage/sim-fat/libdav1d.a" \
    -headers "$WORK_DIR/dav1d-stage/sim-arm64/include" \
    -output "$VENDOR_DIR/dav1d.xcframework"
}

build_libvpx_slice() {
  local slice="$1" src_dir="$2" target="$3" cc="$4" cxx="$5" sdk="$6" arch="$7" min_flag="$8"
  shift 8
  local bdir="$WORK_DIR/libvpx-build/$slice"
  local sdir="$WORK_DIR/libvpx-stage/$slice"
  mkdir -p "$bdir" "$sdir"
  log "Building libvpx ($slice)"
  (
    cd "$bdir"
    CC="$cc" CXX="$cxx" LD="$cc" AR="$AR_TOOL" RANLIB="$RANLIB_TOOL" STRIP="$STRIP_TOOL" \
    CFLAGS="-arch $arch -isysroot $sdk $min_flag" \
    CXXFLAGS="-arch $arch -isysroot $sdk $min_flag" \
    LDFLAGS="-arch $arch -isysroot $sdk $min_flag" \
    "$src_dir/configure" \
      --prefix="$sdir" \
      --target="$target" \
      --disable-avx512 \
      --disable-examples \
      --disable-install-docs \
      --disable-install-srcs \
      --disable-unit-tests \
      --disable-dependency-tracking \
      --disable-vp8-encoder \
      --disable-vp9-encoder \
      --enable-vp8-decoder \
      --enable-vp9-decoder \
      --enable-postproc \
      --enable-realtime-only \
      --enable-vp9-highbitdepth \
      --size-limit=16384x16384 \
      "$@"
    make -j "$JOBS"
    make install
  )
}

build_libvpx() {
  local tar_path="$WORK_DIR/downloads/libvpx-${LIBVPX_COMMIT}.tar.gz"
  local src_dir="$WORK_DIR/libvpx-src"
  download_and_verify "libvpx" "$LIBVPX_URL" "$LIBVPX_SHA256" "$tar_path"

  rm -rf "$src_dir" "$WORK_DIR/libvpx-build" "$WORK_DIR/libvpx-stage"
  mkdir -p "$src_dir" "$WORK_DIR/libvpx-build" "$WORK_DIR/libvpx-stage"
  tar -xzf "$tar_path" --strip-components=1 -C "$src_dir"

  # Device arm64 (matches realtime arm64 config)
  build_libvpx_slice "ios-arm64" "$src_dir" "arm64-darwin-gcc" \
    "$IOS_CLANG" "$IOS_CLANGXX" "$IOS_SDK" arm64 "-mios-version-min=${MIN_IOS}" \
    --disable-neon-dotprod --disable-neon-i8mm --disable-sve --disable-runtime-cpu-detect

  # Simulator arm64 (libvpx uses arm64-darwin-gcc with iphonesimulator sysroot)
  build_libvpx_slice "sim-arm64" "$src_dir" "arm64-darwin-gcc" \
    "$SIM_CLANG" "$SIM_CLANGXX" "$SIM_SDK" arm64 "-mios-simulator-version-min=${MIN_IOS}" \
    --disable-neon-dotprod --disable-neon-i8mm --disable-sve --disable-runtime-cpu-detect

  # Simulator x86_64
  build_libvpx_slice "sim-x86_64" "$src_dir" "x86_64-iphonesimulator-gcc" \
    "$SIM_CLANG" "$SIM_CLANGXX" "$SIM_SDK" x86_64 "-mios-simulator-version-min=${MIN_IOS}" \
    --enable-pic

  mkdir -p "$WORK_DIR/libvpx-stage/sim-fat"
  lipo -create \
    "$WORK_DIR/libvpx-stage/sim-arm64/lib/libvpx.a" \
    "$WORK_DIR/libvpx-stage/sim-x86_64/lib/libvpx.a" \
    -output "$WORK_DIR/libvpx-stage/sim-fat/libvpx.a"

  rm -rf "$VENDOR_DIR/libvpx.xcframework"
  log "Creating Vendor/libvpx.xcframework"
  xcodebuild -create-xcframework \
    -library "$WORK_DIR/libvpx-stage/ios-arm64/lib/libvpx.a" \
    -headers "$WORK_DIR/libvpx-stage/ios-arm64/include" \
    -library "$WORK_DIR/libvpx-stage/sim-fat/libvpx.a" \
    -headers "$WORK_DIR/libvpx-stage/sim-arm64/include" \
    -output "$VENDOR_DIR/libvpx.xcframework"
}

build_dav1d
build_libvpx
log "Done: $VENDOR_DIR/dav1d.xcframework and $VENDOR_DIR/libvpx.xcframework"
