#!/bin/sh
# Usage: ./build.sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$PROJECT_DIR"

if [ "$(uname -s)" != "Darwin" ]; then
    printf '%s\n' 'このアプリのビルドにはmacOSが必要です。' >&2
    exit 1
fi

if ! xcrun --find swiftc >/dev/null 2>&1; then
    printf '%s\n' 'Swiftコンパイラが見つかりません。XcodeまたはCommand Line Toolsをインストールしてください。' >&2
    printf '%s\n' 'インストールコマンド: xcode-select --install' >&2
    exit 1
fi

APP="$PROJECT_DIR/build/Disk Atlas.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$PROJECT_DIR/build/module-cache"

printf '%s\n' 'Disk Atlasをビルドしています…'
xcrun swiftc -swift-version 5 -O \
    -module-cache-path "$PROJECT_DIR/build/module-cache" \
    Sources/*.swift -o "$APP/Contents/MacOS/DiskAtlas" \
    -framework SwiftUI -framework AppKit

cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

printf '\nビルド完了: %s\n' "$APP"
printf '起動コマンド: open "%s"\n' "$APP"
