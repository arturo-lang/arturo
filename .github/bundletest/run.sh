#!/usr/bin/env bash
# Bundles every test (a folder with a main.art) & checks that the bundled
# executable, run from an empty folder, prints exactly what the interpreter does
#
# (a test with an info.art gets bundled as a folder - a package; one with
# a `flags` file gets those passed on too, e.g. --implicit)
#
# usage: run.sh <arturo> [tests...]
# (ARTURO_SOURCES: the Arturo sources to bundle with)

ARTURO="$1"; shift
HERE="$(cd "$(dirname "$0")" && pwd)"
TESTS=("$@"); [ ${#TESTS[@]} -eq 0 ] && TESTS=($(cd "$HERE" && ls -d [0-9]*/ | tr -d /))

EXT=""; case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) EXT=".exe";; esac

passed=0; failed=()
for t in "${TESTS[@]}"; do
    work="$(mktemp -d)"; run="$(mktemp -d)"
    cp -R "$HERE/$t/." "$work/"
    cd "$work"

    echo "::group::$t"
    "$ARTURO" main.art one two > expected.txt 2>&1
    entry="main.art"; [ -f info.art ] && entry="."
    flags=""; [ -f flags ] && flags="$(cat flags)"
    start=$(date +%s)
    if "$ARTURO" --bundle $flags --as testapp "$entry" > bundle.log 2>&1 && [ -f "testapp$EXT" ]; then
        secs=$(( $(date +%s) - start ))
        cp "testapp$EXT" "$run/"
        size=$(du -h "testapp$EXT" | cut -f1)
        (cd "$run" && "./testapp$EXT" one two) > actual.txt 2>&1
        if cmp -s expected.txt actual.txt; then
            result="OK ($size, ${secs}s)"; passed=$((passed+1))
        else
            result="DIFFERENT OUTPUT"; failed+=("$t")
            diff expected.txt actual.txt | head -20
        fi
    else
        result="BUNDLE FAILED"; failed+=("$t")
        tail -30 bundle.log
    fi
    echo "::endgroup::"
    printf "%-20s %s\n" "$t" "$result"

    cd "$HERE"; rm -rf "$work" "$run"
done

echo
echo "Passed: $passed / ${#TESTS[@]}"
[ ${#failed[@]} -eq 0 ] || { echo "Failed: ${failed[*]}"; exit 1; }
