#!/bin/bash
set -eu
cd "$(dirname "$0")"
name=local.market.orbit.daily
target="gui/$(id -u)"
destination="${1:-$HOME/Library/LaunchAgents}"
mkdir -p "$destination"
plist="$destination/$name.plist"
/usr/bin/python3 - "$plist" "$name" <<'PY'
import plistlib,sys
from pathlib import Path
root=Path.cwd()
config=dict(Label=sys.argv[2],ProgramArguments=["/usr/bin/python3",str(root/"sync_markets.py")],
            StartCalendarInterval=dict(Hour=23,Minute=35),RunAtLoad=True,
            StandardOutPath=str(root/"market_sync.log"),StandardErrorPath=str(root/"market_sync.log"))
Path(sys.argv[1]).write_bytes(plistlib.dumps(config))
PY
if launchctl print "$target/$name" >/dev/null 2>&1; then
    launchctl bootout "$target/$name"
fi
launchctl bootstrap "$target" "$plist"
launchctl print "$target/$name" | head -12
