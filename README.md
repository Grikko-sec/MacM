# MacM

Mdir에서 출발한 macOS용 두 패널 파일 관리자입니다. 키보드만으로 두 폴더를 오가며 파일을 고르고 복사·이동합니다.
기획과 진행 내역은 [Mdir_macOS_Swift_Plan.md](Mdir_macOS_Swift_Plan.md)에 있습니다.

## 요구 사항

- macOS 14 이상, Apple Silicon
- Xcode 16 이상(Swift 6)

## 설치

[Releases](https://github.com/Grikko-sec/MacM/releases/latest)에서 `MacM-버전.dmg`를 받아 열고 `MacM.app`을 옆의 `Applications` 폴더로 끌어 놓습니다. (`MacM-버전.zip`을 받아 풀어도 같습니다.)
아직 Apple 개발자 서명·공증이 없어 처음 열 때 macOS가 막습니다. 다음 중 하나로 한 번만 허용하면 됩니다.

- Finder에서 `MacM.app`을 Control-클릭 → 열기, 또는 시스템 설정 → 개인정보 보호 및 보안 → ‘그래도 열기’
- 터미널: `xattr -dr com.apple.quarantine /Applications/MacM.app`

## 업데이트

앱이 한 시간마다 새 버전을 확인합니다. 새 버전이 있으면 내려받아 두었다가 앱을 끌 때 설치하고, 다음 실행부터 새 버전이 됩니다.
바로 확인하려면 MacM 메뉴 → 업데이트 확인…을 누릅니다.

## 빌드와 실행

```sh
cd MacM
swift test                     # 단위 테스트
scripts/bundle.sh release      # .build/app/MacM.app 생성 (숨김 폴더라 Spotlight에 안 뜸)
open .build/app/MacM.app
```

`MacM/Package.swift`를 Xcode에서 열어도 됩니다.

## 릴리스

```sh
cd MacM
scripts/release.sh 0.2.0       # Info.plist 버전을 바꿔 커밋하고 v0.2.0 태그를 올린다
```

태그가 올라가면 GitHub Actions(`.github/workflows/release.yml`)가 테스트·빌드 후 zip을 Sparkle 키(저장소 암호 `SPARKLE_PRIVATE_KEY`)로 서명하고, 설치용 DMG와 zip, `appcast.xml`을 Releases에 올립니다.
서명 개인 키는 만든 Mac의 키체인(계정 `MacM`)에도 있습니다. 잃어버리면 기존 사용자에게 업데이트를 보낼 수 없으니 지우지 마세요.

앱 서명은 자체 서명 인증서(‘MacM Self-Signed’, 저장소 암호 `MACM_SIGNING_P12`·`MACM_SIGNING_PASSWORD`)로 합니다.
매번 같은 인증서로 서명하므로 macOS가 업데이트된 앱을 같은 앱으로 보고, 한 번 허용한 폴더 접근 권한을 다시 묻지 않습니다.
로컬 빌드(`scripts/bundle.sh`)는 임시 서명이라 릴리스 앱과 권한을 따로 받습니다.

## 현재 상태

1단계(두 패널 탐색)와 2단계(복사·이동·이름 변경·새 폴더·휴지통·영구 삭제, 충돌 처리, 작업 대기열)까지 구현했습니다.
고도화(글자 크기, 경로 표시, 메뉴, Finder 연동, 검색·미리보기)와 Sparkle 자동 업데이트까지 넣었습니다.
Apple Developer ID 서명·공증은 아직 없고 자체 서명 인증서로 서명합니다.
