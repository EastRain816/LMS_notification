import json

import httpx
from fastapi.testclient import TestClient

from app import settings
from app.main import create_app


def test_luna_is_default_and_key_file_changes_apply_without_restart(tmp_path, monkeypatch):
    env = tmp_path / '.env'
    env.write_text('OPENAI_API_KEY=\nOPENAI_MODEL=gpt-6-luna\n')
    monkeypatch.setattr(settings, 'ENV_PATH', env)
    monkeypatch.delenv('OPENAI_API_KEY', raising=False)
    monkeypatch.delenv('OPENAI_MODEL', raising=False)
    calls = []
    class Client:
        async def __aenter__(self): return self
        async def __aexit__(self, *args): pass
        async def post(self, url, **kwargs):
            calls.append(kwargs['json']['model'])
            assert kwargs['json']['reasoning'] == {'effort': 'low'}
            assert kwargs['headers']['Authorization'] == 'Bearer synthetic-key'
            return httpx.Response(200, request=httpx.Request('POST', url), json={'status': 'completed', 'output': [{'type': 'message', 'content': [{'type': 'output_text', 'text': json.dumps({'events': []})}]}]})
    monkeypatch.setattr(httpx, 'AsyncClient', lambda **kwargs: Client())
    with TestClient(create_app()) as client:
        assert client.get('/health').json() == {'status': 'ok', 'ai_configured': False, 'model': 'gpt-6-luna'}
        env.write_text('OPENAI_API_KEY=synthetic-key\nOPENAI_MODEL=gpt-6-luna\n')
        health = client.get('/health')
        assert health.json()['ai_configured'] is True
        assert 'synthetic-key' not in health.text
        result = client.post('/api/v1/analysis/deadlines', json={
            'activity_id': 'announcement:1:1', 'course_id': '1', 'title': '공지',
            'body_html': '보고서를 10월 25일까지 제출하세요.', 'posted_at': '2026-10-20T09:00:00+09:00',
        })
        assert result.status_code == 200
        assert calls == ['gpt-6-luna']


def test_settings_representation_never_contains_key(tmp_path, monkeypatch):
    env = tmp_path / '.env'
    env.write_text('OPENAI_API_KEY=synthetic-key\n')
    monkeypatch.setattr(settings, 'ENV_PATH', env)
    monkeypatch.delenv('OPENAI_API_KEY', raising=False)
    monkeypatch.delenv('OPENAI_MODEL', raising=False)
    value = settings.load_settings()
    assert value.model == 'gpt-6-luna'
    assert 'synthetic-key' not in repr(value)
