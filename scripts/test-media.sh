#!/bin/bash
set -eu
export DAVID_MEDIA_TESTS=1
exec "$(dirname "$0")/test.sh" "$@"
