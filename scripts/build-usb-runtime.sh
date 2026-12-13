#!/usr/bin/env bash
# Build a separate USB/IP candidate from *pinned* upstream archives. Never installs a runtime.
set -euo pipefail
usage() {
    echo "Usage: bash $0 [--prepare-only] NEW_BUILD_DIRECTORY [ARCHIVE_DIRECTORY QBRIDGE_CHECKOUT]" >&2
    exit 2
}

prepare=false
if [[ ${1:-} == --prepare-only ]]; then prepare=true; shift; fi
[[ $# == 1 || $# == 3 ]] || usage
[[ ${MSYSTEM:-} == CLANG64 || $prepare == true ]] || usage

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
work=$(realpath -m -- "$1")
if [[ "$work" =~ [[:space:]] ]]; then
    echo "QEMU requires a build path without spaces." >&2; exit 2
fi
# mkdir is intentionally exclusive. Never patch a checkout, an installed VM or a previous build.
mkdir -- "$work"
if git -C "$work" rev-parse --is-inside-work-tree 2>/dev/null | grep -qx true; then
    echo "Use a new directory outside a Git working tree." >&2; exit 2
fi
base_id=c3f4008
runtime_id=$base_id-usb1
source_sha=6c5658e99af8e9a33bc6e8656cf1bb2783c0735a41aa69b77a9a0ca40923912b
binary_sha=0fe99ea5a6232547e9897442fa9457e1c79897bf14a16b6c601bb4f9bde52872
manifest_sha=e2f810d010926d574fdf7392f2f2879543f43340ea25bf633a0c5cc8a247f1cd
qbridge_commit=42cf5d4d34372b82d3856b9e5c51c01bb80fe97c
rust_toolchain=nightly-2026-11-03-x86_64-pc-windows-gnullvm
release=https://github.com/reims-go/reims-vgpu/releases/download/runtime-$base_id
source_name=reims-runtime-src-$base_id.tar.zst
binary_name=reims-runtime-win-x64-$base_id.tar.zst

verify() {
    local actual
    actual=$(sha256sum -- "$1" | cut -d ' ' -f 1)
    [[ $actual == "$2" ]] || { echo "SHA-256 mismatch: $1" >&2; exit 1; }
}

if [[ $# == 1 ]]; then
    archives=$work/download
    bridge=$work/upstream-qbridge
    mkdir -- "$archives"
    for name in "$source_name" "$binary_name"; do
        curl --fail --location --proto '=https' --proto-redir '=https' --retry 3 \
            --output "$archives/$name" "$release/$name"
    done
    git init -q "$bridge"
    git -C "$bridge" fetch --no-tags --depth=1 https://github.com/maasir554/qbridge.git "$qbridge_commit"
else
    archives=$(realpath -- "$2")
    bridge=$(realpath -- "$3")
fi
verify "$archives/$source_name" "$source_sha"
verify "$archives/$binary_name" "$binary_sha"
[[ $(git -C "$bridge" rev-parse --verify "$qbridge_commit^{commit}") == "$qbridge_commit" ]]

mkdir -- "$work/src" "$work/official" "$work/qbridge-source"
unpack() {
    # GNU tar + zstd in MSYS2 or Linux; Windows 10's inbox tar may not support zstd.
    # The upstream QEMU tree has dangling documentation links and forward
    # references. On Windows, materialize build links after their targets;
    # no Developer Mode, elevated link privilege or system tar is required.
    zstd -qdc -- "$1" | python "$project/scripts/unpack-usb-runtime.py" "$2"
}
unpack "$archives/$binary_name" "$work/official"
base=$work/official/reims-runtime-win-x64-$base_id
verify "$base/manifest.json" "$manifest_sha"
unpack "$archives/$source_name" "$work/src"
release_source=$work/src/reims-runtime-src-$base_id
reims=$release_source/reims-vgpu-$base_id
qemu=$reims/vendor/qemu
qbridge=$work/qbridge-source
bridge_prefix=$work/qbridge-prefix
meson_patch=$qbridge/qemu/patches/0001-hw-usb-build-usb-ip-when-qbridge-is-installed.patch
git -C "$bridge" archive "$qbridge_commit" | tar -xf - -C "$qbridge"
git -c core.autocrlf=false -C "$qbridge" apply "$project/patches/qbridge-windows-transport.patch"
git -c core.autocrlf=false -C "$qemu" apply "$meson_patch" "$project/patches/qemu-xhci-segmented-transfer-ring.patch"
cp -- "$qbridge/qemu/hw/usb/dev-usbip.c" "$qemu/hw/usb/dev-usbip.c"

# Use the exact Metal2Vulkan tree shipped in the same verified source archive.
metal=50b6b515df14434eeaa2319cdca88b501dcbcce5
for crate in metal2vulkan metal2vulkan-runtime; do
    path="../metal2vulkan-${metal:0:7}/crates/$crate"
    test -f "$reims/$path/Cargo.toml"
    grep -Fxq "$crate = { git = \"https://github.com/reims-go/metal2vulkan\", rev = \"$metal\" }" "$reims/Cargo.toml"
    sed -i "s!^$crate = .*!$crate = { path = \"$path\" }!" "$reims/Cargo.toml"
    grep -Fxq "$crate = { path = \"$path\" }" "$reims/Cargo.toml"
done
if [[ $prepare == true ]]; then
    echo "Prepared $runtime_id sources only; no compiler, VM or USB device was started."
    exit 0
fi

windows=$(cygpath -u "${SYSTEMROOT:-${WINDIR:-C:/Windows}}")
export CC=clang CXX=clang++ AR=llvm-ar CMAKE_GENERATOR=Ninja
export CC_x86_64_pc_windows_gnullvm=clang CXX_x86_64_pc_windows_gnullvm=clang++ AR_x86_64_pc_windows_gnullvm=llvm-ar
export RUSTUP_TOOLCHAIN=$rust_toolchain
rustup run "$rust_toolchain" rustc --version
mkdir -- "$work/qemu-build" "$work/overlay"
cmake -S "$qbridge" -B "$work/qbridge-build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$(cygpath -m "$bridge_prefix")" \
    -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DCMAKE_INSTALL_LIBDIR=lib \
    -DQBRIDGE_BUILD_SHARED=ON -DQBRIDGE_BUILD_CLI=OFF
cmake --build "$work/qbridge-build" --parallel 3
cp -- /clang64/bin/libc++.dll "$work/qbridge-build/"
ctest --test-dir "$work/qbridge-build" --output-on-failure
cmake --install "$work/qbridge-build"

export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-3}"
export CARGO_TARGET_DIR="$(cygpath -m "$work/rust-target")"
(cd -- "$reims" && rustup run "$rust_toolchain" cargo xtask dist --platform vulkan)

dist="$work/rust-target/dist-vulkan"
export PKG_CONFIG_PATH="$(cygpath -m "$dist/lib/pkgconfig");$(cygpath -m "$bridge_prefix/lib/pkgconfig")"
pkgconf --exists reims-vgpu qbridge
(
    cd -- "$work/qemu-build"
    "$qemu/configure" --target-list=x86_64-softmmu --enable-whpx --enable-reims-vgpu \
        --enable-spice-protocol --enable-usb-redir --enable-gnutls \
        --disable-sdl --enable-gtk --enable-slirp --enable-libusb --disable-guest-agent \
        --disable-docs --disable-tests --disable-werror --bindir=bin
)
ninja -C "$work/qemu-build" -j 3 qemu-system-x86_64.exe

overlay="$work/overlay"
mkdir -- "$overlay/bin"
cp -- "$work/qemu-build/qemu-system-x86_64.exe" "$bridge_prefix/bin/libqbridge.dll" \
    "$dist/bin/reims-vgpu-compile.exe" "$overlay/bin/"
# c3f4008 already ships libfdt-1.dll and the corresponding license.
test -f "$base/qemu/bin/libfdt-1.dll"

# Confirm that the official runtime plus the overlay can start outside CLANG64.
# Do this before publishing any local output package.
probe_bin="$work/probe-bin"
cp -a -- "$base/qemu/bin" "$probe_bin"
cp -- "$overlay/bin/"* "$probe_bin/"
packed_qemu="$probe_bin/qemu-system-x86_64.exe"
for device in usb-ip usb-redir reims-graphics-pci; do
    output=$(PATH="$windows/System32:$windows" "$packed_qemu" -device "$device,help")
    grep -Fq "$device options:" <<<"$output"
done
output=$(PATH="$windows/System32:$windows" "$packed_qemu" -accel help)
grep -Eq '^whpx[[:space:]]*$' <<<"$output"

python "$project/scripts/package-qbridge-runtime.py" \
    --base "$base" --runtime "$overlay" --qemu-source "$qemu" --qbridge-source "$qbridge" \
    --qbridge-commit "$qbridge_commit" --reims-release-source "$release_source" \
    --release-id "$runtime_id" --output "$work/dist"
