#!/bin/bash
set -euo pipefail
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT
for source in .github/scripts/test_history_*.m; do
    echo "Testing $source"
    clang -fobjc-arc -Wall -Wextra -Werror -mmacosx-version-min=12.3 \
        -framework AppKit -framework ApplicationServices -framework Carbon \
        -framework Security -framework CoreGraphics -framework ImageIO -framework CoreImage \
        -framework Vision "$source" -o "$build_dir/test"
    "$build_dir/test"
done
