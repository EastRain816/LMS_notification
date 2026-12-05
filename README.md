# LMS알림 (LMS Notification) · LMS 학습 플래너

한동대학교 LearningX/Canvas의 이번 학기 과제·공지·주차학습에서 마감이 있는 할 일을 모아 보여주는 Flutter 앱입니다. 기본 실행은 실제 LMS 연결 모드입니다.

## 시작하기

```sh
flutter pub get
flutter run
```

앱에서 **LMS로 시작하기 → 개인 액세스 토큰 입력 → 확인**을 누릅니다. 토큰으로 본인 프로필을 검증한 뒤 수강 과목과 학습 자료를 가져옵니다. 모바일 토큰은 iOS Keychain/Android 보안 저장소에 저장됩니다. 웹에서는 학교 CORS 제한 때문에 로컬 중계 API에 토큰을 요청 헤더로 전달하며, 서버는 저장하지 않고 학교 LMS 요청에만 사용합니다. AI 분석 API와 모델에는 토큰을 보내지 않습니다. 앱 재실행 시 기기 내 일정·설정을 먼저 복원하고 동기화합니다. 홈을 아래로 당기거나 설정의 ‘LMS 일정 동기화’로 다시 가져올 수 있습니다.

토큰은 학교 LMS에 로그인한 뒤 **계정 → 설정 → 승인된 통합 → 새 액세스 토큰**에서 발급합니다. 실제 토큰을 소스, 명령줄, 로그 또는 Git에 기록하지 마세요. Google 로그인은 사용하지 않습니다.

**모바일의 Canvas 과제 마감기한은 서버 없이 동작합니다.** LearningX 주차학습 인증 자동화에는 모바일·웹 모두 서버가 필요합니다. Chrome에서는 Canvas CORS 처리에도 같은 서버를 사용합니다. 모델 키 없이도 공식 마감일과 학습 완료 여부를 가져올 수 있습니다. 모바일은 아래처럼 서버 주소를 지정합니다. 본문 기한을 AI로 추출할 때만 서버의 모델 키가 필요합니다.

```sh
# 먼저 backend/README.md에 따라 모델 설정과 서버 실행
# iOS 시뮬레이터 또는 macOS
flutter run --dart-define=ANALYSIS_BASE_URL=http://127.0.0.1:8000
# Android 에뮬레이터 (개발용 debug 빌드)
flutter run --dart-define=ANALYSIS_BASE_URL=http://10.0.2.2:8000
# 실제 휴대폰은 접속 가능한 HTTPS 분석 서버 주소 사용
flutter run --dart-define=ANALYSIS_BASE_URL=https://your-analysis-server.example
```

`your-analysis-server.example`은 예시이며 실제 운영 주소가 아닙니다. LMS 토큰과 별도로 서버의 모델 API 키가 필요합니다. 기본 분석 모델은 `gpt-6-luna`이며 `backend/.env`의 `OPENAI_API_KEY`만 채우면 됩니다. 키·모델 설정 변경은 다음 분석 요청부터 적용됩니다. 키와 모델이 없으면 AI 분석 완료로 표시하지 않고 홈에 분석 실패/설정 안내를 표시하며, 공식 기한 일정과 기존 일정은 유지합니다. 상세 설정은 [서버 실행 안내](backend/README.md)를 참고하세요.

## Chrome에서 실행

학교 LMS는 브라우저의 직접 API 호출에 필요한 CORS 응답을 허용하지 않습니다. 개발용 웹 앱은 기본적으로 `http://127.0.0.1:8000`의 중계 API를 사용합니다. 두 터미널에서 각각 실행합니다.

```sh
# 터미널 1: 서버 (모델 키 없이도 LMS 조회 가능)
backend/.venv/bin/python -m uvicorn app.main:app --app-dir backend --host 127.0.0.1 --port 8000
```

```sh
# 터미널 2: Chrome 앱
flutter run -d chrome --web-port 7357
```

이미 실행 중인 앱은 Flutter 실행 터미널의 `R`로 Hot Restart하거나 중지 후 다시 실행합니다. 서버 연결 경로를 바꾼 뒤에는 브라우저 새로고침만으로 기존 코드가 갱신되지 않을 수 있습니다. 별도 서버 주소를 사용할 때는 `--dart-define=LMS_PROXY_BASE_URL=https://your-server.example`을 지정하고 서버 `CORS_ORIGINS`에 웹 앱 origin을 등록합니다. 출시용 웹 빌드는 기본적으로 웹 앱과 같은 origin의 중계 API를 사용합니다. 웹의 토큰 저장은 브라우저 WebCrypto 기반이며 HTTPS 또는 localhost에서 실행해야 합니다.

UI 확인용 예시 과목 4개·활동 10개는 명시적으로 데모 모드를 선택할 때만 사용합니다.

```sh
flutter run --dart-define=DEMO_MODE=true
```

## 수집과 등록 규칙

- `users/self/enrollments`의 `StudentEnrollment`, `current_and_invited` 조회 결과 중 활성 등록만 사용합니다. `course_id` 중복을 제거한 뒤 과목의 학기 날짜가 제공되면 현재 학기인지 확인합니다. 날짜가 제공되지 않는 학교 과목은 Canvas의 현재 활성 등록 판정을 사용합니다. 초대 상태 과목과 종료된 학기는 제외합니다.
- 모든 목록은 `Link: rel="next"`를 따라 페이지네이션합니다. 모바일은 학교 LMS에 직접, 웹은 설정한 중계 서버를 통해 인증 요청을 보냅니다. 중계 대상은 학교의 읽기 전용 Canvas API만 허용하며 리디렉션과 외부 호스트 페이지 링크에는 토큰을 전달하지 않습니다.
- 과제 `due_at` 등 API에서 제공한 **명시 마감기한은 AI를 호출하지 않고** 등록합니다. `unlock_at`·`lock_at`·게시일을 마감으로 바꾸지 않습니다.
- 공식 기한이 없으면 제목과 본문을 함께 검사해 날짜와 과제·제출·시청 등 기한 후보 표현이 있는 경우에만 서버에 보냅니다. AI는 본문에 근거가 있는 할 일의 기한만 추출합니다. 기한 없는 게시물은 할 일로 등록하지 않습니다.
- 한 원문에서 여러 기한을 지원하며, 시간 없는 날짜는 ‘시간 미지정’으로 표시합니다. AI 확인/승인 단계는 없습니다. 상세에서 근거를 확인하고 기한을 직접 수정할 수 있습니다.
- 과제 게시판과 모듈의 동일 과제는 원문 ID로 중복 제거합니다. 변경 없는 본문 분석 결과는 사용자별로 캐시합니다. 수동 수정·완료·알림 설정은 재동기화 후에도 유지하며, 조회/분석에 실패한 원문의 기존 일정은 삭제하지 않습니다.
- 공지는 학기 날짜 범위를 명시해서 다시 조회하므로 수정된 게시물도 다시 검사합니다. 공지 API가 비어 있거나 실패하면 과목별 공지 목록(`discussion_topics?only_announcements=true`)도 조회합니다. 학기 날짜가 없을 때의 조회 범위는 한국 시간 기준 3~8월 / 9~다음 해 2월입니다.

## 주차학습과 현재 제한

모듈과 모듈 항목을 모두 조회하고 `Page`·`Discussion` 본문 및 `Assignment` 상세를 읽습니다. 학교 내부 Canvas 페이지·과제·토론을 가리키는 `ExternalUrl`도 원문 API로 해석합니다. 모듈 항목이 비어 있으면 과목의 공개 페이지 본문을 대체 조회합니다. 항목 하나의 오류로 뒤 항목의 수집을 중단하지 않습니다.

LearningX `/learningx/lti/lecture_attendance/items/view/<ID>`로 연결된 항목은 서버가 **Canvas 실행 URL 발급 → 서명된 폼 파싱·전송 → `xn_api_token` 발급 → `attendance_items` 조회**를 자동으로 수행합니다. 과목별 동기화마다 새 쿠키 세션을 만들고 한 번 인증한 토큰을 해당 과목의 항목 조회에 재사용합니다. 사용자에게 LearningX 토큰·쿠키를 따로 입력받지 않습니다. 쿠키는 이 인증 과정에서만 유지하며 서버 저장소·앱·AI로 전달하지 않습니다.

- LearningX의 `due_at`을 AI 없이 공식 마감일로 등록하고 한국시간으로 표시합니다. `unlock_at`·`late_at`·`lock_at`은 학습 마감으로 대신 사용하지 않습니다.
- `attendance_data.completed`를 본인의 학습 완료 상태로 사용합니다. Canvas 모듈의 ‘열람 완료’만으로 영상 시청 완료를 판단하지 않습니다. 완료 값이 없으면 미완료로 단정하지 않습니다.
- 완료된 주차학습은 홈에서 제외하고 달력에서 확인합니다. 기한 없는 항목도 완료 상태는 갱신하지만 공식 일정은 생성하지 않습니다. 본문에 실제 기한 표현이 있는 경우에는 기존 본문 분석 규칙이 적용됩니다.
- 인증 실패·일부 항목 오류 시 기존 일정을 유지하며 나머지 항목은 계속 수집합니다. 만료된 LearningX 토큰은 새 실행 URL·폼으로 한 번 재인증합니다. 영상 재생·진도 전송·출석 변경은 하지 않습니다.
- Chrome은 기존 `LMS_PROXY_BASE_URL`, 모바일은 `ANALYSIS_BASE_URL` 서버를 사용합니다. LearningX 서버만 별도로 지정하려면 `--dart-define=LEARNINGX_BASE_URL=https://your-server.example`을 사용합니다. 모바일도 서버를 실행해야 하며 OpenAI 키는 공식 주차학습 기한 조회에 필요 없습니다.

그 밖의 `ExternalTool`·`ExternalUrl`·`File`은 Canvas 응답의 기한·본문만 사용합니다. LearningX 항목 연결 주소가 모듈 응답에 제공되지 않거나 다른 외부 도구를 사용하면 해당 도구의 내부 데이터까지 가져오지 않습니다.

- 강의 원문 링크를 앱 우선으로 열고, 실패하면 브라우저로 엽니다. 실제 기기의 LearningX 로그인·링크 수신은 별도 확인이 필요합니다.
- 남은 할 일 개수는 기한이 지나지 않은 미완료 항목만 셉니다. 날짜만 있는 일정은 해당 날짜가 끝날 때까지 포함합니다. 기한이 지난 미완료 활동은 홈 목록에서 확인할 수 있지만 개수에서는 제외합니다.
- 본인 제출 정보의 제출·채점 완료, 모듈 완료 조건 충족은 LMS 상태로 따로 저장하고 홈에서 항상 제외하며 달력에서 확인할 수 있습니다. 다른 학생의 제출 여부나 공지 읽음 상태로 완료를 판단하지 않습니다.
- 앱의 완료 버튼은 LMS 제출·출석을 변경하지 않습니다. ‘앱에서 완료한 활동 표시’ 설정은 수동 완료에만 적용하고 LMS 완료 항목의 달력 표시에는 영향을 주지 않습니다.
- 알림 설정은 저장하지만 실제 알림 예약·푸시는 아직 구현하지 않았습니다.
- 계정별 일정·설정과 LMS 완료 상태는 기기 SharedPreferences에, 토큰은 보안 저장소에 저장됩니다. 로그아웃하면 현재 계정의 토큰과 기기 캐시를 삭제합니다.
- 모바일 앱은 Canvas에 직접 연결하고, Flutter Web은 `/api/v1/lms/proxy`를 사용합니다. 로컬 서버가 꺼져 있으면 웹에서는 연결할 수 없습니다.
- 실제 학생 토큰·모델 키를 사용한 검증은 별도로 수행해야 합니다. 모의 응답 테스트는 학교의 비공개 API 동작을 증명하지 않습니다.

## 구조와 검증

- `lib/services/canvas_client.dart`: 인증·페이지네이션·재시도·호스트 제한
- `lib/services/lms_sync.dart`: 수강 과목·자료 수집, 공식 기한 우선 등록, 본문 분석 캐시
- `lib/services/deadline_analyzer.dart`: AI 후보 판별·분석 서버 호출
- `lib/services/local_session.dart`: 토큰 보안 저장·사용자별 일정 저장
- `lib/state/demo_store.dart`: 화면 공유 상태, 실제 연결/복원/동기화, 데모 공급
- `backend/app/learningx.py`: 요청별 LTI 인증·쿠키 유지·LearningX 마감일/완료 여부 수집
- `backend/`: FastAPI 분석 서버·웹용 LMS 중계, 구조화 출력 검증, fake 기반 테스트
- `HANDOFF_FASTAPI.md`: 구현 전 인수인계 문서. 당시 미구현 상태와 API 초안은 이 README의 현재 상태를 우선합니다.

```sh
flutter analyze
flutter test
backend/.venv/bin/python -m pytest backend/tests -q
# 서버가 실행된 상태에서 실제 Chrome CORS 확인 (실제 토큰 불필요)
flutter test --platform chrome test/browser/lms_proxy_browser_test.dart
```

설계 참고: [Canvas 수강 등록](https://developerdocs.instructure.com/services/canvas/resources/enrollments), [과제](https://developerdocs.instructure.com/services/canvas/resources/assignments), [모듈](https://developerdocs.instructure.com/services/canvas/resources/modules), [공지](https://developerdocs.instructure.com/services/canvas/resources/announcements).
