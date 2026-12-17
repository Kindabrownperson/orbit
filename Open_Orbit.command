#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
app="Market Orbit.app"
bin="$app/Contents/MacOS"
build="${TMPDIR:-/tmp}/market-orbit-$UID"
mkdir -p "$build"/{swift,ghc,verify} "$bin"
if [[ ! -x "$bin/Orbit" || Orbit.hs -nt "$bin/Orbit" ]]; then
  ghc -O -outputdir "$build/ghc" Orbit.hs -o "$bin/Orbit"
fi
if [[ ! -x "$bin/VerifyLive" || VerifyLive.hs -nt "$bin/VerifyLive" || StockQuality.hs -nt "$bin/VerifyLive" ]]; then
  ghc -O -main-is VerifyLive -outputdir "$build/verify" VerifyLive.hs StockQuality.hs -o "$bin/VerifyLive"
fi
if [[ ! -x "$bin/MarketOrbit" || MarketOrbit.swift -nt "$bin/MarketOrbit" || LiveFeeds.swift -nt "$bin/MarketOrbit" || DemoFeed.swift -nt "$bin/MarketOrbit" || GlobalMarkets.swift -nt "$bin/MarketOrbit" || OrbitData.swift -nt "$bin/MarketOrbit" ]]; then
  swiftc -target arm64-apple-macos14.0 -module-cache-path "$build/swift" -parse-as-library MarketOrbit.swift LiveFeeds.swift OrbitData.swift GlobalMarkets.swift DemoFeed.swift -o "$bin/MarketOrbit"
fi
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MarketOrbit</string>
<key>CFBundleName</key><string>Market Orbit</string>
<key>CFBundleIdentifier</key><string>local.market.orbit</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
if ! codesign --verify "$app" 2>/dev/null; then
  codesign --force --sign - "$app"
fi
if [[ $# -gt 0 ]]; then exec "$bin/MarketOrbit" "$@"; fi
open "$app"
