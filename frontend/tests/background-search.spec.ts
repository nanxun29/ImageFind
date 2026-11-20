import {expect, test} from "@playwright/test";
import {fixtures} from "./fixtures/quality-support";

test("background search survives navigation and reload", async ({page}) => {
  await page.setViewportSize({width: 1440, height: 900});
  await fixtures(page);
  let submitted = 0;
  let status = "queued";
  await page.route("**/api/v1/search-tasks", route => {
    if (route.request().method() === "POST") {
      submitted++;
      return route.fulfill({status: 202, json: {id: "search-1", status}});
    }
    return route.fulfill({json: submitted ? [
      {id: "search-1", status, label: "森林", created_at: new Date().toISOString()},
    ] : []});
  });
  await page.route("**/api/v1/search-tasks/search-1/results", route => route.fulfill({json: {
    items: [{
      frame_id: "forest-frame", video_id: "v0", display_name: "森林视频",
      timestamp_ms: 1000, segment_start_ms: 1000, segment_end_ms: 2000,
      match_sources: ["subtitle"], score: 0.9, match_details: [{text: "森林字幕"}],
    }],
    next_cursor: null, total_candidates: 1,
  }}));

  await page.goto("/");
  const input = page.locator(".global-search input:not([type=file])");
  await input.fill("森林");
  await input.press("Enter");
  await expect(page.getByText("搜索正在后台进行，可以离开此页")).toBeVisible();
  await page.locator(".sidebar").getByRole("button", {name: "首页", exact: true}).click();
  status = "completed";
  await page.reload();
  await page.getByRole("button", {name: "近期搜索", exact: true}).click();
  const dialog = page.getByRole("dialog", {name: "近期搜索"});
  await expect(dialog).toContainText("已完成");
  await dialog.getByRole("button", {name: "查看结果"}).click();
  await expect(page.locator(".match-excerpt")).toHaveText("森林字幕");
  expect(submitted).toBe(1);
});
