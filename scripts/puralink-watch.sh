#!/bin/bash
# Compatibility entry for the installed user LaunchAgent. The actual worker uses IOKit notifications.
set -euo pipefail
app=${1:-"$HOME/Applications/ScreenMoor.app"}
support="$HOME/Library/Application Support/PuraLink/watch"
hdc=${2:-"$support/hdc"}
[[ "$app" == "$HOME/Applications/ScreenMoor.app" && -d "$app" && -x "$support/USBWatch" && -x "$hdc" ]] || exit 2
exec "$support/USBWatch" "$app" "$hdc"
