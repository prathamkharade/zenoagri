#!/usr/bin/env bash
# Every Flutter test in one runner: the screen matrix (test/responsive_test.dart, ~5,000 cases in one file, which runs
# them one after another) is cut into slices that run side by side, compiled once.
#   bash frontend/tool/test_all.sh            everything
#   bash frontend/tool/test_all.sh screens    the screen matrix only
#   bash frontend/tool/test_all.sh rest       everything but the matrix
#   NAME='M16'                                only the tests whose name matches
#   JOBS=14                                   test files at a time (default: cores - 2)
cd "$(dirname "$0")/.." || exit 1
JOBS=${JOBS:-$(( $(nproc) > 4 ? $(nproc) - 2 : 2 ))}
trap 'rm -f test/zz_slice_*_test.dart' EXIT
rm -f test/zz_slice_*_test.dart
FILES=()
if [ "$1" != rest ]; then
  for i in $(seq 0 $((JOBS - 1))); do
    printf "import 'responsive_test.dart' as matrix;\n\nvoid main() => matrix.screenMatrix(%d, %d);\n" "$i" "$JOBS" > "test/zz_slice_${i}_test.dart"
    FILES+=("test/zz_slice_${i}_test.dart")
  done
fi
if [ "$1" != screens ]; then
  for f in test/*_test.dart; do
    case $f in test/responsive_test.dart | test/zz_slice_*) ;; *) FILES+=("$f") ;; esac
  done
fi
flutter test --no-pub -j "$JOBS" --reporter "${REPORTER:-failures-only}" ${NAME:+--name "$NAME"} "${FILES[@]}"
