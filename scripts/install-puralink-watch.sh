#!/bin/bash
set -euo pipefail
exec python3 -B "$(dirname "$0")/usb_watch.py" "$@"
