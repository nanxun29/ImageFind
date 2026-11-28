import type {Page, Route} from "@playwright/test";

type Reply = NonNullable<Parameters<Route["fulfill"]>[0]>;
type SearchQuery = Record<string, unknown>;
type SearchResponder = (route: {
  request: () => {postDataJSON: () => SearchQuery};
  fulfill: (reply: Reply) => Promise<void>;
}) => Promise<void>;

export async function mockCompletedSearch(page: Page, respond: SearchResponder) {
  const tasks = new Map<string, {query: SearchQuery; result: Reply}>();
  let nextId = 0;
  await page.route("**/api/v1/search-tasks", async route => {
    if (route.request().method() === "GET") {
      await route.fulfill({json: [...tasks].reverse().map(([id, {query}]) => ({
        id, label: query.image_id ? "图片搜索" : query.text,
        status: "completed", created_at: new Date().toISOString(),
      }))});
      return;
    }
    const query = route.request().postDataJSON();
    await respond({
      request: () => ({postDataJSON: () => query}),
      fulfill: async result => {
        if (result.status && result.status >= 400) {
          await route.fulfill(result);
          return;
        }
        const id = String(++nextId);
        tasks.set(id, {query, result});
        await route.fulfill({status: 202, json: {id, status: "queued"}});
      },
    });
  });
  await page.route(/\/api\/v1\/search-tasks\/\d+\/results(\?.*)?$/, async route => {
    const url = new URL(route.request().url());
    const task = tasks.get(url.pathname.split("/").at(-2) ?? "");
    if (!task) return route.fulfill({status: 404, json: {detail: "任务不存在"}});
    const cursor = url.searchParams.get("cursor");
    if (!cursor) return route.fulfill(task.result);
    await respond({
      request: () => ({postDataJSON: () => ({...task.query, cursor})}),
      fulfill: reply => route.fulfill(reply),
    });
  });
}
