#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ -d AURA.app ]] || ./package-app.sh
open -a "$PWD/AURA.app"
