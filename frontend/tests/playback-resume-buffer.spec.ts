import {expect, test} from "@playwright/test";
import {fixtures} from "./fixtures/quality-support";

for (const width of [390, 1440]) {
  test(`ordinary playback resumes the latest server position and seeks once per drag at ${width}px`, async ({page}) => {
    await page.setViewportSize({width, height: 900});
    await fixtures(page);
    let progress = 45000;
    let stamp: string | null = "2026-11-12T00:00:00Z";
    const writes: Array<{progress_ms: number; base_last_played_at: string}> = [];
    await page.route("**/api/v1/videos/v0", route => route.fulfill({json: {
      id: "v0", title: "测试视频 0", progress_ms: progress, completed: false,
      last_played_at: stamp, duration_ms: 120000,
    }}));
    await page.route("**/api/v1/videos/v0/state", route => {
      const body = route.request().postDataJSON();
      writes.push(body);
      if (body.base_last_played_at !== stamp) return route.fulfill({status: 409, json: {detail: "进度已更新"}});
      progress = body.progress_ms;
      stamp = new Date().toISOString();
      return route.fulfill({json: {...body, last_played_at: stamp}});
    });
    await page.goto("/");
    const play = () => page.locator(".video-card:visible").first().click();
    await play();
    const video = page.locator("video");
    await expect(video).toHaveJSProperty("currentTime", 45);
    await video.evaluate(element => {
      const native = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, "currentTime")!;
      Object.defineProperties(element, {
        buffered: {value: {length: 1, start: () => 30, end: () => 90}},
        readyState: {value: 4},
        currentTime: {
          get: () => native.get!.call(element),
          set: (value: number) => {
            native.set!.call(element, value);
            element.dataset.seeks = String(Number(element.dataset.seeks ?? 0) + 1);
            element.dispatchEvent(new Event("waiting"));
            element.dispatchEvent(new Event("seeked"));
          },
        },
      });
    });
    const slider = page.getByRole("slider", {name: "播放进度"});
    await slider.scrollIntoViewIfNeeded();
    const box = (await slider.boundingBox())!;
    await page.mouse.move(box.x + box.width * .42, box.y + box.height / 2);
    await page.mouse.down();
    await page.mouse.move(box.x + box.width * .57, box.y + box.height / 2, {steps: 5});
    await expect(video).not.toHaveAttribute("data-seeks", "1");
    await page.mouse.up();
    await expect(video).toHaveAttribute("data-seeks", "1");
    await expect(page.getByRole("status", {name: "加载中"})).toHaveCount(0);
    await expect.poll(() => writes.some(body => body.progress_ms > 50000)).toBe(true);
    await page.goBack();
    await play();
    await expect(video).toHaveJSProperty("currentTime", progress / 1000);
    await page.goBack();
    await expect(video).toHaveCount(0);
    progress = 0;
    stamp = null;
    await page.evaluate(() => localStorage.setItem("imagefind:playback:/:v0", JSON.stringify({
      progress_ms: 90000, completed: false, baseline: "old-version",
    })));
    await play();
    await expect(video).toHaveJSProperty("currentTime", 0);
    expect(writes.some(body => body.progress_ms === 90000)).toBe(false);
  });
}
