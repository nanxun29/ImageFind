/* Regression checks for the approved controls / upload / single-column revision. */
const { chromium } = require('../../frontend/node_modules/playwright');
const { pathToFileURL } = require('node:url');
const path = require('node:path');
const fs = require('node:fs');
const assert = require('node:assert/strict');
const output = path.join(__dirname, 'review', process.argv[2] || 'revision-initial');
fs.mkdirSync(output, { recursive: true });
const base = pathToFileURL(path.join(__dirname, 'index.html')).href;
const report = { checks: [], layouts: [], menus: [], errors: [] };
(async () => {
  const browser = await chromium.launch({ headless: true });
  const page = await browser.newPage({ viewport: { width: 1440, height: 1000 }, reducedMotion: 'reduce' });
  page.setDefaultTimeout(6000);
  page.on('pageerror', e => report.errors.push(e.message));
  async function check(name, fn) {
    try { await fn(); report.checks.push({ name, passed: true }); }
    catch (e) { report.checks.push({ name, passed: false, error: e.message }); }
  }
  async function visit(route) {
    if (await page.locator('dialog').isVisible()) {
      await page.keyboard.press('Escape');
      if (await page.locator('dialog').isVisible()) await page.keyboard.press('Escape');
    }
    await page.goto(base + '#/' + route);
    await page.waitForLoadState('load');
    await page.evaluate(async () => { await Promise.all([...document.images].map(async img => { img.loading = 'eager'; try { await img.decode(); } catch {} })); });
  }
  async function setTheme(theme) {
    await page.evaluate(t => { state.theme = t; applyTheme(); }, theme);
  }
  async function menuBounds(label, width, theme) {
    const menu = page.locator('.select-menu');
    await menu.waitFor();
    const box = await menu.boundingBox();
    assert(box.x >= 0 && box.y >= 0 && box.x + box.width <= width + 1 && box.y + box.height <= page.viewportSize().height + 1, JSON.stringify(box));
    const modalOpen = await page.locator('dialog').isVisible();
    if (modalOpen) assert(await menu.evaluate(e => !!e.closest('dialog[open]')));
    report.menus.push({ label, width, theme, box, modalOpen, direction: await menu.getAttribute('data-direction') });
  }
  for (const width of [1440, 768, 390, 320]) {
    await page.setViewportSize({ width, height: width > 720 ? 1000 : 844 });
    await check(`${width}px single-column image size and typography`, async () => {
      await visit('library');
      await page.locator('[data-action=view][data-value=list]').click();
      const grid = await page.locator('.single-column').boundingBox();
      const cover = await page.locator('.single-column .cover').first().boundingBox();
      assert(Math.abs(cover.width / cover.height - 16 / 9) < .02);
      assert(cover.width >= (width <= 720 ? width - 42 : Math.min(960, width - 142)));
      assert(grid.width <= 961);
      const titleSize = await page.locator('.single-column h3').first().evaluate(e => getComputedStyle(e).fontSize);
      assert.equal(titleSize, width <= 720 ? '18px' : '22px');
      assert(await page.locator('.card-description').first().isVisible());
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth > innerWidth);
      assert.equal(overflow, false);
      report.layouts.push({ width, route: 'single-column', gridWidth: grid.width, coverWidth: cover.width, titleSize, overflow });
      if ([1440, 390].includes(width)) await page.screenshot({ path: path.join(output, `${width}-single-column.png`), fullPage: false });
    });
    await check(`${width}px upload entry is unique in normal and empty states`, async () => {
      await visit('uploads');
      assert.equal(await page.locator('.transfer-intro').count(), 0);
      for (const demo of ['normal', 'empty']) {
        await page.evaluate(s => { state.demo = s; render(); }, demo);
        const visible = await page.locator('[data-action=upload]').evaluateAll(els => els.filter(e => e.getBoundingClientRect().width && e.getBoundingClientRect().height).map(e => e.textContent));
        assert.equal(visible.length, 1, JSON.stringify(visible));
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth > innerWidth), false);
      }
      await page.evaluate(() => { state.demo = 'normal'; render(); });
      if ([1440, 390].includes(width)) await page.screenshot({ path: path.join(output, `${width}-uploads.png`), fullPage: true });
    });
    for (const theme of ['light', 'dark']) {
      await check(`${width}px ${theme} all five selectors expand inside viewport`, async () => {
        const cases = [
          ['媒体排序', 'library', null, '[data-select-for=media-sort]'],
          ['任务状态', 'uploads', null, '[data-select-for=job-filter]'],
          ['保存到', 'uploads', '[data-action=upload]', '[data-select-for=upload-target]'],
          ['收录视频', 'collections', '[data-action=new-collection]', '[data-select-for=collection-video]'],
          ['来源类型', 'library', '[data-action=sources]', null]
        ];
        for (const [label, route, opener, selector] of cases) {
          await visit(route); await setTheme(theme);
          if (opener) {
            if (opener === '[data-action=upload]') {
              const upload = width <= 720 ? '.bottom-nav [data-action=upload]' : '.upload-page-action';
              await page.locator(upload).click();
            } else await page.locator(opener).first().click();
          }
          if (label === '来源类型') await page.locator('[data-action=add-source]').click();
          const trigger = selector ? page.locator(selector) : page.getByRole('combobox', { name: label, exact: true });
          await trigger.click();
          assert.equal(await trigger.evaluate(e => getComputedStyle(e).outlineStyle), 'none');
          await menuBounds(label, width, theme);
          assert.equal(await page.locator('select:visible').count(), 0);
          if ([1440, 390].includes(width) && (label === '保存到' || label === '媒体排序')) {
            await page.screenshot({ path: path.join(output, `${width}-${label === '保存到' ? 'upload-menu' : 'sort-menu'}-${theme}.png`), fullPage: false });
          }
          await page.keyboard.press('Escape');
          assert.equal(await page.locator('.select-menu').count(), 0);
          if (opener) assert(await page.locator('dialog').isVisible());
        }
      });
    }
  }
  await page.setViewportSize({ width: 1440, height: 1000 });
  await check('keyboard select / disabled option / Enter / Escape / Tab / outside click', async () => {
    await visit('library'); await setTheme('light');
    const trigger = page.locator('[data-select-for=media-sort]');
    await page.keyboard.press('Tab'); await trigger.focus();
    assert.equal(await trigger.evaluate(e => getComputedStyle(e).outlineStyle), 'solid');
    await page.evaluate(() => { document.querySelector('#media-sort').options[1].disabled = true; });
    await trigger.press('ArrowDown');
    assert.equal(await page.locator('.select-option[aria-disabled=true]').count(), 1);
    await trigger.press('End'); await trigger.press('Enter');
    assert.equal(await page.locator('#media-sort').inputValue(), 'duration');
    assert.equal(await page.locator('[data-select-for=media-sort] .select-value').textContent(), '时长最长');
    await page.locator('[data-select-for=media-sort]').click(); await page.locator('.page-head h1').click();
    assert.equal(await page.locator('.select-menu').count(), 0);
    await page.locator('[data-select-for=media-sort]').press('Enter'); await page.keyboard.press('Tab');
    assert.equal(await page.locator('.select-menu').count(), 0);
    await page.locator('[data-select-for=media-sort]').click(); await page.getByRole('option', { name: '名称排序', exact: true }).click();
    assert.equal(await page.locator('#media-sort').inputValue(), 'name');
  });
  await check('menu flips upward at viewport edge', async () => {
    await visit('library');
    await page.locator('[data-select-for=media-sort]').evaluate(e => { e.style.position = 'fixed'; e.style.top = '930px'; e.style.left = '1250px'; e.style.zIndex = '80'; });
    await page.locator('[data-select-for=media-sort]').click();
    await menuBounds('edge flip', 1440, 'light');
    assert.equal(await page.locator('.select-menu').getAttribute('data-direction'), 'up');
    await page.keyboard.press('Escape');
  });
  await check('upload custom file picker / target choice / task creation', async () => {
    await visit('uploads'); await page.locator('.upload-page-action').click();
    assert.equal(await page.locator('input[type=file]:visible').count(), 0);
    const chooser = page.waitForEvent('filechooser');
    await page.locator('[data-file-for=upload-input]').click();
    await (await chooser).setFiles([{ name: '自定义影像.mp4', mimeType: 'video/mp4', buffer: Buffer.from('prototype-video') }]);
    assert((await page.locator('#selected-file').innerText()).includes('自定义影像.mp4'));
    await page.locator('[data-select-for=upload-target]').click(); await page.getByRole('option', { name: '本地媒体库', exact: true }).click();
    await page.locator('[data-action=start-upload]').click();
    const row = page.locator('.task-row', { hasText: '自定义影像.mp4' }); await row.waitFor();
    assert((await row.innerText()).includes('本地媒体库'));
    await page.locator('[data-select-for=job-filter]').click(); await page.getByRole('option', { name: '进行中', exact: true }).click();
    assert.equal(await page.locator('.task-row .status.失败').count(), 0);
  });
  await check('drag and drop keeps only video files', async () => {
    await visit('uploads'); await page.locator('.upload-page-action').click();
    await page.locator('#drop-zone').evaluate(el => {
      const data = new DataTransfer(); data.items.add(new File(['test'], '拖入的视频.mp4', { type: 'video/mp4' })); data.items.add(new File(['test'], '非视频.txt', { type: 'text/plain' }));
      el.dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: data }));
    });
    assert.equal(await page.locator('#selected-file').textContent(), '1 个视频：拖入的视频.mp4');
    await page.keyboard.press('Escape');
  });
  await check('image search custom picker still uses system file chooser', async () => {
    await visit('search'); await page.locator('[data-action=image-search]').click();
    assert.equal(await page.locator('#image-input').isVisible(), false);
    await page.locator('#image-input').setInputFiles(path.join(__dirname, 'assets', 'mountains.jpg'));
    assert.equal(await page.locator('#image-name').textContent(), 'mountains.jpg');
    await page.locator('[data-action=image-results]').click(); await page.locator('.result').first().waitFor(); assert.equal(await page.locator('.result').count(), 3);
  });
  await check('single-column sorting / batch checkbox / favorites', async () => {
    await visit('library'); await page.locator('[data-action=view][data-value=list]').click();
    await page.locator('[data-action=batch]').click();
    const checkbox = page.locator('.selector').first(); await checkbox.check();
    assert(await checkbox.isChecked());
    assert.equal(await checkbox.evaluate(e => getComputedStyle(e).opacity), '0');
    assert.equal(await checkbox.evaluate(e => getComputedStyle(e.nextElementSibling).backgroundColor), 'rgb(36, 99, 235)');
    await page.locator('[data-action=batch-save]').click();
    await page.locator('.card-actions [data-action=save]').first().click();
    assert(await page.locator('.single-column').isVisible());
  });
  await check('range is custom painted and keeps arrow-key seeking', async () => {
    await visit('player/v1');
    const range = page.locator('#timeline'); const old = Number(await range.inputValue());
    assert.equal(await range.evaluate(e => getComputedStyle(e).appearance), 'none');
    await range.focus(); await page.keyboard.press('ArrowRight');
    assert(Number(await range.inputValue()) > old);
    assert.notEqual(await range.evaluate(e => e.style.getPropertyValue('--played')), '');
  });
  await check('mobile controls / modal keyboard / single-column touch sizes', async () => {
    await page.setViewportSize({ width: 320, height: 844 }); await visit('library');
    await page.locator('[data-action=view][data-value=list]').click(); await page.locator('[data-action=batch]').click();
    const small = await page.locator('button,input,.card-actions a').evaluateAll(els => els.filter(e => { const r=e.getBoundingClientRect(); return r.width>0&&r.height>0&&!e.closest('.sidebar')&&(r.width<43.9||r.height<43.9); }).map(e => ({ text:e.textContent||e.getAttribute('aria-label'),width:e.getBoundingClientRect().width,height:e.getBoundingClientRect().height })));
    assert.deepEqual(small, []);
    await page.locator('.bottom-nav [data-action=upload]').click(); await page.locator('[data-select-for=upload-target]').click();
    await page.keyboard.press('Escape'); assert(await page.locator('dialog').isVisible());
    await page.keyboard.press('Escape'); assert.equal(await page.locator('dialog').isVisible(), false);
  });
  await check('disabled combobox keeps shared styling', async () => {
    await visit('library');
    await page.evaluate(() => { const select=document.createElement('select');select.id='disabled-demo';select.disabled=true;select.setAttribute('aria-label','禁用示例');select.innerHTML='<option>当前不可选择</option>';document.querySelector('.toolbar').append(select);prototypeControls.enhance(); });
    assert(await page.getByRole('combobox', { name: '禁用示例' }).isDisabled());
  });
  fs.writeFileSync(path.join(output, 'report.json'), JSON.stringify(report, null, 2));
  console.log(JSON.stringify({ checks:report.checks, layouts:report.layouts, menuCases:report.menus.length, errors:report.errors }, null, 2));
  await browser.close();
  if (report.errors.length || report.checks.some(c => !c.passed)) process.exitCode=1;
})().catch(e => { console.error(e); process.exitCode=1; });
