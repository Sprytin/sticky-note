#!/bin/zsh
set -e
cd "${0:A:h}"
A="Sticky Note.app/Contents"
mkdir -p "$A/MacOS"
rm -rf "$A/Resources" && cp -R Resources "$A/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 main.swift details.swift focus.swift cat.swift cat-moves.swift cat-drawing.swift -o "$A/MacOS/StickyNote"
cat > "$A/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.sticky-note</string>
<key>CFBundleName</key><string>Sticky Note</string>
<key>CFBundleExecutable</key><string>StickyNote</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>id</string><string>de</string><string>es</string><string>fr</string><string>it</string><string>pt-BR</string><string>tr</string><string>kk</string><string>ru</string><string>ar</string><string>hi</string><string>ko</string><string>zh-Hans</string><string>ja</string></array>
<key>NSRemindersFullAccessUsageDescription</key><string>Sticky Note shows and edits the reminders in the list you choose.</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force -s - "Sticky Note.app"
