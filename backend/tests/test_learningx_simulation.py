"""Opt-in real HTTP verification against the local Postman simulation."""
import os

import httpx
import pytest
from fastapi.testclient import TestClient

from app import learningx
from app.main import create_app

SIMULATION = os.getenv("LEARNINGX_SIMULATION_URL")
RealAsyncClient = httpx.AsyncClient


class SimulationTransport(httpx.AsyncBaseTransport):
    """Change only the wire destination; preserve original cookie host/scheme."""
    def __init__(self):
        self.inner = httpx.AsyncHTTPTransport()

    async def handle_async_request(self, request):
        upstream = httpx.URL(SIMULATION + request.url.raw_path.decode())
        wire = httpx.Request(request.method, upstream, headers=request.headers,
                             stream=request.stream, extensions=request.extensions)
        return await self.inner.handle_async_request(wire)

    async def aclose(self):
        await self.inner.aclose()


@pytest.mark.skipif(not SIMULATION, reason="Run the local Postman simulation first")
@pytest.mark.parametrize("course", [7, 8])
def test_real_http_login_and_partial_failure(monkeypatch, course):
    monkeypatch.setattr(learningx.httpx, "AsyncClient", lambda **kwargs:
                        RealAsyncClient(**kwargs, transport=SimulationTransport()))
    with TestClient(create_app()) as client:
        response = client.get(f"/api/v1/lms/courses/{course}/weekly-items",
                              headers={"Authorization": "Bearer synthetic-canvas"})
    assert response.status_code == 200, response.text
    data = response.json()
    assert data["failed_item_ids"] == ([] if course == 7 else [1])
    assert len(data["items"]) == (2 if course == 7 else 1)
    assert data["items"][-1]["completed"] is True
