import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";
import { createRequire } from "node:module";

const require = createRequire(new URL("../frontend/package.json", import.meta.url));
const { chromium } = require("playwright");

const baseUrl = process.env.PROTOTYPE_URL || "http://127.0.0.1:4177";
const output = path.resolve(process.env.PROTOTYPE_AUDIT_DIR || ".artifacts/round-3");
const routes = ["home", "search", "library", "collections", "uploads", "tasks", "tags", "people", "profile", "settings", "player/v1"];
const cases = [
  [390, 844, "mobile-390"],
  [1440, 900, "desktop-1440"]
];

fs.mkdirSync(output, { recursive: true });
const browser = await chromium.launch({ headless: true });
const report = [];
const interactions = [];

async function check(name, action) {
  try {
    await action();
    interactions.push({ name, status: "passed" });
  } catch (error) {
    interactions.push({ name, status: "failed", error: error.message });
  }
}

for (const [width, height, name] of cases) {
  const context = await browser.newContext({ viewport: { width, height }, locale: "zh-CN", colorScheme: "light" });
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(`pageerror: ${error.message}`));
  page.on("console", message => message.type() === "error" && errors.push(`console: ${message.text()}`));
  const audits = [];
  for (const route of routes) {
    await page.goto(`${baseUrl}/#/${route}`, { waitUntil: "networkidle" });
    await page.waitForTimeout(250);
    const geometry = await page.evaluate(() => {
      const buttons = [...document.querySelectorAll("button")].filter(button => {
        const style = getComputedStyle(button);
        const box = button.getBoundingClientRect();
        return style.display !== "none" && box.width > 0 && box.height > 0;
      });
      return {
        documentWidth: document.documentElement.scrollWidth,
        viewportWidth: document.documentElement.clientWidth,
        bodyWidth: document.body.scrollWidth,
        horizontalOverflow: document.documentElement.scrollWidth > document.documentElement.clientWidth,
        visibleButtons: buttons.length,
        buttonsBelow44: buttons.filter(button => {
          const box = button.getBoundingClientRect();
          return box.width < 44 || box.height < 44;
        }).length
      };
    });
    audits.push({ route, ...geometry });
    assert.equal(geometry.horizontalOverflow, false, `${name} ${route} 存在横向溢出`);
    await page.screenshot({ path: path.join(output, `${name}-${route.replace("/", "-")}.png`), fullPage: true });
  }

  await page.goto(`${baseUrl}/#/home`, { waitUntil: "networkidle" });
  if (width <= 720) {
    await check(`${name} 更多面板支持打开、Escape 关闭与页面导航`, async () => {
      await page.locator(".bottom-nav button").last().click();
      await page.locator(".more-sheet").waitFor({ state: "visible" });
      await page.screenshot({ path: path.join(output, `${name}-more.png`), fullPage: true });
      await page.keyboard.press("Escape");
      await page.locator(".more-sheet").waitFor({ state: "detached" });
      await page.locator(".bottom-nav button").last().click();
      await page.locator(".more-sheet").getByRole("button", { name: "资料库" }).click();
      await page.waitForURL(/#\/library$/);
      await page.goto(`${baseUrl}/#/home`, { waitUntil: "networkidle" });
    });
    await page.locator(".upload-fab").click();
  } else {
    await page.getByRole("button", { name: "上传中心" }).first().click();
    await page.getByRole("button", { name: "继续上传" }).click();
  }
  await page.locator(".upload-sheet").waitFor({ state: "visible" });
  await page.screenshot({ path: path.join(output, `${name}-upload-sheet.png`), fullPage: true });
  await check(`${name} 上传弹窗可进入上传状态并转入后台`, async () => {
    await page.getByRole("button", { name: "选择演示文件" }).click();
    await page.locator(".selected-upload").waitFor({ state: "visible" });
    await page.getByRole("button", { name: "关闭并在后台继续" }).click();
    await page.locator(".upload-sheet").waitFor({ state: "detached" });
    await page.locator(".toast").waitFor({ state: "visible" });
  });

  await check(`${name} 搜索结果跳转到播放器`, async () => {
    await page.goto(`${baseUrl}/#/search`, { waitUntil: "networkidle" });
    await page.locator(".result-row").first().click();
    await page.waitForURL(/#\/player\//);
    await page.locator(".player-stage").waitFor({ state: "visible" });
  });

  await page.goto(`${baseUrl}/#/player/v1`, { waitUntil: "networkidle" });
  await check(`${name} 播放、倍速和时间点控件`, async () => {
    await page.locator(".main-play").click();
    await page.locator(".main-play .lucide-pause").waitFor({ state: "visible" });
    await page.getByRole("button", { name: "1×", exact: true }).click();
    // 播放器倍速阶梯是 [1, 1.25, 1.5, 2]（main.jsx:679），不是 .5 步进；
    // 旧断言等的是 1.5×，所以这条检查一直是失败的。
    await page.getByRole("button", { name: "1.25×", exact: true }).waitFor({ state: "visible" });
    await page.getByRole("button", { name: "1.25×", exact: true }).click();
    await page.getByRole("button", { name: "1.5×", exact: true }).waitFor({ state: "visible" });
    await page.getByRole("button", { name: "时间点", exact: true }).click();
    await page.locator(".player-drawer").waitFor({ state: "visible" });
    await page.locator(".timeline>button").first().click({ force: true });
    assert.equal(await page.locator('.timeline input[type="range"]').inputValue(), "18");
  });
  await page.screenshot({ path: path.join(output, `${name}-player-markers.png`), fullPage: true });

  await page.goto(`${baseUrl}/#/settings`, { waitUntil: "networkidle" });
  await page.evaluate(() => { document.documentElement.dataset.theme = "dark"; });
  await page.screenshot({ path: path.join(output, `${name}-settings-dark.png`), fullPage: true });

  await check(`${name} 原型控制器切换主题与加载/空/错误状态`, async () => {
    await page.goto(`${baseUrl}/?prototype=1#/settings`, { waitUntil: "networkidle" });
    await page.getByRole("button", { name: "原型" }).click();
    await page.getByLabel("主题").selectOption("dark");
    assert.equal(await page.locator("html").getAttribute("data-theme"), "dark");
    await page.getByLabel("数据状态").selectOption("loading");
    await page.locator(".skeleton-grid").waitFor({ state: "visible" });
    await page.getByLabel("数据状态").selectOption("empty");
    await page.locator(".empty-state").waitFor({ state: "visible" });
    await page.getByLabel("数据状态").selectOption("error");
    await page.locator(".error-state").waitFor({ state: "visible" });
  });
  // ---- 上传中心 / 任务中心：一行三件事 + 手机宽度硬门禁 ----
  const phone = width <= 720;

  await page.goto(`${baseUrl}/#/uploads`, { waitUntil: "networkidle" });
  await check(`${name} 上传中心：分段互斥、失败排最前、列表不再按状态分栏、计数一致`, async () => {
    assert.equal(await page.locator(".state-segments button").count(), 5, "状态分段应为 活动/进行中/等待/失败/已结束");
    assert.equal(await page.locator('.state-segments button[aria-pressed="true"]').count(), 1, "分段必须唯一选中");
    // 列表不再分栏：顶部状态分段已经是筛选器，下面再分组等于把同一件事说两遍
    assert.equal(await page.locator(".task-group").count(), 0, "列表不得再按状态分栏");
    const order = await page.locator(".transfer-row").evaluateAll(nodes => nodes.map(node => (node.className.match(/transfer-row (\w+)/) || [])[1]));
    assert.ok(order.length > 0, "应有任务行");
    const lastFailed = order.lastIndexOf("failed");
    const firstOther = order.findIndex(group => group !== "failed");
    assert.ok(lastFailed < firstOther || firstOther === -1, `失败行必须全部排在最前，实际 ${order.join(",")}`);
    assert.equal(order.filter(group => group === "ended").length, 0, "默认视图不得出现已结束行");
    // 计数必须与同一筛选下的行数一致：之前出现过「分段写 2、分组写 3」的矛盾
    const waitingCount = Number(await page.locator(".state-segments button.waiting b").innerText());
    await page.locator(".state-segments button", { hasText: "等待" }).click();
    assert.equal(await page.locator(".transfer-row.waiting").count(), waitingCount, `等待分段计数 ${waitingCount} 与实际行数不一致`);
    const failedCount = Number(await page.locator(".state-segments button.failed b").innerText());
    await page.locator(".state-segments button", { hasText: "失败" }).click();
    assert.equal(await page.locator(".transfer-row.failed").count(), failedCount, "失败分段计数与实际行数不一致");
    await page.locator(".state-segments button", { hasText: "已结束" }).click();
    assert.ok(await page.locator(".transfer-row.ended").count() > 0, "已结束分段应能看到完成/取消记录");
    await page.locator(".state-segments button", { hasText: "活动" }).click();
  });

  await check(`${name} 上传中心：列式表格（表头 + 固定列 + 空值 — + 对齐）`, async () => {
    const rows = page.locator(".transfer-row");
    assert.ok(await rows.count() > 0, "应有任务行");
    const table = await page.evaluate(() => {
      const rows = [...document.querySelectorAll(".transfer-row")];
      const head = document.querySelector(".row-head-line");
      const cells = ["cell-thumb", "cell-name", "cell-status", "cell-target", "cell-time", "cell-size"];
      const misaligned = [];
      for (const cls of cells) {
        const lefts = [...new Set(rows.map(row => {
          const el = row.querySelector("." + cls);
          return el ? Math.round(el.getBoundingClientRect().left - row.getBoundingClientRect().left) : null;
        }).filter(value => value !== null))];
        if (lefts.length > 1) misaligned.push({ cls, lefts });
      }
      return {
        headLabels: head ? [...head.children].map(child => child.textContent.trim()).filter(Boolean) : null,
        headVisible: head ? getComputedStyle(head).display !== "none" : false,
        misaligned,
        chips: rows.reduce((sum, row) => sum + row.querySelectorAll(".cell-status .chip").length, 0),
        thumbs: rows.reduce((sum, row) => sum + row.querySelectorAll(".cell-thumb").length, 0),
        cols: rows[0] ? rows[0].children.length : 0,
        heights: rows.map(row => Math.round(row.getBoundingClientRect().height)),
        emptyCells: rows.reduce((sum, row) => sum + [...row.querySelectorAll(".cell-target span, .cell-time, .cell-size")].filter(cell => cell.textContent.trim() === "—").length, 0),
        blankCells: rows.reduce((sum, row) => sum + [...row.querySelectorAll(".cell-target span, .cell-time, .cell-size")].filter(cell => !cell.textContent.trim()).length, 0)
      };
    });
    if (phone) {
      // 卡片态：表头隐藏、每行仍是卡片内的同一批单元格
      assert.equal(table.headVisible, false, "窄屏必须隐藏表头行（与 .file-row.file-head 的做法一致）");
      assert.equal(table.thumbs, await rows.count(), "卡片必须有缩略图/通道块");
      assert.equal(table.chips, await rows.count(), "卡片必须有状态胶囊");
    } else {
      assert.ok(table.headVisible, "桌面必须有表头行");
      assert.ok(table.cols >= 6, `桌面行应有 ≥6 列，实际 ${table.cols}`);
      assert.deepEqual(table.misaligned, [], `列未对齐：${JSON.stringify(table.misaligned)}`);
      const spread = Math.max(...table.heights) - Math.min(...table.heights);
      assert.ok(spread <= 8, `行高必须统一，实际极差 ${spread}px`);
    }
    assert.equal(table.blankCells, 0, "空值必须渲染为 —，不能留空白");
  });

  await check(`${name} 状态只出现在状态列，不影响行背景等其余位置`, async () => {
    const snapshot = await page.evaluate(() => {
      const states = {};
      for (const row of document.querySelectorAll(".transfer-row, .task-row")) {
        const state = (row.className.match(/(failed|active|waiting|ended)/) || [])[1];
        if (!state || states[state]) continue;
        const style = getComputedStyle(row);
        const thumb = row.querySelector(".thumb-fallback");
        states[state] = {
          rowBg: style.backgroundColor,
          rowShadow: style.boxShadow,
          thumbBg: thumb ? getComputedStyle(thumb).backgroundColor : null,
          chipText: (row.querySelector(".chip") || {}).textContent || ""
        };
      }
      return states;
    });
    const list = Object.entries(snapshot);
    assert.ok(list.length >= 2, "至少要看到两种状态才能比较");
    const rowBgs = [...new Set(list.map(([, v]) => v.rowBg))];
    const rowShadows = [...new Set(list.map(([, v]) => v.rowShadow))];
    const thumbBgs = [...new Set(list.map(([, v]) => v.thumbBg).filter(Boolean))];
    assert.equal(rowBgs.length, 1, `行背景不得随状态变化：${JSON.stringify(list.map(([k, v]) => [k, v.rowBg]))}`);
    assert.equal(rowShadows.length, 1, `行阴影不得随状态变化：${JSON.stringify(list.map(([k, v]) => [k, v.rowShadow]))}`);
    assert.equal(thumbBgs.length <= 1, true, `缩略图底色不得随状态变化：${JSON.stringify(list.map(([k, v]) => [k, v.thumbBg]))}`);
    for (const [state, value] of list) assert.ok(value.chipText, `状态 ${state} 的胶囊必须存在`);
  });

  await check(`${name} 上传中心：进度语义真实，等待中不画 100%`, async () => {
    const indeterminate = page.locator(".fact-progress[role=progressbar]").filter({ has: page.locator(".bar.indeterminate") }).first();
    if (await indeterminate.count()) assert.ok(await indeterminate.getAttribute("aria-label"), "不确定进度必须有可访问名");
    assert.equal(await page.locator('.transfer-row.waiting .fact-progress[aria-valuenow="100"]').count(), 0, "等待中的任务不得显示 100%");
    const determinate = page.locator(".fact-progress[aria-valuenow]").first();
    if (await determinate.count()) {
      const value = Number(await determinate.getAttribute("aria-valuenow"));
      assert.ok(value > 0 && value <= 100, `确定进度应在 1..100，实际 ${value}`);
    }
  });

  await check(`${name} 上传中心：详情层承载被移走的信息与全部操作`, async () => {
    await page.locator(".transfer-row.failed .cell-name").first().click();
    const sheet = page.locator(".detail-sheet");
    await sheet.waitFor({ state: "visible" });
    assert.equal(await sheet.getAttribute("role"), "dialog", "详情层必须是 dialog");
    assert.equal(await sheet.locator(".stage-list li").count(), 4, "详情层应列出四个处理阶段");
    assert.ok(await sheet.locator(".detail-facts>div").count() >= 4, "详情层应有任务信息表");
    assert.ok(await sheet.locator("footer button").count() >= 2, "详情层应给出全部操作");
    await sheet.getByRole("button", { name: "关闭详情" }).click();
    await sheet.waitFor({ state: "detached" });
  });

  await check(`${name} 上传中心：批量模式只作用于当前可见集合，两个按钮同形`, async () => {
    await page.getByRole("button", { name: "批量", exact: true }).click();
    const bar = page.locator(".selection-bar");
    await bar.waitFor({ state: "visible" });
    assert.equal(await page.locator(".cell-select .checkbox").count(), await page.locator(".transfer-row").count(), "批量模式下每行都有复选框");
    await bar.getByRole("button", { name: "全选本页" }).click();
    const total = await page.locator(".transfer-row").count();
    assert.ok((await bar.locator("strong").innerText()).includes(`已选 ${total} 条`), `已选数量应等于可见行数 ${total}`);
    const retry = bar.getByRole("button", { name: /批量重试/ });
    const cancel = bar.getByRole("button", { name: /批量取消/ });
    assert.ok(await retry.isEnabled() && await cancel.isEnabled(), "选中后两个批量动作都应可用");
    const boxA = await retry.boundingBox(), boxB = await cancel.boundingBox();
    assert.ok(Math.abs(boxA.height - boxB.height) <= 1 && Math.abs(boxA.width - boxB.width) <= 1, "批量重试与批量取消必须同尺寸同形状");
    const min = phone ? 44 : 40;
    for (const box of [boxA, boxB]) assert.ok(box.height >= min, `批量按钮高度 ${box.height} 低于 ${min}`);
    await bar.getByRole("button", { name: "取消全选" }).click();
    await page.getByRole("button", { name: "批量", exact: true }).click();
    await bar.waitFor({ state: "detached" });
  });

  await page.goto(`${baseUrl}/#/tasks`, { waitUntil: "networkidle" });
  await check(`${name} 任务中心：两排分段、四通道资源条、失败排最前、不再分栏`, async () => {
    assert.equal(await page.locator(".state-segments").nth(0).locator("button").count(), 3, "通道分段应为 全部/AI 识别/来源扫描 3 项（上传与下载归上传中心）");
    assert.equal(await page.locator(".state-segments").nth(1).locator("button").count(), 5, "状态分段应为 5 项");
    assert.equal(await page.locator(".lane-strip article").count(), 2, "资源条只应展示本页拥有的两条通道");
    assert.equal(await page.locator(".task-group").count(), 0, "任务列表也不得再按状态分栏");
    const order = await page.locator(".task-row").evaluateAll(nodes => nodes.map(node => (node.className.match(/task-row (\w+)/) || [])[1]));
    assert.ok(order.length > 0, "应有任务行");
    const lastFailed = order.lastIndexOf("failed");
    const firstOther = order.findIndex(group => group !== "failed");
    assert.ok(lastFailed < firstOther || firstOther === -1, `失败任务必须全部排在最前，实际 ${order.join(",")}`);
    // 失败分段的计数必须等于该分段下的行数（含"重试全部失败 (n)"的口径）
    const failedCount = Number(await page.locator(".state-segments").nth(1).locator("button.failed b").innerText());
    const retryAll = await page.getByRole("button", { name: /重试全部失败/ }).innerText();
    assert.ok(retryAll.includes(`(${failedCount})`), `重试全部失败的数量应与失败行数一致：${retryAll} vs ${failedCount}`);
    await page.locator(".state-segments").nth(1).locator("button", { hasText: "失败" }).click();
    assert.equal(await page.locator(".task-row.failed").count(), failedCount, "失败分段计数与实际行数不一致");
    await page.locator(".state-segments").nth(1).locator("button", { hasText: "活动" }).click();
  });

  await check(`${name} 任务中心：通道筛选 + 同样的列式表格`, async () => {
    await page.locator(".state-segments").nth(0).locator("button", { hasText: "AI 识别" }).click();
    const lanes = await page.locator(".task-row").evaluateAll(nodes => nodes.map(node => node.className));
    assert.ok(lanes.length > 0 && lanes.every(value => value.includes("lane-ai")), "通道筛选后只应出现该通道任务");
    const table = await page.evaluate(() => {
      const rows = [...document.querySelectorAll(".task-row")];
      const head = document.querySelector(".row-head-line");
      const cells = ["cell-thumb", "cell-name", "cell-status", "cell-time"];
      const misaligned = [];
      for (const cls of cells) {
        const lefts = [...new Set(rows.map(row => {
          const el = row.querySelector("." + cls);
          return el ? Math.round(el.getBoundingClientRect().left - row.getBoundingClientRect().left) : null;
        }).filter(value => value !== null))];
        if (lefts.length > 1) misaligned.push({ cls, lefts });
      }
      return {
        headVisible: head ? getComputedStyle(head).display !== "none" : false,
        misaligned,
        chips: rows.reduce((sum, row) => sum + row.querySelectorAll(".cell-status .chip").length, 0),
        heights: rows.map(row => Math.round(row.getBoundingClientRect().height)),
        blankCells: rows.reduce((sum, row) => sum + [...row.querySelectorAll(".cell-target span, .cell-time, .cell-size")].filter(cell => !cell.textContent.trim()).length, 0)
      };
    });
    assert.equal(table.chips, await page.locator(".task-row").count(), "每个任务行都必须有状态胶囊");
    if (phone) {
      assert.equal(table.headVisible, false, "窄屏必须隐藏表头行");
    } else {
      assert.ok(table.headVisible, "桌面必须有表头行");
      assert.deepEqual(table.misaligned, [], `任务列未对齐：${JSON.stringify(table.misaligned)}`);
      const spread = Math.max(...table.heights) - Math.min(...table.heights);
      assert.ok(spread <= 8, `任务行高必须统一，实际极差 ${spread}px`);
    }
    assert.equal(table.blankCells, 0, "任务行空值也必须渲染为 —");
    await page.locator(".state-segments").nth(0).locator("button", { hasText: "全部" }).click();
  });

  await check(`${name} 边界：任务中心不含上传/下载分类，计数只算自己的两条通道`, async () => {
    // 1) 不得出现 transfer / download 通道的行或筛选
    assert.equal(await page.locator(".task-row.lane-transfer, .task-row.lane-download").count(), 0, "任务中心不得出现上传转存/后台下载的任务行");
    const laneKeys = await page.locator(".state-segments").nth(0).locator("button").evaluateAll(nodes => nodes.map(node => node.textContent.replace(/\d+$/, "").trim()));
    assert.deepEqual(laneKeys, ["全部", "AI 识别", "来源扫描"], `通道分段只能有这三项，实际 ${JSON.stringify(laneKeys)}`);
    assert.equal(await page.getByRole("button", { name: /上传转存|后台下载/ }).count(), 0, "不得再出现上传转存/后台下载的入口");
    // 2) 计数只能来自自己的两条通道。通道是维度 A、状态是维度 B，
    //    所以不能拿「全部通道」直接比当前行数；要断言的是可证的恒等式：
    //    活动 = 进行中 + 等待 + 失败（并集），全部通道 = 活动 + 已结束（并集），
    //    并且每个状态角标都等于选中它之后实际出现的行数。
    const statusTab = page.locator(".state-segments").nth(1);
    const countOf = async name => Number((await statusTab.locator("button", { hasText: name }).innerText()).replace(/\D/g, ""));
    const allLane = Number((await page.locator(".state-segments").nth(0).locator("button").first().innerText()).replace(/\D/g, ""));
    const moving = await countOf("活动");
    const running = await countOf("进行中");
    const waiting = await countOf("等待");
    const failed = await countOf("失败");
    const ended = await countOf("已结束");
    assert.equal(moving, running + waiting + failed, `活动 ${moving} 应等于 进行中+等待+失败 = ${running + waiting + failed}`);
    assert.equal(allLane, moving + ended, `全部通道 ${allLane} 应等于 活动+已结束 = ${moving + ended}`);
    for (const [name, expected] of [["进行中", running], ["等待", waiting], ["失败", failed], ["已结束", ended]]) {
      await statusTab.locator("button", { hasText: name }).click();
      const rows = await page.locator(".task-row").count();
      assert.equal(rows, expected, `「${name}」角标 ${expected} 与该分段实际行数 ${rows} 不一致`);
    }
    const retryAll = await page.getByRole("button", { name: /重试全部失败/ }).innerText();
    assert.ok(retryAll.includes(`(${failed})`), `重试全部失败 ${retryAll} 应等于本页失败数 ${failed}`);
    await statusTab.locator("button", { hasText: "活动" }).click();
    // 3) 传输通道占用资源时给出让行说明，且链到上传中心
    const note = page.locator(".blocked-note");
    if (await note.count()) {
      const text = await note.innerText();
      assert.ok(/上传转存|后台下载/.test(text), `让行说明应点名阻塞通道，实际「${text}」`);
      assert.ok(await note.getByRole("button", { name: /上传中心/ }).count() > 0, "让行说明必须链到上传中心");
    }
  });

  await check(`${name} 边界：上传中心仍覆盖上传与下载，并指向正确的下一步`, async () => {
    await page.goto(`${baseUrl}/#/uploads`, { waitUntil: "networkidle" });
    assert.equal(await page.locator(".transfer-tabs button").count(), 2, "上传中心必须仍有 上传记录 / 后台下载 两个页签");
    const link = page.locator(".pipeline-link");
    assert.equal(await link.count(), 1, "上传中心应有一条指向任务中心的小字链接");
    const text = await link.innerText();
    assert.ok(/AI 识别/.test(text) && /来源扫描/.test(text), `交叉链接文案必须指向正确的归属，实际「${text}」`);
    assert.ok(!/转存|下载的排队/.test(text), "交叉链接不得再把转存/下载的排队指向任务中心");
  });

  await check(`${name} 需后端支持清单默认隐藏、开启后集中呈现`, async () => {
    await page.goto(`${baseUrl}/?prototype=1#/tasks`, { waitUntil: "networkidle" });
    assert.equal(await page.getByRole("button", { name: /需后端支持/ }).count(), 0, "默认不出现需后端入口");
    await page.getByRole("button", { name: "原型" }).click();
    await page.getByLabel("显示「需后端支持」标注").check();
    await page.getByRole("button", { name: /需后端支持/ }).click();
    const panel = page.locator(".detail-sheet");
    await panel.waitFor({ state: "visible" });
    assert.ok(await panel.locator(".gap-list li").count() >= 4, "需后端清单应列出全部缺口");
    await panel.getByRole("button", { name: "关闭" }).click();
    await page.getByLabel("显示「需后端支持」标注").uncheck();
  });

  await check(`${name} 原生控件已自绘、图标全部正方形且在 4 档尺度内`, async () => {
    await page.goto(`${baseUrl}/#/uploads`, { waitUntil: "networkidle" });
    const selects = await page.evaluate(() => [...document.querySelectorAll("select")].filter(node => getComputedStyle(node).display !== "none").map(node => getComputedStyle(node).appearance || getComputedStyle(node).webkitAppearance));
    for (const appearance of selects) assert.equal(appearance, "none", `选择框必须自绘，实际 appearance=${appearance}`);
    const icons = await page.evaluate(() => [...document.querySelectorAll("svg")].filter(node => { const box = node.getBoundingClientRect(); return box.width > 0 && box.height > 0; }).map(node => { const box = node.getBoundingClientRect(); return { w: Math.round(box.width), h: Math.round(box.height) }; }));
    const nonSquare = icons.filter(icon => Math.abs(icon.w - icon.h) > 1);
    assert.equal(nonSquare.length, 0, `存在非正方形图标 ${JSON.stringify(nonSquare.slice(0, 5))}`);
    const allowed = new Set([14, 16, 20, 24]);
    const off = [...new Set(icons.filter(icon => !allowed.has(icon.w)).map(icon => icon.w))];
    assert.equal(off.length, 0, `图标尺寸超出 4 档尺度：${JSON.stringify(off)}`);
  });

  if (phone) {
    await check(`${name} 手机宽度：列表前高度、首屏完整行数、页高、触控目标`, async () => {
      for (const route of ["uploads", "tasks"]) {
        await page.goto(`${baseUrl}/#/${route}`, { waitUntil: "networkidle" });
        const metrics = await page.evaluate(() => {
          const vis = el => { const style = getComputedStyle(el), box = el.getBoundingClientRect(); return style.display !== "none" && box.width > 0 && box.height > 0; };
          const pageEl = document.querySelector("main.page");
          let above = 0;
          for (const child of pageEl.children) {
            if (child.matches(".data-table, .transfer-list, .transfer-row, .task-row, .task-group, .empty-state")) break;
            if (vis(child)) above += child.getBoundingClientRect().height;
          }
          const rows = [...document.querySelectorAll(".transfer-row, .task-row")];
          const small = [...document.querySelectorAll("button, input, [tabindex]")].filter(vis).filter(node => {
            const wrap = node.closest("label, .bar-field, .cell-select");
            const box = (node.tagName === "INPUT" && wrap ? wrap : node).getBoundingClientRect();
            return box.height < 44;
          }).map(node => (node.closest("label, .bar-field, .cell-select") || node).className || node.tagName);
          return {
            above: Math.round(above),
            full: rows.filter(row => { const box = row.getBoundingClientRect(); return box.top >= 0 && box.bottom <= innerHeight; }).length,
            screens: +(document.documentElement.scrollHeight / innerHeight).toFixed(2),
            overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
            small
          };
        });
        assert.ok(metrics.overflow <= 1, `${route} 横向溢出 ${metrics.overflow}px`);
        assert.ok(metrics.above <= 190, `${route} 列表前 ${metrics.above}px 超过 190px`);
        assert.ok(metrics.full >= 3, `${route} 首屏完整可见行仅 ${metrics.full}，应 ≥3`);
        assert.ok(metrics.screens <= 2, `${route} 页面 ${metrics.screens} 屏，应 ≤2`);
        assert.equal(metrics.small.length, 0, `${route} 触控目标不足 44px：${metrics.small.slice(0, 3).join(", ")}`);
      }
    });
  }

  report.push({ name, viewport: { width, height }, audits, errors: [...new Set(errors)] });
  await context.close();
}
await browser.close();
const result = { report, interactions };
fs.writeFileSync(path.join(output, "report.json"), JSON.stringify(result, null, 2));
console.log(JSON.stringify(result, null, 2));

const failures = interactions.filter(item => item.status === "failed");
if (failures.length) process.exitCode = 1;
