#!/bin/sh
set -eu
S="${MOCHA_SERIAL:-$(adb get-serialno 2>/dev/null | tr -d '\r' || true)}"
adb -s "$S" install -r -d evidence/desktop-audio-20261213/original-0.10.apk
adb -s "$S" shell am start -n io.littleai.launcher/.LauncherActivity
