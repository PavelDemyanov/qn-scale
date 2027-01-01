#!/bin/zsh
# Проверки обмена с весами. Настоящий ScaleManager, а вместо радио — подделка:
# в симуляторе Bluetooth нет, весы же бывают разных ревизий, и всех не купишь.
set -e
ROOT=${0:A:h:h}
SRC="$ROOT/ios/Sources"
TESTS="$ROOT/scripts/scale-tests"
OUT="${TMPDIR:-/tmp}/libra-scale-tests"
mkdir -p "$OUT"
clang -c -fblocks "$TESTS/FakeBluetooth.m" -o "$OUT/FakeBluetooth.o"
swiftc -O -framework CoreBluetooth \
  -import-objc-header "$TESTS/FakeBluetooth.h" "$OUT/FakeBluetooth.o" \
  "$SRC/Scale/QNProtocol.swift" "$SRC/Scale/ScaleManager.swift" \
  "$SRC/Design/L10n.swift" "$SRC/Design/L10nRu.swift" \
  "$TESTS/main.swift" -o "$OUT/run"
"$OUT/run"
