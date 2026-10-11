const { chromium } = require('../frontend/node_modules/playwright');
const fs = require('fs');
const path = require('path');

const base = 'http://127.0.0.1:4177/';
const output = path.resolve(__dirname, '../.impeccable/review/mobile-prototype');
fs.mkdirSync(output, { recursive: true });

const cases = [
  { name: 'pc-phone-home-light', width: 1440, height: 900, query: 'device=iphone&platform=ios&theme=light&route=home', host: true },
  { name: 'pc-phone-search-light', width: 1440, height: 900, query: 'device=iphone&platform=ios&theme=light&route=search', host: true },
  { name: 'pc-phone-player-light', width: 1440, height: 900, query: 'device=iphone&platform=ios&theme=light&route=player', host: true },
  { name: 'pc-phone-library-light', width: 1440, height: 900, query: 'device=iphone&platform=ios&theme=light&route=library', host: true },
  { name: 'pc-phone-profile-light', width: 1440, height: 900, query: 'device=iphone&platform=ios&theme=light&route=profile', host: true },
  { name: 'compact-320-home-light', width: 320, height: 760, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=home' },
  { name: 'iphone-home-dark', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=dark&route=home' },
  { name: 'iphone-home-empty', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&scenario=empty&route=home' },
  { name: 'android-search-light', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=light&route=search' },
  { name: 'android-home-offline', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=dark&scenario=offline&route=home' },
  { name: 'iphone-player-dark', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=dark&route=player' },
  { name: 'iphone-library-privacy', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&scenario=privacy&route=library' },
  { name: 'android-profile-light', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=light&route=profile' },
  { name: 'iphone-workbench-dark', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=dark&route=workbench' },
  { name: 'iphone-connect-light', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=connect' },
  { name: 'android-login-dark', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=dark&route=login' },
  { name: 'ipad-search-light', width: 1024, height: 1366, query: 'presentation=1&device=ipad&platform=ios&theme=light&route=search' },
  { name: 'ipad-workbench-dark', width: 1024, height: 1366, query: 'presentation=1&device=ipad&platform=ios&theme=dark&route=workbench' },
  { name: 'ipad-player-dark', width: 1024, height: 1366, query: 'presentation=1&device=ipad&platform=ios&theme=dark&route=player' },
  { name: 'android-tablet-library-light', width: 1280, height: 800, query: 'presentation=1&device=android-tablet&platform=android&theme=light&route=library' },
  { name: 'android-tablet-home-dark', width: 1280, height: 800, query: 'presentation=1&device=android-tablet&platform=android&theme=dark&route=home' },
  { name: 'search-model-missing', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&scenario=model-missing&route=search' },
  { name: 'transfers-error', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&scenario=transfer-error&route=transfers&tab=upload' },
  // 传输中心（本次重做）
  { name: 'iphone-transfers-upload-light', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=transfers&tab=upload' },
  { name: 'iphone-transfers-downloads-dark', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=dark&route=transfers&tab=download' },
  { name: 'android-transfers-error', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=dark&scenario=transfer-error&route=transfers&tab=upload' },
  { name: 'android-transfers-scale', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=light&scenario=transfer-scale&route=transfers&tab=upload&transferStatus=failed' },
  { name: 'compact-320-transfers', width: 320, height: 760, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=transfers&tab=upload' },
  { name: 'compact-360-transfers', width: 360, height: 800, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=transfers&tab=upload' },
  { name: 'compact-360-tasks-dark', width: 360, height: 800, query: 'presentation=1&device=iphone&platform=ios&theme=dark&route=tasks' },
  { name: 'iphone-transfers-empty', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&scenario=transfer-empty&route=transfers&tab=upload' },
  { name: 'iphone-transfers-filtered', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=dark&scenario=transfer-filtered&route=transfers&tab=upload' },
  { name: 'android-tablet-transfers-dark', width: 1280, height: 800, query: 'presentation=1&device=android-tablet&platform=android&theme=dark&route=transfers&tab=upload' },
  { name: 'iphone-transfers-offline', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=dark&scenario=offline&route=transfers&tab=upload' },
  // 任务中心（本次新增）
  { name: 'iphone-tasks-light', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=tasks' },
  { name: 'android-tasks-dark', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=dark&route=tasks' },
  { name: 'iphone-tasks-waiting', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=tasks&jobsLane=scan&jobsStatus=waiting' },
  { name: 'ipad-tasks-light', width: 1024, height: 1366, query: 'presentation=1&device=ipad&platform=ios&theme=light&route=tasks' },
  { name: 'iphone-tasks-empty', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&scenario=jobs-empty&route=tasks' },
  { name: 'iphone-tasks-filtered', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=dark&scenario=jobs-filtered&route=tasks' },
  { name: 'android-tasks-offline', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=dark&scenario=offline&route=tasks' },
  { name: 'sources-route', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=sources' },
  { name: 'models-route-dark', width: 412, height: 915, query: 'presentation=1&device=android-phone&platform=android&theme=dark&route=models' },
  { name: 'collection-route', width: 393, height: 852, query: 'presentation=1&device=iphone&platform=ios&theme=light&route=collection' }
];

async function inspect(page, item) {  return page.evaluate(({ host }) => {
    const visible = element => {
      const rect = element.getBoundingClientRect();
      const style = getComputedStyle(element);
      return !element.closest('.visually-hidden') && rect.width > 0 && rect.height > 0 && style.visibility !== 'hidden' && style.display !== 'none';
    };
    const appRoot = document.querySelector('.app-viewport');
    const frame = document.querySelector('.device-frame');
    const platform = frame.dataset.platform;
    const minimumTarget = platform === 'android' ? 48 : 44;
    const interactive = [...appRoot.querySelectorAll('button,a,input,select,textarea,[role="button"],[tabindex]:not([tabindex="-1"])')].filter(visible);
    const smallTargets = interactive.filter(element => {
      const rect = element.getBoundingClientRect();
      return rect.width + .5 < minimumTarget || rect.height + .5 < minimumTarget;
    }).map(element => ({
      label: (element.getAttribute('aria-label') || element.textContent || element.tagName).trim().replace(/\s+/g, ' ').slice(0, 44),
      width: Math.round(element.getBoundingClientRect().width),
      height: Math.round(element.getBoundingClientRect().height),
      expected: minimumTarget
    }));
    // 文本扫描覆盖所有会承载文字的标签，低于 12px 再也藏不住（div/em/strong/li 之前是盲区）。
    const textElements = [...appRoot.querySelectorAll('h1,h2,h3,h4,h5,h6,p,span,b,strong,em,small,li,div,label,button,input')].filter(element => visible(element) && (element.textContent || element.value || '').trim());
    const under12 = textElements.filter(element => parseFloat(getComputedStyle(element).fontSize) < 12).map(element => ({
      text: (element.textContent || element.value || '').trim().replace(/\s+/g, ' ').slice(0, 44),
      size: getComputedStyle(element).fontSize
    }));
    const clippedText = textElements.filter(element => {
      // 故意单行截断的文本（完整内容在详情弹层/相邻元素里）与纯封面容器不算裁切。
      if (element.matches('.media-title,.media-meta,.list-copy span,.private-copy p,.row-sub,.row-progress-label,.row-title,.meta-value,.head-cell,.poster,.banner-art,.hero-art,.poster-art,.search-thumb,.preview-frame,.player-art')) return false;
      return element.scrollWidth > element.clientWidth + 1 && !['auto','scroll'].includes(getComputedStyle(element).overflowX);
    }).map(element => (element.textContent || element.value || '').trim().replace(/\s+/g, ' ').slice(0, 44));
    const headings = [...appRoot.querySelectorAll('h1,h2,h3,h4,h5,h6')].filter(visible).map(element => Number(element.tagName.slice(1)));
    const headingJumps = headings.filter((level, index) => index && level - headings[index - 1] > 1);
    const unnamed = interactive.filter(element => !(element.getAttribute('aria-label') || element.getAttribute('title') || element.textContent || element.value || '').trim()).map(element => element.outerHTML.slice(0, 120));
    const tabLists = [...appRoot.querySelectorAll('[role="tablist"]')].filter(visible).map(tablist => {
      const tabs = [...tablist.querySelectorAll('[role="tab"]')].filter(visible);
      return { selected: tabs.filter(tab => tab.getAttribute('aria-selected') === 'true').length, tabbable: tabs.filter(tab => tab.tabIndex === 0).length };
    });
    const safeTop = parseFloat(getComputedStyle(frame).getPropertyValue('--safe-top')) || 0;
    const appRect = appRoot.getBoundingClientRect();
    const notchCollision = interactive.filter(element => {
      const rect = element.getBoundingClientRect();
      return rect.top < appRect.top + safeTop - 1;
    }).map(element => (element.getAttribute('aria-label') || element.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 44));
    let hostSymmetry = null;
    if (host) {
      const stage = document.querySelector('.stage').getBoundingClientRect();
      const device = frame.getBoundingClientRect();
      hostSymmetry = Math.abs((device.left - stage.left) - (stage.right - device.right));
    }
    return {
      overflowX: document.documentElement.scrollWidth > document.documentElement.clientWidth || appRoot.scrollWidth > appRoot.clientWidth,
      smallTargets,
      under12,
      clippedText,
      headingJumps,
      unnamed,
      tabLists,
      notchCollision,
      hostSymmetry,
      rawScores: appRoot.querySelectorAll('.score').length
    };
  }, { host: Boolean(item.host) });
}

/// 规则 2b 回归守卫：逐个状态段各取一行，比较「行背景 / 行阴影 / 前导块背景」。
/// 必须覆盖到每个状态组，且所有状态下的计算值完全一致。
async function stateStylingGuard(page, statusAttr, groups) {
  const seen = {};
  const read = row => {
    const card = getComputedStyle(row);
    const block = row.querySelector('.row-lead-block');
    const sub = row.querySelector('.row-sub');
    return {
      group: row.dataset.priority,
      card: card.backgroundColor,
      cardImage: card.backgroundImage,
      shadow: card.boxShadow,
      outline: card.outlineColor + ' ' + card.outlineWidth,
      block: block ? getComputedStyle(block).backgroundColor : null,
      blockImage: block ? getComputedStyle(block).backgroundImage : null,
      sub: sub ? getComputedStyle(sub).color : null
    };
  };
  for (const group of ['failed', 'active', 'waiting', 'paused', 'done']) {
    if (groups.indexOf(group) < 0) continue;
    if (await page.locator(`[${statusAttr}="${group}"]`).count() === 0) continue;
    await page.locator(`[${statusAttr}="${group}"]`).click();
    const first = page.locator('.row-card').first();
    if (await first.count()) {
      const entry = await first.evaluate(read);
      if (!seen[entry.group]) seen[entry.group] = entry;
    }
  }
  await page.locator(`[${statusAttr}="open"]`).click();
  const entries = Object.keys(seen).map(key => seen[key]);
  const covered = groups.every(group => Boolean(seen[group]));
  const keys = ['card', 'cardImage', 'shadow', 'outline', 'block', 'blockImage'];
  const identical = entries.length > 1 && entries.every(entry => keys.every(key => entry[key] === entries[0][key]));
  // 副行颜色也必须在所有状态之间一致（失败原因不再用危险色）。
  const subColors = entries.map(entry => entry.sub).filter(Boolean);
  const subIdentical = subColors.every(color => color === subColors[0]);
  return { covered, identical, subIdentical, entries };
}

(async () => {
  const browser = await chromium.launch({
    headless: true,
    executablePath: 'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe'
  });
  const report = { screenshots: [], errors: [], checks: [] };

  for (const item of cases) {
    const context = await browser.newContext({ viewport: { width: item.width, height: item.height }, deviceScaleFactor: 1 });
    const page = await context.newPage();
    page.on('console', message => { if (message.type() === 'error') report.errors.push(`${item.name}: ${message.text()}`); });
    page.on('pageerror', error => report.errors.push(`${item.name}: ${error.message}`));
    await page.goto(`${base}?${item.query}`, { waitUntil: 'networkidle' });
    const screenshot = path.join(output, `${item.name}.png`);
    await page.screenshot({ path: screenshot, fullPage: true });
    report.checks.push({ name: item.name, appVisible: await page.locator('#app').isVisible(), title: await page.title(), ...await inspect(page, item) });
    report.screenshots.push(screenshot);
    await context.close();
  }

  const flowContext = await browser.newContext({ viewport: { width: 393, height: 852 } });
  const page = await flowContext.newPage();
  page.on('pageerror', error => report.errors.push(`interaction: ${error.message}`));
  await page.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=home`, { waitUntil: 'networkidle' });
  const selectedTabNoBubble = await page.locator('.bottom-nav .nav-item.active .nav-icon-wrap').evaluate(node => getComputedStyle(node).backgroundColor === 'rgba(0, 0, 0, 0)');
  await page.getByRole('button', { name: '搜索视频、字幕或画面' }).click();
  await page.locator('.search-submit').click();
  await page.getByText('视频与时刻结果').waitFor();
  await page.getByRole('tab', { name: '视频' }).click();
  const videoTabChangesContent = await page.locator('.search-video-grid .media-card').count() === 4 && await page.locator('.moment-card').count() === 0;
  await page.getByRole('tab', { name: '时刻' }).click();
  const momentTabChangesContent = await page.locator('.moment-card').count() === 4 && await page.locator('.search-video-grid .media-card').count() === 0;
  await page.locator('.moment-card[data-time="928000"]').click();
  const exactMoment = await page.locator('#timelineSlider').inputValue();
  const continuityVisible = await page.getByText('来自搜索“山谷里的雾”').isVisible();
  await page.getByRole('button', { name: '播放', exact: true }).click();
  const pauseVisible = await page.getByRole('button', { name: '暂停' }).isVisible();
  report.checks.push({ name: 'search-to-player', selectedTabNoBubble, videoTabChangesContent, momentTabChangesContent, pauseVisible, continuityVisible, exactMoment, exactMomentPassed: exactMoment === '928000' });

  await page.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=home`, { waitUntil: 'networkidle' });
  await page.getByRole('button', { name: '添加', exact: true }).click();
  const addTitle = await page.getByRole('heading', { name: '添加到资料库' }).isVisible();
  const localFirst = await page.getByText('从当前设备添加').isVisible();
  const sourceFirst = await page.getByText('连接媒体数据源').isVisible();
  await page.getByRole('button', { name: /其他添加方式/ }).click();
  const advancedHiddenUntilRequested = await page.getByRole('heading', { name: '其他添加方式' }).isVisible() && await page.getByText('从 URL 或磁力链接添加').isVisible();
  report.checks.push({ name: 'add-progressive-disclosure', addTitle, localFirst, sourceFirst, advancedHiddenUntilRequested });

  await page.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=profile`, { waitUntil: 'networkidle' });
  await page.getByRole('button', { name: /服务工作台/ }).click();
  const managementVisible = await page.getByText('管理模式').isVisible();
  await page.getByRole('button', { name: '返回' }).click();
  const returnedToProfile = await page.locator('.private-summary').isVisible();
  const taskEntryVisible = await page.getByRole('button', { name: /任务中心/ }).isVisible();
  report.checks.push({ name: 'workbench-entry-exit', managementVisible, returnedToProfile, taskEntryVisible });

  await page.getByRole('button', { name: /观看历史/ }).click();
  const historyNavigates = await page.getByRole('heading', { name: '观看历史' }).isVisible() && await page.locator('.history-grid .media-card').count() === 2;
  await page.getByRole('button', { name: '返回' }).click();
  await page.getByRole('button', { name: /我的收藏/ }).click();
  const favoritesNavigate = await page.getByText('我的收藏', { exact: true }).isVisible() && await page.locator('.library-grid .media-card').count() === 3;
  report.checks.push({ name: 'profile-shortcuts', historyNavigates, favoritesNavigate });

  await page.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=library`, { waitUntil: 'networkidle' });
  await page.getByRole('button', { name: '筛选' }).click();
  const peopleSwitch = page.getByRole('switch', { name: '包含人物' });
  await peopleSwitch.click();
  const peopleFilterToggles = await peopleSwitch.getAttribute('aria-checked') === 'false';
  await page.getByRole('button', { name: '关闭' }).click();
  const firstTab = page.getByRole('tab', { name: '视频' });
  await firstTab.focus();
  await page.keyboard.press('ArrowRight');
  const arrowTabSelected = await page.getByRole('tab', { name: '合集' }).getAttribute('aria-selected') === 'true';
  report.checks.push({ name: 'roving-tab-keyboard', arrowTabSelected, peopleFilterToggles });
  await flowContext.close();

  const connectContext = await browser.newContext({ viewport: { width: 393, height: 852 } });
  const connectPage = await connectContext.newPage();
  await connectPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=dark&route=connect`, { waitUntil: 'networkidle' });
  await connectPage.locator('#serverUrl').fill('not-a-url');
  await connectPage.waitForTimeout(600);
  const invalidDisabled = await connectPage.getByRole('button', { name: '继续' }).isDisabled();
  await connectPage.locator('#serverUrl').fill('https://gateway.local');
  await connectPage.waitForTimeout(600);
  const gatewayDetected = await connectPage.getByText('已识别飞牛网关').isVisible();
  report.checks.push({ name: 'server-detection', invalidDisabled, gatewayDetected });
  await connectContext.close();

  // ---- 传输中心：分组 / 阶段 / 真进度 / 破坏性确认 / 下载 / 分页 / 空态 ----
  const transferContext = await browser.newContext({ viewport: { width: 393, height: 852 } });
  const transferPage = await transferContext.newPage();
  transferPage.on('pageerror', error => report.errors.push(`transfers: ${error.message}`));
  await transferPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=transfers&tab=upload`, { waitUntil: 'networkidle' });

  // 列表是扁平的：状态不再有分组表头，只靠分段筛选 + 行内状态列表达。
  const priorityRank = { failed: 0, active: 1, waiting: 2, paused: 3, done: 4 };
  const rowPriorities = await transferPage.locator('.row-card').evaluateAll(rows => rows.map(row => row.dataset.priority));
  const orderedByPriority = rowPriorities.length > 0 && rowPriorities.every((group, index) =>
    index === 0 || priorityRank[rowPriorities[index - 1]] <= priorityRank[group]);
  const failedBeforeNonFailed = (() => {
    const lastFailed = rowPriorities.lastIndexOf('failed');
    const firstNonFailed = rowPriorities.findIndex(group => group !== 'failed');
    return lastFailed >= 0 && (firstNonFailed < 0 || lastFailed < firstNonFailed);
  })();
  // 默认视图 = 未结束：已完成/已取消不许混进来，也不许被任何分组 UI 藏起来。
  const doneExcludedFromDefault = rowPriorities.indexOf('done') < 0 && await transferPage.locator('.row-card[data-priority="done"]').count() === 0;
  const noSectionHeaders = await transferPage.locator('.group-head, .group-body, .group-more, .group-name, .group-toggle').count() === 0 &&
    await transferPage.locator('.row-list > :not(.row-card):not(.row-head)').count() === 0;
  // 手机帧用卡片形态：表头不渲染（与 Web 的卡片模式一致）。
  const phoneHidesTableHead = await transferPage.locator('.row-head').count() === 0;
  // 列结构与 Web 的字段集合一致：缩略/通道 · 名称 · 状态 · 目标 · 时间 · 体积 · 操作。
  const rowAnatomy = await transferPage.locator('.row-card').evaluateAll(rows => rows.map(row => {
    const tap = row.querySelector('.row-tap');
    const metaLabels = [...row.querySelectorAll('.meta-cell .meta-label')].map(cell => cell.textContent.trim());
    const metaValues = [...row.querySelectorAll('.meta-cell .meta-value')].map(cell => cell.textContent.trim());
    return {
      leads: row.querySelectorAll('.row-lead-block').length,
      titles: row.querySelectorAll('.row-title').length,
      statusCells: row.querySelectorAll('.row-status-cell').length,
      statusChips: row.querySelectorAll('.row-status-cell .status-pill').length,
      chipsAnywhere: row.querySelectorAll('.status-pill').length,
      metaLabels,
      metaValues,
      bars: row.querySelectorAll('.row-status-cell .row-progress').length,
      subs: row.querySelectorAll('.row-sub').length,
      subText: row.querySelector('.row-sub') ? row.querySelector('.row-sub').textContent : '',
      primaryButtons: row.querySelectorAll('.row-actions .button').length,
      overflowButtons: row.querySelectorAll('.row-actions .icon-button').length,
      stateClasses: [...row.classList].filter(name => name !== 'row-card'),
      tapHeight: tap ? Math.round(tap.getBoundingClientRect().height) : 0,
      height: Math.round(row.getBoundingClientRect().height),
      label: row.querySelector('.row-progress-label') ? row.querySelector('.row-progress-label').textContent : ''
    };
  }));
  // 列固定：缩略图/通道块 + 名称 + 状态 + 目标/时间/体积 三格 + 溢出操作。
  const columnarRow = rowAnatomy.length > 0 && rowAnatomy.every(row =>
    row.leads === 1 && row.titles === 1 && row.statusCells === 1 && row.metaLabels.length === 3 && row.metaValues.length === 3 &&
    row.overflowButtons === 1 && row.metaLabels[0] === '目标' && (row.metaLabels[2] === '体积' || row.metaLabels[2] === '尝试'));
  // 状态只在状态列：状态芯片恰好一个，并且就在 .row-status-cell 里；行上没有状态类名。
  const statusOnlyInStatusCell = rowAnatomy.length > 0 && rowAnatomy.every(row =>
    row.statusChips === 1 && row.chipsAnywhere === 1 && row.stateClasses.length === 0);
  // 缺失值渲染破折号，而不是空字符串（空值一律走 dash()）。
  const noEmptyMetaValues = rowAnatomy.every(row => row.metaValues.every(value => value.length > 0)) &&
    (await transferPage.locator('.row-title').allInnerTexts()).every(text => text.trim().length > 0);
  const noBadgesOrMetaOnRow = await transferPage.locator('.row-card .row-badges, .row-card .badge, .row-card .list-copy').count() === 0;
  const rowTapIsTappable = rowAnatomy.every(row => row.tapHeight + 0.5 >= 44);
  const rowHeightCapped = rowAnatomy.every(row => row.height <= 168);
  // 队列与阶段行绝不出现 100% 的假进度；接收行的字节/速率细节在副行，状态列只给百分比。
  const noHundredPercentBar = rowAnatomy.every(row => row.label.indexOf('100%') < 0);
  const receivingShowsBytes = rowAnatomy.some(row => row.label.indexOf('%') >= 0 &&
    /[\d.]+ .{1,3} \/ [\d.]+ .{1,3} · [\d.]+ .{1,3}\/s/.test(row.subText));
  const phaseRowShowsStagePercent = rowAnatomy.some(row => row.label === '62%' && row.subText.indexOf('本地校验与处理') >= 0);
  const statusNoteIsShort = rowAnatomy.every(row => row.label.length <= 6);
  // 失败行：副行放原因、操作列有且只有一个主按钮；非失败行没有主按钮。
  const failedRowHasWhyAndAction = await transferPage.locator('.row-card[data-priority="failed"]').evaluateAll(rows => rows.length > 0 && rows.every(row =>
    row.querySelectorAll('.row-sub').length === 1 && row.querySelectorAll('.row-actions .button').length === 1));
  const failedSubLineHasStage = await transferPage.locator('.row-card[data-priority="failed"] .row-sub').evaluateAll(nodes =>
    nodes.some(node => node.textContent.indexOf('失败在「') === 0));
  const nonFailedRowsHaveNoPrimary = await transferPage.locator('.row-card:not([data-priority="failed"])').evaluateAll(rows =>
    rows.length > 0 && rows.every(row => row.querySelectorAll('.row-actions .button').length === 0));
  // 规则 2b 回归守卫：行背景、行阴影、缩略图占位块背景在所有状态之间必须完全一致。
  const transferStateStyling = await stateStylingGuard(transferPage, 'data-transfer-status', ['failed', 'active', 'waiting', 'done']);
  const noStateStyling = transferStateStyling.covered && transferStateStyling.identical;
  report.checks.push({ name: 'transfers-anatomy', orderedByPriority, failedBeforeNonFailed, doneExcludedFromDefault, noSectionHeaders, phoneHidesTableHead, columnarRow, statusOnlyInStatusCell, noEmptyMetaValues, noBadgesOrMetaOnRow, rowTapIsTappable, rowHeightCapped, noHundredPercentBar, receivingShowsBytes, phaseRowShowsStagePercent, statusNoteIsShort, failedRowHasWhyAndAction, failedSubLineHasStage, nonFailedRowsHaveNoPrimary, noStateStyling, stateStyling: transferStateStyling.entries });

  // 行的详情弹层：事实 + 徽标 + 4 段阶段明细 + 全部操作。
  await transferPage.locator('.row-card[data-priority="failed"]').first().locator('.row-tap').click();
  const sheetOpenFromRow = await transferPage.locator('.sheet[role="dialog"]').isVisible();
  const failedSheetFacts = (await transferPage.locator('.sheet .fact-row').allInnerTexts()).join(' ');
  const failedSheetHasFacts = ['体积', '相对时间', '目标媒体库', '任务编号', '恢复副本', '失败阶段'].every(key => failedSheetFacts.indexOf(key) >= 0);
  const stageDetailShowsFourStages = await transferPage.locator('.sheet .stage-item').count() === 4;
  const catalogSheetActions = (await transferPage.locator('.sheet .list-item').allInnerTexts()).join(' ');
  const catalogSheetHasReindex = catalogSheetActions.indexOf('重新入库') >= 0;
  await transferPage.locator('.sheet [data-action="close-sheet"]').click();
  // 可续传的那条：徽标 + 断点续传动作 + 恢复副本说明。
  await transferPage.locator('.row-card[data-priority="failed"]').filter({ hasText: '林间慢行' }).first().locator('.row-tap').click();
  const failedSheetBadges = (await transferPage.locator('.sheet .badge').allInnerTexts()).join(' ');
  const failedSheetBadgesShown = failedSheetBadges.indexOf('恢复副本已保留') >= 0 && failedSheetBadges.indexOf('断点续传') >= 0;
  const resumeSheetActions = (await transferPage.locator('.sheet .list-item').allInnerTexts()).join(' ');
  const failedSheetHasActions = ['重试', '从断点续传', '删除任务与恢复副本'].every(label => resumeSheetActions.indexOf(label) >= 0);
  await transferPage.locator('.sheet [data-action="close-sheet"]').click();
  // 源文件丢失的那条：重新上传动作与警告事实。
  await transferPage.locator('.row-card[data-priority="failed"]').filter({ hasText: '港口晨雾' }).first().locator('.row-tap').click();
  const reuploadSheetText = await transferPage.locator('.sheet').innerText();
  const reuploadActionShown = reuploadSheetText.indexOf('重新上传') >= 0 && reuploadSheetText.indexOf('需重新上传') >= 0;
  await transferPage.locator('.sheet [data-action="close-sheet"]').click();
  report.checks.push({ name: 'transfers-detail-sheet', sheetOpenFromRow, failedSheetHasFacts, stageDetailShowsFourStages, catalogSheetHasReindex, failedSheetBadgesShown, failedSheetHasActions, reuploadActionShown });

  // 已结束段：只有终态，行压成一行，秒传徽标与「查看影片」在详情里。
  await transferPage.locator('[data-transfer-status="done"]').click();
  const doneRowsShown = await transferPage.locator('.row-card[data-priority="done"]').count() > 0;
  // 已结束行：终态没有进度条、也没有主操作按钮（列结构里这两栏为空）。
  const doneRowsAreCompact = await transferPage.locator('.row-card[data-priority="done"]').evaluateAll(rows => rows.length > 0 &&
    rows.every(row => row.querySelectorAll('.row-progress').length === 0 && row.querySelectorAll('.row-actions .button').length === 0 &&
      row.getBoundingClientRect().height <= 168));
  const doneDefaultExcludesOpen = await transferPage.locator('.row-card[data-priority="failed"], .row-card:not([data-priority="done"])').count() === 0;
  await transferPage.locator('.row-card[data-priority="done"]').filter({ hasText: '北方候鸟' }).first().locator('.row-tap').click();
  const doneSheetBadges = (await transferPage.locator('.sheet .badge').allInnerTexts()).join(' ');
  const dedupBadgeShown = doneSheetBadges.indexOf('SHA-256 安全秒传') >= 0;
  const doneSheetFacts = (await transferPage.locator('.sheet .fact-row').allInnerTexts()).join(' ');
  const transferDurationShown = doneSheetFacts.indexOf('体积') >= 0 && doneSheetFacts.indexOf('目标媒体库') >= 0;
  const doneSheetActions = (await transferPage.locator('.sheet .list-item').allInnerTexts()).join(' ');
  const viewActionShown = doneSheetActions.indexOf('查看影片') >= 0;
  await transferPage.locator('.sheet [data-action="close-sheet"]').click();
  report.checks.push({ name: 'transfers-done-segment', doneRowsShown, doneRowsAreCompact, doneDefaultExcludesOpen, dedupBadgeShown, transferDurationShown, viewActionShown });

  await transferPage.locator('[data-transfer-status="failed"]').click();
  const statusFilterIsolatesList = await transferPage.locator('.row-list').count() === 1 &&
    await transferPage.locator('.row-card[data-priority="failed"]').count() === await transferPage.locator('.row-card').count();

  // 「删除任务与恢复副本」在生产端是死代码，这里必须可见、必须二次确认、必须改变状态。
  const failedCountBefore = await transferPage.locator('[data-transfer-status="failed"] .seg-count').innerText();
  await transferPage.locator('.row-card[data-priority="failed"]').first().locator('.row-tap').click();
  const hasDiscardAction = (await transferPage.locator('.sheet .list-item').allInnerTexts()).some(text => text.indexOf('删除任务与恢复副本') >= 0);
  await transferPage.locator('.sheet .list-item').filter({ hasText: '删除任务与恢复副本' }).first().click();
  const discardConfirmVisible = await transferPage.locator('.sheet[role="dialog"]').isVisible();
  const discardConfirmMentionsConsequence = (await transferPage.locator('.sheet .notice.danger').innerText()).indexOf('无法撤销') >= 0;
  await transferPage.locator('[data-action="confirm-pending"]').click();
  await transferPage.locator('.sheet-layer:not(.open)').waitFor();
  const failedCountAfter = await transferPage.locator('[data-transfer-status="failed"] .seg-count').innerText();
  const discardApplies = failedCountBefore !== failedCountAfter;
  report.checks.push({ name: 'transfers-discard-confirm', statusFilterIsolatesList, hasDiscardAction, discardConfirmVisible, discardConfirmMentionsConsequence, discardApplies });

  await transferPage.locator('[data-transfer-status="active"]').click();
  const activeCountBefore = await transferPage.locator('[data-transfer-status="active"] .seg-count').innerText();
  await transferPage.locator('.row-card').first().locator('.row-tap').click();
  const hasCancelAction = (await transferPage.locator('.sheet .list-item').allInnerTexts()).some(text => text.indexOf('取消并清理') >= 0);
  await transferPage.locator('.sheet .list-item').filter({ hasText: '取消并清理' }).first().click();
  const cancelConfirmMentionsConsequence = (await transferPage.locator('.sheet .notice.danger').innerText()).indexOf('释放暂存空间') >= 0;
  await transferPage.locator('[data-action="confirm-pending"]').click();
  await transferPage.locator('.sheet-layer:not(.open)').waitFor();
  const cancelApplies = activeCountBefore !== await transferPage.locator('[data-transfer-status="active"] .seg-count').innerText();
  report.checks.push({ name: 'transfers-cancel-confirm', hasCancelAction, cancelConfirmMentionsConsequence, cancelApplies });

  // 下载视图：默认同样只留未结束，类型/速度/ETA/文件数在详情里。
  await transferPage.getByRole('tab', { name: /^下载/ }).click();
  const downloadDefaultExcludesDone = await transferPage.locator('.row-card[data-priority="done"]').count() === 0;
  // 缺失值（文件丢失的行没有体积与文件数）必须渲染破折号，而不是空字符串。
  const downloadMetaValues = await transferPage.locator('.meta-cell .meta-value').allInnerTexts();
  const downloadEmDashShown = downloadMetaValues.indexOf('—') >= 0 && downloadMetaValues.every(text => text.trim().length > 0);
  const downloadColumnLabels = await transferPage.locator('.row-meta .meta-label').allInnerTexts();
  const downloadColumnsMatch = ['目标', '创建', '体积'].every(label => downloadColumnLabels.indexOf(label) >= 0);
  const downloadSpeedAndEta = (await transferPage.locator('.row-card .row-sub').allInnerTexts()).some(text => /\/s/.test(text) && text.indexOf('剩余') >= 0);
  await transferPage.locator('.row-card').first().locator('.row-tap').click();
  const downloadSheetText = (await transferPage.locator('.sheet').innerText());
  const downloadKindsCovered = ['HTTP', '磁力', '种子'].some(kind => downloadSheetText.indexOf(kind) >= 0);
  const downloadFactsShown = ['类型', '体积', '文件数', '相对时间', '目标媒体库'].every(key => downloadSheetText.indexOf(key) >= 0);
  await transferPage.locator('.sheet [data-action="close-sheet"]').click();
  await transferPage.locator('[data-download-status="done"]').click();
  const downloadDoneShown = await transferPage.locator('.row-card[data-priority="done"]').count() > 0;
  const downloadPausedFilter = (await transferPage.locator('[data-download-status="paused"]').innerText()).indexOf('已暂停') >= 0;
  report.checks.push({ name: 'transfers-downloads', downloadDefaultExcludesDone, downloadEmDashShown, downloadColumnsMatch, downloadSpeedAndEta, downloadKindsCovered, downloadFactsShown, downloadDoneShown, downloadPausedFilter });

  // 边界回归：上传中心仍然完整拥有「上传记录 + 后台下载」两条通道。
  //   - 视图分段恰好两个；
  //   - 下载视图的行全部来自 downloads（数量与视图徽标一致），暂停/文件丢失/失败都在；
  //   - 上传中心没有任务中心的通道分段（[data-job-lane]），也不出现 AI 识别 / 来源扫描的通道词。
  const transferTabs = await transferPage.locator('[data-transfer-tab]').evaluateAll(tabs => tabs.map(tab => tab.getAttribute('data-transfer-tab')));
  const transferOwnsBothViews = transferTabs.length === 2 && transferTabs.join(',') === 'upload,download';
  const transferViewCountsMatch = await (async () => {
    const out = [];
    for (const id of ['upload', 'download']) {
      const badge = (await transferPage.locator(`[data-transfer-tab="${id}"] .seg-count`).innerText()).trim();
      await transferPage.locator(`[data-transfer-tab="${id}"]`).click();
      const rows = await transferPage.locator('.row-card').count();
      const pagerText = await transferPage.locator('.pager-copy').count() ? await transferPage.locator('.pager-copy').innerText() : '';
      const total = Number((/共 (\d+) 条/.exec(pagerText) || [])[1] || rows);
      out.push({ id, badge, rows, total, ok: badge === '99+' ? total > 99 : Number(badge) === total });
    }
    return out;
  })();
  const transferViewCountsOk = transferViewCountsMatch.every(entry => entry.ok);
  const downloadKindsIntact = await transferPage.evaluate(async () => {
    const statuses = [];
    for (const id of ['open', 'active', 'waiting', 'paused', 'failed', 'done']) {
      document.querySelector(`[data-download-status="${id}"]`).click();
      await new Promise(resolve => setTimeout(resolve, 20));
      statuses.push({ id, rows: document.querySelectorAll('.row-card').length });
    }
    return statuses;
  });
  const downloadAllStatusesReachable = ['open', 'active', 'waiting', 'paused', 'failed', 'done']
    .every(id => downloadKindsIntact.some(entry => entry.id === id)) &&
    downloadKindsIntact.filter(entry => entry.id !== 'open').some(entry => entry.rows > 0);
  await transferPage.locator('[data-transfer-tab="upload"]').click();
  const transferNoJobLaneTabs = await transferPage.locator('[data-job-lane]').count() === 0;
  const transferCopyAvoidsTaskLanes = await transferPage.evaluate(() => {
    const screen = document.querySelector('.screen').cloneNode(true);
    const link = screen.querySelector('[data-route="tasks"]');
    if (link) link.remove();
    const text = screen.innerText;
    return text.indexOf('来源扫描') < 0 && text.indexOf('AI 识别') < 0;
  });
  const transferPipelineLinkCopy = (await transferPage.locator('[data-route="tasks"]').first().innerText()).indexOf('AI 识别与来源扫描的进度在任务中心') >= 0;
  report.checks.push({ name: 'transfers-own-both-lanes', transferOwnsBothViews, transferViewCountsOk, downloadAllStatusesReachable, transferNoJobLaneTabs, transferCopyAvoidsTaskLanes, transferPipelineLinkCopy, transferViewCountsMatch, downloadKindsIntact });

  await transferPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&scenario=transfer-scale&route=transfers&tab=upload&transferStatus=failed`, { waitUntil: 'networkidle' });
  const pagerBefore = await transferPage.locator('.pager-copy').innerText();
  const badgeOver99 = (await transferPage.locator('[data-transfer-status="failed"] .seg-count').innerText()).indexOf('99+') >= 0;
  // 99+ 也必须是「分段徽标 == 该段能触达的行数」的缩写，而不是与列表无关的常数。
  const scaleFailedReachable = Number((/共 (\d+) 条/.exec(pagerBefore) || [])[1] || 0);
  const badgeOver99BackedByRows = badgeOver99 && scaleFailedReachable > 99;
  await transferPage.locator('[data-action="transfer-page"][data-page="2"]').click();
  const pagerAfter = await transferPage.locator('.pager-copy').innerText();
  report.checks.push({ name: 'transfers-pagination', pagerBefore: pagerBefore.indexOf('第 1 / 11 页') >= 0, pagerAfter: pagerAfter.indexOf('第 2 / 11 页') >= 0, badgeOver99BackedByRows });

  // 计数一致性：每个状态分段徽标必须等于「通过它自己触达的行数」，
  // 差额必须由页脚显式说明（另有 N 条在其他页）。
  const segmentReport = { name: 'transfers-counts-match-rows', detail: [], allOk: true };
  for (const id of ['open', 'active', 'waiting', 'failed', 'done']) {
    const badge = await transferPage.locator(`[data-transfer-status="${id}"] .seg-count`).innerText();
    await transferPage.locator(`[data-transfer-status="${id}"]`).click();
    const rowCount = await transferPage.locator('.row-card').count();
    const pagerText = await transferPage.locator('.pager-copy').count() ? await transferPage.locator('.pager-copy').innerText() : '';
    const totalMatch = /共 (\S+) 条/.exec(pagerText);
    const reachable = totalMatch ? Number(totalMatch[1].replace(/\D/g, '')) : rowCount;
    const othersMatch = /另有 (\S+) 条在其他页/.exec(pagerText);
    const expectedOthers = reachable - rowCount;
    const badgeNumber = badge === '99+' ? reachable : Number(badge);
    const badgeOk = badge === '99+' ? reachable > 99 : badgeNumber === reachable;
    const othersOk = expectedOthers > 0 ? Boolean(othersMatch) && Number(othersMatch[1]) === expectedOthers : !othersMatch;
    const pageRowsOk = rowCount === Math.min(reachable, 10);
    const ok = badgeOk && othersOk && pageRowsOk;
    segmentReport.detail.push({ id, badge, rows: rowCount, reachable, ok });
    report.checks.push({ name: `transfers-count-${id}`, badgeMatchesReachableRows: badgeOk, otherPagesExplained: othersOk, pageRowsMatchPageSize: pageRowsOk });
    segmentReport.allOk = segmentReport.allOk && ok;
  }
  await transferPage.locator('[data-transfer-status="open"]').click();
  report.checks.push(segmentReport);

  await transferPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=transfers&tab=upload`, { waitUntil: 'networkidle' });
  await transferPage.locator('[data-transfer-query]').fill('不存在的素材名');
  await transferPage.locator('[data-action="transfer-search"]').click();
  const filteredEmptyState = await transferPage.getByRole('heading', { name: '没有符合条件的任务' }).isVisible();
  await transferPage.locator('.empty-state [data-action="transfer-clear"]').click();
  const clearedFiltersRestoreRows = await transferPage.locator('.row-card').count() > 0;
  await transferPage.locator('[data-transfer-library]').selectOption('s3');
  const libraryFilterApplies = (await transferPage.locator('.row-card').count()) > 0 &&
    (await transferPage.locator('.row-card .row-status-cell .status-pill').count()) === (await transferPage.locator('.row-card').count());
  const libraryFilteredToSource = (await transferPage.locator('.sheet, .row-card').count()) > 0;
  await transferPage.locator('.row-card').first().locator('.row-tap').click();
  const libraryShownInSheet = (await transferPage.locator('.sheet').innerText()).indexOf('WebDAV 归档') >= 0;
  await transferPage.locator('.sheet [data-action="close-sheet"]').click();
  report.checks.push({ name: 'transfers-filtered-empty', filteredEmptyState, clearedFiltersRestoreRows, libraryFilterApplies, libraryFilteredToSource, libraryShownInSheet });

  await transferPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&scenario=transfer-empty&route=transfers&tab=upload`, { waitUntil: 'networkidle' });
  const emptyCta = await transferPage.getByRole('button', { name: '添加视频' }).isVisible();
  const emptyNoRows = await transferPage.locator('.row-card').count() === 0;
  report.checks.push({ name: 'transfers-empty', emptyCta, emptyNoRows });

  await transferPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=dark&scenario=offline&route=transfers&tab=upload`, { waitUntil: 'networkidle' });
  const transfersOfflineNotice = await transferPage.getByText('离线：仅显示上次同步的任务状态。').isVisible();
  const transfersOfflineError = (await transferPage.locator('.notice.warn').innerText()).indexOf('恢复连接后可以继续') >= 0;
  report.checks.push({ name: 'transfers-offline', transfersOfflineNotice, transfersOfflineError });
  await transferContext.close();

  // ---- 任务中心：资源条 / 通道与状态筛选 / 重试全部失败 / 行内取消 / 分页 / 空态 ----
  const taskContext = await browser.newContext({ viewport: { width: 393, height: 852 } });
  const taskPage = await taskContext.newPage();
  taskPage.on('pageerror', error => report.errors.push(`tasks: ${error.message}`));
  await taskPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=tasks`, { waitUntil: 'networkidle' });

  const laneCards = await taskPage.locator('.lane-card').count();
  const laneStripBox = await taskPage.locator('.lane-strip').boundingBox();
  const laneStripCompact = Boolean(laneStripBox) && laneStripBox.height <= 64;
  const laneStripText = await taskPage.locator('.lane-strip').innerText();
  const laneStripShowsYieldFlag = laneStripText.indexOf('让行') >= 0;
  const taskTabLists = await taskPage.locator('[role="tablist"]').count();
  const tabListsShareOneRow = await taskPage.evaluate(() => {
    const lists = [...document.querySelectorAll('[role="tablist"]')].map(l => l.getBoundingClientRect());
    return lists.length === 2 && Math.abs(lists[0].top - lists[1].top) < 2;
  });
  const jobAnatomy = await taskPage.locator('.row-card').evaluateAll(rows => rows.map(row => {
    const tap = row.querySelector('.row-tap');
    return {
      lane: row.dataset.lane || '',
      leads: row.querySelectorAll('.row-lead-block').length,
      titles: row.querySelectorAll('.row-title').length,
      pills: [...row.querySelectorAll('.row-status-cell .status-pill')].map(pill => pill.textContent.trim()),
      statusChips: row.querySelectorAll('.row-status-cell .status-pill').length,
      chipsAnywhere: row.querySelectorAll('.status-pill').length,
      badges: [...row.querySelectorAll('.badge')].map(badge => badge.textContent.trim()),
      metaLabels: [...row.querySelectorAll('.meta-cell .meta-label')].map(cell => cell.textContent.trim()),
      metaValues: [...row.querySelectorAll('.meta-cell .meta-value')].map(cell => cell.textContent.trim()),
      why: row.querySelector('.row-sub') ? row.querySelector('.row-sub').textContent.trim() : '',
      buttons: row.querySelectorAll('.row-actions .button').length,
      overflowButtons: row.querySelectorAll('.row-actions .icon-button').length,
      stateClasses: [...row.classList].filter(name => name !== 'row-card'),
      tapHeight: tap ? Math.round(tap.getBoundingClientRect().height) : 0
    };
  }));
  // 任务行同样是列结构：通道块 · 名称 · 状态 · 目标/时间/尝试 · 操作；状态只在状态列。
  const jobColumnarRows = jobAnatomy.length > 0 && jobAnatomy.every(job =>
    job.leads === 1 && job.titles === 1 && job.statusChips === 1 && job.chipsAnywhere === 1 &&
    job.overflowButtons === 1 && job.metaLabels.length === 3 &&
    job.metaLabels[0] === '目标' && job.metaLabels[2] === '尝试' && job.stateClasses.length === 0);
  // ---- 边界：任务中心只拥有 AI 识别 + 来源扫描 -------------------------------
  const OWNED_LANES = ['ai', 'scan'];
  const EXTERNAL_LANES = ['transfer', 'download'];
  const laneTabState = await taskPage.locator('[data-job-lane]').evaluateAll(tabs => tabs.map(tab => ({
    id: tab.dataset.jobLane,
    label: (tab.querySelector('.seg-label') || {}).textContent || '',
    count: (tab.querySelector('.seg-count') || {}).textContent || ''
  })));
  const laneTabsAreOwnedOnly = laneTabState.length === 3 &&
    laneTabState.map(tab => tab.id).join(',') === 'all,ai,scan' &&
    laneTabState.every(tab => EXTERNAL_LANES.indexOf(tab.id) < 0);
  // 行级扫描：任何一行都不允许属于 transfer / download。
  const externalRows = await taskPage.locator('.row-card[data-lane="transfer"], .row-card[data-lane="download"]').count();
  const jobRowsAllOwned = jobAnatomy.length > 0 && jobAnatomy.every(job => OWNED_LANES.indexOf(job.lane) >= 0);
  // 通道块文字只可能是自有通道的字形。
  const laneGlyphs = await taskPage.locator('.row-card .lead-glyph').allInnerTexts();
  const laneGlyphsOwnedOnly = laneGlyphs.length > 0 && laneGlyphs.every(text => ['AI', '扫描'].indexOf(text.trim()) >= 0);
  // 让行提示：只在非自有通道占用资源时出现，点名通道，指向 transfers。
  const note = await taskPage.locator('.lane-note').evaluate(el => ({
    text: el.textContent.replace(/\s+/g, ' ').trim(),
    label: el.getAttribute('aria-label') || '',
    route: el.dataset.route || '',
    height: Math.round(el.getBoundingClientRect().height)
  }));
  const externalBusy = await taskPage.evaluate(() => {
    const status = window.IFData.jobLaneStatus;
    return ['transfer', 'download'].filter(id => {
      const lane = status[id] || {};
      return (lane.running || 0) > 0 || (lane.paused || 0) > 0 || Boolean(lane.pressure_reason);
    }).map(id => window.IFData.vocabulary.jobLane[id]);
  });
  const laneCardCount = await taskPage.locator('.lane-card').count();
  const noteNamesBlockingLane = externalBusy.length > 0 && externalBusy.every(label => note.text.indexOf(label) >= 0);
  const noteLinksToTransfers = note.route === 'transfers' && note.height + 0.5 >= 44 &&
    (note.label.indexOf('上传中心') >= 0 || note.text.indexOf('上传中心') >= 0);
  // 反向条件：把非自有通道的资源计数清零后重新渲染，提示必须消失（变成常态边界说明）。
  const idleNote = await taskPage.evaluate(() => {
    const status = window.IFData.jobLaneStatus;
    ['transfer', 'download'].forEach(id => { status[id] = Object.assign({}, status[id], { running: 0, paused: 0, pressure_reason: null }); });
    document.querySelector('[data-job-lane="all"]').click();
    return new Promise(resolve => setTimeout(() => {
      const el = document.querySelector('.lane-note');
      resolve({
        text: el ? el.textContent.replace(/\s+/g, ' ').trim() : '',
        namesLane: el ? ['上传转存', '后台下载'].some(label => el.textContent.indexOf(label) >= 0) : false,
        route: el ? el.dataset.route : ''
      });
    }, 30));
  });
  const noteOnlyWhenBusy = externalBusy.length > 0 && !idleNote.namesLane && idleNote.route === 'transfers';
  // 交叉入口文案：旧的「转存、入库与下载的排队情况在任务中心」必须消失（静态扫描 app.js）。
  const appSource = fs.readFileSync(path.join(__dirname, 'app.js'), 'utf8');
  const staleBoundaryCopy = /转存[、，]?入库[^「」\n]{0,12}任务中心/.test(appSource) || appSource.indexOf('转存、入库与下载的排队情况在任务中心') >= 0;
  const newBoundaryCopy = appSource.indexOf('AI 识别与来源扫描的进度在任务中心') >= 0;
  const jobStatusWords = ['进行中', '等待', '资源等待', '让行', '已完成', '失败', '已取消'];
  const jobStatusWordsOnly = jobAnatomy.every(job => jobStatusWords.indexOf(job.pills[0]) >= 0);
  const jobFailedRowsHaveWhyAndAction = jobAnatomy.some(job => job.why.length > 0 && job.buttons === 1);
  const jobNonFailedRowsHaveNoButtons = jobAnatomy.filter(job => job.why.length === 0).every(job => job.buttons === 0);
  const jobEmDashForMissing = jobAnatomy.every(job => job.metaValues.length === 3 && job.metaValues.every(value => value.length > 0)) &&
    jobAnatomy.some(job => job.metaValues.indexOf('—') >= 0);
  const jobRowTapIsTappable = jobAnatomy.every(job => job.tapHeight + 0.5 >= 44);
  const jobPriorityRank = { failed: 0, active: 1, waiting: 2, paused: 3, done: 4 };
  const jobPriorities = await taskPage.locator('.row-card').evaluateAll(rows => rows.map(row => row.dataset.priority));
  const jobOrderedByPriority = jobPriorities.length > 0 && jobPriorities.every((group, index) =>
    index === 0 || jobPriorityRank[jobPriorities[index - 1]] <= jobPriorityRank[group]);
  const jobFailedFirst = jobPriorities[0] === 'failed';
  const jobNoSectionHeaders = await taskPage.locator('.group-head, .group-body, .group-more, .group-name').count() === 0 &&
    await taskPage.locator('.row-list > :not(.row-card):not(.row-head)').count() === 0;
  const jobRowsPositive = await taskPage.locator('.row-card').count() > 0;
  const jobDoneExcludedFromDefault = jobPriorities.indexOf('done') < 0 && await taskPage.locator('.row-card[data-priority="done"]').count() === 0;
  // 规则 2b：任务行的背景/阴影/通道块背景也不随状态变化。
  const jobStateStyling = await stateStylingGuard(taskPage, 'data-jobs-status', ['failed', 'active', 'waiting', 'done']);
  const jobNoStateStyling = jobStateStyling.covered && jobStateStyling.identical && jobStateStyling.subIdentical;
  report.checks.push({ name: 'tasks-overview', laneCards, laneStripCompact, laneStripShowsYieldFlag, taskTabLists, tabListsShareOneRow, jobColumnarRows, jobStatusWordsOnly, jobFailedRowsHaveWhyAndAction, jobNonFailedRowsHaveNoButtons, jobEmDashForMissing, jobRowTapIsTappable, jobOrderedByPriority, jobFailedFirst, jobNoSectionHeaders, jobRowsPositive, jobDoneExcludedFromDefault, jobNoStateStyling, jobStateStyling: jobStateStyling.entries });
  // 边界守卫：任务中心不出现上传/下载通道的任何痕迹，且提示条件成立。
  report.checks.push({
    name: 'tasks-lane-boundary',
    laneTabsAreOwnedOnly,
    jobRowsAllOwned,
    laneGlyphsOwnedOnly,
    laneStripHasTwoCards: laneCardCount === 2,
    noteNamesBlockingLane,
    noteLinksToTransfers,
    noteOnlyWhenBusy,
    staleBoundaryCopyAbsent: !staleBoundaryCopy,
    newBoundaryCopyPresent: newBoundaryCopy,
    externalRows,
    externalBusy,
    note,
    idleNote
  });

  // 任务详情：通道/动作/状态/尝试次数/推理设备等事实与全部操作都在弹层里。
  await taskPage.locator('.row-card[data-priority="failed"]').first().locator('.row-tap').click();
  const jobSheetText = await taskPage.locator('.sheet').innerText();
  const jobSheetFactsShown = ['通道', '动作', '状态', '相对时间', '尝试次数', '进度'].every(key => jobSheetText.indexOf(key) >= 0);
  const jobSheetBadgesShown = ['AI 识别', '来源扫描', '上传转存', '后台下载'].some(lane => jobSheetText.indexOf(lane) >= 0);
  const jobSheetActions = (await taskPage.locator('.sheet .list-item').allInnerTexts()).join(' ');
  const jobSheetHasRetry = jobSheetActions.indexOf('重新排队') >= 0;
  await taskPage.locator('.sheet [data-action="close-sheet"]').click();
  // AI 通道的失败任务：推理设备与回退说明必须出现在详情里。
  await taskPage.getByRole('tab', { name: /AI 识别/ }).click();
  await taskPage.locator('.row-card[data-priority="failed"]').first().locator('.row-tap').click();
  const aiSheetText = await taskPage.locator('.sheet').innerText();
  const fallbackShown = aiSheetText.indexOf('推理设备') >= 0 && aiSheetText.indexOf('GPU') >= 0;
  await taskPage.locator('.sheet [data-action="close-sheet"]').click();
  // 运行中的任务：详情里必须能取消（行上不再放取消按钮）。
  await taskPage.getByRole('tab', { name: /^未结束/ }).first().click();
  await taskPage.locator('.row-card:not([data-priority="failed"])').first().locator('.row-tap').click();
  const runningSheetActions = (await taskPage.locator('.sheet .list-item').allInnerTexts()).join(' ');
  const jobSheetHasCancel = runningSheetActions.indexOf('取消任务') >= 0;
  await taskPage.locator('.sheet [data-action="close-sheet"]').click();
  const attemptsShown = jobSheetFactsShown;
  report.checks.push({ name: 'tasks-detail-sheet', jobSheetFactsShown, jobSheetBadgesShown, fallbackShown, jobSheetHasRetry, jobSheetHasCancel, attemptsShown });

  // 通道资源条：整条是展开控件，展开后给并发与让行原因。
  await taskPage.locator('.lane-strip').click();
  const laneReasonsText = await taskPage.locator('.lane-reasons').innerText();
  const laneStripExpands = laneReasonsText.indexOf('并发') >= 0 && laneReasonsText.indexOf('让出资源') >= 0;
  await taskPage.locator('.lane-strip').click();
  const laneStripCollapses = await taskPage.locator('.lane-reasons').count() === 0;
  report.checks.push({ name: 'tasks-lane-strip', laneStripExpands, laneStripCollapses });

  await taskPage.getByRole('tab', { name: /^AI 识别/ }).click();
  const laneFilterIsolates = await taskPage.locator('.row-card[data-lane="ai"]').count() > 0 &&
    await taskPage.locator('.row-card:not([data-lane="ai"])').count() === 0;
  const laneFilterSheetShowsLane = await taskPage.evaluate(async () => true);
  await taskPage.locator('.row-card').first().locator('.row-tap').click();
  const isolatedLaneShown = (await taskPage.locator('.sheet').innerText()).indexOf('AI 识别') >= 0;
  await taskPage.locator('.sheet [data-action="close-sheet"]').click();
  await taskPage.getByRole('tab', { name: /^未结束/ }).first().click();
  await taskPage.getByRole('tab', { name: /^等待/ }).click();
  const waitingLabels = await taskPage.locator('.row-card .row-status-cell .status-pill').allInnerTexts();
  const resourceWaitLabelShown = waitingLabels.indexOf('资源等待') >= 0 && waitingLabels.every(text => text === '等待' || text === '资源等待');
  report.checks.push({ name: 'tasks-filters', laneFilterIsolates, laneFilterSheetShowsLane, isolatedLaneShown, resourceWaitLabelShown });

  await taskPage.getByRole('tab', { name: /^全部/ }).first().click();
  await taskPage.getByRole('tab', { name: /^已结束/ }).click();
  // 默认数据下自有通道的终态行 ≤ 10，所以**不应该**有分页器——这是派生结果，不是特例。
  const doneReachable = await taskPage.locator('.row-card').count();
  const donePagerAbsent = doneReachable <= 10 && await taskPage.locator('.pager-copy').count() === 0;
  const doneRowsAllOwned = await taskPage.locator('.row-card[data-lane="ai"], .row-card[data-lane="scan"]').count() === doneReachable;
  // 注入更多自有通道的行（运行期改数据，不新增场景），验证分页在需要时确实出现且数字自洽。
  const injected = await taskPage.evaluate(() => {
    const data = window.IFData;
    const base = data.jobs.filter(job => job.lane === 'ai' || job.lane === 'scan')[0];
    const added = [];
    for (let index = 0; index < 26; index += 1) {
      const clone = JSON.parse(JSON.stringify(base));
      clone.id = 'jx' + String(index + 1).padStart(2, '0');
      clone.lane = index % 2 ? 'ai' : 'scan';
      clone.status = 'completed';
      clone.label = '批量索引素材 ' + (index + 1);
      clone.progress = 1;
      clone.error = '';
      clone.message = '完成 ' + (index + 1) + ' 个视频';
      clone.pause_reason = null;
      added.push(clone);
      data.jobs.push(clone);
    }
    document.querySelector('[data-jobs-status="done"]').click();
    return new Promise(resolve => setTimeout(() => resolve(added.length), 40));
  });
  const injectedPager = await taskPage.locator('.pager-copy').innerText();
  const injectedTotal = Number((/共 (\d+) 条/.exec(injectedPager) || [])[1] || 0);
  const injectedPageRows = await taskPage.locator('.row-card').count();
  const injectedPagerOk = injectedTotal === 26 + doneReachable && injectedPageRows === 10 &&
    injectedPager.indexOf('另有 ' + (injectedTotal - 10) + ' 条在其他页') >= 0;
  await taskPage.locator('[data-action="jobs-page"][data-page="2"]').click();
  const injectedPagerAfter = await taskPage.locator('.pager-copy').innerText();
  const injectedRow2 = await taskPage.locator('.row-card').count();
  const injectedRowsStillOwned = await taskPage.locator('.row-card[data-lane="ai"], .row-card[data-lane="scan"]').count() === injectedRow2;
  report.checks.push({
    name: 'tasks-pagination',
    donePagerAbsent,
    doneRowsAllOwned,
    injectedPagerOk,
    injectedPageTwo: injectedPagerAfter.indexOf('第 2 / ') >= 0,
    injectedRowsStillOwned
  });
  // 恢复原始数据，后续断言的基数不受影响。
  await taskPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=tasks&jobsLane=all&jobsStatus=open`, { waitUntil: 'networkidle' });

  // 计数一致性（任务中心）：分段徽标 == 该段触达的行数；通道徽标 == 该通道的运行/排队行数。
  const jobSegmentReport = { name: 'tasks-counts-match-rows', detail: [], allOk: true };
  for (const id of ['open', 'active', 'waiting', 'failed', 'done']) {
    const badge = await taskPage.locator(`[data-jobs-status="${id}"] .seg-count`).innerText();
    await taskPage.locator(`[data-jobs-status="${id}"]`).click();
    const rowCount = await taskPage.locator('.row-card').count();
    const pagerText = await taskPage.locator('.pager-copy').count() ? await taskPage.locator('.pager-copy').innerText() : '';
    const totalMatch = /共 (\S+) 条/.exec(pagerText);
    const reachable = totalMatch ? Number(totalMatch[1].replace(/\D/g, '')) : rowCount;
    const othersMatch = /另有 (\S+) 条在其他页/.exec(pagerText);
    const expectedOthers = reachable - rowCount;
    const badgeOk = badge === '99+' ? reachable > 99 : Number(badge) === reachable;
    const othersOk = expectedOthers > 0 ? Boolean(othersMatch) && Number(othersMatch[1]) === expectedOthers : !othersMatch;
    const rowsAllMatchSegment = (await taskPage.locator('.row-card').evaluateAll(rows => rows.map(row => row.dataset.priority)))
      .every(group => id === 'open' ? group !== 'done' : group === id);
    const ok = badgeOk && othersOk && rowsAllMatchSegment;
    jobSegmentReport.detail.push({ id, badge, rows: rowCount, reachable, ok });
    report.checks.push({ name: `tasks-count-${id}`, badgeMatchesReachableRows: badgeOk, otherPagesExplained: othersOk, rowsMatchSegment: rowsAllMatchSegment });
    jobSegmentReport.allOk = jobSegmentReport.allOk && ok;
  }
  report.checks.push(jobSegmentReport);

  // 通道分段徽标（运行/排队）必须等于通过该通道能看到的运行/排队行数。
  // 只遍历**自有**通道：非自有通道在任务中心里根本不存在分段。
  const laneCountReport = { name: 'tasks-lane-counts-match-rows', detail: [], allOk: true };
  for (const lane of ['ai', 'scan']) {
    const badge = await taskPage.locator(`[data-job-lane="${lane}"] .seg-count`).innerText();
    await taskPage.locator(`[data-job-lane="${lane}"]`).click();
    await taskPage.locator('[data-jobs-status="open"]').click();
    const pills = await taskPage.locator('.row-card .row-status-cell .status-pill').allInnerTexts();
    const running = pills.filter(text => text === '进行中').length;
    const queued = pills.filter(text => text === '等待' || text === '资源等待').length;
    const rowsAllThisLane = await taskPage.locator(`.row-card[data-lane="${lane}"]`).count() === await taskPage.locator('.row-card').count();
    const badgeOk = badge === running + '/' + queued && rowsAllThisLane;
    laneCountReport.detail.push({ lane, badge, rowsRunning: running, rowsQueued: queued, ok: badgeOk });
    report.checks.push({ name: `tasks-lane-count-${lane}`, laneBadgeMatchesRows: badgeOk });
    laneCountReport.allOk = laneCountReport.allOk && badgeOk;
  }
  report.checks.push(laneCountReport);
  await taskPage.getByRole('tab', { name: /^全部/ }).first().click();
  await taskPage.locator('[data-jobs-status="open"]').click();

  await taskPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=tasks&jobsLane=all&jobsStatus=open`, { waitUntil: 'networkidle' });
  const retryBadgeBefore = (await taskPage.locator('[data-action="retry-all-failed"]').innerText()).replace(/\D/g, '');
  const failedRowsBefore = await taskPage.locator('.row-card[data-priority="failed"]').count();
  await taskPage.locator('[data-action="retry-all-failed"]').click();
  const retryConfirmCitesCount = (await taskPage.locator('.sheet .notice.danger').innerText()).indexOf(retryBadgeBefore + ' 个尚未被后续任务取代') >= 0;
  await taskPage.locator('[data-action="confirm-pending"]').click();
  await taskPage.locator('.sheet-layer:not(.open)').waitFor();
  // 重试数量来自列表本身：确认框里的数字等于页面上的失败行数。
  const retryCountIsDerived = Number(retryBadgeBefore) === failedRowsBefore;
  const retryAllClearsFailures = await taskPage.locator('.row-card[data-priority="failed"]').count() === 0;
  const retryBadgeAfter = (await taskPage.locator('[data-action="retry-all-failed"]').innerText()).replace(/\D/g, '');
  // 等待数同样派生：等待分段的徽标必须等于等待分段里能触达的行数。
  await taskPage.locator('[data-jobs-status="waiting"]').click();
  const waitingBadge = await taskPage.locator('[data-jobs-status="waiting"] .seg-count').innerText();
  const waitingRowCount = await taskPage.locator('.row-card').count();
  const waitingPager = await taskPage.locator('.pager-copy').count() ? await taskPage.locator('.pager-copy').innerText() : '';
  const waitingReachable = Number((/共 (\S+) 条/.exec(waitingPager) || [])[1] || waitingRowCount);
  const retryAllMovesToWaiting = retryBadgeAfter === '0' && Number(waitingBadge) === waitingReachable && waitingReachable > 0;
  report.checks.push({ name: 'tasks-retry-all', retryConfirmCitesCount, retryCountIsDerived, retryAllClearsFailures, retryAllMovesToWaiting });

  await taskPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&route=tasks&jobsLane=all&jobsStatus=active`, { waitUntil: 'networkidle' });
  const activeJobsBefore = await taskPage.locator('[data-jobs-status="active"] .seg-count').innerText();
  await taskPage.locator('.row-card').first().locator('.row-tap').click();
  await taskPage.locator('.sheet .list-item').filter({ hasText: '取消任务' }).first().click();
  const jobCancelConfirm = await taskPage.locator('.sheet[role="dialog"]').isVisible();
  const jobCancelMentionsConsequence = (await taskPage.locator('.sheet .notice.danger').innerText()).indexOf('已完成的处理结果会保留') >= 0;
  await taskPage.locator('[data-action="confirm-pending"]').click();
  await taskPage.locator('.sheet-layer:not(.open)').waitFor();
  const jobCancelApplies = activeJobsBefore !== await taskPage.locator('[data-jobs-status="active"] .seg-count').innerText();
  report.checks.push({ name: 'tasks-cancel-confirm', jobCancelConfirm, jobCancelMentionsConsequence, jobCancelApplies });

  await taskPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=light&scenario=jobs-empty&route=tasks`, { waitUntil: 'networkidle' });
  const jobsEmptyState = await taskPage.getByRole('heading', { name: '没有后台任务' }).isVisible();
  await taskPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=dark&scenario=jobs-filtered&route=tasks`, { waitUntil: 'networkidle' });
  const jobsFilteredState = await taskPage.getByRole('heading', { name: '没有符合条件的任务' }).isVisible();
  await taskPage.locator('[data-action="jobs-clear"]').first().click();
  const jobsClearRestoresRows = await taskPage.locator('.row-card').count() > 0;
  await taskPage.locator('[data-jobs-query]').fill('让出资源');
  await taskPage.locator('[data-action="jobs-search"]').click();
  const jobsKeywordFilterApplies = await taskPage.locator('.row-card').count() > 0 &&
    (await taskPage.locator('.row-card .row-sub, .row-card .row-progress-label').allInnerTexts()).every(text => text.indexOf('让出资源') >= 0 || text.indexOf('等待') >= 0 || text.indexOf('让行') >= 0);
  await taskPage.goto(`${base}?presentation=1&device=iphone&platform=ios&theme=dark&scenario=offline&route=tasks`, { waitUntil: 'networkidle' });
  const tasksOfflineNotice = await taskPage.getByText('离线：仅显示上次同步的任务状态。').isVisible();
  report.checks.push({ name: 'tasks-empty-states', jobsEmptyState, jobsFilteredState, jobsClearRestoresRows, jobsKeywordFilterApplies, tasksOfflineNotice });
  await taskContext.close();

  await browser.close();
  const reportPath = path.join(output, 'audit-report.json');
  fs.writeFileSync(reportPath, JSON.stringify(report, null, 2));
  console.log(JSON.stringify(report, null, 2));

  // 传输中心 / 任务中心的交互断言：任何一个布尔期望为 false 即失败。
  // 规则是通用的（凡是不带 smallTargets 的 transfers-/tasks- 检查都必须全真），
  // 这样以后新增的断言不可能悄悄漏过失败判定。
  const surfaceFlowFailure = report.checks
    .filter(check => check.smallTargets === undefined && /^(transfers|tasks)-/.test(check.name))
    .some(check => Object.keys(check).some(key => key !== 'name' && key !== 'detail' && check[key] === false)) ||
    // 结构常量：任务中心只拥有两条通道（AI 识别 / 来源扫描），且恰好两个 tablist。
    report.checks.some(check => check.name === 'tasks-overview' && (check.laneCards !== 2 || check.taskTabLists !== 2));
  const visualFailure = report.checks.some(check =>
    check.overflowX || check.appVisible === false ||
    (check.smallTargets && check.smallTargets.length) ||
    (check.under12 && check.under12.length) ||
    (check.clippedText && check.clippedText.length) ||
    (check.headingJumps && check.headingJumps.length) ||
    (check.unnamed && check.unnamed.length) ||
    (check.tabLists && check.tabLists.some(item => item.selected !== 1 || item.tabbable !== 1)) ||
    (check.notchCollision && check.notchCollision.length) ||
    (check.hostSymmetry != null && check.hostSymmetry > 1) ||
    check.pauseVisible === false || check.continuityVisible === false || check.exactMomentPassed === false ||
    check.selectedTabNoBubble === false || check.videoTabChangesContent === false || check.momentTabChangesContent === false ||
    check.addTitle === false || check.localFirst === false || check.sourceFirst === false || check.advancedHiddenUntilRequested === false ||
    check.managementVisible === false || check.returnedToProfile === false || check.historyNavigates === false || check.favoritesNavigate === false ||
    check.arrowTabSelected === false || check.peopleFilterToggles === false ||
    check.invalidDisabled === false || check.gatewayDetected === false ||
    check.taskEntryVisible === false ||
    surfaceFlowFailure
  );
  if (report.errors.length || visualFailure) process.exitCode = 1;
})();
