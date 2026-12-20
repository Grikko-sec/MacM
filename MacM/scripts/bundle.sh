#!/bin/zsh
# 실행 파일을 빌드해 .build/app/MacM.app 번들로 묶는다. 사용: scripts/bundle.sh [debug|release]
# 점으로 시작하는 숨김 폴더라 Spotlight가 이 빌드를 색인하지 않아, 검색에 MacM이 두 개 뜨지 않는다.
set -euo pipefail
cd "${0:A:h}/.."
config="${1:-debug}"
swift build -c "$config"
bin="$(swift build -c "$config" --show-bin-path)/MacM"
app=".build/app/MacM.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin" "$app/Contents/MacOS/MacM"
ditto "${bin:h}/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"   # 자동 업데이트
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/MacM" 2>/dev/null
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# 서명: SIGN_IDENTITY가 있으면 그 인증서(릴리스는 자체 서명 인증서), 없으면 로컬 실행용 임시 서명.
# 같은 인증서로 서명해야 macOS가 업데이트 뒤에도 같은 앱으로 보고 폴더 권한을 다시 묻지 않는다.
sign=(--force --sign "${SIGN_IDENTITY:--}")
[[ -n "${SIGN_KEYCHAIN:-}" ]] && sign+=(--keychain "$SIGN_KEYCHAIN")
codesign "${sign[@]}" "$app" >/dev/null
echo "$PWD/$app"
