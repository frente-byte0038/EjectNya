#!/bin/zsh
set -euo pipefail

# Compatibility wrapper. Use scripts/notarize-release.sh going forward.
exec "${0:A:h}/notarize-release.sh" "$@"
