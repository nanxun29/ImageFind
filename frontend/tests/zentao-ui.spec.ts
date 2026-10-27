import {test,expect} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
for(const width of [390,1440])for(const theme of ['light','dark'] as const)test(`people management and navigation ${width} ${theme}`,async({page})=>{
 await page.setViewportSize({width,height:900});await page.emulateMedia({colorScheme:theme});await fixtures(page);
 const people=[{id:'person1',name:'测试人物',face_count:3,is_named:true},{id:'person2',name:'待合并人物',face_count:1,is_named:true}];
 await page.route('**/api/v1/people/page?*',r=>r.fulfill({json:{items:people,next_cursor:null}}));
 await page.route('**/api/v1/people/person1',r=>r.fulfill({json:people[0]}));
 await page.route('**/api/v1/people/person1/videos/page?*',r=>r.fulfill({json:{items:[],next_cursor:null}}));
 await page.route('**/api/v1/people/person1/faces?*',r=>r.fulfill({json:[]}));
 await page.goto('/');
 if(width<=720){await page.getByRole('button',{name:'打开我的菜单'}).click();await page.getByRole('dialog').getByRole('button',{name:'人物',exact:true}).click()}
 else await page.locator('.sidebar').getByRole('button',{name:'人物',exact:true}).click();
 await page.getByRole('button',{name:'查看 测试人物',exact:true}).click();
 const back=page.locator('.person-detail').getByRole('button',{name:'返回人物',exact:true});await expect(back).toBeVisible();
 await page.screenshot({animations:'disabled',path:`../dist/direct-acceptance/person-${width}-${theme}.png`});
 await page.locator('.person-detail').getByRole('button',{name:'管理人物',exact:true}).click();
 const sheet=page.getByRole('dialog',{name:'管理人物',exact:true});await expect(sheet).toBeVisible();
 await expect(sheet.getByRole('button',{name:'保存人物资料'})).toBeEnabled();await expect(sheet.getByText('待合并人物 · 1 张人脸')).toBeVisible();
 expect(await sheet.evaluate(el=>el.scrollWidth>el.clientWidth+1)).toBe(false);
 await page.screenshot({animations:'disabled',path:`../dist/direct-acceptance/person-edit-${width}-${theme}.png`});
 await page.keyboard.press('Escape');await expect(sheet).toHaveCount(0);await back.click();await expect(page.getByRole('button',{name:'查看 测试人物',exact:true})).toBeVisible();
});
