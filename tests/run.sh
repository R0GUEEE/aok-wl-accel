#!/bin/sh
# tests/run.sh — run the suite. No network, no root needed.
set -u
cd "$(dirname -- "$0")/.." || exit 1
fail=0
for t in tests/test-*.sh; do
    echo "== $t"
    if sh "$t"; then :; else fail=$((fail+1)); fi
done
echo
if [ "$fail" -eq 0 ]; then echo "suite: all passed"; else echo "suite: $fail file(s) failed"; exit 1; fi
