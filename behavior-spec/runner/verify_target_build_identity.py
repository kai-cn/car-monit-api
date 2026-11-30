#!/usr/bin/env python3
"""通过只读健康元数据端点核验目标实际部署版本。"""
from __future__ import annotations

import hashlib
import json
import re
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

IDENTITY_PATH = "/.well-known/behavior-spec-build"
ENVIRONMENT_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")
BUILD_REF_RE = re.compile(r"^(?:[0-9a-f]{40}|[0-9a-f]{64}|sha256:[0-9a-f]{64})$")


class NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """拒绝身份端点重定向，避免请求被转发到非预期主机。"""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def canonical_sha256(value: dict[str, Any]) -> str:
    raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def verify_target_build_identity(base_url: str, variant: str, expected_build_ref: str,
                                 environment_id: str, timeout: float = 10) -> dict[str, Any]:
    """核验目标返回的部署标识与隔离环境声明完全一致。"""
    if not re.fullmatch(r"[a-z][a-z0-9_-]{0,31}", variant):
        raise ValueError("target variant is invalid")
    if not isinstance(expected_build_ref, str) or not BUILD_REF_RE.fullmatch(expected_build_ref):
        raise ValueError("expected deployment build reference must be a full Git commit SHA or sha256 image digest")
    if not ENVIRONMENT_ID_RE.fullmatch(environment_id or ""):
        raise ValueError("expected environment ID is invalid")
    parsed = urllib.parse.urlparse(base_url)
    if parsed.scheme not in {"http", "https"} or not parsed.hostname:
        raise ValueError("target base URL is invalid")
    url = base_url.rstrip("/") + IDENTITY_PATH
    request = urllib.request.Request(
        url,
        headers={
            "Accept": "application/json",
            "Cache-Control": "no-cache, no-store",
            "Pragma": "no-cache",
            "User-Agent": "car-monit-api-behavior-spec/1.0",
        },
        method="GET",
    )
    try:
        opener = urllib.request.build_opener(NoRedirectHandler)
        with opener.open(request, timeout=timeout) as response:
            status = response.status
            content_type = response.headers.get("Content-Type", "")
            cache_control = response.headers.get("Cache-Control", "").lower()
            if status != 200:
                raise ValueError(f"build identity endpoint returned HTTP {status}")
            if "application/json" not in content_type.lower():
                raise ValueError("build identity endpoint must return application/json")
            if "no-store" not in {item.strip() for item in cache_control.split(",")}:
                raise ValueError("build identity endpoint must return Cache-Control: no-store")
            raw = response.read(8193)
    except urllib.error.HTTPError as exc:
        raise ValueError(f"build identity endpoint returned HTTP {exc.code}") from None
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise ValueError(f"build identity endpoint is unreachable ({type(exc).__name__})") from None
    if len(raw) > 8192:
        raise ValueError("build identity response exceeds 8192 bytes")
    try:
        payload = json.loads(raw.decode("utf-8"))
    except (UnicodeError, json.JSONDecodeError):
        raise ValueError("build identity response is not valid UTF-8 JSON") from None
    if not isinstance(payload, dict):
        raise ValueError("build identity response must be a JSON object")
    if set(payload) != {"schema_version", "variant", "build_ref", "environment_id"}:
        raise ValueError("build identity response must contain only the four required fields")
    expected = {
        "schema_version": "1.0.0",
        "variant": variant,
        "build_ref": expected_build_ref,
        "environment_id": environment_id,
    }
    for field, value in expected.items():
        if payload.get(field) != value:
            raise ValueError(f"deployed build identity {field} does not match the expected value")
    return {
        "schema_version": "1.0.0",
        "verified": True,
        "path": IDENTITY_PATH,
        "http_status": 200,
        "variant": variant,
        "build_ref": expected_build_ref,
        "environment_id": environment_id,
        "identity_sha256": canonical_sha256(payload),
    }
