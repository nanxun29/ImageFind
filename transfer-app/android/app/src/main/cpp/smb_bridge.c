#include <jni.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <smb2/smb2.h>
#include <smb2/libsmb2.h>

typedef struct { char *p; size_t n,cap; } text;
static void add(text *t,const char *s) {
  size_t n=strlen(s); if(t->n+n+1>t->cap){t->cap=(t->n+n+1)*2; t->p=realloc(t->p,t->cap);}
  memcpy(t->p+t->n,s,n+1);t->n+=n;
}
static void quote(text *t,const char *s) {
  add(t,"\""); for(const unsigned char *p=(const unsigned char*)s;*p;p++) {
    char b[8]; if(*p=='"'||*p=='\\'){b[0]='\\';b[1]=*p;b[2]=0;add(t,b);}
    else if(*p<32){snprintf(b,sizeof(b),"\\u%04x",*p);add(t,b);}
    else {b[0]=*p;b[1]=0;add(t,b);}
  } add(t,"\"");
}
static char *utf8(JNIEnv *e,jstring value) {
  if(!value) return strdup("");
  jclass cls=(*e)->FindClass(e,"java/lang/String");
  jmethodID method=(*e)->GetMethodID(e,cls,"getBytes","(Ljava/lang/String;)[B");
  jstring encoding=(*e)->NewStringUTF(e,"UTF-8");
  jbyteArray bytes=(*e)->CallObjectMethod(e,value,method,encoding);
  jsize n=(*e)->GetArrayLength(e,bytes);char *out=calloc(n+1,1);
  (*e)->GetByteArrayRegion(e,bytes,0,n,(jbyte*)out);
  (*e)->DeleteLocalRef(e,bytes);(*e)->DeleteLocalRef(e,encoding);(*e)->DeleteLocalRef(e,cls);return out;
}
static void attributes(text *out,struct smb2_stat_64 *s) {
  char buffer[200];snprintf(buffer,sizeof(buffer),"\"size\":%llu,\"modified\":%llu,\"kind\":\"%s\"",
    (unsigned long long)s->smb2_size,(unsigned long long)s->smb2_mtime,
    s->smb2_type==SMB2_TYPE_DIRECTORY?"folder":s->smb2_type==SMB2_TYPE_FILE?"file":"special");add(out,buffer);
}
JNIEXPORT jbyteArray JNICALL Java_com_imagefind_transfer_NativeSmb_perform(
 JNIEnv *e,jobject self,jstring server,jstring share,jstring user,jstring password,jstring domain,
 jstring path,jstring destination,jstring local,jstring operation,jboolean encrypt,jstring key) {
 char *host=utf8(e,server),*root=utf8(e,share),*u=utf8(e,user),*pw=utf8(e,password),*d=utf8(e,domain);
 char *p=utf8(e,path),*to=utf8(e,destination),*file=utf8(e,local),*op=utf8(e,operation);
 text out={0};int rc=0;struct smb2_context *s=smb2_init_context();
 if(!s){add(&out,"{\"error\":\"无法创建 SMB 连接\"}");goto done;}
 smb2_set_timeout(s,15);smb2_set_user(s,u);smb2_set_password(s,pw);smb2_set_domain(s,d);
 smb2_set_security_mode(s,SMB2_NEGOTIATE_SIGNING_ENABLED);if(encrypt)smb2_set_seal(s,1);
 rc=smb2_connect_share(s,host,root,u);if(rc<0)goto failure;
 if(!strcmp(op,"list")) {
   struct smb2dir *dir=smb2_opendir(s,p);if(!dir){rc=-1;goto failure;}add(&out,"{\"items\":[");
   struct smb2dirent *item;int first=1;
   while((item=smb2_readdir(s,dir))){if(!strcmp(item->name,".")||!strcmp(item->name,".."))continue;
     if(!first)add(&out,",");first=0;add(&out,"{\"name\":");quote(&out,item->name);add(&out,",");attributes(&out,&item->st);add(&out,"}");}
   smb2_closedir(s,dir);add(&out,"]}");
 } else if(!strcmp(op,"stat")){struct smb2_stat_64 st;rc=smb2_stat(s,p,&st);if(rc<0)goto failure;add(&out,"{");attributes(&out,&st);add(&out,"}");
 } else if(!strcmp(op,"mkdir")){rc=smb2_mkdir(s,p);if(rc<0)goto failure;add(&out,"{}");
 } else if(!strcmp(op,"rename")){rc=smb2_rename(s,p,to);if(rc<0)goto failure;add(&out,"{}");
 } else if(!strcmp(op,"delete")){struct smb2_stat_64 st;rc=smb2_stat(s,p,&st);if(rc<0)goto failure;
   rc=st.smb2_type==SMB2_TYPE_DIRECTORY?smb2_rmdir(s,p):smb2_unlink(s,p);if(rc<0)goto failure;add(&out,"{}");
 } else if(!strcmp(op,"range")) {
   unsigned long long offset=0,length=0;
   if(sscanf(to,"%llu,%llu",&offset,&length)!=2||length>2097152){rc=-1;goto failure;}
   struct smb2fh *handle=smb2_open(s,p,O_RDONLY);if(!handle){rc=-1;goto failure;}
   FILE *stream=fopen(file,"wb");if(!stream){smb2_close(s,handle);rc=-1;goto failure;}
   uint8_t buffer[65536];unsigned long long at=0;
   jclass cls=(*e)->GetObjectClass(e,self);jmethodID cancelled=(*e)->GetMethodID(e,cls,"isCancelled","(Ljava/lang/String;)Z");
   while(at<length){if((*e)->CallBooleanMethod(e,self,cancelled,key)){rc=-1;break;}
     uint32_t count=(uint32_t)((length-at)>sizeof(buffer)?sizeof(buffer):(length-at));
     int n=smb2_pread(s,handle,buffer,count,offset+at);if(n<0){rc=n;break;}if(!n)break;
     if(fwrite(buffer,1,n,stream)!=(size_t)n){rc=-1;break;}at+=(unsigned)n;
   }
   if(fclose(stream))rc=-1;if(smb2_close(s,handle)<0)rc=-1;(*e)->DeleteLocalRef(e,cls);
   if(rc<0)goto failure;add(&out,"{}");
 } else if(!strcmp(op,"read")||!strcmp(op,"write")) {
   int writing=!strcmp(op,"write");struct smb2fh *handle=smb2_open(s,p,writing?(O_WRONLY|O_CREAT|O_TRUNC):O_RDONLY);
   if(!handle){rc=-1;goto failure;}FILE *stream=fopen(file,writing?"rb":"wb");
   if(!stream){smb2_close(s,handle);rc=-1;goto failure;}uint8_t *buffer=malloc(262144);
   jclass cls=(*e)->GetObjectClass(e,self);jmethodID cancelled=(*e)->GetMethodID(e,cls,"isCancelled","(Ljava/lang/String;)Z");
   for(;;){if((*e)->CallBooleanMethod(e,self,cancelled,key)){rc=-1;break;}
     if(writing){size_t n=fread(buffer,1,262144,stream);if(!n){if(ferror(stream))rc=-1;break;}
       size_t at=0;while(at<n){int sent=smb2_write(s,handle,buffer+at,(uint32_t)(n-at));if(sent<=0){rc=-1;break;}at+=sent;}if(rc<0)break;
     }else{int n=smb2_read(s,handle,buffer,262144);if(n<0){rc=n;break;}if(!n)break;if(fwrite(buffer,1,n,stream)!=(size_t)n){rc=-1;break;}}
   }
   free(buffer);if(fclose(stream))rc=-1;if(smb2_close(s,handle)<0)rc=-1;(*e)->DeleteLocalRef(e,cls);
   if(rc<0)goto failure;add(&out,"{}");
 } else {rc=-1;goto failure;}
 goto disconnect;
failure:
 free(out.p);out=(text){0};add(&out,"{\"error\":");quote(&out,smb2_get_error(s));
 char error[64];snprintf(error,sizeof(error),",\"code\":%d}",rc);add(&out,error);
disconnect:smb2_disconnect_share(s);smb2_destroy_context(s);
done:
 free(host);free(root);free(u);memset(pw,0,strlen(pw));free(pw);free(d);free(p);free(to);free(file);free(op);
 jbyteArray result=(*e)->NewByteArray(e,(jsize)out.n);(*e)->SetByteArrayRegion(e,result,0,(jsize)out.n,(jbyte*)out.p);free(out.p);return result;
}
