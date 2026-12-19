#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

toolchain="${LITTLE_ANDROID_TOOLS:-$HOME/.cache/little-ai-android}"
export JAVA_HOME="${JAVA_HOME:-$toolchain/jdk}"
export PATH="$JAVA_HOME/bin:$PATH"
build_tools="$toolchain/android-14"
platform="$toolchain/android-34/android.jar"
kotlin="$toolchain/kotlin"
stdlib="$kotlin/kotlin-stdlib-1.9.24.jar"
keystore="$toolchain/little-ai-os-debug.p12"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/dex" releases
if [[ ! -f "$keystore" ]]; then
    (umask 077
     keytool -genkeypair -storetype PKCS12 -keystore "$keystore" -storepass android \
       -keypass android -alias little-ai-dev -keyalg RSA -keysize 2048 \
       -validity 3650 -dname 'CN=Little AI OS development')
fi

java -cp "$kotlin/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
    -no-stdlib -no-reflect -jvm-target 1.8 -classpath "$platform:$stdlib" \
    -d "$scratch/app.jar" android/src/LauncherActivity.kt
"$build_tools/d8" --min-api 23 --lib "$platform" --output "$scratch/dex" \
    "$scratch/app.jar" "$stdlib"
"$build_tools/aapt2" link -I "$platform" --manifest android/AndroidManifest.xml -A android/assets \
    -o "$scratch/unsigned.apk"
(cd "$scratch/dex" && zip -q "$scratch/unsigned.apk" classes*.dex)
"$build_tools/zipalign" -f 4 "$scratch/unsigned.apk" "$scratch/aligned.apk"
"$build_tools/apksigner" sign --ks "$keystore" --ks-pass pass:android \
    --out "$scratch/Little-AI-OS.apk" "$scratch/aligned.apk"
"$build_tools/apksigner" verify "$scratch/Little-AI-OS.apk"
cp "$scratch/Little-AI-OS.apk" releases/Little-AI-OS-0.15.apk
