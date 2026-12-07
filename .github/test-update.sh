#!/usr/bin/env bash
# TEMPORARY: checks the self-updater (src/scripts/update.art)
# starting from an older nightly (START), expecting it to pick EXPECT
set -euo pipefail

EXE=""
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) EXE=".exe" ;; esac

rm -rf inst && mkdir inst && cd inst
echo "start: $BASE-$START.zip"
curl -fsSL -o start.zip "$BASE-$START.zip"
unzip -q start.zip && rm start.zip
chmod +x "arturo$EXE" || true

before=$(./arturo$EXE -e 'print sys\version')
echo "before: $before"

echo y | ./arturo$EXE --no-color ../src/scripts/update.art | tee ../update.log

after=$(./arturo$EXE -e 'print sys\version')
echo "after: $after"
./arturo$EXE -e 'print ["features:" sys\features]'

grep -Eq "Picked: arturo-nightly\.[0-9]+-${EXPECT}\.zip" ../update.log \
    || { echo "::error::expected *-$EXPECT.zip"; exit 1; }
[ "$before" != "$after" ] \
    || { echo "::error::version didn't change"; exit 1; }
[ ! -d .arturo-update ] \
    || { echo "::error::staging directory left behind"; exit 1; }
echo "OK"
