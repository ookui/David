#!/bin/bash
source "$(dirname "$0")/env.sh"
export DYLD_LIBRARY_PATH="$(xcode-select -p)/Library/Developer/usr/lib:${DYLD_LIBRARY_PATH:-}"
macro="$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ -f "$macro" ]]; then
    set -- -Xswiftc -Xfrontend -Xswiftc -load-plugin-library -Xswiftc -Xfrontend -Xswiftc "$macro" "$@"
fi
swift test --disable-sandbox --cache-path "$PWD/.build/cache" --disable-xctest "$@"
