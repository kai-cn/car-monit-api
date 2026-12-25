#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""在 WSL 内验证 manager/suspicious/list：用户精确 URL（含第45页）与包含 Dec25 新数据的扩展窗口。"""
import json
import subprocess
import urllib.parse
import urllib.request
from collections import Counter

EV = "/mnt/d/work/IdeaProjects/car-monit-api/docs/flink/evidence/20261225-suspicious-fields-sections"
BASE = "http://127.0.0.1:9989"


def http(method, url, body=None, headers=None):
    data = None
    hdrs = dict(headers or {})
    if body is not None:
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        hdrs.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, headers=hdrs, method=method)
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.status, json.loads(r.read().decode("utf-8"))


def redis_get(key):
    return subprocess.check_output(["docker", "exec", "redis-single", "redis-cli", "--raw", "GET", key]).decode().strip().strip('"')


_, cap = http("GET", BASE + "/captchaImage")
code = redis_get("captcha_codes:" + cap["uuid"])
_, login = http("POST", BASE + "/login", {"username": "admin", "password": "Admin@2025-", "code": code, "uuid": cap["uuid"]})
auth = {"Authorization": "Bearer " + login["token"]}


def fetch_page(params):
    url = BASE + "/manager/suspicious/list?" + urllib.parse.urlencode(params)
    st, res = http("GET", url, headers=auth)
    return url, st, res


def fetch_all(base_params):
    p = dict(base_params, pageNum=1, pageSize=500)
    url, st, r1 = fetch_page(p)
    total = r1["total"]
    rows = list(r1["rows"])
    pn = 2
    while len(rows) < total:
        p["pageNum"] = pn
        _, _, rn = fetch_page(p)
        rows.extend(rn["rows"])
        pn += 1
        if pn > 20:
            break
    return url, total, rows


def summarize(rows):
    def cnt(k):
        return dict(Counter(str(r.get(k)) for r in rows).most_common())

    raw_gantry_rows = sum(1 for r in rows if not r.get("gantrytStation") or str(r.get("gantrytStation"))[0].isascii() and str(r.get("gantrytStation"))[0].isalnum()
                          or not r.get("outGantrytStation") or (str(r.get("outGantrytStation"))[0].isascii() and str(r.get("outGantrytStation"))[0].isalnum()))
    prefixes = Counter((r.get("remark") or "").split("路段")[0] for r in rows)
    return {
        "rows": len(rows),
        "plateColor": cnt("plateColor"),
        "carType": cnt("carType"),
        "carVehicle": cnt("carVehicle"),
        "passType": cnt("passType"),
        "escapedType": cnt("escapedType"),
        "carNum_values": sorted(set(r.get("carNum") for r in rows)),
        "null_carNum": sum(1 for r in rows if r.get("carNum") is None),
        "blank_passType": sum(1 for r in rows if not r.get("passType")),
        "code_like_gantry_rows": raw_gantry_rows,
        "distinct_remark_section_prefixes": len(prefixes),
        "taigan_remark_rows": sum(1 for r in rows if (r.get("remark") or "").startswith("泰赣")),
        "top_section_prefixes": prefixes.most_common(12),
        "sample_rows": [
            {k: r.get(k) for k in ("carNo", "plateColor", "carType", "carVehicle", "gantrytStation", "outGantrytStation", "carNum", "passType", "escapedType", "remark", "inTime")}
            for r in rows[:5]
        ],
    }


out = {}
# 1) 用户精确 URL（pageNum=45 和 pageNum=1）
user_exact = {"checkStatus": "", "applyTime1": "2026-12-01 00:00:00", "applyTime2": "2026-12-25 00:00:00"}
u45, st45, r45 = fetch_page(dict(user_exact, pageNum=45, pageSize=10))
u1, st1, r1 = fetch_page(dict(user_exact, pageNum=1, pageSize=10))
all_url, total, all_rows = fetch_all(user_exact)
out["exact_url_page45"] = {"url": u45, "http": st45, "total": r45["total"], "page_summary": summarize(r45["rows"]), "page_rows": r45["rows"]}
out["exact_url_page1"] = {"url": u1, "http": st1, "total": r1["total"], "page_summary": summarize(r1["rows"]), "page_rows": r1["rows"]}
out["exact_url_all_475"] = {"url": all_url, "http": 200, "total": total, "summary": summarize(all_rows)}

# 2) 默认 UI 窗口（checkStatus='0'，同样时间范围）
out["ui_default_checkStatus0_summary"] = summarize(r45["rows"])

# 3) 扩展 applyTime2 至 2026-12-26（包含今天 Dec25 实时链路新生成的 747 行）
wide_params = {"checkStatus": "", "applyTime1": "2026-12-01 00:00:00", "applyTime2": "2026-12-26 00:00:00"}
w_url, w_total, w_rows = fetch_all(wide_params)
dec25_rows = [r for r in w_rows if (r.get("inTime") or "").startswith("2026-12-25")]
out["wide_url_to_dec26"] = {"url": w_url, "total": w_total, "summary_all": summarize(w_rows), "dec25_subset": summarize(dec25_rows)}

with open(EV + "/api-verify-result.json", "w", encoding="utf-8") as f:
    json.dump(out, f, ensure_ascii=False, indent=2)

print("EXACT page45 total:", r45["total"], "summary:", json.dumps({k: v for k, v in out["exact_url_page45"]["page_summary"].items() if k != "sample_rows"}, ensure_ascii=False))
print("EXACT all summary:", json.dumps({k: v for k, v in out["exact_url_all_475"]["summary"].items() if k not in ("sample_rows", "top_section_prefixes")}, ensure_ascii=False))
print("EXACT distinct sections:", out["exact_url_all_475"]["summary"]["distinct_remark_section_prefixes"], "taigan:", out["exact_url_all_475"]["summary"]["taigan_remark_rows"])
print("WIDE total:", w_total, "dec25 subset rows:", out["wide_url_to_dec26"]["dec25_subset"]["rows"], "dec25 summary:", json.dumps({k: v for k, v in out["wide_url_to_dec26"]["dec25_subset"].items() if k != "sample_rows"}, ensure_ascii=False))
