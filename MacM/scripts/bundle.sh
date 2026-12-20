#!/bin/zsh
# 실행 파일을 빌드해 build/MacM.app 번들로 묶는다. 사용: scripts/bundle.sh [debug|release]
set -euo pipefail
cd "${0:A:h}/.."
config="${1:-debug}"
swift build -c "$config"
bin="$(swift build -c "$config" --show-bin-path)/MacM"
app="build/MacM.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin" "$app/Contents/MacOS/MacM"
ditto "${bin:h}/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"   # 자동 업데이트
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/MacM" 2>/dev/null
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app" >/dev/null   # 로컬 실행용 임시 서명. 배포 서명은 7장 배포 단계에서.
echo "$PWD/$app"
