#!/usr/bin/env python3
"""前端实测（真实浏览器 + dev server 代理 -> backend -> API -> PG）。

覆盖：
  * /login 通过验证码登录（captcha uuid 从响应拦截，验证码从 redis 读取）
  * 门架交易查询 /check/feerecords、门架牌识查询 /check/snapshotflow、基础-收费流水 /base/feerecords
    设置 2025-09-01 ~ 2025-11-30 时间范围并搜索，校验列表有数据、bigId 为字符串
  * 收费站出口流水 /base/feestationexit 直接列表
  * 收费流水详情弹窗金额字段带 (分) 标签
  * 记录 4xx/5xx 请求与控制台错误（头像 404 记为已知无关项）
结果写 frontend-verify.json + screenshots/ 到 OUT 目录。
"""
import json, os, subprocess, sys, time
from playwright.sync_api import sync_playwright

BASE = os.environ.get('FRONT_BASE', 'http://127.0.0.1:8080')
OUT = os.environ.get('OUT_DIR', '/workspace/car-monit-api/docs/flink/evidence/20261225-opt2-fen-e2e')
SHOTS = os.path.join(OUT, 'screenshots')
results = []

def check(name, ok, detail=''):
    results.append({'name': name, 'ok': bool(ok), 'detail': detail})
    print(('PASS' if ok else 'FAIL'), name, detail)

def redis_get(key):
    return subprocess.check_output(['docker', 'exec', 'redis-single', 'redis-cli',
                                    '-h', '127.0.0.1', '-p', '6379', 'get', key]).decode().strip().strip('"')

def fill_date_range(page, start='2025-09-01 00:00:00', end='2025-11-30 00:00:00'):
    ins = page.query_selector_all('input[placeholder="开始日期"], input[placeholder="结束日期"]')
    if len(ins) < 2:
        return False
    for el, val in zip(ins[:2], [start, end]):
        el.click()
        el.fill('')
        el.type(val)
        page.keyboard.press('Enter')
    page.wait_for_timeout(400)
    return True

def main():
    os.makedirs(SHOTS, exist_ok=True)
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True, args=['--no-sandbox', '--disable-dev-shm-usage'])
        ctx = browser.new_context(viewport={'width': 1600, 'height': 900})
        page = ctx.new_page()
        captcha = {}
        api_calls = []
        bad_responses = []
        console_errors = []

        def on_response(resp):
            url = resp.url
            if 'captchaImage' in url:
                try:
                    captcha.update(resp.json())
                except Exception:
                    pass
            if '/dev-api/' in url:
                api_calls.append((resp.status, url))
            if resp.status >= 400:
                bad_responses.append((resp.status, url))

        page.on('response', on_response)
        page.on('console', lambda m: console_errors.append(m.text[:200])
                if m.type == 'error' and 'Permissions policy violation: unload' not in m.text else None)

        # ---------- 登录 ----------
        page.goto(BASE + '/login', wait_until='domcontentloaded', timeout=60000)
        page.wait_for_selector('input[placeholder="账号"]', timeout=30000)
        for _ in range(30):
            if captcha.get('uuid'):
                break
            time.sleep(0.2)
        code = redis_get('captcha_codes:' + captcha.get('uuid', ''))
        page.fill('input[placeholder="账号"]', 'admin')
        page.fill('input[placeholder="密码"]', 'Admin@12345')
        page.fill('input[placeholder="验证码"]', code)
        page.click('button:has-text("登 录"), button:has-text("登录")')
        page.wait_for_timeout(3000)
        check('frontend 登录(验证码+代理)', '/index' in page.url, f'url={page.url}')
        page.screenshot(path=os.path.join(SHOTS, '01-front-home.png'))

        # ---------- 列表页 ----------
        pages = [
            ('门架交易查询', '/check/feerecords', True, '02-front-feerecords-list.png'),
            ('门架牌识查询', '/check/snapshotflow', True, '03-front-snapshotflow-list.png'),
            ('基础-收费流水', '/base/feerecords', True, '04-front-feerecords-base-list.png'),
            ('收费站出口流水', '/base/feestationexit', False, '05-front-feestationexit-list.png'),
        ]
        for title, path, need_range, shot in pages:
            before = len(api_calls)
            page.goto(BASE + path, wait_until='domcontentloaded', timeout=180000)
            page.wait_for_timeout(1500)
            page.wait_for_timeout(1500)
            if need_range:
                filled = fill_date_range(page)
                check(f'{title} 日期范围输入', filled, '')
                page.click('button:has-text("搜索")')
                # 1 亿行下 count(*) ~6s，固定 3s 等不到响应；等列表接口返回后再取 DOM
                deadline = time.time() + 30
                while time.time() < deadline:
                    if [c for c in api_calls[before:] if '/list' in c[1]]:
                        break
                    page.wait_for_timeout(500)
                page.wait_for_timeout(1500)
            rows = page.query_selector_all('.el-table__body-wrapper tbody tr')
            first = rows[0].inner_text().replace('\n', ' | ')[:160] if rows else ''
            calls = [c for c in api_calls[before:] if '/list?' in c[1] or c[1].endswith('/list')]
            check(f'{title} 页面渲染+有数据', len(rows) > 0 and len(calls) > 0,
                  f'rows={len(rows)} calls={[(c[0], c[1].split("/dev-api")[-1][:90]) for c in calls]} first={first}')
            if title == '基础-收费流水':
                headers = [th.inner_text().strip() for th in page.query_selector_all('.el-table__header-wrapper th')]
                has_color_col = '车牌颜色' in headers
                no_suffix = '_' not in first
                color_cell = any(c in first for c in ('黄色', '蓝色', '绿色', '白色', '黑色', '黄绿', '渐变绿'))
                check('收费流水 车牌号与车牌颜色分列展示', has_color_col and no_suffix and color_cell,
                      f'headers={headers} no_suffix={no_suffix} color_cell={color_cell}')
            if title == '收费站出口流水':
                headers = [th.inner_text().strip() for th in page.query_selector_all('.el-table__header-wrapper th')]
                need_cols = ['费用(分)', '优惠金额(分)', '应收金额(分)', '卡面扣费金额(分)',
                             '0BU 总累计交易金额(分)', 'OBU累计优惠后通行费金额(分)',
                             '最短收费金额(分)', '本省费用(分)', '入站车轴数', 'OBU序号编码']
                missing = [h for h in need_cols if h not in headers]
                check('收费站出口流水 列表金额列(分)+39补列', not missing,
                      f'missing={missing} headers_sample={[h for h in headers if "金额" in h or "费用" in h]}')
                view_loc = page.locator('button:has-text("查看"):visible').first
                try:
                    view_loc.click(timeout=8000)
                    page.wait_for_timeout(1500)
                    ok_click = True
                except Exception as e:
                    ok_click = False
                    click_err = str(e)[:200]
                if ok_click:
                    labels = [t.strip() for t in page.locator('.el-dialog__wrapper .el-form-item__label:visible, .el-dialog__wrapper .el-descriptions-item__label:visible').all_inner_texts()]
                    need_labels = ['费用(分)', '优惠金额(分)', '应收金额(分)', '卡面扣费金额(分)',
                                   '0BU 总累计交易金额(分)', 'OBU累计优惠后通行费金额(分)',
                                   '最短收费金额(分)', '本省费用(分)']
                    miss_labels = [l for l in need_labels if l not in labels]
                    has_placeholder = any('${comment}' in l or '$column' in l for l in labels)
                    check('收费站出口流水 详情金额标签(分)', bool(labels) and not miss_labels and not has_placeholder,
                          f'missing={miss_labels} placeholder={has_placeholder} labels={labels[:24]}')
                    page.screenshot(path=os.path.join(SHOTS, '06-front-feestationexit-detail.png'), full_page=False)
                    close_btn = page.locator('.el-dialog__wrapper .el-dialog__headerbtn:visible').first
                    if close_btn.count() > 0:
                        close_btn.click()
                        page.wait_for_timeout(500)
                else:
                    check('收费站出口流水 详情金额标签(分)', False, '点击查看按钮失败: ' + (click_err if not ok_click else '未找到可见按钮'))
            page.screenshot(path=os.path.join(SHOTS, shot), full_page=False)

        # ---------- 详情链路（前端域下走代理取收费流水详情，校验 bigId 字符串与金额分） ----------
        token = next((c['value'] for c in ctx.cookies() if c['name'].endswith('-token')), '')
        # 从当前列表动态取一条真实 bigId（避免硬编码 ID 在新数据集下 404/空数据）
        listing = page.evaluate("""async (token) => {
            const r = await fetch('/dev-api/base/feerecords/list?pageNum=1&pageSize=1'
                + '&inApplyTime1=' + encodeURIComponent('2025-09-01 00:00:00')
                + '&inApplyTime2=' + encodeURIComponent('2025-11-30 00:00:00'),
                {headers: {'Authorization': 'Bearer ' + token}});
            return await r.json();
        }""", token)
        rows = (listing or {}).get('rows') or []
        big_id_real = str(rows[0].get('bigId')) if rows else ''
        detail = page.evaluate("""async ({bigId, token}) => {
            const r = await fetch('/dev-api/base/feerecords/' + bigId, {
                headers: {'Authorization': 'Bearer ' + token}
            });
            return {status: r.status, body: await r.json()};
        }""", {'bigId': big_id_real, 'token': token})
        d = (detail.get('body') or {}).get('data') or {}
        exp = rows[0] if rows else {}
        check('前端代理取收费详情(bigId字符串+金额分+车牌颜色)',
              detail.get('status') == 200 and isinstance(d.get('bigId'), str)
              and d.get('payfee') == exp.get('payfee') and d.get('discountfee') == exp.get('discountfee')
              and d.get('vehicleplate') == exp.get('vehicleplate')
              and d.get('plateColorName') == exp.get('plateColorName'),
              f'status={detail.get("status")} bigId={d.get("bigId")} type={type(d.get("bigId")).__name__} '
              f'payfee={d.get("payfee")} discountfee={d.get("discountfee")} '
              f'plate={d.get("vehicleplate")} color={d.get("plateColorName")}')

        # ---------- 汇总 ----------
        avatar_info = page.evaluate("""() => {
            const img = document.querySelector('.img_name');
            return img ? {src: img.getAttribute('src'), complete: img.complete, width: img.naturalWidth} : null;
        }""")
        check('头像资源正常加载(无404)',
              bool(avatar_info) and avatar_info.get('complete') and (avatar_info.get('width') or 0) > 0,
              f'avatar={avatar_info}')
        check('无 4xx/5xx 请求', len(bad_responses) == 0, f'bad={bad_responses[:5]}')
        check('无 JS 控制台错误', len(console_errors) == 0, f'errors={console_errors[:3]}')

        browser.close()

    passed = sum(1 for r in results if r['ok'])
    failed = [r for r in results if not r['ok']]
    with open(os.path.join(OUT, 'frontend-verify.json'), 'w', encoding='utf-8') as f:
        json.dump({'total': len(results), 'passed': passed, 'failed': len(failed),
                   'results': results, 'api_calls': api_calls,
                   'bad_responses': bad_responses, 'console_errors': console_errors},
                  f, ensure_ascii=False, indent=2)
    print(f'\nSUMMARY: {passed}/{len(results)} passed, {len(failed)} failed')
    for r in failed:
        print('  FAILED:', r['name'], r['detail'])
    return 0 if not failed else 1

if __name__ == '__main__':
    sys.exit(main())
