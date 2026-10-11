import { expect, test } from "@playwright/test";
import { createHash } from "node:crypto";

test("streaming SHA-256 matches standard vectors across boundaries", async ({ page }) => {
  await page.goto("/");
  for (const length of [0, 1, 55, 56, 63, 64, 65, 1000, 4 * 1024**2 + 17]) {
    const expected = createHash("sha256").update(Buffer.alloc(length, 0x61)).digest("hex");
    const actual = await page.evaluate(async length => {
      const { Sha256 } = await import("/src/sha256.ts");
      const hash = new Sha256();
      for (let offset = 0; offset < length; offset += 137) hash.update(new Uint8Array(Math.min(137, length - offset)).fill(0x61));
      return hash.digest();
    }, length);
    expect(actual).toBe(expected);
  }
});

test("one unreadable file remains identifiable and does not stop the batch", async ({ page }) => {
  const created: string[] = [];
  await page.route("**/api/v1/**", async route => {
    const path = new URL(route.request().url()).pathname;
    let body: unknown = { configured: false };
    if (path.endsWith("/uploads") && route.request().method() === "POST") {
      const data = route.request().postDataJSON();
      created.push(data.filename);
      expect(data.sha256).toHaveLength(64);
      expect(data.client_task_id).toBeTruthy();
      body = { id: data.client_task_id, status: "receiving", chunk_size: 1024, total_chunks: 1 };
    } else if (path.endsWith("/complete")) body = { completed: true };
    await route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
  });
  await page.goto("/");
  await page.evaluate(async () => {
    const NativeWorker = window.Worker;
    window.Worker = class extends NativeWorker {
      postMessage(file: File) {
        if (file.name === "blocked.mp4") setTimeout(() => this.onmessage?.call(this, new MessageEvent("message", { data: { name: "NotReadableError", error: "permission revoked" } })), 0);
        else super.postMessage(file);
      }
    };
    const { UploadQueue } = await import("/src/uploadQueue.ts");
    const queue = new UploadQueue();
    (window as unknown as { testQueue: typeof queue }).testQueue = queue;
    await queue.setAccount("reliability-test");
    await queue.start();
    await queue.enqueue([new File(["first"], "first.mp4"), new File(["bad"], "blocked.mp4"), new File(["last"], "last.mp4")], { sourceId: "source", relativePath: "", conflict: "rename" });
  });
  await expect.poll(() => page.evaluate(() => (window as unknown as { testQueue: { snapshot(): Array<{ status: string }> } }).testQueue.snapshot().map(e => e.status))).toEqual(["transferring", "needs-file", "transferring"]);
  const failed = await page.evaluate(() => (window as unknown as { testQueue: { snapshot(): Array<{ name: string; error: string; stage: string }> } }).testQueue.snapshot()[1]);
  expect(failed.name).toBe("blocked.mp4");
  expect(failed.stage).toBe("hashing");
  expect(failed.error).toContain("permission revoked");
  expect(created).toEqual(["first.mp4", "last.mp4"]);
});

test("transient failures retry and pause cancels a scheduled retry", async ({ page }) => {
  let attempts = 0;
  await page.route("**/api/v1/**", async route => {
    const path = new URL(route.request().url()).pathname;
    let body: unknown = { configured: false };
    if (path.endsWith("/uploads") && route.request().method() === "POST") {
      const data = route.request().postDataJSON();
      body = { id: data.client_task_id, status: "receiving", chunk_size: 1024, total_chunks: 1 };
    } else if (path.includes("/chunks/")) {
      attempts++;
      await route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ detail: "temporary outage" }) });
      return;
    }
    await route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
  });
  await page.goto("/");
  await page.evaluate(async () => {
    const { UploadQueue } = await import("/src/uploadQueue.ts");
    const queue = new UploadQueue();
    (window as unknown as { testQueue: typeof queue }).testQueue = queue;
    await queue.setAccount("retry-test");
    await queue.start();
    await queue.enqueue([new File(["data"], "retry.mp4")], { sourceId: "source", relativePath: "", conflict: "rename" });
  });
  await expect.poll(() => attempts).toBe(1);
  await page.evaluate(async () => {
    const queue = (window as unknown as { testQueue: { snapshot(): Array<{ id: string }>; pause(id: string): Promise<void> } }).testQueue;
    await queue.pause(queue.snapshot()[0].id);
  });
  await page.waitForTimeout(1600);
  expect(attempts).toBe(1);
  expect(await page.evaluate(() => (window as unknown as { testQueue: { snapshot(): Array<{ status: string }> } }).testQueue.snapshot()[0].status)).toBe("paused");
});

test("transient chunk errors succeed on the fourth attempt", async ({ page }) => {
  let attempts = 0;
  await page.route("**/api/v1/**", async route => {
    const path = new URL(route.request().url()).pathname;
    let body: unknown = { configured: false };
    if (path.endsWith("/uploads") && route.request().method() === "POST") {
      const data = route.request().postDataJSON();
      body = { id: data.client_task_id, status: "receiving", chunk_size: 1024, total_chunks: 1 };
    } else if (path.includes("/chunks/") && ++attempts < 4) {
      await route.fulfill({ status: 503, contentType: "application/json", body: '{"detail":"temporary outage"}' });
      return;
    } else if (path.endsWith("/complete")) body = { completed: true };
    await route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
  });
  await page.goto("/");
  await page.evaluate(async () => {
    const { UploadQueue } = await import("/src/uploadQueue.ts");
    const queue = new UploadQueue();
    (window as unknown as { testQueue: typeof queue }).testQueue = queue;
    await queue.setAccount("four-attempt-test");
    await queue.start();
    await queue.enqueue([new File(["data"], "retry.mp4")], { sourceId: "source", relativePath: "", conflict: "rename" });
  });
  await expect.poll(() => page.evaluate(() => (window as unknown as { testQueue: { snapshot(): Array<{ status: string }> } }).testQueue.snapshot()[0].status), { timeout: 25000 }).toBe("transferring");
  expect(attempts).toBe(4);
});

test("same-name files remain independent and ambiguous re-selection is refused", async ({ page }) => {
  await page.route("**/api/v1/**", route => route.fulfill({ contentType: "application/json", body: '{"configured":false}' }));
  await page.goto("/");
  const result = await page.evaluate(async () => {
    const NativeWorker = window.Worker;
    window.Worker = class extends NativeWorker {
      postMessage() { setTimeout(() => this.onmessage?.call(this, new MessageEvent("message", { data: { name: "NotReadableError", error: "file moved" } })), 0); }
    };
    const { UploadQueue } = await import("/src/uploadQueue.ts");
    const queue = new UploadQueue();
    await queue.setAccount("ambiguous-test");
    await queue.start();
    await queue.enqueue([new File(["aaaa"], "same.mp4"), new File(["bbbb"], "same.mp4")], { sourceId: "source", relativePath: "", conflict: "rename" });
    while (queue.snapshot().some(e => e.status !== "needs-file")) await new Promise(resolve => setTimeout(resolve, 10));
    const selected = await queue.attachFiles([new File(["aaaa"], "same.mp4")]);
    queue.stop();
    return { count: queue.snapshot().length, ...selected };
  });
  expect(result.count).toBe(2);
  expect(result.attached).toBe(0);
  expect(result.errors[0]).toContain("同名任务");
});
