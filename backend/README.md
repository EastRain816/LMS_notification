# LMS알림 마감기한 분석·웹 LMS 중계 서버

FastAPI의 본문 분석 API, Chrome CORS 문제를 해결하는 LMS 중계 API, LearningX 주차학습 인증·수집 API를 제공합니다. 모바일 앱은 Canvas를 직접 조회하며 LearningX 인증에는 서버를 사용합니다. 웹 앱은 서버를 통해 조회하고 공식 마감은 AI 없이 앱에서 등록합니다. 분석 API는 학생 토큰을 받지 않으며, LMS API는 요청 헤더의 토큰을 학교 요청에만 사용하고 저장하거나 AI에 전달하지 않습니다.

## 실행

프로젝트 루트에서:

```sh
python3 -m venv backend/.venv
backend/.venv/bin/python -m pip install -e 'backend[test]'
cp backend/.env.example backend/.env
```

`backend/.env`의 `OPENAI_API_KEY`에 서버에서 사용할 API 키를 설정합니다. 사용자 지정 모델 `OPENAI_MODEL=gpt-6-luna`가 기본값입니다. GPT-6 Luna의 Responses API·strict Structured Outputs를 사용하며 reasoning effort는 low입니다. 계정에서 이 모델을 사용할 권한이 있어야 합니다. 키·모델 변경은 다음 분석 요청부터 읽으므로 파일 저장 후 앱에서 다시 동기화하면 됩니다. 프로세스에 명시적으로 설정한 환경변수는 파일보다 우선합니다. `.env`는 Git에서 제외됩니다. 키를 Flutter 빌드 옵션에 넣지 않습니다.

```sh
backend/.venv/bin/python -m uvicorn app.main:app --app-dir backend --host 127.0.0.1 --port 8000
```

- 상태: `http://127.0.0.1:8000/health` (`ai_configured` 확인)
- API 문서: `http://127.0.0.1:8000/docs`
- iOS 시뮬레이터/macOS 앱: `--dart-define=ANALYSIS_BASE_URL=http://127.0.0.1:8000`
- Android 에뮬레이터: `--dart-define=ANALYSIS_BASE_URL=http://10.0.2.2:8000`
- 실기기: 접근 가능한 HTTPS 서버 주소를 사용합니다. 공용 배포 전에는 사용자 인증·요청량 제한을 배포 환경에서 추가해야 합니다. 현재 서버는 로컬 개발용이며 인터넷에 공개하지 않습니다.
- localhost·127.0.0.1 브라우저 origin은 개발용으로 허용됩니다. 별도 배포 주소는 `.env`의 `CORS_ORIGINS`에 실제 허용할 origin을 쉼표로 구분해 지정합니다. 학교 CORS 제한은 LMS 중계 API가 처리합니다.

키가 없더라도 서버 실행·health·테스트·공식 기한 정규화는 가능합니다. 본문 분석이 필요한 요청은 `503`을 반환합니다. 모델 호출에 성공한 것으로 가장하는 기본 fake 모드는 없습니다. 테스트에서만 fake를 주입합니다.

## 웹 LMS 중계

`GET /api/v1/lms/proxy?url=<인코딩한 Canvas API URL>`에 `Authorization: Bearer <학생 토큰>` 헤더를 보냅니다. 토큰은 URL에 넣지 않습니다. 조회 대상은 `https://lms.handong.edu:443`의 프로필·수강 등록·과목·과제·공지·모듈·페이지 API로 제한하고, GET 요청만 허용합니다. 다른 호스트·포트·사용자정보·경로 탐색·토큰 쿼리와 리디렉션은 거부합니다.

성공 응답의 `Link`를 전달하고 CORS에 노출해 브라우저 페이지네이션을 지원합니다. `Retry-After`도 전달하며 쿠키와 임의 응답 헤더는 전달하지 않습니다. 모든 중계 응답은 캐시하지 않습니다. 공개 페이지 목록과 공지·토론 상세, `include[]=submission`을 통한 본인 제출·채점 정보도 읽습니다. 학교의 `401`·`403` 상태를 보존하고, 서버 연결 실패는 `502`, 시간 초과는 `504`로 구분합니다. 실제 학생 자료·토큰은 서버 디스크나 로그에 기록하지 않습니다.

Chrome 개발 앱은 이 서버를 실행한 뒤 `flutter run -d chrome --web-port 7357`로 시작합니다. 별도 빌드 옵션 없이 기본 로컬 중계 주소를 사용합니다. 모델 키가 없어도 LMS 중계와 공식 마감 등록은 가능합니다.

## LearningX 주차학습 자동 연결

```http
GET /api/v1/lms/courses/22233/weekly-items
Authorization: Bearer <Canvas 개인 액세스 토큰>
```

모델 설정과 관계없이 동작합니다. Canvas 모듈·항목을 페이지네이션해 LearningX 강의/출결 연결만 선별합니다. 도구 ID와 영상 ID는 실제 모듈 메타데이터에서 얻으며 사용자·과목 ID를 하드코딩하지 않습니다. 과목별 새 HTTP 세션에서 다음을 실행합니다.

1. Canvas `external_tools/sessionless_launch`에 개인 토큰으로 실행 URL 요청
2. 발급 URL에서 `tool_form`의 hidden 입력을 HTML entity까지 복원해 파싱
3. 동일 쿠키 세션으로 서명된 필드를 `application/x-www-form-urlencoded` POST; Origin·Referer 포함
4. 해당 POST 응답의 `xn_api_token`을 읽어 LearningX `attendance_items/<ID>`의 Bearer 인증에 사용

Canvas 토큰은 Canvas API에만, LearningX 토큰은 LearningX API에만 전달합니다. 허용한 학교 HTTPS 호스트·과목의 실행 경로·정확한 폼 목적지를 검증하며 리디렉션은 따르지 않습니다. 소비한 verifier/nonce를 재전송하지 않습니다. HTML 400·401·403으로 토큰이 거절되면 새 URL/폼으로 한 번 재인증합니다. 진도·출석 API나 영상 재생 URL은 호출하지 않습니다.

응답 예시(합성 데이터):

```json
{
  "course_id": 22233,
  "items": [{
    "module_item_id": 100,
    "module_id": 200,
    "attendance_item_id": 300,
    "title": "8주차 강의",
    "description": "",
    "due_at": "2026-10-29T14:59:59Z",
    "created_at": "2026-10-22T00:00:00Z",
    "updated_at": null,
    "completed": false,
    "week": 8
  }],
  "failed_item_ids": [],
  "failed_module_ids": []
}
```

`completed`는 `attendance_data.completed`의 bool 또는 null입니다. `due_at`을 공식 기한으로 사용하며, 값이 없으면 열람 종료일 등으로 대체하지 않습니다. 부분 실패는 200 응답의 실패 ID 목록으로 구분해 기존 일정 보존에 사용합니다. 전체 수집 실패는 502/504, 최초 Canvas 인증 실패는 401/403입니다. 전체 요청 제한은 110초, 개별 학교 요청은 20초입니다. 응답에는 쿠키·토큰·서명·학번·재생/진도 URL을 포함하지 않고 `Cache-Control: no-store`를 적용합니다. 사용자별 쿠키 세션은 요청이 끝날 때 폐기합니다.

이 인증 경로는 사용자가 Postman에서 관찰한 성공 응답을 바탕으로 구현했습니다. 기존 브라우저 쿠키가 전혀 없는 조건은 모의 LMS로 검증했으며 실제 학교 서버의 새 세션 인증은 별도 확인이 필요합니다.

## 분석 API 계약

`POST /api/v1/analysis/deadlines`

```json
{
  "activity_id": "announcement:22232:12345",
  "course_id": "22232",
  "title": "보고서 제출 안내",
  "body_html": "<p>보고서는 10월 25일 오후 6시까지 제출하세요.</p>",
  "posted_at": "2026-10-20T09:00:00+09:00",
  "timezone": "Asia/Seoul",
  "explicit_due_at": null
}
```

```json
{
  "activity_id": "announcement:22232:12345",
  "events": [{
    "title": "보고서 제출",
    "due_at": "2026-10-25T18:00:00+09:00",
    "due_date": "2026-10-25",
    "timezone": "Asia/Seoul",
    "time_precision": "minute",
    "source": "ai",
    "evidence": "보고서는 10월 25일 오후 6시까지 제출하세요."
  }],
  "analysis_status": "completed"
}
```

기한이 없으면 `events: []`, `analysis_status: "no_deadline"`입니다. 날짜만 알면 `due_at: null`, `time_precision: "date"`입니다. 명시 기한이 있으면 AI 없이 `source: "lms"`로 반환합니다. 빈 내용과 날짜·마감 후보가 없는 내용은 AI를 호출하지 않습니다.

- HTML에서 스크립트·스타일을 제외하고 텍스트 경계를 보존합니다.
- 게시일과 한국 시간대를 기준으로 상대 날짜를 해석하도록 지시합니다. 게시일을 받지 못한 경우에는 근거에 연·월·일이 모두 명시된 절대 날짜만 분석하며, 생략된 연도나 상대 날짜를 현재 날짜로 채우지 않습니다. 정확한 날짜를 결정할 수 없는 표현은 일정으로 만들지 않습니다.
- 구조화 출력, 날짜 유효성·시간대·날짜/시각 일치·실제 원문 근거·기한 후보·일부 명시/상대 날짜 모순을 검증합니다. 검증이 AI의 모든 의미 해석 오류를 보장해서 제거하는 것은 아니며 앱에서 기한을 수정할 수 있습니다.
- 공식 기한을 우선하며 영상 길이·출석·게시일·공개일·잠금일을 추정하지 않습니다.
- `store: false`, 도구 없이 OpenAI Responses API를 사용합니다. 학생 이름·LMS 토큰·원문 URL은 모델에 보내지 않고 제목·본문·게시일만 보냅니다. 본문 자체의 개인정보는 사용자가 올린 원문에 포함될 수 있습니다.
- 요청 본문 450 KB, `body_html` 100,000자, 모델 요청 35초(기본), 전체 분석 40초, 프로세스당 모델 동시 호출 4개 제한입니다. 한 콘텐츠당 최대 일정 30개를 반환합니다.
- 입력 오류 `422`, 요청 크기 초과 `413`, 모델 미설정 `503`, 모델/검증/시간 초과 `502`입니다. 실패를 ‘기한 없음’으로 반환하지 않습니다. 오류 응답에 원문과 모델 응답을 포함하지 않습니다.
- 원문 안의 명령문은 자료로만 취급하며 원문 링크를 방문하지 않습니다.

## 테스트

```sh
backend/.venv/bin/python -m pytest backend/tests -q
```

fake와 모의 HTTP 응답으로 검증하므로 실제 키·유료 호출이 필요하지 않습니다. 실모델 검증은 키와 모델을 설정하고 합성 예제를 `/docs`에서 요청해 별도로 확인합니다. 학생 콘텐츠를 기본 테스트에 넣지 않습니다.

LearningX 실제 HTTP 모의 검증은 로컬 Postman simulation을 사용합니다. 모의 계약은 이 대화에서 관찰한 인증·응답 구조로 작성했으며 공식 제공자 mock이 아닙니다. CLI가 로그인되지 않아 제공자 workspace 검색은 생략했습니다. 클라우드 배포·업로드는 하지 않습니다.

```sh
# 터미널 1: 합성 LMS 서버
postman simulation run postman/simulations/learningx.sim.yaml --port 4900 --no-history --output ndjson
# 터미널 2: 새 쿠키 세션 인증·정상 조회·일부 항목 500을 실제 HTTP로 검증
LEARNINGX_SIMULATION_URL=http://127.0.0.1:4900/lms backend/.venv/bin/python -m pytest backend/tests/test_learningx_simulation.py -q
```

일반 pytest 실행에서는 simulation 테스트 두 건이 생략됩니다. simulation은 실제 학교 인증 성공을 증명하지 않으며, 클라이언트의 쿠키 유지·폼 인코딩·헤더·토큰 분리·부분 실패 처리를 검증합니다.

공식 참고: [GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna), [OpenAI Structured Outputs](https://developers.openai.com/api/docs/guides/structured-outputs?api-mode=responses), [FastAPI 테스트](https://fastapi.tiangolo.com/tutorial/testing/).
