import {api} from './api';

/** Shared by the player and card organizer; creation may also assign videos. */
export function createCollection<T>(name:string,videoIds:string[]=[]):Promise<T>{
  return api<T>('/collections',{method:'POST',body:JSON.stringify({name:name.trim(),video_ids:videoIds})});
}
