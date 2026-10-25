import {useCallback,useEffect,useRef,useState} from 'react';
import {api} from '../api';

export function useDirectoryPage<T extends {id:string}>(path:string,revision=0){
  const [items,setItems]=useState<T[]>([]),[next,setNext]=useState<string|null>(null),[busy,setBusy]=useState(true),[error,setError]=useState('');
  const generation=useRef(0),pending=useRef(false),controller=useRef<AbortController|null>(null);
  const load=useCallback(async(cursor:string|null=null,reset=false)=>{
    if(pending.current&&!reset)return;
    if(reset){generation.current++;controller.current?.abort();setItems([]);setNext(null)}
    const epoch=generation.current,abort=new AbortController();controller.current=abort;pending.current=true;setBusy(true);setError('');
    try{const query=new URLSearchParams({limit:'30'});if(cursor)query.set('cursor',cursor);
      const result=await api<{items:T[];next_cursor:string|null}>(`${path}${path.includes('?')?'&':'?'}${query}`,{signal:abort.signal});
      if(epoch!==generation.current||abort.signal.aborted)return;
      if(!result||!Array.isArray(result.items))throw new Error('列表数据格式无效，请刷新或检查服务端版本');
      setItems(old=>reset?result.items:[...old,...result.items.filter(item=>!old.some(value=>value.id===item.id))]);setNext(result.next_cursor);
    }catch(reason){if(epoch===generation.current&&!abort.signal.aborted)setError((reason as Error).message)}
    finally{if(epoch===generation.current){pending.current=false;setBusy(false)}}
  },[path]);
  useEffect(()=>{const requests=generation;void load(null,true);return()=>{requests.current++;controller.current?.abort();pending.current=false}},[load,revision]);
  return {items,next,busy,error,more:()=>load(next),refresh:()=>load(null,true)};
}
