const { chromium } = require('C:/Users/abelz/AppData/Local/Temp/pw-tools/node_modules/playwright-core');
const fs = require('fs');
const path = require('path');
const { execSync } = require('child_process');

const EVID = path.resolve(__dirname, '..');
const SHOTS = path.join(EVID, 'screenshots');

(async () => {
  fs.mkdirSync(SHOTS, { recursive: true });
  const browser = await chromium.launch({
    executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe',
    headless: true,
    args: ['--no-sandbox'],
  });
  const ctx = await browser.newContext({ viewport: { width: 1920, height: 1080 } });
  const page = await ctx.newPage();
  const summary = { login: {}, scenes: [], consoleErrors: [] };
  page.on('pageerror', e => summary.consoleErrors.push(String(e).slice(0, 200)));

  let captcha = null;
  const apiCalls = [];
  page.on('response', async r => {
    try {
      if (r.url().includes('/captchaImage')) captcha = await r.json();
      if (r.url().includes('/manager/suspicious/list')) {
        const j = await r.json();
        apiCalls.push({ url: decodeURIComponent(r.url()), code: j.code, total: j.total, count: (j.rows || []).length });
      }
    } catch (e) {}
  });

  await page.goto('http://localhost:8080/login', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(2500);
  const code = execSync('wsl.exe -e docker exec redis-single redis-cli --raw GET captcha_codes:' + captcha.uuid).toString().replace(/[\r\n"]/g, '').trim();
  await page.locator('input[placeholder="账号"]').fill('admin');
  await page.locator('input[placeholder="密码"]').fill('Admin@2025-');
  await page.locator('input[placeholder="验证码"]').fill(code);
  await page.locator('button:has-text("登 录")').click();
  await page.waitForURL(u => !u.pathname.includes('/login'), { timeout: 60000 });
  summary.login.ok = true;
  await page.waitForTimeout(2000);

  await page.goto('http://localhost:8080/check/suspicious', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(6000);

  async function captureScene(name, query, pageNo, shotFile) {
    const beforeCalls = apiCalls.length;
    await page.evaluate(({ query, pageNo }) => {
      const all = Array.from(document.querySelectorAll('*'));
      for (const el of all) {
        const vm = el.__vue__;
        if (vm && vm.queryParams && typeof vm.queryParams.applyTime1 !== 'undefined' && vm.fetchList) {
          Object.assign(vm.queryParams, query);
          vm.doQuery();
          if (pageNo > 1) {
            setTimeout(() => {
              vm.fetchList.listQuery.page = pageNo;
              vm.getList();
            }, 1500);
          }
          return true;
        }
      }
      return false;
    }, { query, pageNo });
    await page.waitForTimeout(pageNo > 1 ? 8000 : 5000);

    const scene = await page.evaluate(({ name, pageNo }) => {
      const all = Array.from(document.querySelectorAll('*'));
      let vm = null;
      for (const el of all) {
        if (el.__vue__ && el.__vue__.queryParams && typeof el.__vue__.queryParams.applyTime1 !== 'undefined' && el.__vue__.fetchList) {
          vm = el.__vue__;
          break;
        }
      }
      const list = (vm && vm.fetchList.list) || [];
      // 主表格 body（排除 fixed 固定列副本）
      const mainBody = document.querySelector('.el-table__body-wrapper .el-table__body') || document.querySelector('.el-table__body');
      const trs = mainBody ? Array.from(mainBody.querySelectorAll('tr')) : [];
      return {
        name,
        targetPage: pageNo,
        vmPage: vm && vm.fetchList.listQuery.page,
        vmTotal: vm && vm.fetchList.total,
        vmListLen: list.length,
        domRowCount: trs.length,
        domFirstRowsText: trs.slice(0, 10).map(tr => Array.from(tr.querySelectorAll('td')).map(td => td.innerText.replace(/\s+/g, ' ').trim())),
        rowSummaries: list.map(r => ({
          carNo: r.carNo, plateColor: r.plateColor, carType: r.carType, carVehicle: r.carVehicle,
          gantrytStation: r.gantrytStation, outGantrytStation: r.outGantrytStation,
          carNum: r.carNum, passType: r.passType, escapedType: r.escapedType, remark: r.remark,
        })),
        bodyTextHasUnknownType: false,
      };
    }, { name, pageNo });

    scene.newApiCalls = apiCalls.slice(beforeCalls);
    summary.scenes.push(scene);
    await page.screenshot({ path: path.join(SHOTS, shotFile), fullPage: false });
    return scene;
  }

  const exactQ = { checkStatus: '', applyTime1: '2026-12-01 00:00:00', applyTime2: '2026-12-25 00:00:00' };
  await captureScene('exact-window-page45', exactQ, 45, '01-suspicious-exact-window-page45.png');
  await captureScene('exact-window-page1', exactQ, 1, '02-suspicious-exact-window-page1.png');
  await captureScene('live-dec25-window-page1', { checkStatus: '', applyTime1: '2026-12-01 00:00:00', applyTime2: '2026-12-26 00:00:00' }, 1, '03-suspicious-wide-window-page1.png');

  summary.apiCallsTail = apiCalls.slice(-8);
  fs.writeFileSync(path.join(EVID, 'ui-verify-result.json'), JSON.stringify(summary, null, 2), 'utf-8');
  await browser.close();

  for (const s of summary.scenes) {
    console.log('=== ' + s.name + ' vmPage=' + s.vmPage + ' total=' + s.vmTotal + ' rows=' + s.vmListLen + ' domRows=' + s.domRowCount);
    console.log(s.domFirstRowsText.slice(0, 3).map(r => r.join(' | ')).join('\n'));
  }
  console.log('consoleErrors:', summary.consoleErrors.length);
})();
