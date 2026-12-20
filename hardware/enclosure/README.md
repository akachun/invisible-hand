# Invisible Hand — ESP32-S3 Super Mini 맞춤형 3D 프린팅 케이스 & CAD 도면 (`v4`)

핀헤더 없는 실물 **ESP32-S3 Super Mini (`HW-747`, 양쪽 9핀 · 실측 `23.00 × 18.00 mm`)** 전용 무서포트(Support-Free) 2피스 스냅핏 하우징입니다.  
실물 보드와 밀리미터 자(Steel Ruler)를 촬영한 사진을 픽셀 캘리브레이션(`22.00 px/mm`)하여 `BOOT`/`RESET` 버튼, `GPIO48` RGB LED, 적색 세라믹 BLE 안테나, USB-C 돌출량까지 오차 `±0.1 mm` 수준으로 반영했습니다.

## 1. 실물 측정 도면 & 하우징 4면 CAD 설계 도면 (`v4`)

### ① 실물 PCB 측정 도면 (`blueprint_pcb_spec.png`)
![ESP32-S3 Super Mini 실물 측정 도면 v4](blueprint_pcb_spec.png)

### ② 하우징 4면 CAD 설계 도면 (`blueprint_housing_cad.png` — STL 치수 100% 직결)
![Invisible Hand 하우징 4면 CAD 설계 도면 v4](blueprint_housing_cad.png)

### ③ 조감도 (참고용 컨셉 렌더)
- 조립 분해 참고: [`enclosure_exploded_view.jpg`](enclosure_exploded_view.jpg)
- 노트북 장착 사용 참고: [`enclosure_usage_view.jpg`](enclosure_usage_view.jpg)

---

## 2. 파일 목록 (모두 2-Manifold `bad_edges=0` 검증 완료)

> 출력 대행 사이트에는 본체+뚜껑이 한 판에 합쳐진 **`esp32s3_supermini_set.stl` 1개만 업로드**하시면 세팅비가 1회만 부과되어 가장 저렴합니다.

| 파일 | 용도 | 크기 / 부피 |
| :--- | :--- | :--- |
| [`esp32s3_supermini_set.stl`](esp32s3_supermini_set.stl) | **출력 대행 추천 (본체+뚜껑 1판 통합본)** | `47.6 × 26.8 × 7.6 mm` · `2.58 cm³` (~3.1g) |
| [`esp32s3_supermini_base.stl`](esp32s3_supermini_base.stl) | 하단 본체 단독 | `21.8 × 26.8 × 7.6 mm` · `1.68 cm³` |
| [`esp32s3_supermini_lid.stl`](esp32s3_supermini_lid.stl) | 상단 스냅핏 뚜껑 단독 (무서포트 평면 배치) | `21.8 × 26.8 × 3.2 mm` · `0.90 cm³` |
| [`blueprint_pcb_spec.png`](blueprint_pcb_spec.png) / [`.svg`](blueprint_pcb_spec.svg) | 실물 자 측정 PCB 스펙 도면 (`v4`) | 2048px PNG / 벡터 SVG |
| [`blueprint_housing_cad.png`](blueprint_housing_cad.png) / [`.svg`](blueprint_housing_cad.svg) | 하우징 4면 CAD 설계 도면 (`v4`) | 2048px PNG / 벡터 SVG |
| [`esp32s3_supermini_case.scad`](esp32s3_supermini_case.scad) | OpenSCAD 파라미터 원본 (치수/공차 커스텀용) | — |
| [`generate_case.py`](generate_case.py) | 바이너리 STL 재생성 + 무결성 자동 검증 스크립트 | Python 3 |
| [`generate_blueprints.py`](generate_blueprints.py) | `generate_case.py` 치수 직결 CAD 도면 생성 스크립트 | Python 3 |

---

## 3. 실물 보드 측정치 & `v4` 설계 포인트 (`v3 → v4` 보정 내역)

- **완성 외형 (슬림화):** **`26.80 × 21.80 × 9.00 mm`** (기존 `9.6 mm` → `9.0 mm`로 0.6 mm 슬림화, 45° 모따기 마감)
- **실물 기판 크기 & 내부 공차:** 실측 `23.00 × 18.00 × 1.60 mm` → 내부 공동 `23.60 × 18.60 × 6.20 mm` (사방 `+0.30 mm` 여유 공차)
- **수직 적층 스택 (`9.00 mm`):** 바닥 `1.4` + 레일 `1.0` + PCB `1.6` + USB-C `3.2` + 상단 유격 `0.40` + 뚜껑 `1.4 = 9.00 mm`
- **`BOOT` / `RESET` 슬롯 (`3.2 × 4.2 mm`):** 실물 사진 대조 결과 `v = 7.2 mm → 8.40 mm` (`+1.20 mm` 뒤로 보정)
  - `BOOT` 중심: `u = 4.20 mm, v = 8.40 mm` (TX 상단 쪽)
  - `RESET` 중심: `u = 13.05 mm, v = 8.40 mm` (5V 하단 쪽 · 두 버튼 간격 `8.85 mm`)
  - 뚜껑 상단에서 버튼 상면까지 깊이 `3.5 mm` (핀/이쑤시개/손톱끝으로 가볍게 조작 가능, 오작동 방지)
- **`GPIO48` RGB LED 투시창 (`2.6 × 2.6 mm`):** 실물 사진 대조 결과 `v = 16.8 mm → 17.70 mm` (`+0.90 mm` 뒤로 보정, `u = 14.20 mm`)
- **전면 USB-C 개구부 (`11.60 × 4.60 mm`):** USB-C 본체 폭 `8.95 mm` 대비 좌우 `1.3 mm` 여유 · 전면 돌출 `+1.50 mm`가 전면 벽 `1.60 mm`와 `0.1 mm` 수준으로 평면 일치
- **무서포트(Support-Free) & 립 간섭 0%:** 본체·뚜껑 모두 서포트 없이 평면 출력 가능하며, 뚜껑 내부 결합 립(두께 `1.2 mm`, 공차 `0.25 mm`)과 버튼/LED 구멍 간 최소 `1.4 mm+` 이격 확보
- **적색 세라믹 BLE 안테나(`C3`):** 좌측 후면(`u = 3.5~9.5 mm, v = 20.9~22.8 mm`)에 위치 — 비금속 `1.6 mm` 플라스틱 외벽으로 무선 신호 감쇠 없음 (금속/알루미늄 출력 금지)

---

## 4. 국내 3D 프린팅 출력 대행 업체 비교 & 주문 가이드

| 업체 / 플랫폼 | 특징 | 예상 가격 (1세트 `2.58 cm³` 기준) | 추천 용도 |
| :--- | :--- | :--- | :--- |
| **크렐로 (Creallo)** (`creallo.com`) | STL 업로드 시 AI 실시간 자동 견적 · 1개부터 주문 · DFM 자동 검수 | FDM `1만~2만원대` / SLA 레진 `3만~5만원대` | 빠른 자동 견적 + 안정적인 품질 검수 |
| **3DFARM / 이도3D프린팅 / 메이커박스** | 회원가입 없이 STL 업로드 즉시 자동 견적 · 국내 소량 특화 | FDM 기본료 포함 `약 5천~1.5만원대` + 배송비 | 가성비 좋은 FDM/레진 소량 출력 |
| **네이버 스마트스토어 3D출력 대행** | `"3D 프린팅 출력 대행"` 검색 → 톡톡으로 STL 전송 견적 | PLA/PETG `약 5천~1만원` + 배송비 | 가장 저렴하게 2~3세트 부담 없이 출력할 때 |
| **글룩 (GLUCK)** (`glucklab.com`) | 산업용 고정밀 SLA 레진 + 후가공(무광 도색/샌딩) 전문 | SLA 단품 `3만~7만원대` | 완제품 수준의 최상급 표면 마감 원할 때 |

### 추천 출력 옵션 & 조립 팁
1. **가성비·실용 추천:** **FDM 방식 · 무광 블랙 PETG(또는 PLA) · 레이어 `0.16 mm` · 채움 `20~30%` · 서포트 없음**
2. **상용 동글 마감 최우선:** **SLA/DLP 방식 · 블랙/다크그레이 ABS-like(터프) 레진** (적층 결 거의 없음)
3. **수량 팁:** 부피가 `2.58 cm³`로 매우 작아 1세트나 2~3세트나 기본료·배송비 비중이 큽니다. **2세트(예비용 1개 포함)** 주문을 권장합니다.
4. **조립 팁:** 기판을 좌우 레일 위에 얹고 뚜껑을 눌러 닫아주세요. USB-C 상단과 뚜껑 사이 유격이 `0.40 mm`로 타이트해 별도 접착제 없이도 고정되며, 완전히 단단하게 밀착하고 싶다면 기판 뒷면 안테나 쪽에 `0.5~1 mm` 양면테이프를 작게 붙여주시면 됩니다.
5. **추천 액세서리:** 쿠팡/알리 등에서 **`초소형 USB-C 수컷 → USB-A 수컷 직결 어댑터`**(2,000~3,000원대)를 꽂아두면 노트북 옆면에 딱 붙는 일반 USB 동글 형태로 사용할 수 있습니다.
