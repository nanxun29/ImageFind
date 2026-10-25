import {test,expect} from '@playwright/test';
for(const width of [390,1440])test(`manual duplicate checks, paging, evidence and explicit deletion ${width}`,async({page})=>{
 await page.setViewportSize({width,height:1000});
 const video=(id:string)=>({id,title:`测试视频 ${id}`,fingerprint:`fp-${id}`,duration_ms:180000,size_bytes:300000000,width:1920,height:1080,source_name:'测试来源'});
 const item=(id:string,stale=false)=>({id,kind:'overlap',stale,left:video('a'),right:video('b'),evidence:{left_start_ms:30000,left_end_ms:90000,right_start_ms:1000,right_end_ms:61000,matched_frames:7}});
 let run=false,analyzed=0,deleted=0,dismissed=0;
 await page.route('**/api/v1/duplicate-suggestions**',route=>{
  const url=new URL(route.request().url());
  if(url.pathname.endsWith('/analyze')){analyzed++;run=true;return route.fulfill({status:202,json:{job_id:'check'}})}
  if(url.pathname.endsWith('/dismiss')){dismissed++;return route.fulfill({status:204,body:''})}
  return route.fulfill({json:{items:run?(url.searchParams.has('after')?[item('two',true)]:[item('one')]):[],next_cursor:run&&!url.searchParams.has('after')?'one':null,run:run?{id:'check',status:'completed',progress:1,message:'检查完成',stats:{indexed_videos:3,total_videos:4}}:null}});
 });
 await page.route('**/api/v1/videos/a?**',route=>{deleted++;expect(route.request().method()).toBe('DELETE');expect(new URL(route.request().url()).searchParams.get('expected_fingerprint')).toBe('fp-a');return route.fulfill({json:{source_deleted:true}})});
 await page.goto('/tests/fixtures/duplicates.html');
 await expect(page.getByText('点击“检查重复内容”开始，已有文件不会自动删除。')).toBeVisible();
 expect(analyzed).toBe(0);expect(deleted).toBe(0);
 await page.getByRole('button',{name:'检查重复内容',exact:true}).click();
 await expect(page.getByText('部分片段重叠',{exact:true})).toHaveCount(1);
 await expect(page.getByText('匹配片段 0:30–1:30 · 7 个画面')).toBeVisible();
 await page.getByRole('button',{name:'播放对比：测试视频 a',exact:true}).click();
 await expect(page.getByText('播放 a：30000',{exact:true})).toBeVisible();
 await page.getByRole('button',{name:'加载更多',exact:true}).click();
 await expect(page.getByText('部分片段重叠',{exact:true})).toHaveCount(2);
 await expect(page.getByRole('button',{name:'移入回收站：测试视频 a',exact:true}).last()).toBeDisabled();
 expect(deleted).toBe(0);
 page.once('dialog',dialog=>dialog.dismiss());
 await page.getByRole('button',{name:'移入回收站：测试视频 a',exact:true}).first().click();expect(deleted).toBe(0);
 page.once('dialog',dialog=>dialog.accept());
 await page.getByRole('button',{name:'移入回收站：测试视频 a',exact:true}).first().click();
 await expect(page.getByText('视频已移入回收站',{exact:true})).toBeVisible();expect(deleted).toBe(1);
 await page.getByRole('button',{name:'忽略此建议',exact:true}).first().click();
 await expect(page.getByText('已忽略这条建议',{exact:true})).toBeVisible();expect(dismissed).toBe(1);
 expect(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth)).toBe(true);
});
