#!/bin/bash
# Builds static MariaDB Connector/C 3.4.12 into vendor/. Idempotent.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
[ -f vendor/mariadb/lib/mariadb/libmariadbclient.a ] && { echo "already built"; exit 0; }
brew install cmake openssl@3
SSL=$(brew --prefix openssl@3)
mkdir -p build/deps && cd build/deps
curl -fsSL -o cc.tar.gz https://github.com/mariadb-corporation/mariadb-connector-c/archive/refs/tags/v3.4.12.tar.gz
rm -rf src && mkdir src && tar xzf cc.tar.gz -C src --strip-components=1
cmake -S src -B out -DCMAKE_BUILD_TYPE=Release -DWITH_SSL=OPENSSL -DOPENSSL_ROOT_DIR="$SSL" \
  -DWITH_UNIT_TESTS=OFF -DWITH_CURL=OFF \
  -DCLIENT_PLUGIN_CACHING_SHA2_PASSWORD=STATIC -DCLIENT_PLUGIN_SHA256_PASSWORD=STATIC \
  -DCLIENT_PLUGIN_CLIENT_ED25519=STATIC \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_INSTALL_PREFIX="$ROOT/vendor/mariadb"
cmake --build out -j"$(sysctl -n hw.ncpu)"
cmake --install out
mkdir -p "$ROOT/vendor/openssl/lib"
cp "$SSL/lib/libssl.a" "$SSL/lib/libcrypto.a" "$ROOT/vendor/openssl/lib/"
