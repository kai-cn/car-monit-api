const { chromium } = require('playwright-core');
const fs = require('fs');
const { execSync } = require('child_process');
const path = require('path');

(async () => {
  const shotDir = process.argv[2];
  const plate = process.argv[3] || '浙FFBN8N';
  fs.mkdirSync(shotDir, { recursive: true });
  const browser = await chromium.launch({ executablePath: 'C:/Program Files/Google/Chrome/Application/chrome.exe', headless: true, args: ['--no-sandbox'] });
  const ctx = await browser.newContext({ viewport: { width: 1600, height: 900 } });
  const page = await ctx.newPage();
  const summary = { login: {}, index: {}, bigScreen: {}, routeinfo: {}, consoleErrors: [], tileStats: {} };
  page.on('console', m => { if (m.type() === 'error') summary.consoleErrors.push(m.text().slice(0, 200)); });
  page.on('pageerror', e => summary.consoleErrors.push('PAGEERROR ' + String(e).slice(0, 200)));

  let captcha = null;
  page.on('response', async r => {
    const u = r.url();
    if (u.includes('/captchaImage')) {
      try { captcha = await r.json(); } catch (e) {}
    }
    if (u.includes('arcgisonline.com')) {
      const k = r.status() === 200 ? 'ok' : 'fail';
      summary.tileStats[k] = (summary.tileStats[k] || 0) + 1;
    }
  });

  // 1) 登录页 -> UI 登录（验证码从 Redis 读取）
  await page.goto('http://localhost:8080/login', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(2500);
  if (!captcha) throw new Error('captcha not captured');
  const uuid = captcha.uuid;
  const code = execSync('wsl.exe -e docker exec redis-single redis-cli --raw GET captcha_codes:' + uuid).toString().replace(/[\r\n"]/g, '').trim();
  summary.login.captchaUuid = uuid;
  summary.login.captchaCode = code;
  await page.locator('input[placeholder="账号"]').fill('admin');
  await page.locator('input[placeholder="密码"]').fill('Admin@2025-');
  await page.locator('input[placeholder="验证码"]').fill(code);
  await page.locator('button:has-text("登 录")').click();
  await page.waitForTimeout(5000);
  summary.login.urlAfterLogin = page.url();
  summary.login.cookieTokenPresent = !!(await ctx.cookies()).find(c => c.name === 'xmgl-zbgl-token');
  await page.screenshot({ path: path.join(shotDir, '01-login-to-index.png') });

  // 2) 首页菜单 + 路段下拉
  const sidebarText = (await page.locator('.sidebar-container').innerText().catch(() => '')).replace(/\s+/g, ' ').trim();
  summary.index.sidebarText = sidebarText;
  summary.index.sidebarMenuCount = await page.locator('.sidebar-container .el-menu-item, .sidebar-container .el-submenu').count();
  const selects = page.locator('.searchBox .el-select');
  summary.index.searchSelectCount = await selects.count();
  if (summary.index.searchSelectCount > 0) {
    await selects.first().click();
    await page.waitForTimeout(1000);
    summary.index.sectionOptionCount = await page.locator('.el-select-dropdown:visible .el-select-dropdown__item').count();
    summary.index.sectionOptionsSample = await page.locator('.el-select-dropdown:visible .el-select-dropdown__item').allInnerTexts().then(a => a.slice(0, 5));
    await page.screenshot({ path: path.join(shotDir, '02-index-menu-dropdown.png') });
    await page.keyboard.press('Escape');
  }
  await page.waitForTimeout(1500);
  await page.screenshot({ path: path.join(shotDir, '03-index-map.png') });

  // 3) 大屏地图
  await page.goto('http://localhost:8080/bigScreen', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(6000);
  summary.bigScreen.url = page.url();
  summary.bigScreen.canvasCount = await page.locator('canvas').count();
  summary.bigScreen.mapBoxVisible = await page.locator('#boxMap, .city-map').first().isVisible().catch(() => false);
  await page.screenshot({ path: path.join(shotDir, '04-bigscreen-map.png') });

  // 4) 车辆历史轨迹（实时 produce 新造车牌）
  await page.goto('http://localhost:8080/car/routeinfo', { waitUntil: 'domcontentloaded', timeout: 60000 });
  await page.waitForTimeout(3000);
  await page.locator('input[placeholder="请输入车辆"]').first().fill(plate);
  await page.getByRole('button', { name: '搜索' }).first().click();
  await page.waitForTimeout(2500);
  const items = page.locator('.markers_list');
  summary.routeinfo.itemCount = await items.count();
  if (summary.routeinfo.itemCount > 0) {
    await items.first().click();
    await page.waitForTimeout(5000);
  }
  summary.routeinfo.canvasCount = await page.locator('canvas').count();
  summary.routeinfo.leftListText = (await page.locator('.markers_list').first().innerText().catch(() => '')).replace(/\s+/g, ' ').trim();
  summary.routeinfo.summaryText = (await page.locator('body').innerText()).replace(/\s+/g, ' ').match(/汇总[\s\S]{0,120}/)?.[0] || '';
  await page.screenshot({ path: path.join(shotDir, '05-routeinfo-trajectory.png') });

  console.log(JSON.stringify(summary, null, 2));
  await browser.close();
})().catch(e => { console.error('FATAL', e); process.exit(1); });
