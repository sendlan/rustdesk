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
  libxdo-dev libpam0g-dev libopus-dev unzip ninja-build zip libssl-dev libdbus-1-dev \
  libyuv-dev libaom-dev libvpx-dev

# Debian trixie's libyuv-dev ships headers and libyuv.so but no libyuv.pc,
# so scrap's pkg-config probe (feature linux-pkg-config) cannot find it.
MULTIARCH=$(gcc -dumpmachine)
cat > "/usr/lib/$MULTIARCH/pkgconfig/libyuv.pc" <<'EOF'
prefix=/usr
libdir=${prefix}/lib/@MULTIARCH@
includedir=${prefix}/include

Name: libyuv
Description: YUV scaling and conversion library
Version: 0.0.1904
Libs: -L${libdir} -lyuv
Cflags: -I${includedir}
EOF
sed -i "s/@MULTIARCH@/$MULTIARCH/" "/usr/lib/$MULTIARCH/pkgconfig/libyuv.pc"
pkg-config --modversion libyuv

. "$HOME/.cargo/env" 2>/dev/null || true
if ! command -v cargo >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
  . "$HOME/.cargo/env"
fi
rustc --version
# flutter_rust_bridge_codegen formats its generated bridge_generated.rs with rustfmt;
# the minimal toolchain profile does not include it.
rustup component add rustfmt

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
  # The flutter tool refuses to run unless the SDK directory is a git clone
  # ("The Flutter directory is not a clone of the GitHub project"). The official
  # loong64 tarball ships without .git, so fake a minimal repo like the local
  # build machine does: track everything, one commit, tag, dead remote.
  git -C "$FLUTTER_DIR" init -q
  git -C "$FLUTTER_DIR" config user.name a
  git -C "$FLUTTER_DIR" config user.email a@b
  git -C "$FLUTTER_DIR" add -A 2>/dev/null
  git -C "$FLUTTER_DIR" -c commit.gpgsign=false commit -q -m init
  git -C "$FLUTTER_DIR" tag 3.45.0
  git -C "$FLUTTER_DIR" remote add origin /nonexistent-local-flutter
fi
export PATH="$FLUTTER_DIR/bin:$PATH"
export FLUTTER_PREBUILT_ENGINE_VERSION=efede77a24d2a7737ae2e339d1f0693fe0d356a1

cd "$SRC"

# --- loong64 patches already live in the tree (committed). Verify integrity. ---
bash patches/apply.sh --check

# --- Bridge codegen (gitignored generated files, must run every clean build) ---
# Build codegen 1.80.1 from its official crates.io source. Its lockfile pins
# linux-raw-sys 0.1.4 (clap 4.1 -> is-terminal 0.4.4 -> rustix 0.36), which has
# no loongarch64 tables. is-terminal >=0.4.16 uses libc at runtime instead of
# rustix, and clap 4.1's is-terminal req (0.4.1) accepts it, so a semver
# compatible `cargo update` removes the linux-raw-sys 0.1.x subgraph entirely.
# Everything compiles from crates.io sources; no prebuilt binaries involved.
CODEGEN_DIR=/tmp/frb-codegen
if [ ! -x "$CODEGEN_DIR/target/release/flutter_rust_bridge_codegen" ]; then
  mkdir -p "$CODEGEN_DIR/.cargo" "$CODEGEN_DIR/vendor"
  cat > "$CODEGEN_DIR/.cargo/config.toml" <<'EOF'
[patch.crates-io]
is-terminal = { path = "vendor/is-terminal-0.4.16" }
EOF
  curl -sSL -o /tmp/ist.crate https://static.crates.io/crates/is-terminal/is-terminal-0.4.16.crate
  tar xf /tmp/ist.crate -C "$CODEGEN_DIR/vendor"
  curl -sSL -o /tmp/fbrc.crate https://static.crates.io/crates/flutter_rust_bridge_codegen/flutter_rust_bridge_codegen-1.80.1.crate
  tar xf /tmp/fbrc.crate -C "$CODEGEN_DIR"
  cd "$CODEGEN_DIR/flutter_rust_bridge_codegen-1.80.1"
  cargo update -p is-terminal --precise 0.4.16
  cargo build --release
  cp target/release/flutter_rust_bridge_codegen /usr/local/bin/
  flutter_rust_bridge_codegen --version
  cd "$SRC"
fi
# ffigen wants LLVM's base dir (it appends /lib/libclang.so itself).
LLVM_BASE=$(dirname "$(dirname "$(find /usr/lib -name libclang.so 2>/dev/null | head -1)")")
flutter --version
(cd "$SRC/flutter" && flutter pub get)
flutter_rust_bridge_codegen \
  --rust-input ./src/flutter_ffi.rs \
  --dart-output ./flutter/lib/generated_bridge.dart \
  --llvm-path "$LLVM_BASE"

# --- pub-cache compatibility patches (Flutter 3.45 / Dart 3.13) ---
python3 patches/pubcache/fix-google-fonts.py
python3 patches/pubcache/fix-extended-text.py

# Some nix versions (e.g. 0.23/0.25 via evdev, portable-pty, shared_memory)
# predate loongarch64 ioctl consts. Only nix 0.26 is covered by the vendored
# patch. Fetch first so Cargo extracts crate sources, then add the same one-line
# arch to every nix ioctl source that still needs it. Idempotent and version-
# agnostic: source already patched -> skip; layout changed -> warn and let the
# build decide (never fail the build here).
cargo fetch --locked
while IFS= read -r f; do
  if grep -q 'target_arch = "loongarch64"' "$f"; then
    continue
  fi
  if grep -q 'target_arch = "riscv64"' "$f"; then
    sed -i 's/target_arch = "riscv64"/target_arch = "riscv64", target_arch = "loongarch64"/g' "$f"
    echo "patched nix ioctl consts for loongarch64: $f"
  else
    echo "warning: no riscv64 anchor in $f; nix ioctl patch skipped" >&2
  fi
done < <(find "$HOME/.cargo/registry/src" -path '*/nix-*/src/sys/ioctl/linux.rs' 2>/dev/null)

# mozjpeg-sys 2.2.2 declares WITH_SIMD on loongarch64 but ships no jsimd backend
# for it, leaving 26 undefined jsimd_* symbols (librustdesk.so fails to load).
# Force jsimd_none.c into the build on unsupported arches. Idempotent; with_simd
# is enabled by an upstream dep so we edit the source, not the feature set.
while IFS= read -r f; do
  if grep -q 'simd_backend_supported' "$f"; then
    continue
  fi
  anchor='    if !with_simd {'
  if grep -qF "$anchor" "$f"; then
    python3 - "$f" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '    if !with_simd {\n        c.file("vendor/jsimd_none.c");'
new = ('    let simd_backend_supported = matches!(target_arch.as_str(), "x86_64" | "x86" | "mips" | "powerpc" | "powerpc64" | "arm" | "aarch64");\n'
       '    if !with_simd || !simd_backend_supported {\n'
       '        c.file("vendor/jsimd_none.c");')
if old in s:
    open(p, 'w').write(s.replace(old, new, 1))
PY
    echo "patched mozjpeg-sys SIMD backend guard: $f"
  else
    echo "warning: mozjpeg-sys build.rs anchor changed; SIMD patch skipped" >&2
  fi
done < <(find "$HOME/.cargo/registry/src" -path '*/mozjpeg-sys-*/src/build.rs' 2>/dev/null)

# --- Rust lib (linux-pkg-config -> system libopus, no vcpkg needed) ---
export CARGO_BUILD_JOBS=4
export MAKEFLAGS=-j4
export CXXFLAGS="-include cstdint"   # webm-sys mkvparser.cc needs <cstdint>
cargo build --locked --features flutter,linux-pkg-config --lib --release

# --- Flutter + deb via upstream build.py ---
export DEB_ARCH=loong64
# Cross-built loong64 bundle has no DRM/KMS capture backend (no libdrmtap), so
# skip the drm feature that upstream 1.5.5 enables by default for Linux Flutter.
python3 build.py --flutter --skip-cargo --no-drm

deb=$(ls rustdesk-*.deb | head -1)
# Name artifacts <version>-<arch>, deriving version from the built package so
# the file name always matches the package's own Version field.
version=${deb#rustdesk-}; version=${version%.deb}
arch=loong64
final="rustdesk-${version}-${arch}.deb"
cp "$deb" "$OUT/$final"
sha256sum "$OUT/$final" > "$OUT/$final.sha256"
ls -lh "$OUT"
