#!/bin/bash
set -euo pipefail

packages=$(cd "$(dirname "$0")/../Packages" && pwd)
source_dir=${INSTERM_SSH_SOURCE_DIR:-"$HOME/Library/Mobile Documents/com~apple~CloudDocs/iOS/Insterm SSH Sources"}
openssl_version=3.5.10
libssh2_revision=373022ad26bb8f6e446fcfe9dbcfee405f25d0bb
jobs=${INSTERM_SSH_BUILD_JOBS:-3}
command -v cmake >/dev/null || { echo "CMake is required to rebuild the SSH framework." >&2; exit 1; }

# 通常のXcodeビルドはソースを使わない。再生成する場合だけ、保管先のアーカイブを照合する。
if [[ ! -d $source_dir ]]; then
    echo "SSH source archive directory not found: $source_dir" >&2
    echo "Set INSTERM_SSH_SOURCE_DIR to the archive directory described in Packages/README.md." >&2
    exit 1
fi
source_dir=$(cd "$source_dir" && pwd)
(cd "$source_dir" && shasum -a 256 -c "$packages/SSH-SHA256SUMS")
work=$(mktemp -d "${TMPDIR:-/tmp}/insterm-ssh-build.XXXXXX")
trap 'rm -rf "$work"' EXIT
export ZERO_AR_DATE=1

build_slice() (
    local sdk=$1 arch=$2 openssl_target=$3 triple=$4
    local slice="$work/$sdk-$arch"
    local prefix="$slice/openssl-install"
    local sdkroot clang
    sdkroot=$(xcrun --sdk "$sdk" --show-sdk-path)
    clang=$(xcrun --sdk "$sdk" --find clang)
    mkdir -p "$slice"
    tar -xf "$source_dir/OpenSSL/Vendor/openssl-$openssl_version.tar.gz" -C "$slice"
    tar -xf "$source_dir/libssh2/Vendor/libssh2-$libssh2_revision.tar.gz" -C "$slice"

    cd "$slice/openssl-$openssl_version"
    # 共通のC実装を使うことで、Appleのリンカーが警告していたARM64アセンブリのデバッグ情報を生成しない。
    CC="$clang" CFLAGS="-target $triple -isysroot $sdkroot" \
        ./Configure "$openssl_target" no-shared no-apps no-tests no-module no-dso no-asm \
        --prefix="$prefix" --libdir=lib
    make -j "$jobs" build_libs
    make install_dev

    # 旧型機器向けのSHA-1鍵交換を収録する。アプリの許可リストで明示的に選んだ接続だけで使用する。
    cmake -S "$slice/libssh2" -B "$slice/libssh2-build" \
        -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdkroot" \
        -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
        -DCMAKE_C_COMPILER="$clang" -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS="-DLIBSSH2_KEX_SHA1_ENABLE -DLIBSSH2_RSA_SHA1_ENABLE" \
        -DCRYPTO_BACKEND=OpenSSL -DOPENSSL_ROOT_DIR="$prefix" \
        -DOPENSSL_INCLUDE_DIR="$prefix/include" -DOPENSSL_CRYPTO_LIBRARY="$prefix/lib/libcrypto.a" \
        -DOPENSSL_SSL_LIBRARY="$prefix/lib/libssl.a" -DOPENSSL_USE_STATIC_LIBS=ON \
        -DLIBSSH2_USE_PKGCONFIG=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_TESTING=OFF -DBUILD_EXAMPLES=OFF -DLIBSSH2_BUILD_DOCS=OFF
    cmake --build "$slice/libssh2-build" --parallel "$jobs"

)

# スライスごとにビルド領域を分け、実機とApple Silicon・Intelのシミュレータを並行で生成する。
build_slice iphoneos arm64 ios64-xcrun arm64-apple-ios17.0 >"$work/device.log" 2>&1 &
device_pid=$!
build_slice iphonesimulator arm64 iossimulator-arm64-xcrun arm64-apple-ios17.0-simulator >"$work/sim-arm.log" 2>&1 &
sim_arm_pid=$!
build_slice iphonesimulator x86_64 iossimulator-x86_64-xcrun x86_64-apple-ios17.0-simulator >"$work/sim-intel.log" 2>&1 &
sim_intel_pid=$!
failed=0
for job in "device:$device_pid" "sim-arm:$sim_arm_pid" "sim-intel:$sim_intel_pid"; do
    if ! wait "${job#*:}"; then
        tail -50 "$work/${job%%:*}.log" >&2
        failed=1
    fi
done
[[ "$failed" == 0 ]]

# それぞれを独立したXCFrameworkにする。Xcodeがアプリのリンク時に両方を解決する。
mkdir -p "$work/headers-libssh2" "$work/headers-openssl"
cp "$work/iphoneos-arm64/libssh2/include/"*.h "$work/headers-libssh2/"
cp -R "$work/iphoneos-arm64/openssl-install/include/openssl" "$work/headers-openssl/"
cat > "$work/headers-libssh2/module.modulemap" <<'MODULE'
module CLibSSH2 {
    header "libssh2.h"
    header "libssh2_sftp.h"
    export *
}
MODULE
# Xcodeは静的XCFrameworkのヘッダーを共通のincludeへ展開する。
# OpenSSLのモジュールマップはopenssl配下に置き、libssh2のmodule.modulemapと衝突させない。
cat > "$work/headers-openssl/openssl/module.modulemap" <<'MODULE'
module COpenSSL {
    header "crypto.h"
    export *
}
MODULE

make_framework() {
    local name=$1 static_library_path=$2 headers=$3
    local simulator="$work/simulator-$name"
    mkdir -p "$simulator"
    xcrun lipo -create "$work/iphonesimulator-arm64/$static_library_path" \
        "$work/iphonesimulator-x86_64/$static_library_path" \
        -output "$simulator/${static_library_path##*/}"
    xcodebuild -create-xcframework \
        -library "$work/iphoneos-arm64/$static_library_path" -headers "$headers" \
        -library "$simulator/${static_library_path##*/}" -headers "$headers" \
        -output "$work/$name.xcframework"
}
make_framework CLibSSH2 libssh2-build/src/libssh2.a "$work/headers-libssh2"
make_framework COpenSSL openssl-install/lib/libcrypto.a "$work/headers-openssl"

# 両方の成果物が揃ってから差し替え、途中の失敗で以前の成果物を変更しない。
for entry in libssh2:CLibSSH2 OpenSSL:COpenSSL; do
    destination="$packages/${entry%%:*}/Artifacts"
    framework="${entry#*:}.xcframework"
    mkdir -p "$destination"
    rm -rf "$destination/$framework"
    mv "$work/$framework" "$destination/"
done
