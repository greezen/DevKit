#!/bin/bash
set -euo pipefail
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT
node --input-type=module -e 'import {defaults} from "./src/tools/mouse/defaults.js"; console.log(JSON.stringify(defaults()))' > "$build_dir/defaults.json"
for source in .github/scripts/test_mouse_*.m; do
    echo "Testing $source"
    set -- "$source"
    if [[ $source == */test_mouse_filter.m ]]; then
        set -- "$@" src-tauri/src/mouse/{actions,devices,drawing,gestures,overlay,transfer,wheel}.m
    fi
    clang -fobjc-arc -Wall -Wextra -Werror -mmacosx-version-min=12.3 \
        -framework AppKit -framework ApplicationServices -framework Carbon \
        -framework IOKit -framework UniformTypeIdentifiers "$@" -o "$build_dir/test"
    "$build_dir/test" "$build_dir/defaults.json"
done
