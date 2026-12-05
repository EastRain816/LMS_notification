import asyncio
from fastapi import FastAPI, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from .analysis import Input, NotConfigured, OpenAIProvider, Output, Provider, ProviderError, analyze
from .lms_proxy import router as lms_router
from .learningx import router as learningx_router
from .settings import load_settings


class ConfiguredProvider:
    def __init__(self):
        self.settings = None
        self.provider = None

    async def extract(self, request, text):
        settings = load_settings()
        if self.settings != settings:
            self.settings = settings
            self.provider = OpenAIProvider(settings.api_key, settings.model, settings.timeout)
        return await self.provider.extract(request, text)


def create_app(provider: Provider | None = None) -> FastAPI:
    app = FastAPI(title="LMS Notification 기한 분석", version="1.0.0")
    selected = provider or ConfiguredProvider()
    origins = list(load_settings().cors_origins)
    app.add_middleware(
        CORSMiddleware, allow_origins=origins,
        allow_origin_regex=r"https?://(?:localhost|127\.0\.0\.1)(?::\d+)?",
        allow_methods=["POST", "GET"], allow_headers=["Content-Type", "Authorization"],
        expose_headers=["Link", "Retry-After"],
    )
    app.include_router(lms_router)
    app.include_router(learningx_router)

    @app.middleware("http")
    async def limit_input(request: Request, call_next):
        # Also cap chunked bodies; avoid leaking invalid input via validation responses.
        if request.method == "POST":
            size = 0
            chunks = []
            async for chunk in request.stream():
                size += len(chunk)
                if size > 450_000:
                    return JSONResponse(status_code=413, content={"detail": "Request too large"})
                chunks.append(chunk)
            request._body = b"".join(chunks)
        return await call_next(request)

    @app.exception_handler(RequestValidationError)
    async def invalid_input(request, exc):
        return JSONResponse(status_code=422, content={"detail": "Invalid analysis input"})

    @app.get("/health")
    def health():
        settings = load_settings()
        return {"status": "ok", "ai_configured": provider is not None or bool(settings.api_key), "model": settings.model}

    @app.post("/api/v1/analysis/deadlines", response_model=Output)
    async def deadlines(payload: Input):
        try:
            return await asyncio.wait_for(analyze(payload, selected), timeout=40)
        except NotConfigured:
            raise HTTPException(503, "AI provider is not configured") from None
        except (ProviderError, TimeoutError):
            raise HTTPException(502, "Deadline analysis failed; retain existing tasks") from None

    return app


app = create_app()
