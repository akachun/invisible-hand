# Invisible Hand

스마트폰(iOS / Android)에서 복사한 텍스트·클립보드(한글/영문/특수문자)를 **BLE**로 **ESP32-S3 USB 동글**에 전송해, PC에 **일반 USB 키보드가 타이핑하는 것처럼** 입력해 주는 오픈소스 프로젝트입니다.

- PC에 별도 드라이버나 프로그램 설치가 필요 없습니다 (표준 USB HID Boot Keyboard).
- BLE LE Secure Connections(LESC) + 6자리 Passkey + Bonding 보안으로 본인 스마트폰만 연결 가능합니다.
- 한글 두벌식 자모 분해, Windows/macOS 한·영 전환, 가변 딜레이, PC CapsLock LED 동기화, 비상 중단(Abort)을 지원합니다.

## 프로젝트 구조

- [`docs/protocol.md`](docs/protocol.md) — BLE GATT UUID 및 바이너리 HID 프로토콜 명세
- [`firmware/`](firmware/) — ESP32-S3 Super Mini PlatformIO 펌웨어 (`supermini_dev` / `supermini_release`)
- [`mobile/`](mobile/) — Flutter 크로스플랫폼 앱 (iOS / Android, 한글 두벌식 분해 + BLE GATT 제어)

## 빠른 시작 (1단계: ESP32-S3 Super Mini 펌웨어)

### 1. Passkey 커스터마이징 (선택)
```bash
cp firmware/include/config_local.h.example firmware/include/config_local.h
# config_local.h 에서 IH_BLE_PASSKEY (6자리 숫자)를 원하는 값으로 수정
```

### 2. 빌드 및 업로드
ESP32-S3 Super Mini를 USB-C 케이블로 Mac/PC에 연결합니다.
> 첫 업로드 시 시리얼 포트가 안 잡히면 보드의 **`BOOT` 버튼을 누른 상태에서 `RST`를 한 번 눌렀다 떼거나**, **`BOOT` 버튼을 누른 채 USB를 꽂으면** 다운로드 모드로 진입합니다.

```bash
cd firmware

# 개발용 빌드 & 업로드 (USB HID 키보드 + 시리얼 로그 확인 가능)
pio run -e supermini_dev -t upload
pio device monitor

# 실사용 빌드 & 업로드 (순수 USB HID 키보드 단독 모드, 시리얼 포트 숨김)
pio run -e supermini_release -t upload
```

### 3. 앱 없이 즉시 동작 테스트 (nRF Connect / LightBlue)
1. 스마트폰에 **nRF Connect** (iOS/Android) 설치 후 `InvisibleHand` 스캔 및 연결
2. 페어링 팝업이 뜨면 Passkey (`config_local.h` 또는 기본 `482910`) 입력
3. 서비스 `7a5c0001-...` 아래 `TEXT_TX` (`7a5c0003-...`)에 UTF-8 텍스트 예: `Hello Invisible Hand!` 전송
4. PC 메모장/편집기에 키보드 타이핑처럼 입력되는지 확인!

## 2단계: 모바일 앱 (Flutter — Android / iOS)

### 테스트 및 Android APK 빌드
```bash
cd mobile
flutter test

# Android Release APK 빌드 (macOS Homebrew OpenJDK 17 사용 시)
JAVA_HOME=/opt/homebrew/opt/openjdk@17 PATH="/opt/homebrew/opt/openjdk@17/bin:$PATH" flutter build apk --release
# 결과물: mobile/build/app/outputs/flutter-apk/app-release.apk
```

### Android 기기 직접 설치 (USB 디버깅 연결 시)
```bash
adb install -r mobile/build/app/outputs/flutter-apk/app-release.apk
```

### iOS 빌드 (CocoaPods 필요)
```bash
brew install cocoapods
cd mobile && flutter build ios --release
```

## 보드 물리 버튼 (`BOOT` / GPIO 0)

| 동작 | 기능 |
| :--- | :--- |
| **짧게 누르기 (< 1초)** | 비상 중단 (즉시 타이핑 큐 비우기 & 모든 키 해제) |
| **3초 길게 누르기** | 60초간 BLE 페어링 모드 열기 (추가 스마트폰 등록) |
| **10초 길게 누르기** | 모든 페어링 정보 초기화 후 재부팅 |
