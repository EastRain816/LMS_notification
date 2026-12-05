import httpx
import pytest
from fastapi.testclient import TestClient

from app.main import create_app

URL = 'https://lms.handong.edu/api/v1/users/self/profile'
HEADERS = {'Authorization': 'Bearer synthetic-token', 'Origin': 'http://localhost:7357'}


def test_local_chrome_preflight_and_pagination_headers(monkeypatch):
    calls = []
    class Client:
        async def __aenter__(self): return self
        async def __aexit__(self, *args): pass
        async def get(self, url, **kwargs):
            calls.append((url, kwargs))
            return httpx.Response(200, json=[{'id': 1}], headers={'Link': '<https://lms.handong.edu/api/v1/users/self/enrollments?page=2>; rel="next"', 'Set-Cookie': 'must-not-forward'})
    def create_client(**kwargs):
        assert kwargs['follow_redirects'] is False
        return Client()
    monkeypatch.setattr(httpx, 'AsyncClient', create_client)
    with TestClient(create_app()) as client:
        preflight = client.options('/api/v1/lms/proxy', headers={
            'Origin': 'http://localhost:7357', 'Access-Control-Request-Method': 'GET',
            'Access-Control-Request-Headers': 'authorization',
        })
        assert preflight.status_code == 200
        assert preflight.headers['access-control-allow-origin'] == 'http://localhost:7357'
        response = client.get('/api/v1/lms/proxy', params={'url': URL}, headers=HEADERS)
        assert response.status_code == 200
        assert response.json() == [{'id': 1}]
        assert response.headers['access-control-allow-origin'] == 'http://localhost:7357'
        assert 'Link' in response.headers['access-control-expose-headers']
        assert response.headers['cache-control'] == 'no-store'
        assert 'set-cookie' not in response.headers
    assert calls == [(URL, {'headers': {'Authorization': 'Bearer synthetic-token', 'Accept': 'application/json'}})]


@pytest.mark.parametrize('url', [
    'https://evil.example/api/v1/users/self/profile',
    'http://lms.handong.edu/api/v1/users/self/profile',
    'https://lms.handong.edu:444/api/v1/users/self/profile',
    'https://user:password@lms.handong.edu/api/v1/users/self/profile',
    'https://lms.handong.edu/api/v1/users/self/profile?access_token=secret',
    'https://lms.handong.edu/login',
    'https://lms.handong.edu/api/v1/courses/2/pages/../../users/self/profile',
    'https://lms.handong.edu/api/v1/courses/2/pages/%2E%2E',
    'https://lms.handong.edu/api/v1/courses/2/pages/%252e%252e',
])
def test_proxy_cannot_be_used_for_external_urls_or_unrelated_resources(url):
    with TestClient(create_app()) as client:
        response = client.get('/api/v1/lms/proxy', params={'url': url}, headers=HEADERS)
        assert response.status_code == 400
        assert 'secret' not in response.text


def test_token_is_required_and_nonlocal_origins_are_not_permitted():
    with TestClient(create_app()) as client:
        assert client.get('/api/v1/lms/proxy', params={'url': URL}).status_code == 401
        assert client.post('/api/v1/lms/proxy', params={'url': URL}, headers=HEADERS).status_code == 405
        response = client.options('/api/v1/lms/proxy', headers={
            'Origin': 'https://unexpected.example', 'Access-Control-Request-Method': 'GET',
            'Access-Control-Request-Headers': 'authorization',
        })
        assert response.status_code == 400
        assert 'access-control-allow-origin' not in response.headers


@pytest.mark.parametrize('status', [200, 401, 403, 429, 302])
def test_upstream_status_and_redirect_refusal(monkeypatch, status):
    class Client:
        async def __aenter__(self): return self
        async def __aexit__(self, *args): pass
        async def get(self, url, **kwargs):
            return httpx.Response(status, json={'id': 1}, headers={'Location': 'https://evil.example', 'Retry-After': '2'})
    monkeypatch.setattr(httpx, 'AsyncClient', lambda **kwargs: Client())
    with TestClient(create_app()) as client:
        response = client.get('/api/v1/lms/proxy', params={'url': URL}, headers=HEADERS)
        assert response.status_code == (502 if status == 302 else status)
        assert 'synthetic-token' not in response.text
        assert 'location' not in response.headers
        assert response.headers['retry-after'] == '2'


@pytest.mark.parametrize('error,status', [(httpx.ConnectError('sensitive'), 502), (httpx.ReadTimeout('sensitive'), 504)])
def test_connection_failures_are_sanitized(monkeypatch, error, status):
    class Client:
        async def __aenter__(self): return self
        async def __aexit__(self, *args): pass
        async def get(self, url, **kwargs): raise error
    monkeypatch.setattr(httpx, 'AsyncClient', lambda **kwargs: Client())
    with TestClient(create_app()) as client:
        response = client.get('/api/v1/lms/proxy', params={'url': URL}, headers=HEADERS)
        assert response.status_code == status
        assert 'sensitive' not in response.text
        assert response.headers['access-control-allow-origin'] == 'http://localhost:7357'


@pytest.mark.parametrize('url', [
    'https://lms.handong.edu/api/v1/courses/7/assignments?include%5B%5D=submission&override_assignment_dates=true',
    'https://lms.handong.edu/api/v1/courses/7/discussion_topics?only_announcements=true',
    'https://lms.handong.edu/api/v1/courses/7/discussion_topics/12',
    'https://lms.handong.edu/api/v1/courses/7/pages?include%5B%5D=body&published=true',
])
def test_completion_and_content_collection_routes_are_allowed(url):
    from app.lms_proxy import validate_url
    assert validate_url(url) == url
