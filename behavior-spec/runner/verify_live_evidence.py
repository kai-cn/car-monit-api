#!/usr/bin/env python3
"""复核下载的真实矩阵证据包是否与登记清单中的文件摘要完全一致。"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

from live_evidence import validate_approval, verify_evidence_files


def load_json(path: str) -> Any:
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"cannot read {path}: {type(exc).__name__}") from None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--artifact-root", required=True)
    parser.add_argument("--approval")
    args = parser.parse_args()
    try:
        manifest = load_json(args.manifest)
        errors = verify_evidence_files(manifest, args.artifact_root)
        if args.approval:
            errors.extend(validate_approval(manifest, load_json(args.approval)))
        if errors:
            for error in errors:
                print(f"ERROR: {error}", file=sys.stderr)
            return 2
        print(f"LIVE_EVIDENCE_VERIFIED evidence_sha256={manifest['evidence_sha256']}")
        return 0
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError, KeyError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
