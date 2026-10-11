import { expect, test } from "@playwright/test";

for (const width of [1440, 390]) {
  test(`selective storage migration controls fit ${width}px`, async ({ page }) => {
    await page.setViewportSize({ width, height: 960 });
    let migration: unknown = null;
    let submitted: unknown;
    await page.route("**/api/v1/**", async route => {
      const path = new URL(route.request().url()).pathname;
      if (path.endsWith("/migrate")) {
        submitted = route.request().postDataJSON();
        migration = { status: "completed", progress: 1, target: "/vol2/data", categories: ["thumbnails"] };
      }
      const body = path.endsWith("/locations") ? {
        target_root: "", migration,
        categories: [
          { id: "thumbnails", label: "缩略图", path: "/vol1/VeryLongServerDirectory/ImageFind/data/thumbnails", bytes: 10485760, available_bytes: 1024**4 },
          { id: "upload_recovery", label: "上传恢复副本", path: "/vol1/ImageFind/data/upload-staging", bytes: 1024**3, available_bytes: 1024**4 },
        ],
      } : path.endsWith("/content-hashes") ? { total: 200, verified: 30, paused: true } : { configured: false };
      await route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
    });
    await page.goto("/");
    await page.evaluate(async () => {
      const { default: React } = await import("/node_modules/.vite/deps/react.js");
      const { default: { createRoot } } = await import("/node_modules/.vite/deps/react-dom_client.js");
      const { StorageLocationsPanel } = await import("/src/components/StorageLocationsPanel.tsx");
      const container = document.createElement("main");
      container.className = "panel";
      container.style.cssText = "max-width:1000px;margin:16px auto;padding:16px";
      document.body.replaceChildren(container);
      createRoot(container).render(React.createElement(StorageLocationsPanel));
    });
    await expect(page.getByText("AI 索引由 PostgreSQL", { exact: false })).toBeVisible();
    await page.getByLabel("统一目标目录").fill("/vol2/data");
    await page.getByLabel("缩略图", { exact: false }).check();
    await expect(page.getByLabel("上传恢复副本", { exact: false })).not.toBeChecked();
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
    await page.screenshot({ path: `../.playwright-results/storage-locations-${width}.png`, fullPage: true });
    await page.getByRole("button", { name: "迁移所选数据" }).click();
    await expect(page.getByRole("button", { name: "校验并清理旧副本" })).toBeVisible();
    expect(submitted).toEqual({ target: "/vol2/data", categories: ["thumbnails"] });
    await expect(page.getByRole("button", { name: "迁移所选数据" })).toBeDisabled();
  });
}
