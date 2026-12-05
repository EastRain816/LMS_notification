import asyncio
import json

import httpx
import pytest
from fastapi.testclient import TestClient

from app.analysis import Candidate, Candidates, OpenAIProvider, ProviderError, Input
from app.main import create_app


class Fake:
    def __init__(self, events=(), error=None):
        self.events, self.error, self.calls = list(events), error, 0

    async def extract(self, request, text):
        self.calls += 1
        if self.error:
            raise self.error
        return Candidates(events=self.events)


def payload(**overrides):
    return {"activity_id": "announcement:2:3", "course_id": "2", "title": "보고서", "body_html": "<p>보고서는 10월 25일 오후 6시까지 제출하세요.</p>", "posted_at": "2026-10-20T09:00:00+09:00", **overrides}


def event(**overrides):
    return Candidate(**{"title": "보고서 제출", "due_at": "2026-10-25T18:00:00+09:00", "due_date": "2026-10-25", "time_precision": "minute", "evidence": "보고서는 10월 25일 오후 6시까지 제출하세요.", **overrides})


def post(fake, **overrides):
    with TestClient(create_app(fake)) as client:
        return client.post('/api/v1/analysis/deadlines', json=payload(**overrides))


def test_official_deadline_bypasses_ai_even_with_conflicting_body():
    fake = Fake(error=AssertionError('AI must not be called'))
    response = post(fake, explicit_due_at="2026-10-26T01:00:00Z")
    assert response.status_code == 200
    assert fake.calls == 0
    assert response.json()['events'][0]['due_at'] == '2026-10-26T10:00:00+09:00'
    assert response.json()['events'][0]['source'] == 'lms'


@pytest.mark.parametrize('body', ['', '<script>내일 과제 제출</script>', '교재 소개입니다.', '과제를 제출해주세요.', '2026년 10월 20일 강의 자료 공개'])
def test_non_deadline_content_never_calls_ai(body):
    fake = Fake()
    response = post(fake, body_html=body)
    assert response.status_code == 200
    assert response.json()['events'] == []
    assert fake.calls == 0


def test_zero_one_multiple_deadlines():
    for events in ([], [event()], [event(), event(title='보고서 초안 제출')]):
        fake = Fake(events)
        response = post(fake)
        assert response.status_code == 200
        assert len(response.json()['events']) == len(events)
        assert fake.calls == 1


def test_date_only_does_not_invent_time():
    fake = Fake([event(due_at=None, time_precision='date', evidence='보고서는 10월 25일까지 제출하세요.')])
    response = post(fake, body_html='보고서는 10월 25일까지 제출하세요.')
    assert response.status_code == 200
    assert response.json()['events'][0]['due_at'] is None


def test_relative_dates_use_posted_at_not_server_clock():
    fake = Fake([event(due_at=None, due_date='2024-02-29', time_precision='date', evidence='내일까지 보고서를 제출하세요.')])
    response = post(fake, body_html='내일까지 보고서를 제출하세요.', posted_at='2024-02-28T23:00:00+09:00')
    assert response.status_code == 200
    assert response.json()['events'][0]['due_date'] == '2024-02-29'


@pytest.mark.parametrize('candidate', [
    event(evidence='없는 문장입니다.'),
    event(due_date='2026-10-24'),
    event(due_at='2026-10-25T18:00:00'),
    event(due_date='2026-02-30'),
    event(due_at=None),
    event(evidence='보고서는 10월 25일까지 제출하세요.'),
])
def test_invalid_dates_or_evidence_return_failure(candidate):
    response = post(Fake([candidate]))
    assert response.status_code == 502
    assert 'events' not in response.json()


@pytest.mark.parametrize('error', [ProviderError('sensitive provider output'), TimeoutError()])
def test_provider_failures_are_not_reported_as_no_deadline(error):
    response = post(Fake(error=error))
    assert response.status_code == 502
    assert 'sensitive' not in response.text


def test_missing_config_does_not_block_official_deadlines(monkeypatch):
    monkeypatch.setenv('OPENAI_API_KEY', '')
    monkeypatch.setenv('OPENAI_MODEL', '')
    with TestClient(create_app()) as client:
        assert client.post('/api/v1/analysis/deadlines', json=payload()).status_code == 503
        assert client.post('/api/v1/analysis/deadlines', json=payload(explicit_due_at='2026-10-25T18:00:00+09:00')).status_code == 200
        assert client.get('/health').json() == {'status': 'ok', 'ai_configured': False, 'model': 'gpt-6-luna'}
        assert client.get('/openapi.json').status_code == 200


def test_input_limit_and_validation_do_not_echo_student_content():
    with TestClient(create_app(Fake())) as client:
        response = client.post('/api/v1/analysis/deadlines', json=payload(posted_at='invalid-private-value'))
        assert response.status_code == 422
        assert 'private' not in response.text
        assert client.post('/api/v1/analysis/deadlines', content='x' * 450001).status_code == 413


def test_real_adapter_contract_without_paid_api(monkeypatch):
    class Client:
        async def __aenter__(self): return self
        async def __aexit__(self, *args): pass
        async def post(self, url, **kwargs):
            assert url == 'https://api.openai.com/v1/responses'
            assert kwargs['json']['store'] is False
            assert kwargs['json']['text']['format']['strict'] is True
            assert 'token' not in kwargs['json']['input']
            return httpx.Response(200, request=httpx.Request('POST', url), json={'status': 'completed', 'output': [{'type': 'message', 'content': [{'type': 'output_text', 'text': json.dumps({'events': [event().model_dump()]})}]}]})
    monkeypatch.setattr(httpx, 'AsyncClient', lambda **kwargs: Client())
    result = asyncio.run(OpenAIProvider('fake-key', 'configured-model').extract(Input(**payload()), 'content'))
    assert len(result.events) == 1


def test_invalid_model_json_is_provider_failure(monkeypatch):
    class Client:
        async def __aenter__(self): return self
        async def __aexit__(self, *args): pass
        async def post(self, url, **kwargs):
            return httpx.Response(200, request=httpx.Request('POST', url), json={'status': 'completed', 'output': [{'type': 'message', 'content': [{'type': 'output_text', 'text': '{bad json'}]}]})
    monkeypatch.setattr(httpx, 'AsyncClient', lambda **kwargs: Client())
    with pytest.raises(ProviderError):
        asyncio.run(OpenAIProvider('fake-key', 'model').extract(Input(**payload()), 'content'))


def test_vague_next_week_cannot_become_an_invented_calendar_date():
    response = post(Fake([event(due_at=None, time_precision='date', evidence='다음 주까지 보고서를 제출하세요.')]), body_html='다음 주까지 보고서를 제출하세요.')
    assert response.status_code == 200
    assert response.json()['events'] == []
    assert response.json()['analysis_status'] == 'no_deadline'


def test_vague_candidate_is_dropped_while_concrete_deadline_in_same_post_is_kept():
    body = '다음 주까지 조를 구성하세요. 보고서는 10월 25일까지 제출하세요.'
    response = post(Fake([
        event(title='조 구성', due_at=None, time_precision='date', evidence='다음 주까지 조를 구성하세요.'),
        event(due_at=None, time_precision='date', evidence='보고서는 10월 25일까지 제출하세요.'),
    ]), body_html=body)
    assert response.status_code == 200
    events = response.json()['events']
    assert len(events) == 1
    assert events[0]['due_date'] == '2026-10-25'



def test_invented_time_is_rejected_even_when_date_is_supported():
    response = post(Fake([event(evidence='보고서는 10월 25일까지 제출하세요.')]), body_html='보고서는 10월 25일까지 제출하세요.')
    assert response.status_code == 502


def test_changed_deadline_evidence_can_include_original_date():
    evidence = '보고서 제출 기한을 10월 24일에서 10월 25일 오후 6시까지로 연장합니다.'
    response = post(Fake([event(evidence=evidence)]), body_html=evidence)
    assert response.status_code == 200
    assert response.json()['events'][0]['due_date'] == '2026-10-25'


def test_full_absolute_date_can_be_analyzed_without_a_publication_date():
    evidence = '보고서는 2026년 10월 25일 오후 6시까지 제출하세요.'
    response = post(Fake([event(evidence=evidence)]), posted_at=None, body_html=evidence)
    assert response.status_code == 200
    assert response.json()['events'][0]['due_date'] == '2026-10-25'


def test_missing_publication_date_does_not_invent_a_relative_date():
    fake = Fake()
    response = post(fake, posted_at=None, body_html='내일까지 제출해주세요.')
    assert response.status_code == 200
    assert response.json()['events'] == []
    assert fake.calls == 0


def test_temporary_model_api_error_is_retried_once(monkeypatch):
    calls = []

    class Client:
        async def __aenter__(self): return self
        async def __aexit__(self, *args): pass
        async def post(self, url, **kwargs):
            calls.append(url)
            request = httpx.Request('POST', url)
            if len(calls) == 1:
                return httpx.Response(503, request=request, json={})
            return httpx.Response(200, request=request, json={'status': 'completed', 'output': [{'type': 'message', 'content': [{'type': 'output_text', 'text': json.dumps({'events': [event().model_dump()]})}]}]})

    async def no_sleep(_): pass
    monkeypatch.setattr(httpx, 'AsyncClient', lambda **kwargs: Client())
    monkeypatch.setattr('app.analysis.asyncio.sleep', no_sleep)
    result = asyncio.run(OpenAIProvider('fake-key', 'model').extract(Input(**payload()), 'content'))
    assert len(result.events) == 1
    assert len(calls) == 2


def test_persistent_model_api_error_fails_after_one_retry(monkeypatch, caplog):
    calls = []

    class Client:
        async def __aenter__(self): return self
        async def __aexit__(self, *args): pass
        async def post(self, url, **kwargs):
            calls.append(url)
            return httpx.Response(500, request=httpx.Request('POST', url), json={'error': 'secret-detail'})

    async def no_sleep(_): pass
    monkeypatch.setattr(httpx, 'AsyncClient', lambda **kwargs: Client())
    monkeypatch.setattr('app.analysis.asyncio.sleep', no_sleep)
    with pytest.raises(ProviderError):
        asyncio.run(OpenAIProvider('fake-key', 'model').extract(Input(**payload()), 'content'))
    assert len(calls) == 2
    assert 'HTTP 500' in caplog.text
    assert 'secret-detail' not in caplog.text and 'fake-key' not in caplog.text
