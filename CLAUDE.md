# TeslaDashCam

## 릴리스

"릴리스해 줘", "새 버전 올려 줘" 같은 요청이 오면 따로 지시가 없어도 아래 규칙대로 `./release.sh` 를 쓴다.

- **버전은 정수 하나**: v3, v4, v5 … 처럼 1씩 올린다. `v2.5` 같은 x.y 형식은 쓰지 않는다.
  `Info.plist` 의 `CFBundleShortVersionString` 이 버전이다. 빌드 번호 `CFBundleVersion` 은 이미 v2.4 때 6 이라
  버전과 맞추면 줄어드므로 따로 1씩 올린다 (스크립트가 처리).
- **GitHub 릴리스는 최신 하나만 남긴다.** 새 릴리스를 올린 뒤 이전 릴리스와 그 태그를 모두 지운다.
  (GitHub 에는 "최신 릴리스만 보이기" 설정이 없어서 스크립트가 지운다.)
- **릴리스 파일**: `TeslaDashCam.app` 을 담은 `TeslaDashCam-vN.zip`. GitHub 는 폴더(.app 번들)를 그대로 올릴 수 없어서 zip 으로 묶는다.
- **릴리스 후 이 Mac 에 설치**: 같은 .app 을 `/Applications/TeslaDashCam.app` 에 덮어써 바로 쓸 수 있게 한다.
  실행 중이면 먼저 종료한다.

순서:

1. 기능 변경을 main 에 커밋해 작업 트리를 깨끗하게 한다.
2. 지난 릴리스 이후 커밋(`git log <지난 태그>..HEAD`)을 보고 **바뀐 점** 목록을 사용자가 읽는 말로 적어
   저장소 밖(스크래치패드 등)에 notes 파일로 둔다. 제목과 설치 안내는 스크립트가 붙이므로 목록만 쓴다.
3. `./release.sh --dry-run` 으로 다음 버전과 지울 릴리스를 확인한다.
4. `./release.sh <notes 파일>` — 버전 올리기 → 빌드 → zip → 커밋·태그·푸시 → 릴리스 → 이전 릴리스 삭제 → /Applications 설치.

`Info.plist` 는 plutil/PlistBuddy 로 고치지 않는다. 키 순서가 바뀌고 주석이 사라진다.
