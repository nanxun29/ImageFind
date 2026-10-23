export function transferSize(bytes: number): string {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let value = Math.max(0, Number.isFinite(bytes) ? bytes : 0), unit = 0;
  while (value >= 1024 && unit < units.length - 1) { value /= 1024; unit++; }
  return `${unit ? Number(value.toFixed(2)) : Math.round(value)} ${units[unit]}`;
}
export function transferBytes(done: number, total?: number | null): string {
  return `${transferSize(done)} / ${total && total > 0 ? transferSize(total) : '大小未知'}`;
}
export function transferRemaining(done:number,total?:number|null,speed?:number|null):string {
  if(!Number.isFinite(done)||!total||!Number.isFinite(total)||total<=done||!speed||!Number.isFinite(speed)||speed<=0)return '';
  const seconds=Math.ceil((total-Math.max(0,done))/speed);
  const minutes=Math.ceil(seconds/60);
  const duration=seconds<60?`${Math.max(1,Math.ceil(seconds/5)*5)} 秒`:seconds<3600?`${Math.ceil(seconds/60)} 分钟`:`${Math.floor(minutes/60)} 小时${minutes%60?` ${minutes%60} 分钟`:''}`;
  return `预计剩余 ${duration}`;
}
export function transferSpeed(speed?: number | null,done?:number,total?:number|null): string {
  const label=speed == null ? '计算中' : `${transferSize(speed)}/s`;
  const remaining=done===undefined?'':transferRemaining(done,total,speed);
  return `${label}${remaining?` · ${remaining}`:''}`;
}
export class TransferRate {
  private samples: Array<[number, number]> = [];
  sample(done: number, now = performance.now()): void {
    if (this.samples.length && done < this.samples[this.samples.length - 1][1]) this.samples = [];
    this.samples.push([now, done]);
    while (this.samples.length > 2 && now - this.samples[1][0] >= 8000) this.samples.shift();
  }
  speed(now = performance.now()): number | null {
    if (this.samples.length < 2) return null;
    const first = this.samples[0], last = this.samples[this.samples.length - 1];
    if (now - last[0] >= 3000) return 0;
    return now > first[0] ? Math.max(0, (last[1] - first[1]) * 1000 / (now - first[0])) : null;
  }
}
