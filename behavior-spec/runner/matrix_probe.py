#!/usr/bin/env python3
"""Run the same approved behavior catalog against a configured language matrix.

Targets and collector connections are supplied through environment variables.
No shell commands or fixture lifecycle scripts are executed. Writes and remote
targets remain opt-in. Declared side-effect scopes are collected read-only before
and after each scenario.
"""
from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path, PurePosixPath
from typing import Any

ROOT = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("scenario_probe", ROOT / "scenario_probe.py")
scenario_probe = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(scenario_probe)
COMPARE_SPEC = importlib.util.spec_from_file_location("behavior_compare", ROOT / "behavior_compare.py")
behavior_compare = importlib.util.module_from_spec(COMPARE_SPEC)
assert COMPARE_SPEC and COMPARE_SPEC.loader
COMPARE_SPEC.loader.exec_module(behavior_compare)
COLLECTOR_SPEC = importlib.util.spec_from_file_location("collect_side_effects", ROOT / "collect_side_effects.py")
collect_side_effects = importlib.util.module_from_spec(COLLECTOR_SPEC)
assert COLLECTOR_SPEC and COLLECTOR_SPEC.loader
COLLECTOR_SPEC.loader.exec_module(collect_side_effects)
COMBINE_SPEC = importlib.util.spec_from_file_location("combine_side_effect_snapshots", ROOT / "combine_side_effect_snapshots.py")
combine_side_effect_snapshots = importlib.util.module_from_spec(COMBINE_SPEC)
assert COMBINE_SPEC and COMBINE_SPEC.loader
COMBINE_SPEC.loader.exec_module(combine_side_effect_snapshots)
MERGE_SPEC = importlib.util.spec_from_file_location("merge_side_effects", ROOT / "merge_side_effects.py")
merge_side_effects = importlib.util.module_from_spec(MERGE_SPEC)
assert MERGE_SPEC and MERGE_SPEC.loader
MERGE_SPEC.loader.exec_module(merge_side_effects)
BUILD_IDENTITY_SPEC = importlib.util.spec_from_file_location(
    "verify_target_build_identity", ROOT / "verify_target_build_identity.py"
)
build_identity = importlib.util.module_from_spec(BUILD_IDENTITY_SPEC)
assert BUILD_IDENTITY_SPEC and BUILD_IDENTITY_SPEC.loader
BUILD_IDENTITY_SPEC.loader.exec_module(build_identity)

REPO_ROOT = ROOT.parents[1]
COLLECTOR_ROOT = (REPO_ROOT / "behavior-spec" / "fixtures" / "collectors").resolve()

IDENTITY_SCHEMA_PATH = REPO_ROOT / "behavior-spec" / "schemas" / "deployment-identity.schema.json"
IDENTITY_SCHEMA = json.loads(IDENTITY_SCHEMA_PATH.read_text(encoding="utf-8"))
IDENTITY_REQUIRED_FIELDS = tuple(IDENTITY_SCHEMA["required"])
IDENTITY_VARIANTS = tuple(IDENTITY_SCHEMA["properties"]["variant"]["enum"])
VARIANT_RE = re.compile(r"^[a-z][a-z0-9_-]{0,31}$")
ENVIRONMENT_ID_RE = re.compile(IDENTITY_SCHEMA["properties"]["environment_id"]["pattern"])
_BUILD_REF_PATTERNS = tuple(
    re.compile(item["pattern"])
    for item in IDENTITY_SCHEMA["properties"]["build_ref"]["oneOf"]
)
BUILD_REF_RE = re.compile(
    "^(?:" + "|".join(pattern.pattern[1:-1] for pattern in _BUILD_REF_PATTERNS) + ")$"
)
ENV_RE = re.compile(r"^[A-Z][A-Z0-9_]*$")
WRITE_METHODS = {"POST", "PUT", "PATCH", "DELETE"}


def load_json(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read JSON {path}: {exc}") from exc


def validate_targets(config: Any) -> list[str]:
    errors: list[str] = []
    if not isinstance(config, dict) or config.get("schema_version") != "1.0.0":
        return ["target matrix must be an object with schema_version=1.0.0"]
    allowed_top = {"schema_version", "description", "targets"}
    if set(config) - allowed_top:
        errors.append("target matrix contains unsupported top-level fields")
    targets = config.get("targets")
    if not isinstance(targets, list) or not targets:
        return errors + ["targets must be a non-empty array"]
    seen: set[str] = set()
    for index, target in enumerate(targets):
        where = f"targets[{index}]"
        if not isinstance(target, dict):
            errors.append(f"{where} must be an object")
            continue
        allowed_target = {"variant", "base_url_env", "enabled", "allow_remote", "allow_write", "allow_write_repeat", "allow_response_preview", "side_effect_manifest_dir"}
        for unknown in sorted(set(target) - allowed_target):
            errors.append(f"{where} contains unsupported field: {unknown}")
        for required in ("variant", "base_url_env", "enabled", "allow_remote", "allow_write", "allow_write_repeat", "allow_response_preview"):
            if required not in target:
                errors.append(f"{where} missing {required}")
        variant = target.get("variant")
        if not isinstance(variant, str) or not VARIANT_RE.fullmatch(variant):
            errors.append(f"{where}.variant is invalid")
        elif variant in seen:
            errors.append(f"duplicate target variant: {variant}")
        else:
            seen.add(variant)
        env_name = target.get("base_url_env")
        if not isinstance(env_name, str) or not ENV_RE.fullmatch(env_name):
            errors.append(f"{where}.base_url_env must be an uppercase environment variable name")
        if not isinstance(target.get("enabled"), bool):
            errors.append(f"{where}.enabled must be boolean")
        collector_dir = target.get("side_effect_manifest_dir")
        if collector_dir is not None:
            relative = PurePosixPath(collector_dir) if isinstance(collector_dir, str) else None
            if (relative is None or relative.is_absolute() or ".." in relative.parts
                    or len(relative.parts) != 4
                    or relative.parts[:3] != ("behavior-spec", "fixtures", "collectors")
                    or relative.parts[3] != variant):
                errors.append(f"{where}.side_effect_manifest_dir must be behavior-spec/fixtures/collectors/<variant>")
        for field in ("allow_write", "allow_remote", "allow_write_repeat"):
            if field in target and not isinstance(target[field], bool):
                errors.append(f"{where}.{field} must be boolean")
    return errors


def validate_live_environment(targets: list[dict[str, Any]],
                              environment: dict[str, str] | None = None) -> list[str]:
    """在首次 HTTP 请求前验证隔离环境 ID 和全部启用目标的部署版本标识。"""
    values = os.environ if environment is None else environment
    active = [item for item in targets if item.get("enabled") is True]
    environment_name = "BEHAVIOR_SPEC_ENVIRONMENT_ID"
    build_names = [f"BEHAVIOR_SPEC_{item.get('variant', '').upper()}_BUILD_REF" for item in active]
    live_keys = [environment_name, *build_names]
    if not any(name in values for name in live_keys):
        return []
    errors: list[str] = []
    environment_id = values.get(environment_name, "")
    if not environment_id:
        errors.append(f"required environment variable {environment_name} is not set")
    elif not ENVIRONMENT_ID_RE.fullmatch(environment_id):
        errors.append(f"{environment_name} is not a valid non-secret environment identifier")
    for name in build_names:
        value = values.get(name, "")
        if not value:
            errors.append(f"required deployment build reference {name} is not set")
        elif not BUILD_REF_RE.fullmatch(value):
            errors.append(f"deployment build reference {name} must be a full Git commit SHA or sha256 image digest")
    return errors


def validate_live_target_hosts(
    prepared_targets: list[tuple[dict[str, Any], str]],
    environment: dict[str, str] | None = None,
) -> list[str]:
    """限制真实隔离矩阵只能访问受保护 Environment 明确允许的主机。"""
    values = os.environ if environment is None else environment
    allowed_raw = values.get("BEHAVIOR_SPEC_ALLOWED_HOSTS", "")
    allowed_hosts = {
        item.strip().lower()
        for item in allowed_raw.split(",")
        if item.strip()
    }
    errors: list[str] = []
    for target, base_url in prepared_targets:
        variant = target.get("variant", "unknown")
        parsed = urllib.parse.urlparse(base_url)
        host = (parsed.hostname or "").lower()
        if host in {"localhost", "127.0.0.1", "::1"}:
            if values.get("BEHAVIOR_SPEC_ALLOW_LOOPBACK") == "true":
                continue
            errors.append(
                f"{variant}: loopback targets require explicit local-test opt-in"
            )
            continue
        if not allowed_hosts:
            errors.append(
                f"{variant}: BEHAVIOR_SPEC_ALLOWED_HOSTS is required for non-loopback targets"
            )
            continue
        if any(
            not re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?", item)
            or ".." in item
            or "*" in item
            for item in allowed_hosts
        ):
            errors.append("BEHAVIOR_SPEC_ALLOWED_HOSTS contains an invalid hostname entry")
            break
        if host not in allowed_hosts:
            errors.append(
                f"{variant}: target host is not present in BEHAVIOR_SPEC_ALLOWED_HOSTS"
            )
    return errors


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """拒绝身份端点重定向，避免把部署核验请求转发到其他主机。"""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def verify_target_identity(base_url: str, variant: str, environment_id: str,
                           build_ref: str, timeout: float = 20) -> dict[str, Any]:
    """读取目标自报的部署身份，并与受保护环境声明逐字段核对。"""
    if not ENVIRONMENT_ID_RE.fullmatch(environment_id):
        raise ValueError("expected environment ID is invalid")
    if not BUILD_REF_RE.fullmatch(build_ref):
        raise ValueError("expected build ref must be a full Git commit SHA or SHA-256 content digest")
    parsed_base = urllib.parse.urlparse(base_url)
    endpoint = urllib.parse.urlunparse((
        parsed_base.scheme, parsed_base.netloc,
        "/.well-known/behavior-spec/identity", "", "", ""
    ))
    request = urllib.request.Request(
        endpoint,
        headers={
            "Accept": "application/json",
            "User-Agent": "car-monit-api-behavior-spec-identity-check",
        },
        method="GET",
    )
    opener = urllib.request.build_opener(_NoRedirectHandler())
    try:
        with opener.open(request, timeout=timeout) as response:
            if response.status != 200:
                raise ValueError("deployment identity endpoint must return HTTP 200")
            content_type = response.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
            if content_type != "application/json":
                raise ValueError("deployment identity endpoint must return application/json")
            cache_control = response.headers.get("Cache-Control", "").lower()
            if "no-store" not in {part.strip() for part in cache_control.split(",")}:
                raise ValueError("deployment identity endpoint must return Cache-Control: no-store")
            raw = response.read(4097)
    except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError, OSError) as exc:
        raise ValueError(f"deployment identity request failed ({type(exc).__name__})") from None
    if len(raw) > 4096:
        raise ValueError("deployment identity response exceeds 4096 bytes")
    try:
        payload = json.loads(raw.decode("utf-8"))
    except (UnicodeError, json.JSONDecodeError):
        raise ValueError("deployment identity response is not valid UTF-8 JSON") from None
    expected_keys = set(IDENTITY_REQUIRED_FIELDS)
    if (IDENTITY_SCHEMA.get("additionalProperties") is not False
            or not isinstance(payload, dict) or set(payload) != expected_keys):
        raise ValueError("deployment identity response must contain exactly the four contract fields")
    expected_schema_version = IDENTITY_SCHEMA["properties"]["schema_version"]["const"]
    if payload.get("schema_version") != expected_schema_version:
        raise ValueError(f"deployment identity schema_version must be {expected_schema_version}")
    if payload.get("variant") not in IDENTITY_VARIANTS:
        raise ValueError("deployment identity variant is not in the language-neutral schema")
    if payload.get("environment_id") != environment_id:
        raise ValueError("deployment identity environment_id does not match the protected environment")
    if payload.get("variant") != variant:
        raise ValueError("deployment identity variant does not match the target")
    if payload.get("build_ref") != build_ref:
        raise ValueError("deployment identity build_ref does not match the pinned build")
    if not isinstance(payload.get("build_ref"), str) or not BUILD_REF_RE.fullmatch(payload["build_ref"]):
        raise ValueError("deployment identity build_ref is not an immutable commit or digest")
    canonical = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return {
        "schema_version": "1.0.0",
        "status": "VERIFIED",
        "environment_id": environment_id,
        "variant": variant,
        "build_ref": build_ref,
        "identity_sha256": hashlib.sha256(canonical).hexdigest(),
    }


def validate_base_url(value: str, allow_remote: bool) -> None:
    parsed = urllib.parse.urlparse(value)
    if parsed.scheme not in {"http", "https"} or not parsed.hostname:
        raise ValueError("target base URL must be an absolute http(s) URL")
    if parsed.username or parsed.password or parsed.query or parsed.fragment:
        raise ValueError("target base URL must not contain credentials, query or fragment")
    is_loopback = parsed.hostname in {"localhost", "127.0.0.1", "::1"}
    if not is_loopback and parsed.scheme != "https":
        raise ValueError("remote target base URL must use HTTPS")
    if not is_loopback and not allow_remote:
        raise ValueError("remote target refused; enable target.allow_remote and pass --allow-remote")
    if not is_loopback and parsed.scheme != "https":
        raise ValueError("remote target must use HTTPS for authenticated deployment identity and evidence")


def load_collector_manifest(target: dict[str, Any], scenario: dict[str, Any]) -> dict[str, Any]:
    """Load a target-specific collector manifest and bind it to the approved scenario."""
    directory = target.get("side_effect_manifest_dir")
    if not isinstance(directory, str):
        raise ValueError("side-effect scenario requires target.side_effect_manifest_dir")
    relative = PurePosixPath(directory)
    if relative.is_absolute() or ".." in relative.parts or len(relative.parts) != 4:
        raise ValueError("collector manifest directory is unsafe")
    resolved_dir = (REPO_ROOT / Path(*relative.parts)).resolve()
    if COLLECTOR_ROOT not in resolved_dir.parents or resolved_dir.name != target["variant"]:
        raise ValueError("collector manifest directory must be isolated under its target variant")
    behavior_id = scenario["behavior_id"]
    manifest_path = (resolved_dir / f"{behavior_id}.json").resolve()
    if manifest_path.parent != resolved_dir or not manifest_path.is_file():
        raise ValueError(f"missing target-specific collector manifest for {behavior_id}")
    manifest = collect_side_effects.load_manifest(str(manifest_path))
    errors = collect_side_effects.validate_manifest(manifest)
    if errors:
        raise ValueError("invalid collector manifest: " + "; ".join(errors))
    if manifest["behavior_id"] != behavior_id:
        raise ValueError("collector manifest behavior_id does not match scenario")
    oracle = scenario.get("oracle_record") or {}
    if oracle.get("fixture_id") and manifest["fixture_id"] != oracle["fixture_id"]:
        raise ValueError("collector manifest fixture_id does not match approved Oracle")
    environment_id = os.environ.get("BEHAVIOR_SPEC_ENVIRONMENT_ID")
    if environment_id and manifest["environment_id"] != environment_id:
        raise ValueError("collector manifest environment_id does not match isolated environment")
    expected = {
        (item["system"], item["scope"])
        for item in scenario.get("assertions", {}).get("side_effects", [])
    }
    actual = {(item["system"], item["scope"]) for item in manifest["scopes"]}
    if expected != actual:
        raise ValueError("collector manifest scopes do not exactly match scenario side_effect assertions")
    return manifest


def load_collector_secret_values(required_names: set[str]) -> dict[str, str]:
    """Load only environment values referenced by enabled scenarios from one GitHub secret."""
    raw = os.environ.get("BEHAVIOR_SPEC_COLLECTOR_ENV_JSON")
    if not raw:
        return {}
    try:
        values = json.loads(raw)
    except json.JSONDecodeError:
        raise ValueError("BEHAVIOR_SPEC_COLLECTOR_ENV_JSON must contain a JSON object") from None
    if not isinstance(values, dict):
        raise ValueError("BEHAVIOR_SPEC_COLLECTOR_ENV_JSON must contain a JSON object")
    for name, value in values.items():
        if not isinstance(name, str) or not ENV_RE.fullmatch(name) or not isinstance(value, str) or not value:
            raise ValueError("collector secret map contains an invalid name or empty value")
    unused = sorted(set(values) - required_names)
    if unused:
        raise ValueError("collector secret map contains unreferenced names: " + ", ".join(unused))
    return values


def run_matrix(catalog: dict[str, Any], targets: list[dict[str, Any]], out_dir: str,
               allow_remote: bool = False, allow_write: bool = False,
               allow_write_repeat: bool = False, allow_response_preview: bool = False,
               timeout: float = 20, body_limit: int = 6000) -> dict[str, Any]:
    catalog_errors = behavior_compare.validate_catalog(catalog)
    if catalog_errors:
        raise ValueError("invalid behavior catalog: " + "; ".join(catalog_errors))
    target_errors = validate_targets({"schema_version": "1.0.0", "targets": targets})
    if target_errors:
        raise ValueError("invalid target matrix: " + "; ".join(target_errors))
    if timeout <= 0 or body_limit <= 0:
        raise ValueError("timeout and body_limit must be positive")

    enabled_scenarios = [s for s in catalog.get("scenarios", []) if s.get("enabled") is True]
    if not enabled_scenarios:
        raise ValueError("catalog has zero enabled scenarios; refusing an empty green run")
    active_targets = [t for t in targets if t.get("enabled") is True]
    if len(active_targets) < 2:
        raise ValueError("at least two enabled targets are required for cross-language parity")

    output = Path(out_dir)
    output.mkdir(parents=True, exist_ok=True)
    failures: list[str] = validate_live_environment(targets)
    prepared_targets: list[tuple[dict[str, Any], str]] = []
    prepared_collectors: dict[tuple[str, str], dict[str, Any]] = {}
    build_attestations: dict[str, dict[str, Any]] = {}

    # Preflight every target and every scenario before sending the first request.
    # This prevents partial runs when a later implementation lacks a URL, secret,
    # permission or valid request definition.
    for target in active_targets:
        variant = target["variant"]
        env_name = target["base_url_env"]
        base_url = os.environ.get(env_name)
        if not base_url:
            failures.append(f"{variant}: required environment variable {env_name} is not set")
            continue
        try:
            validate_base_url(base_url, allow_remote and target.get("allow_remote") is True)
            prepared_targets.append((target, base_url))
        except ValueError as exc:
            failures.append(f"{variant}: {exc}")

    live_identity_configured = (
        "BEHAVIOR_SPEC_ENVIRONMENT_ID" in os.environ
        or any(f"BEHAVIOR_SPEC_{item['variant'].upper()}_BUILD_REF" in os.environ
               for item in active_targets)
    )
    if live_identity_configured and not failures:
        failures.extend(validate_live_target_hosts(prepared_targets))
    if live_identity_configured and not failures:
        environment_id = os.environ["BEHAVIOR_SPEC_ENVIRONMENT_ID"]
        for target, base_url in prepared_targets:
            variant = target["variant"]
            build_ref = os.environ[f"BEHAVIOR_SPEC_{variant.upper()}_BUILD_REF"]
            try:
                build_attestations[variant] = build_identity.verify_target_build_identity(
                    base_url, variant, build_ref, environment_id, timeout=min(timeout, 10)
                )
            except ValueError as exc:
                failures.append(f"{variant}: deployed build identity preflight failed: {exc}")

    for target in active_targets:
        variant = target["variant"]
        for scenario in enabled_scenarios:
            behavior_id = scenario.get("behavior_id", "<missing-id>")
            method = scenario.get("method")
            try:
                expanded = scenario_probe.expand_env(scenario)
                scenario_errors = scenario_probe.validate_scenario(expanded)
                if scenario_errors:
                    failures.append(f"{variant}/{behavior_id}: " + "; ".join(scenario_errors))
            except (ValueError, TypeError) as exc:
                failures.append(f"{variant}/{behavior_id}: invalid scenario inputs: {exc}")
            if method in WRITE_METHODS and not (allow_write and target.get("allow_write") is True):
                failures.append(f"{variant}/{behavior_id}: write scenario requires both CLI and target opt-in")
            repeat = scenario.get("repeat", 3 if method in {"GET", "HEAD", "OPTIONS"} else 1)
            if method in WRITE_METHODS and repeat > 1 and not (
                allow_write_repeat and target.get("allow_write_repeat") is True
                and scenario.get("repeat_safe") is True
            ):
                failures.append(f"{variant}/{behavior_id}: repeated write requires scenario repeat_safe, target allow_write_repeat=true and --allow-write-repeat")
            if scenario.get("capture_body_preview") is True and not (
                allow_response_preview and target.get("allow_response_preview") is True
            ):
                failures.append(f"{variant}/{behavior_id}: response preview requires --allow-response-preview and target allow_response_preview=true")
            side_effect_rules = scenario.get("assertions", {}).get("side_effects", [])
            if side_effect_rules:
                try:
                    manifest = load_collector_manifest(target, scenario)
                    prepared_collectors[(variant, behavior_id)] = manifest
                except (OSError, ValueError) as exc:
                    failures.append(f"{variant}/{behavior_id}: side-effect manifest preflight failed: {exc}")
                except Exception as exc:
                    failures.append(f"{variant}/{behavior_id}: side-effect manifest preflight failed ({type(exc).__name__})")

    deployment_identities: dict[str, dict[str, Any]] = {}
    if allow_remote and not failures:
        environment_id = os.environ.get("BEHAVIOR_SPEC_ENVIRONMENT_ID", "")
        for target, base_url in prepared_targets:
            variant = target["variant"]
            build_ref = os.environ.get(f"BEHAVIOR_SPEC_{variant.upper()}_BUILD_REF", "")
            try:
                deployment_identities[variant] = verify_target_identity(
                    base_url, variant, environment_id, build_ref, timeout
                )
            except ValueError as exc:
                failures.append(f"{variant}: deployment identity preflight failed: {exc}")

    required_collector_envs: set[str] = set()
    for manifest in prepared_collectors.values():
        required_collector_envs.update(collect_side_effects.environment_references(manifest))
    if prepared_collectors and not failures:
        try:
            secret_values = load_collector_secret_values(required_collector_envs)
            missing = sorted(name for name in required_collector_envs
                             if not os.environ.get(name) and name not in secret_values)
            if missing:
                failures.append("missing collector environment variables: " + ", ".join(missing))
            else:
                # Secrets are held only in this runner process and are never written to artifacts.
                for name, value in secret_values.items():
                    if not os.environ.get(name):
                        os.environ[name] = value
                # Probe every configured data source before the first HTTP request.
                for (variant, behavior_id), manifest in prepared_collectors.items():
                    try:
                        collect_side_effects.collect(manifest, "before")
                    except Exception as exc:
                        failures.append(f"{variant}/{behavior_id}: side-effect connection preflight failed ({type(exc).__name__})")
        except ValueError as exc:
            failures.append(f"collector secret preflight failed: {exc}")

    if failures:
        summary = {
            "schema_version": "1.0.0", "scenario_count": len(enabled_scenarios),
            "target_count": len(active_targets), "results": [], "failures": failures,
            "complete": False,
        }
        (output / "matrix-summary.json").write_text(
            json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        return summary

    results: list[dict[str, Any]] = []
    for target, base_url in prepared_targets:
        variant = target["variant"]
        endpoints: list[dict[str, Any]] = []
        for scenario in enabled_scenarios:
            behavior_id = scenario.get("behavior_id", "<missing-id>")
            try:
                manifest = prepared_collectors.get((variant, behavior_id))
                before = collect_side_effects.collect(manifest, "before") if manifest else None
                probe = scenario_probe.run_scenario(
                    scenario, base_url, variant, timeout=timeout, body_limit=body_limit,
                    capture_body_preview=scenario.get("capture_body_preview") is True
                )
                if manifest:
                    after = collect_side_effects.collect(manifest, "after")
                    combined = combine_side_effect_snapshots.combine(before, after)
                    probe = merge_side_effects.merge(probe, combined)
                endpoints.extend(probe["endpoints"])
            except Exception as exc:
                failures.append(f"{variant}/{behavior_id}: execution failed ({type(exc).__name__})")
        artifact = {
            "schema_version": "1.0.0", "variant": variant,
            "build_ref": os.environ.get(f"BEHAVIOR_SPEC_{variant.upper()}_BUILD_REF", "unknown"),
            "environment_id": os.environ.get("BEHAVIOR_SPEC_ENVIRONMENT_ID", "unspecified"),
            "build_identity": build_attestations.get(variant),
            "mode": "full", "endpoint_count": len(endpoints),
            "error": None if not failures else "matrix run has failures; see matrix-summary.json",
            "deployment_identity": deployment_identities.get(variant),
            "endpoints": endpoints,
        }
        artifact_path = output / f"{variant}.json"
        artifact_path.write_text(json.dumps(artifact, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        results.append({"variant": variant, "artifact": str(artifact_path), "scenario_count": len(endpoints)})

    summary = {
        "schema_version": "1.0.0", "scenario_count": len(enabled_scenarios),
        "target_count": len(active_targets), "results": results, "failures": failures,
        "complete": not failures and len(results) == len(active_targets),
    }
    (output / "matrix-summary.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    return summary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", required=True)
    parser.add_argument("--targets", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--allow-remote", action="store_true")
    parser.add_argument("--allow-write", action="store_true")
    parser.add_argument("--allow-write-repeat", action="store_true")
    parser.add_argument("--allow-response-preview", action="store_true")
    parser.add_argument("--timeout", type=float, default=20)
    parser.add_argument("--body-limit", type=int, default=6000)
    args = parser.parse_args()
    try:
        catalog, config = load_json(args.catalog), load_json(args.targets)
        catalog_errors = behavior_compare.validate_catalog(catalog)
        if catalog_errors:
            raise ValueError("invalid behavior catalog: " + "; ".join(catalog_errors))
        config_errors = validate_targets(config)
        if config_errors:
            raise ValueError("; ".join(config_errors))
        if not isinstance(catalog, dict) or not isinstance(catalog.get("scenarios"), list):
            raise ValueError("catalog must contain a scenarios array")
        if args.timeout <= 0 or args.body_limit <= 0:
            raise ValueError("--timeout and --body-limit must be positive")
        summary = run_matrix(catalog, config["targets"], args.out_dir, args.allow_remote,
                             args.allow_write, args.allow_write_repeat, args.allow_response_preview,
                             args.timeout, args.body_limit)
        print(f"MATRIX_PROBE targets={summary['target_count']} scenarios={summary['scenario_count']} complete={summary['complete']} failures={len(summary['failures'])}")
        return 0 if summary["complete"] else 1
    except (OSError, UnicodeError, ValueError, json.JSONDecodeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
