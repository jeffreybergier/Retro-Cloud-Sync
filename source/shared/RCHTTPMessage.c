#include "RCHTTPMessage.h"
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdio.h>
#include <ctype.h>
#include <errno.h>
#include <time.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/time.h>

void RCHTTPMessageClear(RCHTTPMessage *m)
{
  size_t i;
  if (!m) return;
  free(m->method); free(m->target);
  for (i=0; i<m->fieldCount; i++) {
    /* Authorization and cookie values may be secret. */
    if (m->fields[i].value) memset(m->fields[i].value,0,strlen(m->fields[i].value));
    free(m->fields[i].name); free(m->fields[i].value);
  }
  free(m->body); memset(m,0,sizeof(*m));
}
const char *RCHTTPHeader(const RCHTTPMessage *m, const char *name)
{
  size_t i;
  for (i=0; i<m->fieldCount; i++)
    if (!strcasecmp(m->fields[i].name,name)) return m->fields[i].value;
  return NULL;
}
static int Token(const char *s)
{
  if (!*s) return 0;
  for (; *s; s++) if (!isalnum((unsigned char)*s) &&
      !strchr("!#$%&'*+-.^_`|~",*s)) return 0;
  return 1;
}
int RCHTTPAddHeader(RCHTTPMessage *m, const char *name, const char *value)
{
  size_t i,total=0;
  const unsigned char *p=(const unsigned char *)value;
  if (!Token(name) || m->fieldCount==RC_HTTP_FIELD_LIMIT) return 0;
  for (; *p; p++) if ((*p<32 && *p!='\t') || *p==127) return 0;
  for (i=0; i<m->fieldCount; i++)
    total+=strlen(m->fields[i].name)+strlen(m->fields[i].value)+4;
  if (total+strlen(name)+strlen(value)+4>RC_HTTP_HEADER_LIMIT) return 0;
  m->fields[m->fieldCount].name=strdup(name);
  m->fields[m->fieldCount].value=strdup(value);
  if (!m->fields[m->fieldCount].name || !m->fields[m->fieldCount].value) {
    free(m->fields[m->fieldCount].name); free(m->fields[m->fieldCount].value);
    return 0;
  }
  m->fieldCount++; return 1;
}
int RCHTTPAppendBody(RCHTTPMessage *m, const void *bytes, size_t n)
{
  unsigned char *next;
  if (n>RC_HTTP_BODY_LIMIT-m->length) return 0;
  next=realloc(m->body,m->length+n+1);
  if (!next) return 0;
  m->body=next;
  if (n) memcpy(next+m->length,bytes,n);
  m->length+=n; next[m->length]=0; return 1;
}
static int ContainsToken(const char *list,const char *name)
{
  size_t n=strlen(name);
  if (!list) return 0;
  while (*list) {
    const char *end,*trim;
    while (*list==' ' || *list=='\t' || *list==',') list++;
    end=strchr(list,','); if (!end) end=list+strlen(list);
    trim=end; while (trim>list && (trim[-1]==' ' || trim[-1]=='\t')) trim--;
    if ((size_t)(trim-list)==n && !strncasecmp(list,name,n)) return 1;
    list=end;
  }
  return 0;
}
int RCHTTPIsHopHeader(const RCHTTPMessage *m, const char *name)
{
  return ContainsToken("Connection,Keep-Alive,Proxy-Authenticate,Proxy-Authorization,TE,Trailer,Transfer-Encoding,Upgrade",name) ||
      ContainsToken(RCHTTPHeader(m,"Connection"),name);
}
/* Buffered reader with both an idle timeout and an overall request deadline. */
typedef struct {
  int fd;
  unsigned char bytes[8192];
  size_t start,end;
  time_t deadline;
} Reader;
static int ReadBytes(Reader *r, void *out, size_t n)
{
  unsigned char *p=out;
  while (n) {
    size_t take;
    if (time(NULL)>r->deadline) return 0;
    if (r->start==r->end) {
      ssize_t got=recv(r->fd,r->bytes,sizeof(r->bytes),0);
      if (got<0 && errno==EINTR) continue;
      if (got<=0) return 0;
      r->start=0; r->end=(size_t)got;
    }
    take=r->end-r->start; if (take>n) take=n;
    memcpy(p,r->bytes+r->start,take); r->start+=take; p+=take; n-=take;
  }
  return 1;
}
static int ReadLine(Reader *r,char *line,size_t capacity)
{
  size_t n=0; unsigned char c,next;
  while (n+1<capacity) {
    if (!ReadBytes(r,&c,1) || !c || c=='\n') return 0;
    if (c=='\r') {
      if (!ReadBytes(r,&next,1) || next!='\n') return 0;
      line[n]=0; return 1;
    }
    line[n++]=(char)c;
  }
  return 0;
}
static int SendAll(int fd,const void *bytes,size_t length)
{
  const unsigned char *p=bytes;
  while (length) {
    ssize_t n=send(fd,p,length,0);
    if (n<0 && errno==EINTR) continue;
    if (n<=0) return 0;
    p+=n; length-=(size_t)n;
  }
  return 1;
}
static int Number(const char *s,int base,size_t *number)
{
  size_t n=0; int digit;
  if (!s || !*s) return 0;
  for (; *s; s++) {
    if (*s>='0' && *s<='9') digit=*s-'0';
    else if (base==16 && *s>='a' && *s<='f') digit=*s-'a'+10;
    else if (base==16 && *s>='A' && *s<='F') digit=*s-'A'+10;
    else return 0;
    if (n>(RC_HTTP_BODY_LIMIT-(size_t)digit)/(size_t)base) return 0;
    n=n*(size_t)base+(size_t)digit;
  }
  *number=n; return 1;
}
static int ReadBody(Reader *r,RCHTTPMessage *m,size_t n)
{
  unsigned char buffer[8192];
  while (n) {
    size_t take=n>sizeof(buffer) ? sizeof(buffer) : n;
    if (!ReadBytes(r,buffer,take) || !RCHTTPAppendBody(m,buffer,take)) return 0;
    n-=take;
  }
  return 1;
}
int RCHTTPReadRequest(int fd,RCHTTPMessage *m)
{
  Reader r;
  char line[RC_HTTP_HEADER_LIMIT+1],*target,*version,*colon,*value,*end;
  const char *length,*encoding,*expect;
  size_t total,n=0;
  struct timeval timeout={15,0};
  memset(&r,0,sizeof(r)); r.fd=fd; r.deadline=time(NULL)+60;
  setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
  setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout));
  if (!ReadLine(&r,line,sizeof(line))) return 400;
  total=strlen(line)+2;
  target=strchr(line,' '); if (!target) return 400; *target++=0;
  version=strchr(target,' '); if (!version) return 400; *version++=0;
  if (!Token(line) || strlen(line)>24 || strlen(target)>8192 ||
      (strcmp(version,"HTTP/1.1") && strcmp(version,"HTTP/1.0"))) return 400;
  for (end=target; *end; end++) if ((unsigned char)*end<=32 || *end==127) return 400;
  if (*target!='/' || target[1]=='/' || strchr(target,'#')) return 400;
  m->method=strdup(line); m->target=strdup(target);
  if (!m->method || !m->target) return 500;
  for (;;) {
    if (!ReadLine(&r,line,sizeof(line))) return 400;
    total+=strlen(line)+2; if (total>RC_HTTP_HEADER_LIMIT) return 431;
    if (!*line) break;
    colon=strchr(line,':'); if (!colon) return 400; *colon=0;
    value=colon+1; while (*value==' ' || *value=='\t') value++;
    end=value+strlen(value); while (end>value && (end[-1]==' ' || end[-1]=='\t')) *--end=0;
    /* No obs-fold or duplicate fields. In particular, never normalize
       conflicting Content-Length/Host/Authorization into a valid request. */
    if (RCHTTPHeader(m,line) || !RCHTTPAddHeader(m,line,value)) return 400;
  }
  if (!RCHTTPHeader(m,"Host")) return 400;
  length=RCHTTPHeader(m,"Content-Length");
  encoding=RCHTTPHeader(m,"Transfer-Encoding");
  expect=RCHTTPHeader(m,"Expect");
  if ((length && encoding) || RCHTTPHeader(m,"Trailer")) return 400;
  if (encoding && strcasecmp(encoding,"chunked")) return 501;
  if (length && !Number(length,10,&n)) return 413;
  if (expect) {
    if (strcasecmp(expect,"100-continue")) return 417;
    if (!SendAll(fd,"HTTP/1.1 100 Continue\r\n\r\n",25)) return 400;
  }
  if (encoding) {
    for (;;) {
      if (!ReadLine(&r,line,1024)) return 400;
      /* Chunk extensions have no semantics here. Bound and validate them. */
      end=strchr(line,';'); if (end) *end=0;
      if (!Number(line,16,&n) || n>RC_HTTP_BODY_LIMIT-m->length) return 413;
      if (!n) {
        if (!ReadLine(&r,line,sizeof(line)) || *line) return 400;
        return 0;
      }
      if (!ReadBody(&r,m,n) || !ReadLine(&r,line,3) || *line) return 400;
    }
  }
  if (length && !ReadBody(&r,m,n)) return 400;
  return 0;
}
int RCHTTPWriteResponse(int fd,const RCHTTPMessage *m,int headOnly)
{
  char line[RC_HTTP_HEADER_LIMIT+128];
  size_t i;
  int n=snprintf(line,sizeof(line),"HTTP/1.1 %d Response\r\nConnection: close\r\n",m->status);
  if (n<0 || !SendAll(fd,line,(size_t)n)) return 0;
  for (i=0; i<m->fieldCount; i++) {
    const char *name=m->fields[i].name;
    if (RCHTTPIsHopHeader(m,name) || !strcasecmp(name,"Content-Length")) continue;
    n=snprintf(line,sizeof(line),"%s: %s\r\n",name,m->fields[i].value);
    if (n<0 || (size_t)n>=sizeof(line) || !SendAll(fd,line,(size_t)n)) return 0;
  }
  if (m->status==204 || m->status==304) return SendAll(fd,"\r\n",2);
  if (headOnly && RCHTTPHeader(m,"Content-Length"))
    n=snprintf(line,sizeof(line),"Content-Length: %s\r\n\r\n",RCHTTPHeader(m,"Content-Length"));
  else n=snprintf(line,sizeof(line),"Content-Length: %lu\r\n\r\n",(unsigned long)m->length);
  return n>0 && SendAll(fd,line,(size_t)n) &&
      (headOnly || !m->length || SendAll(fd,m->body,m->length));
}
