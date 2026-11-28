#!/usr/bin/env python3
"""Execute one declarative HTTP scenario and emit a privacy-conscious probe artifact.

This tool sends requests only when explicitly invoked. It does not reset databases,
inspect Redis/ES/Kafka, or perform cleanup. Use synthetic fixtures and an isolated target.
"""
from __future__ import annotations
import argparse
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

METHODS = {"GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"}

class NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Do not forward credentials or request data to an unexpected redirect target."""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def open_no_redirect(request: urllib.request.Request, timeout: float):
    return urllib.request.build_opener(NoRedirectHandler).open(request, timeout=timeout)
WRITE_METHODS = {"POST", "PUT", "PATCH", "DELETE"}
ENV_PATTERN = re.compile(r"\$\{([A-Z][A-Z0-9_]*)\}")


def expand_env(value: Any) -> Any:
    if isinstance(value, dict):
        if set(value) == {"$env"}:
            name = value["$env"]
            if not isinstance(name, str) or name not in os.environ:
                raise ValueError(f"required environment variable is not set: {name}")
            return os.environ[name]
        return {key: expand_env(item) for key, item in value.items()}
    if isinstance(value, list):
        return [expand_env(item) for item in value]
    if isinstance(value, str):
        def replace(match: re.Match[str]) -> str:
            name = match.group(1)
            if name not in os.environ:
                raise ValueError(f"required environment variable is not set: {name}")
            return os.environ[name]
        return ENV_PATTERN.sub(replace, value)
    return value


def validate_scenario(scenario: Any) -> list[str]:
    errors = []
    if not isinstance(scenario, dict):
        return ["scenario must be an object"]
    for key in ("behavior_id", "method", "path"):
        if key not in scenario:
            errors.append(f"missing required field: {key}")
    if not isinstance(scenario.get("behavior_id"), str) or not re.fullmatch(r"[A-Z][A-Z0-9-]+", scenario["behavior_id"]):
        errors.append("behavior_id must match [A-Z][A-Z0-9-]+")
    if scenario.get("method") not in METHODS:
        errors.append("method is invalid")
    if not isinstance(scenario.get("path"), str) or not scenario["path"].startswith("/"):
        errors.append("path must start with /")
    if "?" in scenario.get("path", "") or "#" in scenario.get("path", ""):
        errors.append("path must be a route template without query or fragment")
    if "capture_body_preview" in scenario and not isinstance(scenario["capture_body_preview"], bool):
        errors.append("capture_body_preview must be boolean")
    if scenario.get("path_params") is not None and not isinstance(scenario["path_params"], dict):
        errors.append("path_params must be an object")
    if scenario.get("query") is not None and not isinstance(scenario["query"], dict):
        errors.append("query must be an object")
    if scenario.get("headers") is not None and not isinstance(scenario["headers"], dict):
        errors.append("headers must be an object")
    repeat = scenario.get("repeat", 3 if scenario.get("method") in {"GET", "HEAD", "OPTIONS"} else 1)
    if not isinstance(repeat, int) or isinstance(repeat, bool) or repeat < 1 or repeat > 20:
        errors.append("repeat must be an integer from 1 to 20")
    if scenario.get("method") in {"GET", "HEAD", "OPTIONS"} and repeat < 3:
        errors.append("read-only scenarios require at least 3 repetitions for stability evidence")
    if scenario.get("method") in WRITE_METHODS and repeat > 1 and scenario.get("repeat_safe") is not True:
        errors.append("write scenarios may repeat only when repeat_safe=true")
    return errors


def request_fingerprint(method: str, path: str, query: dict[str, Any], body: Any) -> str:
    body_bytes = b"" if body is None else (
        body.encode("utf-8") if isinstance(body, str)
        else json.dumps(body, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    )
    descriptor = {
        "method": method,
        "path": path,
        "query": query,
        "body_sha256": hashlib.sha256(body_bytes).hexdigest(),
    }
    raw = json.dumps(descriptor, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def send_once(url: str, method: str, headers: dict[str, str], body: Any, timeout: float,
              body_limit: int, capture_body_preview: bool = False) -> dict[str, Any]:
    if body is None:
        data = None
    elif isinstance(body, str):
        data = body.encode("utf-8")
    else:
        data = json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        headers = dict(headers)
        headers.setdefault("Content-Type", "application/json; charset=utf-8")
    request = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        response = open_no_redirect(request, timeout)
        status = response.status
        response_headers = response.headers
        stream = response
        error = None
    except urllib.error.HTTPError as exc:
        status = exc.code
        response_headers = exc.headers
        stream = exc
        error = None
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        return {"status": 0, "bytes": 0, "sha256_full": hashlib.sha256(b"").hexdigest(),
                "body": "", "body_truncated": False, "error": type(exc).__name__, "headers": {}}
    digest = hashlib.sha256()
    total = 0
    preview = bytearray()
    try:
        while True:
            chunk = stream.read(65536)
            if not chunk:
                break
            digest.update(chunk)
            total += len(chunk)
            if capture_body_preview and len(preview) < body_limit:
                preview.extend(chunk[:body_limit - len(preview)])
    finally:
        stream.close()
    body_preview = bytes(preview)
    safe_headers = {}
    for key in ("content-type", "content-length", "etag", "last-modified", "cache-control"):
        value = response_headers.get(key)
        if value is not None:
            safe_headers[key] = value
    return {
        "status": status,
        "bytes": total,
        "sha256_full": digest.hexdigest(),
        "body": body_preview.decode("utf-8", "replace"),
        "body_truncated": total > len(body_preview),
        "error": error,
        "headers": safe_headers,
    }


def run_scenario(scenario: dict[str, Any], base_url: str, variant: str,
                 timeout: float = 20, body_limit: int = 6000,
                 capture_body_preview: bool = False) -> dict[str, Any]:
    scenario = expand_env(scenario)
    errors = validate_scenario(scenario)
    if errors:
        raise ValueError("; ".join(errors))
    method = scenario["method"]
    path_template = scenario["path"]
    path_params = scenario.get("path_params") or {}
    actual_path = path_template
    placeholders = set(re.findall(r"\{([^/{}]+)\}", path_template))
    if placeholders != set(path_params):
        raise ValueError("path_params must provide exactly the placeholders in path")
    for name, value in path_params.items():
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
            raise ValueError("path_params keys must be simple placeholder names")
        actual_path = actual_path.replace("{" + name + "}", urllib.parse.quote(str(value), safe=""))
    if re.search(r"\{[^/{}]+\}", actual_path):
        raise ValueError("path template contains an unresolved placeholder")
    query = scenario.get("query") or {}
    headers = {str(k): str(v) for k, v in (scenario.get("headers") or {}).items()}
    body = scenario.get("body")
    url = base_url.rstrip("/") + actual_path
    if query:
        url += ("&" if "?" in url else "?") + urllib.parse.urlencode(query, doseq=True)
    repeat = scenario.get("repeat", 3 if method in {"GET", "HEAD", "OPTIONS"} else 1)
    samples = [send_once(url, method, headers, body, timeout, body_limit, capture_body_preview) for _ in range(repeat)]
    first = samples[0]
    stable = all((x["status"], x["sha256_full"], x["error"]) ==
                 (first["status"], first["sha256_full"], first["error"]) for x in samples[1:])
    return {
        "schema_version": "1.0.0",
        "label": variant,
        "variant": variant,
        "build_ref": os.environ.get("BEHAVIOR_SPEC_BUILD_REF", "unknown"),
        "environment_id": os.environ.get("BEHAVIOR_SPEC_ENVIRONMENT_ID", "unspecified"),
        "mode": "full",
        "endpoint_count": 1,
        "error": None,
        "endpoints": [{
            "behavior_id": scenario["behavior_id"],
            "method": method,
            "endpoint": path_template,
            "request_sha256": request_fingerprint(method, actual_path, query, body),
            "body_preview_captured": capture_body_preview,
            **first,
            "stable": stable,
            "stability_samples": [
                {"status": x["status"], "sha256_full": x["sha256_full"], "error": x["error"]}
                for x in samples
            ],
            "side_effects": [],
        }],
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--scenario", required=True)
    ap.add_argument("--base-url", required=True)
    ap.add_argument("--variant", required=True, help="language/runtime label, e.g. java or go")
    ap.add_argument("--out", required=True)
    ap.add_argument("--timeout", type=float, default=20)
    ap.add_argument("--body-limit", type=int, default=6000)
    ap.add_argument("--allow-write", action="store_true", help="explicitly permit POST/PUT/PATCH/DELETE")
    ap.add_argument("--allow-response-preview", action="store_true",
                    help="explicitly permit storing a bounded response-body preview for synthetic test data")
    ap.add_argument("--allow-write-repeat", action="store_true", help="permit repeated writes only for repeat_safe scenarios")
    ap.add_argument("--allow-remote", action="store_true", help="permit a non-loopback target; use only isolated test environments")
    args = ap.parse_args()
    try:
        scenario = json.loads(Path(args.scenario).read_text(encoding="utf-8"))
        errors = validate_scenario(scenario)
        if errors:
            raise ValueError("; ".join(errors))
        parsed = urllib.parse.urlparse(args.base_url)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname:
            raise ValueError("--base-url must be an absolute http(s) URL")
        if parsed.hostname not in {"localhost", "127.0.0.1", "::1"} and not args.allow_remote:
            raise ValueError("non-loopback target refused; pass --allow-remote only for an isolated environment")
        if scenario["method"] in WRITE_METHODS and not args.allow_write:
            raise ValueError("write method refused; pass --allow-write only for an isolated environment")
        capture_preview = scenario.get("capture_body_preview") is True
        if capture_preview and not args.allow_response_preview:
            raise ValueError("response preview capture refused; pass --allow-response-preview only for synthetic fixture data")
        comparison = scenario.get("comparison")
        comparison_mode = comparison.get("mode") if isinstance(comparison, dict) else None
        assertions = scenario.get("assertions", {})
        if not isinstance(assertions, dict):
            raise ValueError("assertions must be an object")
        body_mode = assertions.get("body_mode", "json")
        needs_preview = (
            comparison_mode in {"semantic", "exact"} and body_mode in {"json", "text"}
        ) or any(assertions.get(key) for key in ("json_equals", "json_types", "json_lengths"))
        if needs_preview and not capture_preview:
            raise ValueError("semantic comparison or JSON assertions require capture_body_preview=true")
        repeat = scenario.get("repeat", 3 if scenario["method"] in {"GET", "HEAD", "OPTIONS"} else 1)
        if scenario["method"] in WRITE_METHODS and repeat > 1 and not args.allow_write_repeat:
            raise ValueError("repeated write refused; pass --allow-write-repeat after verifying repeat_safe")
        if args.timeout <= 0 or args.body_limit <= 0:
            raise ValueError("--timeout and --body-limit must be positive")
        report = run_scenario(scenario, args.base_url, args.variant, args.timeout, args.body_limit, capture_preview)
        output = Path(args.out)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"SCENARIO_PROBE_DONE behavior_id={scenario['behavior_id']} variant={args.variant} status={report['endpoints'][0]['status']} stable={report['endpoints'][0]['stable']}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
