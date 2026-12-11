#!/usr/bin/env bash
# Parser test suite runner.
#
# Usage:  bash tests/run_tests.sh [-v] [file.tren ...]
#   -v      on failure, also print the tail of the program's output
#   files   run only these tests (default: tests/valid/*.tren tests/errors/*.tren
#           plus the sample programs in the project root)
#
# Each test is a .tren file. Expected syntax errors are written inside it as
# comment lines, in the order the parser should report them:
#
#   # EXPECT line 12: got LINE_END, want ASSIGN        (expected token)
#   # EXPECT line 5: got LINE_END, want <LITERAL>      (expected rule)
#   # EXPECT line 23: got EOF, want PROG_END           (unexpected end of file)
#
# A file with no EXPECT lines must parse with zero errors.
# A test also fails if the program hangs (10 s timeout) or crashes.
#
# Everything runs in a temporary folder, so the project's Output/ is untouched.

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERBOSE=0
if [ "${1:-}" = "-v" ]; then VERBOSE=1; shift; fi

if [ $# -gt 0 ]; then
    TESTS=("$@")
else
    TESTS=("$ROOT"/tests/valid/*.tren "$ROOT"/tests/errors/*.tren)
    for f in sample.tren sample_checklist.tren all_tokens_valid.tren; do
        [ -f "$ROOT/$f" ] && TESTS+=("$ROOT/$f")
    done
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/Output" "$WORK/Test" "$WORK/Misc"
cp "$ROOT/Misc/newStates.txt" "$WORK/Misc/"

echo "Building parser..."
if ! gcc -g -w "$ROOT"/*.c -o "$WORK/ppl"; then
    echo "BUILD FAILED"; exit 2
fi

# Turn Output/SyntaxError.txt into one line per error, in EXPECT format.
normalize() {
    [ -f "$1" ] || return 0
    tr -d '\r' < "$1" | awk '
        /SYNTAX ERROR/ {
            match($0, /line [0-9]+/); line = substr($0, RSTART + 5, RLENGTH - 5)
            got = (/Unexpected EOF/) ? "EOF" : "?"; want = ""; have = 1
        }
        /Received Token:/             { got = ($4 == "END_OF_FILE") ? "EOF" : $4 }
        /Expected Token:/             { want = $4 }
        /Expected Encompassing Rule:/ { want = "<" $5 ">" }
        /^=+$/ && have && want != "" {
            print "line " line ": got " got ", want " want; have = 0
        }
    '
}

pass=0; fail=0; failed=()
for t in "${TESTS[@]}"; do
    name="${t#$ROOT/}"
    base="$(basename "$t")"
    cp "$t" "$WORK/$base"
    rm -f "$WORK/Output/SyntaxError.txt"

    (cd "$WORK" && timeout 10 ./ppl "$base" > run.log 2>&1)
    rc=$?

    expected="$(grep -E '^#[[:space:]]*EXPECT ' "$t" | sed -E 's/^#[[:space:]]*EXPECT[[:space:]]+//; s/[[:space:]]+$//' | tr -d '\r')"
    actual="$(normalize "$WORK/Output/SyntaxError.txt")"

    problem=""
    if   [ $rc -eq 124 ]; then problem="HANG (killed after 10 s)"
    elif [ $rc -ne 0 ];   then problem="CRASH (exit code $rc)"
    elif ! grep -q "SYNTACTIC ANALYSIS" "$WORK/run.log"; then problem="parser never ran (lexer failed?)"
    elif [ "$expected" != "$actual" ]; then problem="wrong syntax errors"
    fi

    if [ -z "$problem" ]; then
        pass=$((pass + 1)); echo "PASS  $name"
    else
        fail=$((fail + 1)); failed+=("$name"); echo "FAIL  $name  -- $problem"
        if [ "$problem" = "wrong syntax errors" ]; then
            echo "      expected:"; printf '%s\n' "${expected:-(no errors)}" | sed 's/^/        /'
            echo "      actual:";   printf '%s\n' "${actual:-(no errors)}"   | sed 's/^/        /'
        fi
        [ $VERBOSE -eq 1 ] && tail -20 "$WORK/run.log" | sed 's/^/      | /'
    fi
done

echo
echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
