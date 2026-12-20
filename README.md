# 두칸 (가칭)

Mdir에서 출발한 macOS용 두 패널 파일 관리자입니다. 키보드만으로 두 폴더를 오가며 파일을 고르고 복사·이동합니다.
기획과 진행 내역은 [Mdir_macOS_Swift_Plan.md](Mdir_macOS_Swift_Plan.md)에 있습니다.

## 요구 사항

- macOS 14 이상, Apple Silicon
- Xcode 16 이상(Swift 6)

## 빌드와 실행

```sh
cd Dukan
swift test                     # 단위 테스트
scripts/bundle.sh release      # build/두칸.app 생성
open build/두칸.app
```

`Dukan/Package.swift`를 Xcode에서 열어도 됩니다.

## 현재 상태

1단계(두 패널 탐색)와 2단계(복사·이동·이름 변경·새 폴더·휴지통·영구 삭제, 충돌 처리, 작업 대기열)까지 구현했습니다.
서명·공증과 자동 업데이트(Sparkle)는 아직 없으며, 로컬 빌드는 임시 서명만 합니다.
