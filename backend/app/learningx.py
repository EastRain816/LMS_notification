"""Request-scoped LearningX LTI login and read-only weekly item collection.

Canvas and LearningX tokens are deliberately separate. No browser cookie is
accepted, and no launch credential, cookie or viewer/progress URL is returned.
"""
import asyncio
import re
from html.parser import HTMLParser
from urllib.parse import parse_qs, urlencode, urlsplit

import httpx
from fastapi import APIRouter, Header, HTTPException, Path
from fastapi.responses import JSONResponse
from pydantic import BaseModel

ORIGIN = "https://lms.handong.edu"
TOKEN = re.compile(r"[A-Za-z0-9_~.+/=-]{1,4096}\Z")
router = APIRouter()


class WeeklyItem(BaseModel):
    module_item_id: int
    module_id: int
    attendance_item_id: int
    title: str
    description: str
    due_at: str | None
    created_at: str | None
    updated_at: str | None
    completed: bool | None
    week: int | None


class WeeklyItems(BaseModel):
    course_id: int
    items: list[WeeklyItem]
    failed_item_ids: list[int]
    failed_module_ids: list[int]


class LearningXError(Exception):
    def __init__(self, detail: str, status: int = 502):
        self.detail, self.status = detail, status


def school_url(value: str) -> str:
    """Check every link before cookies, signed fields or credentials are sent."""
    try:
        p = urlsplit(value)
        if (p.scheme != "https" or p.hostname != "lms.handong.edu" or
                p.port not in (None, 443) or p.username is not None or
                p.password is not None or p.fragment):
            raise ValueError()
    except (ValueError, TypeError):
        raise LearningXError("Unsupported LearningX link") from None
    return value


def attendance_target(item: dict) -> tuple[str, int, int] | None:
    """Resolve only the actual lecture-attendance tool, never arbitrary LTI tools."""
    external = item.get("external_url")
    tool = item.get("content_id")
    launch = item.get("url")
    if isinstance(launch, str):
        school_url(launch)
        p = urlsplit(launch)
        if re.fullmatch(r"/api/v1/courses/\d+/external_tools/sessionless_launch", p.path):
            q = parse_qs(p.query)
            external = external or q.get("url", [None])[0]
            tool = tool or q.get("id", [None])[0]
    if not isinstance(external, str):
        return None
    # External tools at other providers are not LearningX login candidates.
    if "/learningx/lti/lecture_attendance/items/view/" not in external:
        return None
    school_url(external)
    p = urlsplit(external)
    m = re.fullmatch(r"/learningx/lti/lecture_attendance/items/view/([1-9]\d*)", p.path)
    if not m or p.query or not str(tool).isdigit() or int(tool) <= 0:
        raise LearningXError("Invalid LearningX module item")
    return external, int(tool), int(m[1])


class LaunchForm(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.active = False
        self.action = None
        self.fields: dict[str, str] = {}

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "form" and attrs.get("id") == "tool_form":
            if self.action is not None or attrs.get("method", "").lower() != "post":
                raise LearningXError("Invalid LearningX launch form")
            self.active = True
            self.action = attrs.get("action")
        elif tag == "input" and self.active and attrs.get("type", "").lower() == "hidden":
            name = attrs.get("name")
            if name:
                if name in self.fields:
                    raise LearningXError("Duplicate LearningX launch field")
                self.fields[name] = attrs.get("value") or ""

    def handle_endtag(self, tag):
        if tag == "form":
            self.active = False


class LearningXSession:
    def __init__(self, client: httpx.AsyncClient, authorization: str):
        self.client = client
        self.authorization = authorization
        self.token: str | None = None

    async def request(self, method, url, **kwargs) -> httpx.Response:
        school_url(url)
        response = await self.client.request(method, url, **kwargs)
        if response.status_code != 200:
            status = response.status_code if response.status_code in (401, 403, 429) else 502
            raise LearningXError("LearningX upstream request failed", status)
        return response

    async def canvas(self, path, params=None):
        response = await self.request("GET", ORIGIN + path, params=params, headers={
            "Authorization": self.authorization, "Accept": "application/json",
        })
        return response.json()

    async def canvas_list(self, path):
        url = ORIGIN + path + "?per_page=100"
        seen = set()
        items = []
        while url:
            school_url(url)
            if urlsplit(url).path != path or url in seen or len(seen) >= 100:
                raise LearningXError("Invalid Canvas pagination")
            seen.add(url)
            response = await self.request("GET", url, headers={
                "Authorization": self.authorization, "Accept": "application/json",
            })
            data = response.json()
            if not isinstance(data, list) or any(not isinstance(x, dict) for x in data):
                raise LearningXError("Invalid Canvas list")
            items.extend(data)
            url = response.links.get("next", {}).get("url")
        return items

    async def login(self, course_id: int, target: tuple[str, int, int]):
        external, tool_id, _ = target
        # Start fresh every time. A consumed verifier/nonce is never replayed.
        self.token = None
        launch = await self.canvas(f"/api/v1/courses/{course_id}/external_tools/sessionless_launch", {
            "id": tool_id, "url": external,
        })
        url = school_url(launch["url"])
        p = urlsplit(url)
        if (p.path != f"/courses/{course_id}/external_tools/sessionless_launch" or
                set(parse_qs(p.query)) != {"verifier"}):
            raise LearningXError("Invalid Canvas launch URL")
        response = await self.request("GET", url, headers={"Accept": "text/html"})
        form = LaunchForm()
        form.feed(response.text)
        if (form.action != external or
                form.fields.get("custom_canvas_course_id") != str(course_id) or
                not all(form.fields.get(k) for k in ("oauth_signature", "oauth_nonce", "oauth_timestamp"))):
            raise LearningXError("Invalid LearningX launch form")
        # Reuse the same cookie jar across all three requests; no Authorization
        # default is set on the client, so the Canvas token cannot reach LTI.
        response = await self.request("POST", school_url(form.action),
            content=urlencode(form.fields).encode(), headers={
                "Content-Type": "application/x-www-form-urlencoded",
                "Origin": ORIGIN, "Referer": url, "Accept": "text/html",
            })
        tokens = [c.value for c in response.cookies.jar if c.name == "xn_api_token"]
        if len(tokens) != 1 or not TOKEN.fullmatch(tokens[0]):
            raise LearningXError("LearningX token was not issued")
        self.token = tokens[0]

    async def detail(self, course_id, target):
        if self.token is None:
            await self.login(course_id, target)
        url = f"{ORIGIN}/learningx/api/v1/courses/{course_id}/attendance_items/{target[2]}"
        for attempt in range(2):
            response = await self.client.get(url, headers={
                "Authorization": f"Bearer {self.token}", "Accept": "application/json", "X-User-Locale": "ko",
            })
            # The school's expired/wrong LearningX token can return HTML 400.
            if response.status_code in (400, 401, 403) and attempt == 0:
                await self.login(course_id, target)
                continue
            if response.status_code != 200:
                raise LearningXError("LearningX item lookup failed")
            data = response.json()
            if (not isinstance(data, dict) or data.get("course_id") != course_id or
                    data.get("item_id") != target[2]):
                raise LearningXError("LearningX item identity mismatch")
            return data


async def collect_weekly_items(client: httpx.AsyncClient, authorization: str, course_id: int) -> WeeklyItems:
    session = LearningXSession(client, authorization)
    result = WeeklyItems(course_id=course_id, items=[], failed_item_ids=[], failed_module_ids=[])
    modules = await session.canvas_list(f"/api/v1/courses/{course_id}/modules")
    for module in modules:
        module_id = int(module["id"])
        try:
            items = await session.canvas_list(f"/api/v1/courses/{course_id}/modules/{module_id}/items")
        except (LearningXError, httpx.HTTPError, ValueError):
            result.failed_module_ids.append(module_id)
            continue
        for item in items:
            if item.get("type") not in ("ExternalTool", "ExternalUrl") or item.get("published") is False:
                continue
            try:
                target = attendance_target(item)
                if target is None:
                    continue
                data = await session.detail(course_id, target)
                attendance = data.get("attendance_data") or {}
                if not isinstance(attendance, dict):
                    raise LearningXError("Invalid LearningX attendance status")
                completed = attendance.get("completed")
                result.items.append(WeeklyItem(
                    module_item_id=int(item["id"]), module_id=module_id, attendance_item_id=target[2],
                    title=data.get("title") or item.get("title") or "제목 없음",
                    description=data.get("description") or "", due_at=data.get("due_at"),
                    created_at=data.get("created_at"), updated_at=data.get("updated_at"),
                    completed=completed if isinstance(completed, bool) else None,
                    week=data.get("week_position"),
                ))
            except (LearningXError, httpx.HTTPError, ValueError, KeyError, TypeError):
                result.failed_item_ids.append(int(item["id"]))
    return result


@router.get("/api/v1/lms/courses/{course_id}/weekly-items", response_model=WeeklyItems)
async def weekly_items(course_id: int = Path(gt=0), authorization: str | None = Header(default=None)):
    if not authorization or not authorization.startswith("Bearer ") or not TOKEN.fullmatch(authorization[7:]):
        raise HTTPException(401, "LMS Bearer token required", headers={"Cache-Control": "no-store"})
    headers = {"Cache-Control": "no-store"}
    try:
        async with asyncio.timeout(110):
            # One request = one fresh isolated session. No global token/cache or
            # caller cookies; works the same from Flutter web and native apps.
            async with httpx.AsyncClient(timeout=20, follow_redirects=False) as client:
                result = await collect_weekly_items(client, authorization, course_id)
        return JSONResponse(result.model_dump(), headers=headers)
    except LearningXError as error:
        return JSONResponse({"detail": error.detail}, status_code=error.status, headers=headers)
    except (TimeoutError, httpx.TimeoutException):
        return JSONResponse({"detail": "LearningX upstream timeout"}, status_code=504, headers=headers)
    except (httpx.HTTPError, ValueError, KeyError, TypeError):
        return JSONResponse({"detail": "LearningX connection or response failed"}, status_code=502, headers=headers)
