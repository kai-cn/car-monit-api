const { chromium } = require('C:/Users/abelz/AppData/Local/Temp/pw-tools/node_modules/playwright-core');
const fs = require('fs');
const { execSync } = require('child_process');
const path = require('path');

const EVID = path.resolve(__dirname, '..');
const SHOTS = path.join(EVID, 'screenshots');
const PLATE = process.argv[2] || '浙FFBN8N';

(async () => {
  fs.mkdirSync(SHOTS, { recursive: true });
  const browser = await chromium.launch({
    executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe',
    headless: true,
    args: ['--no-sandbox'],
  });
  const ctx = await browser.newContext({ viewport: { width: 1600, height: 900 } });
  const page = await ctx.newPage();
  const summary = { login: {}, suspiciousList: {}, routeinfo: {}, bigScreen: {}, consoleErrors: [] };
  page.on('pageerror', e => summary.consoleErrors.push('PAGEERROR ' + String(e).slice(0, 200)));

  let captcha = null;
  page.on('response', async r => {
    const u = r.url();
    try {
      if (u.includes('/captchaImage')) captcha = await r.json();
      if (u.includes('/manager/suspicious/list')) {
        const j = await r.json();
        summary.suspiciousList.responses = summary.suspiciousList.responses || [];
        summary.suspiciousList.responses.push({
          url: decodeURIComponent(r.url()),
          code: j.code,
          total: j.total,
          rowsCount: (j.rows || []).length,
          plates: (j.rows || []).slice(0, 10).map(x => x.carNo),
          firstRowGantry: (j.rows || [])[0] && (j.rows || [])[0].gantrytStation,
        });
      }
      if (u.includes('/manager/cartrackinfo/changeTrailInfo')) {
        const j = await r.json();
        const tl = (j.data && j.data.trailList) || [];
        summary.routeinfo.changeTrailInfoApi = {
          code: j.code,
          trailListCount: tl.length,
          fakeDevNames: tl.filter(p => /gantrycapture/i.test(String(p.devName || '')) || /gantrycapture/i.test(String(p.locationCode || ''))).map(p => p.devName),
          blankDevNameCount: tl.filter(p => !p.devName).length,
          sampleDevNames: tl.slice(0, 12).map(p => p.devName),
        };
      }
      if (u.includes('/manager/bigScreen/carWarning')) {
        const j = await r.json();
        summary.bigScreen.api = {
          code: j.code,
          count: (j.data || []).length,
          sample: (j.data || []).slice(0, 5).map(x => ({ carNo: x.carNo, gantrytStation: x.gantrytStation, gantryTime: x.gantryTime })),
        };
      }
    } catch (e) {}
  });

  // 1) 登录
  await page.goto('http://localhost:8080/login', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(2500);
  if (!captcha) throw new Error('captcha not captured');
  const code = execSync('wsl.exe -e docker exec redis-single redis-cli --raw GET captcha_codes:' + captcha.uuid).toString().replace(/[\r\n"]/g, '').trim();
  await page.locator('input[placeholder="账号"]').fill('admin');
  await page.locator('input[placeholder="密码"]').fill('Admin@2025-');
  await page.locator('input[placeholder="验证码"]').fill(code);
  await page.locator('button:has-text("登 录")').click();
  await page.waitForURL(u => !u.pathname.includes('/login'), { timeout: 60000 });
  summary.login.ok = true;
  await page.waitForTimeout(2000);

  // 2) 可疑车辆列表 /check/suspicious（先记录默认昨日窗口，再把通行时间放宽到 2026-12-22~2026-12-26）
  await page.goto('http://localhost:8080/check/suspicious', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(6000);
  summary.suspiciousList.defaultWindowDom = await page.evaluate(() => {
    const all = Array.from(document.querySelectorAll('*'));
    let vm = null;
    for (const el of all) {
      if (el.__vue__ && el.__vue__.queryParams && typeof el.__vue__.queryParams.applyTime1 !== 'undefined' && el.__vue__.fetchList) {
        vm = el.__vue__;
        break;
      }
    }
    if (!vm) return { vmFound: false };
    return {
      vmFound: true,
      applyTime1: vm.queryParams.applyTime1,
      applyTime2: vm.queryParams.applyTime2,
      checkStatus: vm.queryParams.checkStatus,
      fetchListTotal: vm.fetchList.total,
      fetchListRows: (vm.fetchList.list || []).length,
    };
  });
  await page.evaluate(() => {
    const all = Array.from(document.querySelectorAll('*'));
    for (const el of all) {
      const vm = el.__vue__;
      if (vm && vm.queryParams && typeof vm.queryParams.applyTime1 !== 'undefined' && vm.fetchList) {
        vm.queryParams.applyTime1 = '2026-12-22 00:00:00';
        vm.queryParams.applyTime2 = '2026-12-26 00:00:00';
        vm.doQuery();
        return;
      }
    }
  });
  await page.waitForTimeout(5000);
  summary.suspiciousList.dom = await page.evaluate(() => {
    const rows = Array.from(document.querySelectorAll('.el-table__row'));
    const all = Array.from(document.querySelectorAll('*'));
    let vm = null;
    for (const el of all) {
      if (el.__vue__ && el.__vue__.queryParams && typeof el.__vue__.queryParams.applyTime1 !== 'undefined' && el.__vue__.fetchList) {
        vm = el.__vue__;
        break;
      }
    }
    return {
      elTableRowCount: rows.length,
      firstRowsText: rows.slice(0, 4).map(r => r.innerText.replace(/\s+/g, ' ').trim()),
      vmTotal: vm ? vm.fetchList.total : null,
      vmListCount: vm ? (vm.fetchList.list || []).length : null,
      vmFirstPlates: vm ? (vm.fetchList.list || []).slice(0, 10).map(r => r.carNo) : [],
      bodyHasGantrycapture: document.body.innerText.includes('gantrycapture'),
    };
  });
  await page.screenshot({ path: path.join(SHOTS, '08-suspicious-list.png'), fullPage: false });

  // 3) 车辆历史轨迹 /car/routeinfo 搜浙FFBN8N并点击轨迹触发 changeTrailInfo
  await page.goto('http://localhost:8080/car/routeinfo', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(4000);
  const plateInput = page.locator('input[placeholder="请输入车辆"]');
  await plateInput.fill(PLATE);
  await page.locator('button:has-text("搜索")').first().click();
  await page.waitForTimeout(5000);
  const itemCount = await page.locator('.markers_list').count();
  summary.routeinfo.historyItemCount = itemCount;
  if (itemCount > 0) {
    await page.locator('.markers_list').first().click();
    await page.waitForTimeout(6000);
  }
  summary.routeinfo.dom = await page.evaluate(() => {
    // 找到 markers.vue 组件实例，读取渲染到地图上的点位 olMapMarkers
    const all = Array.from(document.querySelectorAll('*'));
    let vm = null;
    for (const el of all) {
      if (el.__vue__ && Array.isArray(el.__vue__.olMapMarkers) && el.__vue__.olMapMarkers.length > 0) {
        vm = el.__vue__;
        break;
      }
    }
    const pts = vm ? vm.olMapMarkers : [];
    return {
      olMapMarkersCount: pts.length,
      olMapMarkersDevNames: pts.slice(0, 15).map(p => p.devName),
      olMapMarkersFakeCount: pts.filter(p => /gantrycapture/i.test(String(p.devName || '')) || /gantrycapture/i.test(String(p.devCode || ''))).length,
      bodyTextHasGantrycapture: document.body.innerText.includes('gantrycapture'),
    };
  });
  await page.screenshot({ path: path.join(SHOTS, '09-routeinfo-changeTrailInfo-ui.png'), fullPage: false });

  // 4) 大屏 /bigScreen 预警面板
  await page.goto('http://localhost:8080/bigScreen', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(12000);
  summary.bigScreen.dom = await page.evaluate(() => {
    // 定位「重点关注车辆预警」所在容器，只统计该面板的行
    let panel = null;
    for (const el of Array.from(document.querySelectorAll('*'))) {
      if (el.children.length === 0 && el.textContent.trim() === '重点关注车辆预警') {
        panel = el.closest('.container') || el.parentElement.parentElement.parentElement;
        break;
      }
    }
    const items = Array.from((panel || document).querySelectorAll('.enterprise-list .list-item'));
    return {
      panelFound: !!panel,
      renderedWarningItems: items.length,
      firstItemsText: items.slice(0, 5).map(el => el.innerText.replace(/\s+/g, ' ').trim()),
      emptyPlaceholderVisible: !!panel && items.length === 0,
    };
  });
  await page.screenshot({ path: path.join(SHOTS, '10-bigscreen-carWarning-ui.png'), fullPage: false });

  fs.writeFileSync(path.join(EVID, 'ui-verify-latest.json'), JSON.stringify(summary, null, 2), 'utf8');
  console.log(JSON.stringify(summary, null, 2));
  await browser.close();
})().catch(e => { console.error(e); process.exit(1); });
