"""Synthetic fixtures based on the user's observed Canvas/LearningX exchange."""
import html
from urllib.parse import parse_qs

import httpx
import pytest
from fastapi.testclient import TestClient

from app import learningx
from app.main import create_app

ORIGIN = learningx.ORIGIN
ENDPOINT = "/api/v1/lms/courses/7/weekly-items"
HEADERS = {"Authorization": "Bearer synthetic-canvas", "Cookie": "xn_api_token=caller-must-not-be-used"}
RealAsyncClient = httpx.AsyncClient


class School:
    def __init__(self):
        self.requests = []
        self.logins = 0
        self.fail_item = None
        self.expire_once = False
        self.bad_action = False
        self.redirect = False
        self.no_token = False
        self.wrong_identity = False
        self.fail_module = False

    def __call__(self, request):
        self.requests.append(request)
        path = request.url.path
        auth = request.headers.get("authorization")
        cookies = request.headers.get("cookie", "")
        if path.startswith("/api/"):
            assert auth == "Bearer synthetic-canvas"
            assert "caller-must-not-be-used" not in cookies
            if path.endswith("/modules"):
                if "page=2" in str(request.url):
                    return httpx.Response(200, json=[{"id": 9}])
                return httpx.Response(200, json=[{"id": 8}], headers={
                    "Link": f'<{ORIGIN}/api/v1/courses/7/modules?page=2>; rel="next"',
                })
            if path.endswith("/modules/9/items"):
                return httpx.Response(403 if self.fail_module else 200, json=[])
            if path.endswith("/modules/8/items"):
                return httpx.Response(200, json=[
                    {"id": n, "type": "ExternalTool", "content_id": 45, "title": "영상",
                     "external_url": f"{ORIGIN}/learningx/lti/lecture_attendance/items/view/{n + 100}"}
                    for n in (1, 2)
                ] + [{"id": 3, "type": "ExternalTool", "content_id": 9,
                      "external_url": "https://unrelated.example/tool"}])
            if path.endswith("/sessionless_launch"):
                self.logins += 1
                self.target = request.url.params["url"]
                return httpx.Response(200, json={"id": 45, "url":
                    f"{ORIGIN}/courses/7/external_tools/sessionless_launch?verifier=synthetic-{self.logins}"},
                    headers={"Set-Cookie": "launch_session=new; Path=/; Secure"})
        if path == "/courses/7/external_tools/sessionless_launch":
            assert auth is None
            assert "launch_session=new" in cookies  # cookie continuity is essential
            if self.redirect:
                return httpx.Response(302, headers={"Location": "https://evil.example/"})
            action = "https://evil.example/collect" if self.bad_action else self.target
            fields = {"oauth_signature": "synthetic+/=", "oauth_nonce": "fresh", "oauth_timestamp": "123",
                      "custom_canvas_course_id": "7", "context_title": '테스트 & "과목"',
                      "empty": "", "custom_module_id": "$Canvas.module.id"}
            body = '<form id="tool_form" method="POST" action="' + action + '">'
            body += "".join(f'<input type="hidden" name="{k}" value="{html.escape(v, quote=True)}">'
                            for k, v in fields.items())
            return httpx.Response(200, text=body + "</form>", headers={
                "Set-Cookie": "lti_session=preserved; Path=/learningx; Secure"})
        if request.method == "POST":
            assert auth is None
            assert str(request.url) == self.target
            assert "launch_session=new" in cookies and "lti_session=preserved" in cookies
            assert request.headers["origin"] == ORIGIN
            assert request.headers["referer"].startswith(ORIGIN + "/courses/7/external_tools/sessionless_launch?")
            assert request.headers["content-type"] == "application/x-www-form-urlencoded"
            fields = parse_qs(request.content.decode(), keep_blank_values=True)
            assert fields["oauth_signature"] == ["synthetic+/="]
            assert fields["context_title"] == ['테스트 & "과목"']
            assert fields["custom_module_id"] == ["$Canvas.module.id"]
            assert fields["empty"] == [""]
            return httpx.Response(200, text="<html>Item Learn</html>", headers={} if self.no_token else {
                "Set-Cookie": f"xn_api_token=synthetic-lx-{self.logins}; Path=/learningx; Secure"})
        if "/learningx/api/v1/" in path:
            assert auth == f"Bearer synthetic-lx-{self.logins}"
            if self.expire_once:
                self.expire_once = False
                return httpx.Response(400, text="Invalid request")
            item_id = int(path.rsplit("/", 1)[1])
            if item_id == self.fail_item:
                return httpx.Response(500, text="private upstream diagnostics")
            return httpx.Response(200, json={
                "item_id": item_id, "course_id": 99 if self.wrong_identity else 7,
                "title": "강의", "description": "", "due_at": "2026-10-29T14:59:59Z",
                "unlock_at": "2026-10-21T15:00:00Z", "lock_at": "2026-12-19T14:59:59Z",
                "week_position": 8, "attendance_data": {"completed": item_id == 102},
                "viewer_url": "private-tracking-url", "user_id": "private-user",
            })
        raise AssertionError(f"Unexpected synthetic request {request.method} {path}")


@pytest.fixture
def school(monkeypatch):
    school = School()
    monkeypatch.setattr(learningx.httpx, "AsyncClient", lambda **kwargs:
                        RealAsyncClient(**kwargs, transport=httpx.MockTransport(school)))
    return school


def test_full_login_starts_without_browser_cookies_and_returns_only_task_metadata(school):
    with TestClient(create_app()) as client:
        for _ in range(2):
            response = client.get(ENDPOINT, headers=HEADERS)
            assert response.status_code == 200
            data = response.json()
            assert len(data["items"]) == 2
            assert data["items"][0]["due_at"] == "2026-10-29T14:59:59Z"
            assert [x["completed"] for x in data["items"]] == [False, True]
            assert data["failed_item_ids"] == data["failed_module_ids"] == []
            assert response.headers["cache-control"] == "no-store"
            assert "set-cookie" not in response.headers
            for secret in ("synthetic-", "xn_api_token", "viewer_url", "user_id", "lock_at"):
                assert secret not in response.text
    assert school.logins == 2  # one login/course; each inbound request gets a new session
    initial = [r for r in school.requests if r.url.path.endswith("/modules") and "page" not in r.url.params]
    assert all("cookie" not in r.headers for r in initial)
    assert not any("/progress" in r.url.path for r in school.requests)


def test_partial_failure_keeps_successful_siblings_and_marks_failures(school):
    school.fail_item, school.fail_module = 101, True
    with TestClient(create_app()) as client:
        response = client.get(ENDPOINT, headers=HEADERS)
    assert response.status_code == 200
    assert response.json()["failed_item_ids"] == [1]
    assert response.json()["failed_module_ids"] == [9]
    assert response.json()["items"][0]["module_item_id"] == 2
    assert "diagnostics" not in response.text


def test_expired_learningx_token_gets_a_new_verifier_and_form(school):
    school.expire_once = True
    with TestClient(create_app()) as client:
        response = client.get(ENDPOINT, headers=HEADERS)
    assert response.status_code == 200
    assert len(response.json()["items"]) == 2
    assert school.logins == 2


@pytest.mark.parametrize("flag", ["bad_action", "redirect", "no_token", "wrong_identity"])
def test_unsafe_or_invalid_login_never_yields_a_task(school, flag):
    setattr(school, flag, True)
    with TestClient(create_app()) as client:
        response = client.get(ENDPOINT, headers=HEADERS)
    assert response.json()["items"] == []
    assert response.json()["failed_item_ids"] == [1, 2]
    assert all(r.url.host == "lms.handong.edu" for r in school.requests)
    if flag in ("bad_action", "redirect"):
        assert not any(r.method == "POST" for r in school.requests)


def test_authorization_and_contract():
    with TestClient(create_app()) as client:
        assert client.get(ENDPOINT).status_code == 401
        assert client.get(ENDPOINT, headers={"Authorization": "Bearer bad\ttoken"}).status_code == 401
        assert client.post(ENDPOINT, headers=HEADERS).status_code == 405
        spec = client.get("/openapi.json").json()
        assert "WeeklyItems" in spec["components"]["schemas"]


@pytest.mark.parametrize("failure,status", [(httpx.ConnectError("private"), 502), (httpx.ReadTimeout("private"), 504)])
def test_initial_network_errors_are_safe(monkeypatch, failure, status):
    def fail(request):
        raise failure
    monkeypatch.setattr(learningx.httpx, "AsyncClient", lambda **kwargs:
                        RealAsyncClient(**kwargs, transport=httpx.MockTransport(fail)))
    with TestClient(create_app()) as client:
        response = client.get(ENDPOINT, headers=HEADERS)
    assert response.status_code == status
    assert "private" not in response.text
    assert response.headers["cache-control"] == "no-store"


def test_pagination_never_sends_canvas_token_offsite(monkeypatch):
    calls = []
    def handler(request):
        calls.append(request)
        return httpx.Response(200, json=[], headers={"Link": '<https://evil.example/steal>; rel="next"'})
    monkeypatch.setattr(learningx.httpx, "AsyncClient", lambda **kwargs:
                        RealAsyncClient(**kwargs, transport=httpx.MockTransport(handler)))
    with TestClient(create_app()) as client:
        response = client.get(ENDPOINT, headers=HEADERS)
    assert response.status_code == 502
    assert len(calls) == 1
