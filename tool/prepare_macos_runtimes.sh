#!/usr/bin/env bash
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
CACHE_DIR="${CACHE_DIR:-$ROOT/.rtcache/macos}"
RUNTIME_DIR="$ROOT/runtime"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

[[ "$(uname -s)" == "Darwin" ]] || fail "only macOS can prepare macOS runtimes"
[[ "$(uname -m)" == "arm64" ]] || fail "only Apple Silicon arm64 is supported"

mkdir -p "$CACHE_DIR"
rm -rf "$RUNTIME_DIR"
mkdir -p "$RUNTIME_DIR"

fetch_verified() {
  local url="$1"
  local dest="$2"
  local sha="$3"
  if [[ -f "$dest" ]] && printf '%s  %s\n' "$sha" "$dest" | shasum -a 256 -c - >/dev/null 2>&1; then
    echo "[=] cached $(basename "$dest")"
    return
  fi
  echo "[*] download $(basename "$dest")"
  curl -fL --retry 3 --retry-delay 2 --connect-timeout 30 -o "$dest.part" "$url"
  printf '%s  %s\n' "$sha" "$dest.part" | shasum -a 256 -c -
  mv "$dest.part" "$dest"
}

assert_arm64() {
  local file="$1"
  local arches
  arches="$(lipo -archs "$file")"
  echo "    $file: $arches"
  echo "$arches" | grep -qw arm64 || fail "not arm64: $file"
  if echo "$arches" | grep -qw x86_64; then
    fail "unexpected x86_64 slice: $file"
  fi
}

JRE_VERSION="17.0.21.1"
JRE_ARCHIVE="$CACHE_DIR/OpenJDK17U-jre_aarch64_mac_hotspot_${JRE_VERSION}_2.tar.gz"
JRE_SHA="398046289ca1acef2d3800d74c55a31f08b2fee32a17ee7c1c4e4ad7489f8311"
fetch_verified \
  "https://github.com/adoptium/temurin17-binaries/releases/download/jdk-${JRE_VERSION}%2B2/OpenJDK17U-jre_aarch64_mac_hotspot_${JRE_VERSION}_2.tar.gz" \
  "$JRE_ARCHIVE" "$JRE_SHA"
JRE_STAGE="$CACHE_DIR/jre-stage"
rm -rf "$JRE_STAGE"
mkdir -p "$JRE_STAGE"
tar -xzf "$JRE_ARCHIVE" -C "$JRE_STAGE"
JRE_ROOT="$(find "$JRE_STAGE" -type f -path '*/bin/java' -print -quit)"
[[ -n "$JRE_ROOT" ]] || fail "JRE archive has no bin/java"
JRE_ROOT="$(dirname "$(dirname "$JRE_ROOT")")"
[[ -f "$JRE_ROOT/legal/java.base/LICENSE" ]] || fail "JRE legal/java.base/LICENSE missing"
cp -R "$JRE_ROOT" "$RUNTIME_DIR/jre"
assert_arm64 "$RUNTIME_DIR/jre/bin/java"
"$RUNTIME_DIR/jre/bin/java" -version

DEX_ARCHIVE="$CACHE_DIR/dex-tools-v2.4.zip"
DEX_SHA="ee7c45eb3c1d2474a6145d8d447e651a736a22d9664b6d3d3be5a5a817dda23a"
fetch_verified \
  "https://gh-proxy.com/https://github.com/pxb1988/dex2jar/releases/download/v2.4/dex-tools-v2.4.zip" \
  "$DEX_ARCHIVE" "$DEX_SHA"
DEX_STAGE="$CACHE_DIR/dex-stage"
rm -rf "$DEX_STAGE"
mkdir -p "$DEX_STAGE"
unzip -q "$DEX_ARCHIVE" -d "$DEX_STAGE"
DEX_JAR="$(find "$DEX_STAGE" -type f -name 'dex-tools-v2.4.jar' -print -quit)"
[[ -n "$DEX_JAR" ]] || fail "dex2jar archive has no dex-tools-v2.4.jar"
mkdir -p "$RUNTIME_DIR/d2j"
find "$(dirname "$DEX_JAR")" -maxdepth 1 -type f -name '*.jar' -exec cp {} "$RUNTIME_DIR/d2j/" \;
[[ "$(find "$RUNTIME_DIR/d2j" -type f -name '*.jar' | wc -l | tr -d ' ')" -ge 10 ]] || fail "dex2jar jar count too small"

MAVEN_BASES=(
  "https://maven.aliyun.com/repository/public/"
  "https://mirrors.huaweicloud.com/repository/maven/"
  "https://repo1.maven.org/maven2/"
)

fetch_maven() {
  local rel="$1"
  local dest="$2"
  local cache="$CACHE_DIR/maven/$(basename "$rel")"
  local base
  mkdir -p "$(dirname "$cache")" "$(dirname "$dest")"
  if [[ -f "$cache.jar" && -f "$cache.sha1" ]] && \
     printf '%s  %s\n' "$(tr -d '[:space:]' < "$cache.sha1")" "$cache.jar" | shasum -a 1 -c - >/dev/null 2>&1; then
    cp "$cache.jar" "$dest"
    return
  fi
  for base in "${MAVEN_BASES[@]}"; do
    if curl -fsSL --retry 2 --connect-timeout 30 -o "$cache.jar.part" "$base$rel" && \
       curl -fsSL --retry 2 --connect-timeout 30 -o "$cache.sha1.part" "$base$rel.sha1"; then
      mv "$cache.jar.part" "$cache.jar"
      mv "$cache.sha1.part" "$cache.sha1"
      printf '%s  %s\n' "$(tr -d '[:space:]' < "$cache.sha1")" "$cache.jar" | shasum -a 1 -c -
      cp "$cache.jar" "$dest"
      return
    fi
    rm -f "$cache.jar.part" "$cache.sha1.part"
  done
  fail "Maven artifact download failed: $rel"
}

HOST_LIBS=(
  "com/squareup/okhttp3/okhttp/3.14.9/okhttp-3.14.9.jar"
  "com/squareup/okio/okio/1.17.5/okio-1.17.5.jar"
  "com/google/code/gson/gson/2.10.1/gson-2.10.1.jar"
  "org/jsoup/jsoup/1.17.2/jsoup-1.17.2.jar"
  "org/json/json/20180813/json-20180813.jar"
  "org/slf4j/slf4j-api/2.0.16/slf4j-api-2.0.16.jar"
  "org/slf4j/slf4j-simple/2.0.16/slf4j-simple-2.0.16.jar"
  "org/bouncycastle/bcprov-jdk18on/1.78.1/bcprov-jdk18on-1.78.1.jar"
  "org/xerial/sqlite-jdbc/3.46.1.0/sqlite-jdbc-3.46.1.0.jar"
)
mkdir -p "$RUNTIME_DIR/libs"
for rel in "${HOST_LIBS[@]}"; do
  fetch_maven "$rel" "$RUNTIME_DIR/libs/$(basename "$rel")"
done

PYTHON_VERSION="3.11.18"
PYTHON_ARCHIVE="$CACHE_DIR/cpython-${PYTHON_VERSION}-aarch64-apple-darwin.tar.gz"
PYTHON_SHA="e9840948169972436f80241773458cdb95923a639f652c01bdc3f1066e45f113"
fetch_verified \
  "https://github.com/astral-sh/python-build-standalone/releases/download/20261124/cpython-${PYTHON_VERSION}%2B20261124-aarch64-apple-darwin-install_only_stripped.tar.gz" \
  "$PYTHON_ARCHIVE" "$PYTHON_SHA"
PYTHON_STAGE="$CACHE_DIR/python-stage"
rm -rf "$PYTHON_STAGE"
mkdir -p "$PYTHON_STAGE"
tar -xzf "$PYTHON_ARCHIVE" -C "$PYTHON_STAGE"
cp -R "$PYTHON_STAGE/python" "$RUNTIME_DIR/python"
PYTHON_BIN="$RUNTIME_DIR/python/bin/python"
assert_arm64 "$PYTHON_BIN"
PYTHON_SITE="$RUNTIME_DIR/python/lib/python3.11/site-packages"
"$PYTHON_BIN" -m pip install --disable-pip-version-check --no-input --no-compile \
  --only-binary=:all: --index-url https://pypi.org/simple/ \
  --target "$PYTHON_SITE" \
  requests urllib3 certifi charset-normalizer idna lxml beautifulsoup4 soupsieve \
  pycryptodome pyquery cssselect chardet requests-toolbelt typing-extensions \
  websocket-client 'pywasm==0.4.8'
printf 'bundled-by-kniephos\n' > "$PYTHON_SITE/.kniephos-libs-v2"
printf '0.4.8\n' > "$PYTHON_SITE/.kniephos-wheel-pywasm-0.4.8"
"$PYTHON_BIN" -B -c "import requests,urllib3,certifi,charset_normalizer,idna,lxml,bs4,soupsieve,Crypto,pyquery,cssselect,chardet,requests_toolbelt,typing_extensions,websocket,pywasm; print('Python runtime imports OK')"

NODE_VERSION="22.22.2"
NODE_ARCHIVE="$CACHE_DIR/node-v${NODE_VERSION}-darwin-arm64.tar.gz"
NODE_SHA="db4b275b83736df67533529a18cc55de2549a8329ace6c7bcc68f8d22d3c9000"
fetch_verified "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-darwin-arm64.tar.gz" "$NODE_ARCHIVE" "$NODE_SHA"
NODE_STAGE="$CACHE_DIR/node-stage"
rm -rf "$NODE_STAGE"
mkdir -p "$NODE_STAGE"
tar -xzf "$NODE_ARCHIVE" -C "$NODE_STAGE"
NODE_ROOT="$(find "$NODE_STAGE" -type f -path '*/bin/node' -print -quit)"
[[ -n "$NODE_ROOT" ]] || fail "Node archive has no bin/node"
mkdir -p "$RUNTIME_DIR/node/bin"
cp "$NODE_ROOT" "$RUNTIME_DIR/node/bin/node"
cp "$(dirname "$(dirname "$NODE_ROOT")")/LICENSE" "$RUNTIME_DIR/node/LICENSE"
assert_arm64 "$RUNTIME_DIR/node/bin/node"
"$RUNTIME_DIR/node/bin/node" --version

UNIDBG_JARS=(
  "com/github/zhkl0228/unidbg-android/0.9.9/unidbg-android-0.9.9.jar"
  "com/github/zhkl0228/unidbg-api/0.9.9/unidbg-api-0.9.9.jar"
  "com/github/zhkl0228/unidbg-unicorn2/0.9.9/unidbg-unicorn2-0.9.9.jar"
  "com/github/zhkl0228/unidbg-dynarmic/0.9.9/unidbg-dynarmic-0.9.9.jar"
  "com/github/zhkl0228/unicorn/1.0.15/unicorn-1.0.15.jar"
  "com/github/zhkl0228/capstone/3.1.8/capstone-3.1.8.jar"
  "com/github/zhkl0228/keystone/0.9.7/keystone-0.9.7.jar"
  "com/github/zhkl0228/demumble/1.0.4/demumble-1.0.4.jar"
  "commons-codec/commons-codec/1.21.0/commons-codec-1.21.0.jar"
  "org/apache/commons/commons-collections4/4.5.0/commons-collections4-4.5.0.jar"
  "commons-io/commons-io/2.21.0/commons-io-2.21.0.jar"
  "com/alibaba/fastjson/1.2.83/fastjson-1.2.83.jar"
  "net/dongliu/apk-parser/2.6.10/apk-parser-2.6.10.jar"
  "net/java/dev/jna/jna/5.10.0/jna-5.10.0.jar"
  "org/scijava/native-lib-loader/2.3.5/native-lib-loader-2.3.5.jar"
  "org/slf4j/slf4j-api/2.0.16/slf4j-api-2.0.16.jar"
  "org/slf4j/slf4j-simple/2.0.16/slf4j-simple-2.0.16.jar"
  "org/ow2/asm/asm/9.7/asm-9.7.jar"
)
mkdir -p "$RUNTIME_DIR/unidbg"
for rel in "${UNIDBG_JARS[@]}"; do
  fetch_maven "$rel" "$RUNTIME_DIR/unidbg/$(basename "$rel")"
done
unzip -l "$RUNTIME_DIR/unidbg/unidbg-unicorn2-0.9.9.jar" | grep -q 'natives/osx_arm64/' || fail "unidbg unicorn2 lacks osx_arm64 natives"
unzip -l "$RUNTIME_DIR/unidbg/unidbg-dynarmic-0.9.9.jar" | grep -q 'natives/osx_arm64/' || fail "unidbg dynarmic lacks osx_arm64 natives"

if ! brew list aria2 >/dev/null 2>&1; then
  brew install aria2
fi
ARIA2_PREFIX="$(brew --prefix aria2)"
ARIA2_SOURCE="$ARIA2_PREFIX/bin/aria2c"
[[ -x "$ARIA2_SOURCE" ]] || fail "Homebrew aria2c not found"
ARIA2_DIR="$RUNTIME_DIR/aria2"
ARIA2_LIB="$ARIA2_DIR/lib"
mkdir -p "$ARIA2_DIR/bin" "$ARIA2_LIB" "$ARIA2_DIR/licenses"
cp "$ARIA2_SOURCE" "$ARIA2_DIR/bin/aria2c"
chmod 755 "$ARIA2_DIR/bin/aria2c"
assert_arm64 "$ARIA2_DIR/bin/aria2c"

ARIA2_SEEN="$CACHE_DIR/aria2-seen.txt"
: > "$ARIA2_SEEN"
resolve_homebrew_dep() {
  local dep="$1"
  local file="$2"
  local name candidate
  case "$dep" in
    @rpath/*)
      name="${dep#@rpath/}"
      for candidate in /opt/homebrew/lib/"$name" /opt/homebrew/opt/*/lib/"$name"; do
        if [[ -f "$candidate" ]]; then
          echo "$candidate"
          return
        fi
      done
      ;;
    @loader_path/*)
      echo "$(dirname "$file")/${dep#@loader_path/}"
      return
      ;;
  esac
  echo "$dep"
}

bundle_aria2_deps() {
  local file="$1"
  local kind="$2"
  local deps dep resolved base target replacement
  if grep -Fxq "$file" "$ARIA2_SEEN"; then
    return
  fi
  echo "$file" >> "$ARIA2_SEEN"
  deps="$(otool -L "$file" | tail -n +2 | sed -n 's/^[[:space:]]*\(.*\) (compatibility version.*/\1/p')"
  while IFS= read -r dep; do
    [[ -n "$dep" ]] || continue
    resolved="$(resolve_homebrew_dep "$dep" "$file")"
    case "$resolved" in
      /opt/homebrew/*|/usr/local/*)
        base="$(basename "$resolved")"
        target="$ARIA2_LIB/$base"
        if [[ ! -f "$target" ]]; then
          cp "$resolved" "$target"
          chmod u+w "$target"
          bundle_aria2_deps "$target" dylib
        fi
        if [[ "$kind" == "exe" ]]; then
          replacement="@executable_path/../lib/$base"
        else
          replacement="@loader_path/$base"
        fi
        install_name_tool -change "$dep" "$replacement" "$file"
        ;;
    esac
  done <<< "$deps"
}
bundle_aria2_deps "$ARIA2_DIR/bin/aria2c" exe

for formula in aria2 c-ares libssh2 openssl@4 sqlite gettext; do
  prefix="$(brew --prefix "$formula" 2>/dev/null || true)"
  [[ -n "$prefix" && -d "$prefix" ]] || continue
  while IFS= read -r license_file; do
    cp "$license_file" "$ARIA2_DIR/licenses/${formula}-$(basename "$license_file")"
  done < <(find "$prefix" -maxdepth 4 -type f \( -iname 'LICENSE*' -o -iname 'COPYING*' \) -print)
done

if otool -L "$ARIA2_DIR/bin/aria2c" | grep -q '/opt/homebrew'; then
  fail "aria2 still references Homebrew absolute paths"
fi
env -u DYLD_LIBRARY_PATH "$ARIA2_DIR/bin/aria2c" --version

if find "$RUNTIME_DIR" -type f -exec file {} + | grep -q 'ELF'; then
  fail "runtime contains ELF binaries"
fi
if find "$RUNTIME_DIR" -type f -exec file {} + | grep -Eq 'PE32|MS-DOS executable'; then
  fail "runtime contains Windows PE binaries"
fi

"$PYTHON_BIN" - "$RUNTIME_DIR" "$JRE_VERSION" "$PYTHON_VERSION" "$NODE_VERSION" <<'PY'
import json
import os
import sys

runtime, jre, python, node = sys.argv[1:]
files = []
size = 0
for root, _, names in os.walk(runtime):
    for name in names:
        path = os.path.join(root, name)
        size += os.path.getsize(path)
        files.append(os.path.relpath(path, runtime))
manifest = {
    "platform": "macos-arm64",
    "jre": jre,
    "python": python,
    "node": node,
    "aria2": "homebrew-arm64",
    "files": len(files),
    "bytes": size,
}
with open(os.path.join(runtime, "manifest.json"), "w", encoding="utf-8") as handle:
    json.dump(manifest, handle, ensure_ascii=False, indent=2)
    handle.write("\n")
PY

echo "[+] macOS arm64 runtime ready: $RUNTIME_DIR"
