#!/usr/bin/env bash
set -euo pipefail
curl --fail --location --retry 3 -o /tmp/openssl.tar.gz https://github.com/openssl/openssl/releases/download/openssl-3.3.2/openssl-3.3.2.tar.gz
echo '2e8a40b01979afe8be0bbfb3de5dc1c6709fedb46d6c89c10da114ab5fc3d281  /tmp/openssl.tar.gz' | shasum -a 256 -c -
cd /tmp
tar -xzf openssl.tar.gz
cd openssl-3.3.2

# Build for device (arm64)
./Configure ios64-xcrun --prefix=/tmp/openssl-out/device --openssldir=/tmp/openssl-out/device no-shared no-tests -mios-version-min=16.0
make -j4
make install_sw

# Build for simulator (arm64 + x86_64)
make distclean
./Configure iossimulator-arm64-xcrun --prefix=/tmp/openssl-out/sim-arm64 --openssldir=/tmp/openssl-out/sim-arm64 no-shared no-tests -mios-simulator-version-min=16.0
make -j4
make install_sw

make distclean
./Configure iossimulator-x86_64-xcrun --prefix=/tmp/openssl-out/sim-x86_64 --openssldir=/tmp/openssl-out/sim-x86_64 no-shared no-tests -mios-simulator-version-min=16.0
make -j4
make install_sw

# Combine into xcframework
mkdir -p "$GITHUB_WORKSPACE/Vendor/openssl/include"
cp -R /tmp/openssl-out/device/include/openssl "$GITHUB_WORKSPACE/Vendor/openssl/include/openssl"

libtool -static -o /tmp/openssl-out/libcrypto-device.a /tmp/openssl-out/device/lib/libcrypto.a /tmp/openssl-out/device/lib/libssl.a
libtool -static -o /tmp/openssl-out/libcrypto-sim-arm64.a /tmp/openssl-out/sim-arm64/lib/libcrypto.a /tmp/openssl-out/sim-arm64/lib/libssl.a
libtool -static -o /tmp/openssl-out/libcrypto-sim-x86_64.a /tmp/openssl-out/sim-x86_64/lib/libcrypto.a /tmp/openssl-out/sim-x86_64/lib/libssl.a
lipo -create -output /tmp/openssl-out/libcrypto-sim.a /tmp/openssl-out/libcrypto-sim-arm64.a /tmp/openssl-out/libcrypto-sim-x86_64.a

xcodebuild -create-xcframework \
  -library /tmp/openssl-out/libcrypto-device.a -headers "$GITHUB_WORKSPACE/Vendor/openssl/include" \
  -library /tmp/openssl-out/libcrypto-sim.a -headers "$GITHUB_WORKSPACE/Vendor/openssl/include" \
  -output "$GITHUB_WORKSPACE/Vendor/openssl/openssl.xcframework"
