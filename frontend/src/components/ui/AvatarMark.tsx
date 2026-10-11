import { RefreshCw } from "./Icons";
import type { Profile } from "../../types/models";

/** 个人头像：加载中显示旋转指示，加载完成后使用个人资料中的渐变与文字。 */
export function AvatarMark({ profile, className = "", loading = false }: { profile: Profile | null; className?: string; loading?: boolean }) {
  if (loading) return <span className={`generated-avatar avatar-loading ${className}`.trim()} role="status" aria-label="正在加载个人资料"><RefreshCw className="spin" /></span>;
  const primary = profile?.avatar.color || "#3974dc"; const accent = profile?.avatar.accent || "#6f9df1";
  const rgb=/^#([0-9a-f]{6})$/i.exec(primary)?.[1];
  const light=rgb ? [0,2,4].map((offset)=>Number.parseInt(rgb.slice(offset,offset+2),16)).reduce((sum,value,index)=>sum+value*[.2126,.7152,.0722][index],0)>180 : false;
  return <span className={`generated-avatar ${className}`.trim()} style={{ backgroundImage: `linear-gradient(145deg,${primary},${accent})`, color: light ? "#3465af" : "#fff" }}>{profile?.avatar.text || "IF"}</span>;
}
