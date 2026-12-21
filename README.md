# Invisible Hand

스마트폰(iOS / Android)에서 복사한 텍스트·클립보드(한글/영문/특수문자) 및 ZIP/다중 파일 배치를 **BLE**로 **ESP32-S3 USB 동글**에 전송해, PC에 **별도 드라이버/프로그램 설치 없이** 전달하는 프라이빗 프로젝트입니다.

## 주요 기능 (`v0.6.0`)
- **표준 USB HID Boot Keyboard + 선택형 단방향 IN-Only Vendor HID (Report ID 6):** PC에 드라이버/저장장치(MSC)/시리얼(COM) 없이 즉시 인식되며, Vendor HID는 최소 권한 원칙에 따라 **`Output = 0, Feature = 0` 읽기 전용(IN-Only)**으로 구성되어 64바이트 PC→동글 반출 경로가 존재하지 않습니다.
- **텍스트·클립보드 타이핑:** 한글 두벌식(KS X 5002) 자모 분해, Windows/macOS별 한·영 전환 키 및 설정 자동 저장, 백틱(`` ` ``)/백슬래시(`\`) 영문 자동 전환, PC CapsLock LED 동기화, 멀티 동글 별칭/OS 매핑, 실시간 예상 소요시간 및 비상 중단(Abort).
- **ZIP/다중 파일 배치 전송 (2가지 모드):**
  1. **초고속 단방향 IN-Only Vendor HID 모드 (Windows PowerShell 옵션 · 실측 ~13.3 KB/s · 용량 무제한):** Windows 기본 `hidusb.sys` (`GENERIC_READ` 전용, `WriteFile` 미사용)와 표준 키보드 `ScrollLock` 1비트 시작 신호로 Raw 바이너리를 단방향 스트리밍합니다. 같은 PowerShell 창에서 2회차부터는 수신기 재로드 없이 바로 전송합니다.
  2. **순수 키보드 폴백 모드 (보안 차단 환경 / macOS / CMD):** Windows에서는 제로-리페인트 `Form.KeyPress` + `StringBuilder` 팝업으로 Windows Terminal 4KB ConPTY 병목을 우회하고(실측 ~43 c/s 무오타), 동글 64KB 스풀에 적재해 스마트폰 화면이 꺼져도 끝까지 단독 완주합니다.
- **레포 다이어트 & 고압축:** `.git`/`node_modules`/빌드 폴더/미디어·바이너리·소스맵 원클릭 제외(`코드만 선택`), 용량 큰 순 정렬, `BZip2 L9` vs `GZip L9` 자동 최적 압축, SHA-256 무결성 검증 및 PC 내장 `tar -xf` 자동 해제.
- **보안:** BLE LE Secure Connections (LESC ECDH P-256) + Bonding + 암호화 전용 GATT + 물리 `BOOT` 버튼 페어링 게이트(`supermini_release`).

## 프로젝트 구조 (모노레포 — 펌웨어 · Android · iOS 통합)

- [`docs/protocol.md`](docs/protocol.md) — BLE GATT UUID, 바이너리 HID 프로토콜(v2), Vendor HID 프레임 명세
- [`firmware/`](firmware/) — ESP32-S3 통합 PlatformIO 펌웨어 (`supermini` / `atoms3u` / `tdongle_s3` 각 `dev`·`release`)
- [`hardware/enclosure/`](hardware/enclosure/) — ESP32-S3 Super Mini 맞춤형 3D 프린팅 케이스 STL, OpenSCAD 도면, 조감도 및 국내 출력 대행 가이드
- [`mobile/`](mobile/) — Flutter 크로스플랫폼 앱
  - [`mobile/lib/`](mobile/lib/) — 공통 Dart 코드 (한글 인코더, BLE 컨트롤러, 배치 엔진, UI)
  - [`mobile/android/`](mobile/android/) — Android 프로젝트 (Gradle / APK)
  - [`mobile/ios/`](mobile/ios/) — iOS 프로젝트 (Xcode / CocoaPods / 무선 배포)
  - [`mobile/test/`](mobile/test/) — 유닛/위젯 테스트 (23개)

## 1. ESP32-S3 펌웨어 빌드 및 업로드 (3종 동글 지원)

### 로컬 설정 (선택)
```bash
cp firmware/include/config_local.h.example firmware/include/config_local.h
```
> 순수 키보드만 노출하고 Vendor HID를 아예 끄려면 `config_local.h`에 `#define IH_ENABLE_VENDOR_HID 0`을 추가합니다.

### 지원 동글별 빌드 프로필 & 업로드 방법

| 동글 모델 | Flash / 버튼 핀 | BLE 이름 | 다운로드 모드 진입 방법 | 실사용 업로드 명령어 (`firmware/` 내) |
| :--- | :---: | :---: | :--- | :--- |
| **ESP32-S3 Super Mini** | `4MB` / `GPIO 0` | `InvisibleHand` | `BOOT` 버튼 누른 채 USB 연결 | `pio run -e supermini_release -t upload` |
| **M5Stack AtomS3U (`K125`)** | `8MB` / `GPIO 41` | `InvisibleHand-Atom` | 측면 리셋 버튼 ~2초 누름 (내부 녹색 LED 점등) | `pio run -e atoms3u_release -t upload` |
| **LILYGO T-Dongle-S3** | `16MB` / `GPIO 0` | `InvisibleHand-T` | `BOOT` 버튼 누른 채 USB 연결 (LCD 백라이트 스텔스 OFF) | `pio run -e tdongle_s3_release -t upload` |

> 디버그 시리얼(USB CDC) 로그가 필요할 때는 `_release` 대신 `_dev` 프로필(`supermini_dev`, `atoms3u_dev`, `tdongle_s3_dev`)을 사용하세요. 업로드 완료 후 USB를 뺐다 다시 꽂으면 정상 부팅됩니다.

## 2. 모바일 앱 빌드 및 배포 (Android / iOS)

### 단위 테스트
```bash
cd mobile
flutter test
```

### Android Release APK 빌드
```bash
cd mobile
JAVA_HOME=/opt/homebrew/opt/openjdk@17 PATH="/opt/homebrew/opt/openjdk@17/bin:$PATH" flutter build apk --release
# 산출물: mobile/build/app/outputs/flutter-apk/app-release.apk
```

### iOS Release 빌드 및 무선 설치 (macOS + Xcode)
```bash
cd mobile
flutter build ios --release
# 산출물: mobile/build/ios/iphoneos/Runner.app

# 페어링된 iPhone 목록 확인 및 무선 설치
xcrun devicectl list devices
xcrun devicectl device install app --device <DEVICE_ID> build/ios/iphoneos/Runner.app
```

## 3. 보드 물리 버튼 (`BOOT` / GPIO 0)

| 동작 | 기능 |
| :--- | :--- |
| **짧게 누르기 (< 1초)** | 비상 중단 (타이핑 큐/스풀/Vendor HID 즉시 중단 및 모든 키 해제) |
| **3초 길게 누르기** | 60초간 BLE 페어링 모드 열기 (추가 스마트폰 등록) |
| **10초 길게 누르기** | 모든 페어링 정보 초기화 후 재부팅 |
