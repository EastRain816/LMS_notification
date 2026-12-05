"""Stateless, read-only Canvas gateway for browsers blocked by school CORS."""
import re
from urllib.parse import unquote, urlsplit

import httpx
from fastapi import APIRouter, Header, HTTPException, Query
from fastapi.responses import JSONResponse, Response

router = APIRouter()
ALLOWED_PATH = re.compile(
    r"/api/v1/(?:users/self/(?:profile|enrollments)|announcements|"
    r"courses/\d+(?:/assignments(?:/\d+)?|/modules(?:/\d+/items)?|/pages(?:/[\w~-]+)?|/discussion_topics(?:/\d+)?)?)\Z"
)
ALLOWED_QUERY = {"per_page", "page", "type[]", "state[]", "include[]", "context_codes[]", "start_date", "end_date", "override_assignment_dates", "only_announcements", "published"}


def validate_url(url: str) -> str:
    try:
        parsed = urlsplit(url)
        if (parsed.scheme != "https" or parsed.hostname != "lms.handong.edu" or
                parsed.port not in (None, 443) or parsed.username is not None or
                parsed.password is not None or parsed.fragment or
                not ALLOWED_PATH.fullmatch(unquote(parsed.path))):
            raise ValueError()
        if any(key not in ALLOWED_QUERY for key in httpx.QueryParams(parsed.query)):
            raise ValueError()
    except ValueError:
        raise HTTPException(400, "Unsupported LMS resource") from None
    return url


@router.get("/api/v1/lms/proxy")
async def proxy(
    url: str = Query(min_length=1, max_length=20000),
    authorization: str | None = Header(default=None),
):
    target = validate_url(url)
    if not authorization or not re.fullmatch(r"Bearer [A-Za-z0-9_~.+/=-]{1,4096}", authorization):
        raise HTTPException(401, "LMS Bearer token required")
    try:
        # The caller's token exists only for this request. Never store it, pass it
        # to the AI provider, or follow a redirect to an uncontrolled host.
        async with httpx.AsyncClient(timeout=25, follow_redirects=False) as client:
            upstream = await client.get(target, headers={"Authorization": authorization, "Accept": "application/json"})
        headers = {"Cache-Control": "no-store"}
        for key in ("link", "retry-after"):
            if key in upstream.headers:
                headers[key] = upstream.headers[key]
        if 300 <= upstream.status_code < 400:
            return JSONResponse(status_code=502, content={"detail": "LMS redirect refused"}, headers=headers)
        if upstream.status_code != 200:
            return JSONResponse(status_code=upstream.status_code, content={"detail": "LMS request failed"}, headers=headers)
        if "application/json" not in upstream.headers.get("content-type", ""):
            return JSONResponse(status_code=502, content={"detail": "Invalid LMS response"}, headers=headers)
        return Response(content=upstream.content, status_code=200, media_type="application/json", headers=headers)
    except httpx.TimeoutException:
        raise HTTPException(504, "LMS upstream timeout") from None
    except httpx.HTTPError:
        raise HTTPException(502, "LMS upstream connection failed") from None
