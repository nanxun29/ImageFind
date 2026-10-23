import {test, expect} from '@playwright/test';
import {TransferRate, transferBytes, transferSpeed, transferRemaining} from '../src/transferMetrics';

test('byte formatting and rates handle unknown totals, retries and stalls', () => {
  expect(transferBytes(256 * 1024 ** 2, 1024 ** 3)).toBe('256 MB / 1 GB');
  expect(transferBytes(0)).toBe('0 B / 大小未知');
  expect(transferSpeed(1536)).toBe('1.5 KB/s');
  expect(transferSpeed(null)).toBe('计算中');
  const rate = new TransferRate();
  rate.sample(1000, 0);
  expect(rate.speed(0)).toBeNull();
  rate.sample(2024, 1000);
  expect(rate.speed(1000)).toBe(1024);
  expect(rate.speed(4000)).toBe(0);
  rate.sample(1000, 4000);
  expect(rate.speed(4000)).toBeNull();
});

test('remaining time hides unknown, stalled and completed transfers',()=>{
 expect(transferRemaining(100,1000,100)).toBe('预计剩余 10 秒');
 expect(transferRemaining(0,120000,1000)).toBe('预计剩余 2 分钟');
 expect(transferRemaining(0,7200000,1000)).toBe('预计剩余 2 小时');
 for(const [done,total,speed] of [[0,null,10],[0,100,null],[0,100,0],[100,100,10],[110,100,10],[0,100,Infinity]])expect(transferRemaining(done!,total,speed)).toBe('');
});
