#!/bin/bash
# Runs INSIDE the loong64 QEMU container (ghcr.io/loong64/debian:trixie).
# Builds RustDesk 1.5.3 loong64 and stages the .deb into /src/out/.
set -euxo pipefail

export DEBIAN_FRONTEND=noninteractive
SRC=/src
OUT=$SRC/out
mkdir -p "$OUT"

apt-get update
apt-get install -y --no-install-recommends \
  build-essential clang cmake curl git pkg-config python3 ca-certificates xz-utils \
  libgtk-3-dev libxcb-randr0-dev libxcb-shape0-dev libxcb-xfixes0-dev \
  libasound2-dev libpulse-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  libva-dev libunwind-dev libclang-dev libayatana-appindicator3-dev \
  libxdo-dev libpam0g-dev libopus-dev

. "$HOME/.cargo/env" 2>/dev/null || true
if ! command -v cargo >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
  . "$HOME/.cargo/env"
fi
rustc --version

# --- Flutter loong64 SDK (v2026.05.20.1, verified SHA256) ---
FLUTTER_DIR=/opt/flutter-loong64
if [ ! -x "$FLUTTER_DIR/bin/flutter" ]; then
  mkdir -p /opt/fldl && cd /opt/fldl
  BASE=https://github.com/Flutter-Dart-loong64/flutter-loong64-releases/releases/download/v2026.05.20.1
  # Keep the upstream file names: SHA256SUMS verifies by name.
  curl -sSL -O "$BASE/flutter-sdk-linux-loong64-20260520.1-9b43981fc5d6-dartae9f14de3805-enginea7a98649a2c8-fontconfig.tar.xz"
  curl -sSL -O "$BASE/flutter-engine-linux-loong64-gtk-20260520.1-a7a98649a2c8-dartae9f14de3805-fontconfig.tar.xz"
  curl -sSL -O "$BASE/SHA256SUMS"
  grep -E 'flutter-(sdk|engine)-linux' SHA256SUMS > check.txt
  sha256sum -c check.txt
  mkdir -p "$FLUTTER_DIR"
  tar xf flutter-sdk-linux-loong64-*.tar.xz -C "$FLUTTER_DIR" --strip-components=1
  # 引擎 tarball 的内容覆盖到 bin/cache/artifacts/engine/linux-loong64-release/
  ENGDIR="$FLUTTER_DIR/bin/cache/artifacts/engine/linux-loong64-release"
  mkdir -p "$ENGDIR"
  tar xf flutter-engine-linux-loong64-gtk-*.tar.xz -C "$ENGDIR"
  # Flutter's cache.isUpToDate check requires BOTH pkg dirs to exist, otherwise
  # it tries to re-download sky_engine.zip from storage.googleapis.com (404).
  # The SDK tarball carries sky_engine under engine/src/flutter/sky/packages/.
  SKY_SRC="$FLUTTER_DIR/engine/src/flutter/sky/packages/sky_engine"
  mkdir -p "$FLUTTER_DIR/bin/cache/pkg/flutter_gpu/lib"
  if [ -d "$SKY_SRC" ]; then
    cp -a "$SKY_SRC" "$FLUTTER_DIR/bin/cache/pkg/sky_engine"
  else
    echo "sky_engine source not found in SDK tarball" >&2
    exit 1
  fi
  cat > "$FLUTTER_DIR/bin/cache/pkg/flutter_gpu/pubspec.yaml" <<'EOF'
name: flutter_gpu
environment:
  sdk: ^3.10.0-0
EOF
  echo 'flutter_gpu' > "$FLUTTER_DIR/bin/cache/pkg/flutter_gpu/lib/gpu.dart"
fi
export PATH="$FLUTTER_DIR/bin:$PATH"
export FLUTTER_PREBUILT_ENGINE_VERSION=efede77a24d2a7737ae2e339d1f0693fe0d356a1

cd "$SRC"

# --- loong64 patches already live in the tree (committed). Verify integrity. ---
bash patches/apply.sh --check

# --- Bridge codegen (gitignored generated files, must run every clean build) ---
# Upstream codegen 1.80.1's own Cargo.lock pulls linux-raw-sys 0.1.4, which has
# no loongarch64 support, so `cargo install` cannot build it here. Use the
# prebuilt loong64 binary checked into tools/ (built on glibc 2.42, needs >=2.39;
# trixie ships 2.41). It is the exact same 1.80.1 version.
CODEGEN=/usr/local/bin/flutter_rust_bridge_codegen
if [ ! -x "$CODEGEN" ]; then
  test -f /src/tools/flutter_rust_bridge_codegen-1.80.1-loong64.gz
  echo '3664dea062e9a382a93436ef5e6241abc37beb369ab131e950dc1d55bc6a2b55  /src/tools/flutter_rust_bridge_codegen-1.80.1-loong64.gz' | sha256sum -c -
  gunzip -c /src/tools/flutter_rust_bridge_codegen-1.80.1-loong64.gz > "$CODEGEN"
  chmod +x "$CODEGEN"
fi
"$CODEGEN" --version
# ffigen wants LLVM's base dir (it appends /lib/libclang.so itself).
LLVM_BASE=$(dirname "$(dirname "$(find /usr/lib -name libclang.so 2>/dev/null | head -1)")")
flutter --version
flutter pub get
$CODEGEN \
  --rust-input ./src/flutter_ffi.rs \
  --dart-output ./flutter/lib/generated_bridge.dart \
  --llvm-path "$LLVM_BASE"

# --- pub-cache compatibility patches (Flutter 3.45 / Dart 3.13) ---
python3 patches/pubcache/fix-google-fonts.py
python3 patches/pubcache/fix-extended-text.py

# --- Rust lib (linux-pkg-config -> system libopus, no vcpkg needed) ---
export CARGO_BUILD_JOBS=4
export MAKEFLAGS=-j4
export CXXFLAGS="-include cstdint"   # webm-sys mkvparser.cc needs <cstdint>
cargo build --locked --features flutter,linux-pkg-config --lib --release

# --- Flutter + deb via upstream build.py ---
export DEB_ARCH=loong64
python3 build.py --flutter --skip-cargo

deb=$(ls rustdesk-*.deb | head -1)
cp "$deb" "$OUT/"
sha256sum "$OUT/$deb" > "$OUT/$deb.sha256"
ls -lh "$OUT"
