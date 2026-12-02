import {forwardRef} from 'react';
import * as LegacyIcons from 'lucide-react';
import type {LucideIcon,LucideProps} from 'lucide-react';

// Paths copied from the approved offline prototype. Additional business actions
// use the same canvas, stroke and line caps through this one entry point.
export const prototypeIconPaths = {
  home: 'M3 10 12 3l9 7v10a1 1 0 0 1-1 1h-5v-7H9v7H4a1 1 0 0 1-1-1Z',
  search: 'M21 21l-5-5M18 10a8 8 0 1 1-16 0 8 8 0 0 1 16 0',
  library: 'M4 4v16M8 4v16M12 4v16M16 5l4 14',
  collection: 'M3 7h18v14H3ZM6 3h12M4 5h16M10 11l5 3-5 3Z',
  upload: 'M12 16V3m-5 5 5-5 5 5M4 15v5a1 1 0 0 0 1 1h14a1 1 0 0 0 1-1v-5',
  download: 'M12 3v13m-5-5 5 5 5-5M4 17v4h16v-4',
  task: 'M4 5h4v4H4ZM12 6h8M12 9h5M4 15l2 2 4-4M12 15h8M12 18h5',
  tag: 'M3 3h8l10 10-8 8L3 11ZM7 7h.01',
  people: 'M16 21v-3a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v3M13 6a4 4 0 1 1-8 0 4 4 0 0 1 8 0M17 3a4 4 0 0 1 0 8M22 21v-3a4 4 0 0 0-3-3.87',
  user: 'M20 21v-2a7 7 0 0 0-14 0v2M17 6a4 4 0 1 1-8 0 4 4 0 0 1 8 0',
  settings: 'M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8M10 2h4l1 3 3 1 3 2-1 4 1 4-3 2-3 1-1 3h-4l-1-3-3-1-3-2 1-4-1-4 3-2 3-1Z',
  play: 'm9 5 11 7-11 7Z',
  pause: 'M8 5v14M16 5v14',
  bookmark: 'M6 3h12v18l-6-4-6 4Z',
  heart: 'M20.8 4.6a5.5 5.5 0 0 0-7.8 0L12 5.7l-1.1-1.1a5.5 5.5 0 0 0-7.8 7.8L12 21l8.8-8.6a5.5 5.5 0 0 0 0-7.8',
  clock: 'M12 8v5l3 2M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0',
  arrow: 'm9 5 7 7-7 7',
  back: 'm15 5-7 7 7 7',
  plus: 'M12 5v14M5 12h14',
  close: 'm6 6 12 12M6 18 18 6',
  more: 'M5 12h.01M12 12h.01M19 12h.01',
  grid: 'M3 3h7v7H3ZM14 3h7v7h-7ZM3 14h7v7H3ZM14 14h7v7h-7Z',
  list: 'M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01',
  moon: 'M21 12.8A9 9 0 0 1 11.2 3a9 9 0 1 0 9.8 9.8Z',
  sun: 'M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8M12 2v2M12 20v2M2 12h2M20 12h2M5 5l1 1M18 18l1 1M5 19l1-1M18 6l1-1',
  bell: 'M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4',
  disk: 'M4 3h16v18H4ZM7 7h10M7 16h.01M11 16h.01',
  shield: 'M12 2 3 6v6c0 5 9 10 9 10s9-5 9-10V6ZM8 12l3 3 5-6',
  check: 'm5 12 4 4L19 6',
  info: 'M12 11v6M12 7h.01M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0',
  image: 'M3 3h18v18H3ZM3 17l5-5 4 4 4-7 5 8M7 7h.01',
  film: 'M3 3h18v18H3ZM7 3v18M17 3v18M3 8h4M3 16h4M17 8h4M17 16h4',
  folder: 'M3 5h6l2 2h10v13H3Z',
  network: 'M3 8a14 14 0 0 1 18 0M6 12a9 9 0 0 1 12 0M9 16a4 4 0 0 1 6 0M12 20h.01',
  refresh: 'M20 7v5h-5M4 17v-5h5M5 7a8 8 0 0 1 13-2l2 2M4 17l2 2a8 8 0 0 0 13-2',
  volume: 'M11 4 6 8H2v8h4l5 4ZM15 8a6 6 0 0 1 0 8M18 5a10 10 0 0 1 0 14',
  mute: 'M11 4 6 8H2v8h4l5 4ZM16 9l5 6M16 15l5-6',
  full: 'M8 3H3v5M16 3h5v5M3 16v5h5M21 16v5h-5',
  rewind: 'm11 5-8 7 8 7ZM21 5l-8 7 8 7Z',
  eye: 'M2 12s4-7 10-7 10 7 10 7-4 7-10 7-10-7-10-7ZM15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0',
  logout: 'M9 3H3v18h6M9 12h12m-5-5 5 5-5 5',
  edit: 'm15 4 5 5M4 16 16 4a3 3 0 0 1 4 4L8 20H4ZM14 21h7',
  cpu: 'M7 7h10v10H7ZM4 4h16v16H4ZM9 1v3M15 1v3M9 20v3M15 20v3M1 9h3M1 15h3M20 9h3M20 15h3',
  filter: 'M3 5h18M6 12h12M9 19h6',
  calendar: 'M3 5h18v16H3ZM3 10h18M7 3v4M17 3v4',
  spark: 'm12 3 2.5 6.5L21 12l-6.5 2.5L12 21l-2.5-6.5L3 12l6.5-2.5Z',
  trash: 'M3 6h18M9 6V3h6v3M5 6l1 15h12l1-15M10 10v7M14 10v7',
} as const;
function icon(name:keyof typeof prototypeIconPaths|undefined,Fallback:LucideIcon){
 return forwardRef<SVGSVGElement,LucideProps>(function ImageFindIcon({size=24,strokeWidth=1.7,absoluteStrokeWidth:_absolute,className='',...props},ref){
  const classes=`prototype-icon ${className}`.trim();
  if(!name)return <Fallback ref={ref} size={size} strokeWidth={strokeWidth} className={classes} strokeLinecap="round" strokeLinejoin="round" data-icon="advanced" {...props}/>;
  return <svg ref={ref} width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={strokeWidth} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" className={classes} data-icon={name} {...props}><path d={prototypeIconPaths[name]}/></svg>;
 });
}
export const Activity=icon(undefined,LegacyIcons.Activity);
export const AlertCircle=icon('info',LegacyIcons.AlertCircle);
export const ArrowDown=icon(undefined,LegacyIcons.ArrowDown);
export const ArrowLeft=icon('back',LegacyIcons.ArrowLeft);
export const ArrowUp=icon(undefined,LegacyIcons.ArrowUp);
export const Bell=icon('bell',LegacyIcons.Bell);
export const Bookmark=icon('bookmark',LegacyIcons.Bookmark);
export const Boxes=icon('collection',LegacyIcons.Boxes);
export const CalendarDays=icon('calendar',LegacyIcons.CalendarDays);
export const Check=icon('check',LegacyIcons.Check);
export const CheckCircle2=icon('check',LegacyIcons.CheckCircle2);
export const ChevronDown=icon(undefined,LegacyIcons.ChevronDown);
export const ChevronLeft=icon('back',LegacyIcons.ChevronLeft);
export const ChevronRight=icon('arrow',LegacyIcons.ChevronRight);
export const Clock3=icon('clock',LegacyIcons.Clock3);
export const Cloud=icon(undefined,LegacyIcons.Cloud);
export const Copy=icon(undefined,LegacyIcons.Copy);
export const Download=icon('download',LegacyIcons.Download);
export const ExternalLink=icon(undefined,LegacyIcons.ExternalLink);
export const Eye=icon('eye',LegacyIcons.Eye);
export const EyeOff=icon(undefined,LegacyIcons.EyeOff);
export const Film=icon('film',LegacyIcons.Film);
export const Folder=icon('folder',LegacyIcons.Folder);
export const FolderPlus=icon(undefined,LegacyIcons.FolderPlus);
export const GalleryVerticalEnd=icon('collection',LegacyIcons.GalleryVerticalEnd);
export const Grid2X2=icon('grid',LegacyIcons.Grid2X2);
export const GripVertical=icon(undefined,LegacyIcons.GripVertical);
export const HardDrive=icon('disk',LegacyIcons.HardDrive);
export const House=icon('home',LegacyIcons.House);
export const Image=icon('image',LegacyIcons.Image);
export const ImageDown=icon('download',LegacyIcons.ImageDown);
export const KeyRound=icon(undefined,LegacyIcons.KeyRound);
export const Library=icon('library',LegacyIcons.Library);
export const List=icon('list',LegacyIcons.List);
export const ListChecks=icon('task',LegacyIcons.ListChecks);
export const ListPlus=icon(undefined,LegacyIcons.ListPlus);
export const LockKeyhole=icon(undefined,LegacyIcons.LockKeyhole);
export const LogOut=icon('logout',LegacyIcons.LogOut);
export const Maximize=icon('full',LegacyIcons.Maximize);
export const Menu=icon('list',LegacyIcons.Menu);
export const Moon=icon('moon',LegacyIcons.Moon);
export const MoreHorizontal=icon('more',LegacyIcons.MoreHorizontal);
export const MoreVertical=icon('more',LegacyIcons.MoreVertical);
export const Pause=icon('pause',LegacyIcons.Pause);
export const Pencil=icon('edit',LegacyIcons.Pencil);
export const PictureInPicture=icon(undefined,LegacyIcons.PictureInPicture);
export const Play=icon('play',LegacyIcons.Play);
export const Plus=icon('plus',LegacyIcons.Plus);
export const RefreshCw=icon('refresh',LegacyIcons.RefreshCw);
export const Search=icon('search',LegacyIcons.Search);
export const Settings=icon('settings',LegacyIcons.Settings);
export const Share2=icon(undefined,LegacyIcons.Share2);
export const ShieldCheck=icon('shield',LegacyIcons.ShieldCheck);
export const SkipBack=icon('rewind',LegacyIcons.SkipBack);
export const SkipForward=icon(undefined,LegacyIcons.SkipForward);
export const SlidersHorizontal=icon('filter',LegacyIcons.SlidersHorizontal);
export const Sparkles=icon('spark',LegacyIcons.Sparkles);
export const Sun=icon('sun',LegacyIcons.Sun);
export const Tags=icon('tag',LegacyIcons.Tags);
export const ThumbsUp=icon(undefined,LegacyIcons.ThumbsUp);
export const Trash2=icon('trash',LegacyIcons.Trash2);
export const Upload=icon('upload',LegacyIcons.Upload);
export const UserCircle2=icon('user',LegacyIcons.UserCircle2);
export const Users=icon('people',LegacyIcons.Users);
export const Volume2=icon('volume',LegacyIcons.Volume2);
export const VolumeX=icon('mute',LegacyIcons.VolumeX);
export const Wifi=icon('network',LegacyIcons.Wifi);
export const X=icon('close',LegacyIcons.X);


export const Unlock = icon(undefined,LegacyIcons.LockKeyholeOpen);
