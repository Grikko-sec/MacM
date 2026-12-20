#!/bin/zsh
# 새 버전을 올린다. 사용: scripts/release.sh 0.2.0
# Info.plist 버전을 바꿔 커밋하고 v0.2.0 태그를 올리면 GitHub Actions가 빌드·서명·릴리스를 한다.
set -euo pipefail
cd "${0:A:h}/.."
version="${1:?버전을 적어 주세요. 예: scripts/release.sh 0.2.0}"
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "버전 형식은 0.2.0 처럼 적습니다"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "커밋하지 않은 변경이 있습니다"; exit 1; }
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $version" Resources/Info.plist
git add Resources/Info.plist
git commit -q -m "버전 $version"
git tag "v$version"
git push -q origin HEAD "v$version"
echo "v$version 태그를 올렸습니다. 진행 상황: gh run watch"
