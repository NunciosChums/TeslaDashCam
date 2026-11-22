# 테슬라 대시캠 뷰어 (macOS)

테슬라 대시캠 영상을 열어 필요한 구간만 자르고, 촬영 시각·주행 정보·지도·위치·앞차 번호판을
영상에 입혀 **mp4** 로 저장합니다. 신고에 바로 쓸 수 있는 발생 일시·위치·좌표도 함께 보여 줍니다.

**영상은 이 Mac 밖으로 나가지 않습니다.** 지도와 주소만 애플 서버에 좌표를 묻습니다.

<br>

## 쓰기

```bash
./build.sh --run
```

만들어진 `build/TeslaDashCam.app` 을 `/Applications` 에 옮겨 두면 그다음부터는 그냥 열면 됩니다.

창에 **TeslaCam 폴더(또는 날짜 폴더)를 끌어다 놓거나** `⌘O` 로 엽니다.
`RecentClips` / `SavedClips` / `SentryClips` 를 알아서 가려내고, 1분씩 잘린 파일들을 한 편으로 이어 줍니다.

| 단축키 | 하는 일 |
| --- | --- |
| `Space` | 재생 · 정지 |
| `←` `→` | 한 프레임 뒤 · 앞 |
| `⇧←` `⇧→` | 5초 뒤 · 앞 |
| `I` `O` | 자를 구간의 시작 · 끝 지점 |
| `E` | 이벤트 시각으로 이동 |
| `⌘1`…`⌘6` | 카메라 바꾸기 |
| `⌘S` / `⇧⌘S` | 영상 저장 / 정지 화면 저장 |
| `⌘R` | 지금 보는 원본을 Finder 에서 보기 |

자를 구간은 아이폰 사진첩처럼 정합니다. 영상 아래 필름 띠에 두른 **노란 테두리의 양쪽 손잡이를 끌면**
구간이 바뀌고, 끄는 동안 영상은 손잡이 자리 프레임을 보여 줍니다. 손잡이가 아닌 곳을 끌면 재생 위치만 옮깁니다.

**주행 정보**를 켜 두면 차량의 대시캠 뷰어처럼 영상 위쪽 가운데에 기어·속도·브레이크·가속 페달을
밟은 정도·방향지시등·핸들 각도·오토파일럿 상태가 뜹니다. 방향지시등은 켜져 있는 동안 깜빡이지 않고
계속 초록으로 보이므로, 정지 화면 한 장으로도 켰는지 알 수 있습니다. 이 정보는 차량 소프트웨어
2025.44.25 이상으로 주행 중에 찍힌 영상에만 들어 있습니다(센트리 모드 영상에는 없음).

오른쪽 패널의 **주소** 칸은 비워 두면 애플 지도에서 찾은 주소를 쓰고, 적어 넣으면 그 값이
영상과 신고 정보 양쪽에 들어갑니다. 신고 정보의 좌표는 **열기…** 로 애플 지도(Maps 앱)나
네이버 지도에서 바로 볼 수 있습니다.

목록은 오래된 것이 위, 최근 것이 아래입니다. 사이드바 툴바의 ↑↓ 메뉴에서 뒤집을 수 있고
그 선택은 기억합니다. 행의 휴지통 단추는 **목록에서만** 빼므로, 폴더를 다시 열면 돌아옵니다.

저장은 두 가지입니다.

- **원본 그대로** — 압축된 프레임을 그대로 옮깁니다. 화질이 전혀 떨어지지 않고 30초 구간이 0.1초면 끝납니다.
- **시각·지도 입히기** — 다시 인코딩하면서 오버레이를 구워 넣습니다. 2896×1876 30초가 약 8초 걸립니다.

둘 다 촬영 시각과 좌표가 mp4 메타데이터에 들어가므로, 사진 앱이나 Finder 에서 언제 어디서 찍혔는지 바로 보입니다.

<br>

## 빌드 (Xcode 없이)

Command Line Tools 만 있으면 됩니다. Xcode 전체는 필요 없습니다.

```bash
xcode-select --install
```

```bash
./build.sh                # 릴리스 빌드, 약 10초
./build.sh --debug        # 최적화 없이 (더 빠름)
./build.sh --run          # 빌드하고 바로 실행
```

만들어진 `.app` 은 애플 실리콘(arm64) 전용이며, 개발 도구가 전혀 없는 macOS 14 이상에서 그대로 실행됩니다.

코어 코드를 실제 TeslaCam 폴더에 대고 확인하는 점검 도구도 있습니다. UI 없이 돌기 때문에
폴더 해석·합성·텔레메트리·지도·주소·저장이 맞는지 한눈에 볼 수 있습니다.

```bash
./check.sh ~/Downloads/sample front --export --plate 0.41,0.386,0.195,0.308
```

### 매크로를 쓰지 않는 이유

SDK 27 부터 SwiftUI 의 `@State` 가 매크로가 되었는데, 그 매크로 플러그인(`SwiftUIMacros`)은
Xcode 에만 들어 있고 Command Line Tools 에는 없습니다. Xcode 없이 빌드되어야 하므로
이 앱은 매크로를 하나도 쓰지 않습니다 — `ObservableObject` / `@Published` 와,
`@State` 를 대신하는 [`@Local`](Sources/UI/Local.swift) 만 씁니다.

<br>

## 웹 버전에서 무엇이 바뀌었나

출발점은 브라우저 안에서만 도는 단일 HTML 파일이었습니다([`reference/tesla-dashcam.html`](reference/tesla-dashcam.html)).
브라우저에는 없는 기능을 전부 직접 만들어야 했던 2,300줄짜리 파일입니다.
macOS 에는 그 대부분이 이미 들어 있습니다.

| 하는 일 | 웹 버전 | macOS |
| --- | --- | --- |
| 1분 파일 이어 붙이기 | MP4 상자를 직접 파싱 | `AVMutableComposition` |
| 무손실 자르기 | MOV 라이터를 손으로 작성 (약 250줄) | `AVAssetExportSession` passthrough |
| 오버레이 입혀 다시 인코딩 | WebCodecs | `AVAssetReader`/`AVAssetWriter` (VideoToolbox 하드웨어 인코딩) |
| 지도 | OpenStreetMap 벡터 타일을 받아 도로·건물·글자를 직접 그림 (약 200줄) | `MKMapSnapshotter` (애플 지도, 주변 장소까지) |
| 주소 | Overpass API 로 도로 모양을 받아 방위까지 따져 직접 매칭 (약 120줄) | `CLGeocoder` (지번 주소) |
| 번호판 읽기 | ONNX 모델 두 개를 내려받아 WASM 으로 실행 (약 400줄) | `Vision` (`ko-KR`) |
| 오버레이 그리기 | canvas 2D | AppKit — 미리보기와 저장이 **같은 함수**를 씁니다 |
| 정지 화면 EXIF | EXIF 라이터를 손으로 작성 | `CGImageDestination` |
| 설정 저장 · 파일 고르기 | localStorage · `<input type=file>` | `UserDefaults` · `NSOpenPanel` · Finder 끌어다 놓기 |

직접 옮겨 온 것은 **테슬라가 영상에 심어 둔 주행 정보(SEI)** 하나뿐입니다. macOS 에는
H.264 SEI 를 꺼내 주는 API 가 없어서 [`Sources/Core/SEI.swift`](Sources/Core/SEI.swift) 가
직접 읽습니다. 다만 디코딩은 하지 않고 압축 샘플만 지나가므로, 11분 클립 전체(22,391프레임)를
0.5초에 읽습니다.

주소는 한 가지가 다릅니다. 애플 지도는 한국에서 도로명이 아니라 지번을 돌려줍니다.
영상에는 그 지번을 그대로 입힙니다 — **"경기도 구리시 교문동 259-6"** 처럼 어디였는지가
또렷합니다. 지번이 없는 곳에서만 차량이 `event.json` 에 적어 둔 도로명으로 갈음합니다
("경기도 구리시 경춘로"). 어느 쪽이든 외부 지도 서버에 도로망을 따로 묻지 않습니다.

지도에는 경로와 함께 애플이 아는 장소(병원·가게·사거리 이름)가 나옵니다. 도로명보다
먼저 "아, 거기" 하고 알아보게 되는 경우가 많습니다.

지도는 영상 속 차를 따라갑니다. 늘 지금 자리를 가운데 두고 가로세로 400 m 를 보여 주며,
자르는 구간과 상관없이 클립 어디로 옮겨 가도 그 자리가 나옵니다. 차가 지도 가장자리에
가까워지면 앞쪽 지도를 미리 받아 둡니다.

<br>

## 짜임

```
build.sh                 Xcode 없이 .app 을 만든다
check.sh                 UI 없이 코어를 실제 폴더에 대고 확인한다
Sources/
  App.swift              앱 뼈대, 메뉴 막대, 환경설정
  Core/
    Library.swift        파일 이름·event.json → 클립. 폴더 훑기
    Timeline.swift       합성 시간 ↔ 실제 시각, 텔레메트리 찾아보기, 저장 계획
    SEI.swift            테슬라가 심어 둔 주행 정보 (직접 이식한 유일한 부분)
    Media.swift          AVMutableComposition 만들기, 텔레메트리 읽기
    Overlay.swift        영상에 입히는 것들 — 미리보기와 저장이 같이 쓴다
    DriveHUD.swift       위쪽 가운데 주행 정보 패널 (차량 대시캠 뷰어와 같은 짜임)
    MapSnapshot.swift    MKMapSnapshotter (경로 + 주변 장소)
    Geocoder.swift       CLGeocoder 지번 주소 (없으면 차량이 적어 둔 도로명)
    PlateReader.swift    Vision 번호판 인식
    Exporter.swift       mp4 저장 (무손실 / 오버레이) 과 정지 화면
  UI/
    AppModel.swift       폴더·클립 목록
    PlayerModel.swift    플레이어 한 대의 상태
    RootView.swift       클립 목록과 창 짜임
    PlayerView.swift     영상·조종 막대·단축키
    VideoStage.swift     AVPlayerLayer 위에 겹친 오버레이, 차 끌어서 고르기
    SidePanel.swift      오버레이 설정·구간·저장·신고 정보
    Local.swift          매크로 없는 @State 대체품
Tools/
  MakeIcon.swift         앱 아이콘을 코드로 그린다 (바이너리 자료 없음)
  Probe/main.swift       check.sh 가 쓰는 점검 도구
```

<br>

## 알아 둘 것

- **암호화된 클립은 열 수 없습니다.** 차량에서 대시캠 암호화를 끄세요.
- 안전신문고는 한 편에 약 130 MB 까지 받습니다. 구간이 길면 경고가 뜹니다.
- 번호판 인식이 확실하지 않은 자리는 `?` 로 둡니다. 확대 화면을 보고 직접 고치세요.
- 지도와 주소는 네트워크가 있어야 합니다. 없으면 나머지는 그대로 동작합니다.

<br>

## 라이선스

[MIT](LICENSE)
