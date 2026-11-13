#!/bin/sh

set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$repo_root"

fvm flutter build apk --release --target-platform android-arm64 --split-per-abi
