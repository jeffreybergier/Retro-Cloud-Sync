#include "RCDAVProxy.h"
#ifdef __APPLE__
#include <AltivecCore/curl/curl.h>
#else
#include <curl/curl.h>
#endif
#include <openssl/evp.h>
#include <libxml/parser.h>
#include <libxml/xpath.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <errno.h>
#include <unistd.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#define RC_DAV_CONNECTIONS 4
typedef struct RCRequest RCRequest;
struct RCDAVProxy {
  RCDAVProxyConfig config;
  RCDAVRoute route;
  char origin[80];
  char *authorization;
  int listener,started,stopping;
  pthread_t thread;
  pthread_mutex_t mutex;
  pthread_cond_t condition;
  RCRequest *requests;
  unsigned int active;
};
struct RCRequest { RCDAVProxy *proxy; int socket; RCRequest *next; };
static int Stopping(RCDAVProxy *p)
{
  int result;
  pthread_mutex_lock(&p->mutex); result=p->stopping; pthread_mutex_unlock(&p->mutex);
  return result;
}
static int Cancel(void *context,curl_off_t a,curl_off_t b,curl_off_t c,curl_off_t d)
{ (void)a; (void)b; (void)c; (void)d; return Stopping(context); }
static void ErrorResponse(RCHTTPMessage *m,int status,const char *text)
{
  RCHTTPMessageClear(m); m->status=status;
  RCHTTPAddHeader(m,"Content-Type","text/plain; charset=utf-8");
  RCHTTPAddHeader(m,"Cache-Control","no-store");
  RCHTTPAppendBody(m,text,strlen(text));
}
static int Authorized(RCDAVProxy *p,const char *value)
{
  size_t i,n=strlen(p->authorization); unsigned char difference=0;
  if (!value || strlen(value)!=n) return 0;
  for (i=0; i<n; i++) difference|=(unsigned char)(value[i]^p->authorization[i]);
  return difference==0;
}
static int IsXML(const char *type)
{
  const char *end; size_t n;
  if (!type) return 0;
  end=strchr(type,';'); n=end ? (size_t)(end-type) : strlen(type);
  return (n==15 && !strncasecmp(type,"application/xml",15)) ||
      (n==8 && !strncasecmp(type,"text/xml",8)) ||
      (n>4 && !strncasecmp(type+n-4,"+xml",4));
}
static size_t ReceiveBody(char *bytes,size_t size,size_t count,void *context)
{
  if (size && count>RC_HTTP_BODY_LIMIT/size) return 0;
  return RCHTTPAppendBody(context,bytes,size*count) ? size*count : 0;
}
static size_t ReceiveHeader(char *bytes,size_t size,size_t count,void *context)
{
  RCHTTPMessage *m=context;
  char *copy,*colon,*value,*end;
  size_t n=size*count;
  if (size && count>RC_HTTP_HEADER_LIMIT/size) return 0;
  if (n>=5 && !strncmp(bytes,"HTTP/",5)) { RCHTTPMessageClear(m); return n; }
  if (n==2 && bytes[0]=='\r' && bytes[1]=='\n') return n;
  copy=malloc(n+1); if (!copy) return 0;
  memcpy(copy,bytes,n); copy[n]=0;
  colon=strchr(copy,':'); if (!colon) { free(copy); return 0; }
  *colon=0; value=colon+1;
  while (*value==' ' || *value=='\t') value++;
  end=copy+n;
  while (end>value && (end[-1]=='\r' || end[-1]=='\n' || end[-1]==' ' || end[-1]=='\t')) *--end=0;
  if (!RCHTTPAddHeader(m,copy,value)) { free(copy); return 0; }
  free(copy); return n;
}
static int AddCurlHeader(struct curl_slist **list,const char *name,const char *value)
{
  char *line=malloc(strlen(name)+strlen(value)+3);
  struct curl_slist *next;
  if (!line) return 0;
  sprintf(line,"%s: %s",name,value);
  next=curl_slist_append(*list,line); free(line);
  if (!next) return 0;
  *list=next; return 1;
}
static int Forward(RCDAVProxy *p,RCHTTPMessage *request,const char *url,
    RCHTTPMessage *response,RCError *error)
{
  CURL *curl=curl_easy_init();
  struct curl_slist *headers=NULL;
  size_t i;
  int ok=0; CURLcode result=CURLE_OK; long status=0;
  if (!curl) goto done;
  for (i=0; i<request->fieldCount; i++) {
    const char *name=request->fields[i].name,*value=request->fields[i].value;
    char *mapped=NULL;
    if (RCHTTPIsHopHeader(request,name) || !strcasecmp(name,"Host") ||
        !strcasecmp(name,"Authorization") || !strcasecmp(name,"Content-Length") ||
        !strcasecmp(name,"Accept-Encoding") || !strcasecmp(name,"Expect") ||
        !strcasecmp(name,"Cookie")) continue;
    if (!strcasecmp(name,"Destination")) {
      if (!RCDAVRouteToRemote(&p->route,value,&mapped,error)) goto done;
    } else if (!strcasecmp(name,"If")) {
      if (!RCDAVRouteIf(&p->route,value,&mapped,error)) goto done;
    }
    ok=AddCurlHeader(&headers,name,mapped ? mapped : value);
    free(mapped); if (!ok) goto done; ok=0;
  }
  if (!AddCurlHeader(&headers,"Expect","") ||
      !AddCurlHeader(&headers,"Connection","close")) goto done;
#define SET(option,value) do { if (curl_easy_setopt(curl,option,value)!=CURLE_OK) goto done; } while (0)
  SET(CURLOPT_URL,url);
  SET(CURLOPT_PROXY,"");
  SET(CURLOPT_NETRC,(long)CURL_NETRC_IGNORED);
  SET(CURLOPT_PROTOCOLS,(long)CURLPROTO_HTTPS);
  SET(CURLOPT_FOLLOWLOCATION,0L);
  SET(CURLOPT_HTTP_VERSION,(long)CURL_HTTP_VERSION_1_1);
  SET(CURLOPT_USERNAME,p->config.username);
  SET(CURLOPT_PASSWORD,p->config.password);
  SET(CURLOPT_HTTPAUTH,(long)CURLAUTH_BASIC);
  SET(CURLOPT_CAINFO,p->config.certificatePath);
  SET(CURLOPT_SSL_VERIFYPEER,1L);
  SET(CURLOPT_SSL_VERIFYHOST,2L);
  SET(CURLOPT_SSLVERSION,(long)CURL_SSLVERSION_TLSv1_2);
  SET(CURLOPT_NOSIGNAL,1L);
  SET(CURLOPT_CONNECTTIMEOUT,15L);
  SET(CURLOPT_TIMEOUT,60L);
  SET(CURLOPT_NOPROGRESS,0L);
  SET(CURLOPT_XFERINFOFUNCTION,Cancel);
  SET(CURLOPT_XFERINFODATA,p);
  SET(CURLOPT_HTTPHEADER,headers);
  SET(CURLOPT_ACCEPT_ENCODING,"");
  SET(CURLOPT_WRITEFUNCTION,ReceiveBody);
  SET(CURLOPT_WRITEDATA,response);
  SET(CURLOPT_HEADERFUNCTION,ReceiveHeader);
  SET(CURLOPT_HEADERDATA,response);
  if (!strcmp(request->method,"HEAD")) SET(CURLOPT_NOBODY,1L);
  else if (request->length || RCHTTPHeader(request,"Content-Length") || RCHTTPHeader(request,"Transfer-Encoding")) {
    SET(CURLOPT_POSTFIELDS,request->body ? (const char *)request->body : "");
    SET(CURLOPT_POSTFIELDSIZE_LARGE,(curl_off_t)request->length);
  }
  SET(CURLOPT_CUSTOMREQUEST,request->method);
#undef SET
  result=curl_easy_perform(curl);
  if (result!=CURLE_OK || curl_easy_getinfo(curl,CURLINFO_RESPONSE_CODE,&status)!=CURLE_OK ||
      status<200 || status>599) goto done;
  response->status=(int)status; ok=1;
done:
  curl_slist_free_all(headers); if (curl) curl_easy_cleanup(curl);
  if (!ok) RCErrorSet(error,1,"Upstream request failed; write outcome may be uncertain");
  return ok;
}
static int MapResponse(RCDAVProxy *p,const char *url,RCHTTPMessage *response,RCError *e)
{
  RCHTTPMessage mapped; size_t i;
  memset(&mapped,0,sizeof(mapped)); mapped.status=response->status;
  for (i=0; i<response->fieldCount; i++) {
    const char *name=response->fields[i].name,*value=response->fields[i].value;
    char *local=NULL; int ok;
    if (RCHTTPIsHopHeader(response,name) || !strcasecmp(name,"Content-Encoding") ||
        !strcasecmp(name,"Set-Cookie") || !strcasecmp(name,"WWW-Authenticate") ||
        !strcasecmp(name,"Alt-Svc") || !strcasecmp(name,"Strict-Transport-Security")) continue;
    if (!strcasecmp(name,"Location") || !strcasecmp(name,"Content-Location")) {
      if (!RCDAVRouteToLocal(&p->route,url,value,&local,e)) goto failed;
    }
    ok=RCHTTPAddHeader(&mapped,name,local ? local : value); free(local);
    if (!ok) goto failed;
  }
  if (response->length && IsXML(RCHTTPHeader(response,"Content-Type"))) {
    if (!RCDAVRouteXML(&p->route,url,1,response->body,response->length,
        &mapped.body,&mapped.length,e)) goto failed;
  } else {
    mapped.body=response->body; mapped.length=response->length;
    response->body=NULL; response->length=0;
  }
  RCHTTPMessageClear(response); *response=mapped; return 1;
failed:
  RCHTTPMessageClear(&mapped); return 0;
}
static int MethodAllowed(const char *method)
{
  static const char *methods[]={"OPTIONS","PROPFIND","REPORT","GET","HEAD",
      "PUT","DELETE","PROPPATCH","MKCALENDAR","MKCOL","MOVE","COPY","POST","ACL"};
  size_t i;
  for (i=0; i<sizeof(methods)/sizeof(*methods); i++) if (!strcmp(method,methods[i])) return 1;
  return 0;
}
static void Process(RCDAVProxy *p,RCHTTPMessage *request,RCHTTPMessage *response)
{
  char host[80],alternate[80],*url=NULL;
  const char *authority=RCHTTPHeader(request,"Host");
  RCError error;
  snprintf(host,sizeof(host),"127.0.0.1:%u",p->config.localPort);
  snprintf(alternate,sizeof(alternate),"localhost:%u",p->config.localPort);
  if (!authority || (strcasecmp(authority,host) && strcasecmp(authority,alternate)) ||
      RCHTTPHeader(request,"Origin")) {
    ErrorResponse(response,403,"Local DAV clients only.\n"); return;
  }
  if (!Authorized(p,RCHTTPHeader(request,"Authorization"))) {
    ErrorResponse(response,401,"Local DAV authentication required.\n");
    RCHTTPAddHeader(response,"WWW-Authenticate","Basic realm=\"rCloud local DAV\""); return;
  }
  if (!MethodAllowed(request->method)) {
    ErrorResponse(response,405,"Unsupported DAV method.\n"); return;
  }
  /* Never decode a client representation without negotiating/recalculating
     its validators. Native DAV requests normally carry uncompressed bodies. */
  if (RCHTTPHeader(request,"Content-Encoding") || RCHTTPHeader(request,"Upgrade")) {
    ErrorResponse(response,415,"Unsupported request encoding.\n"); return;
  }
  RCErrorClear(&error);
  if (!RCDAVRouteToRemote(&p->route,request->target,&url,&error)) {
    ErrorResponse(response,403,"Refused DAV destination.\n"); return;
  }
  if (request->length && IsXML(RCHTTPHeader(request,"Content-Type"))) {
    unsigned char *body=NULL; size_t length=0;
    if (!RCDAVRouteXML(&p->route,url,0,request->body,request->length,&body,&length,&error)) {
      ErrorResponse(response,400,"Invalid DAV XML.\n"); free(url); return;
    }
    free(request->body); request->body=body; request->length=length;
  }
  /* Never weaken preconditions, routing, or scheduling by stripping a
     semantic header that was nominated hop-by-hop. */
  {
    const char *critical[]={"If-Match","If-None-Match","If-Unmodified-Since",
        "If-Modified-Since","If-Range","Destination","If","Overwrite",
        "If-Schedule-Tag-Match","Schedule-Reply","Depth","Content-Type"};
    size_t i;
    for (i=0; i<sizeof(critical)/sizeof(*critical); i++)
      if (RCHTTPHeader(request,critical[i]) && RCHTTPIsHopHeader(request,critical[i])) {
        ErrorResponse(response,400,"Invalid Connection header.\n"); free(url); return;
      }
  }
  if (!Forward(p,request,url,response,&error))
    ErrorResponse(response,502,"Upstream request failed. A write may have reached iCloud; no automatic retry was made by rCloud.\n");
  else if (response->status==401)
    ErrorResponse(response,502,"iCloud authentication failed. Update the account password in rCloud, not the native account's local password.\n");
  else if (!MapResponse(p,url,response,&error))
    ErrorResponse(response,502,"Unsupported upstream DAV response.\n");
  free(url);
}
static void *Serve(void *context)
{
  RCRequest *connection=context;
  RCDAVProxy *p=connection->proxy;
  RCHTTPMessage request,response; RCRequest **cursor; int error;
  memset(&request,0,sizeof(request)); memset(&response,0,sizeof(response));
  error=RCHTTPReadRequest(connection->socket,&request);
  if (error) ErrorResponse(&response,error,"Invalid or oversized HTTP request.\n");
  else if (!Stopping(p)) Process(p,&request,&response);
  if (response.status) {
    RCHTTPWriteResponse(connection->socket,&response,request.method && !strcmp(request.method,"HEAD"));
    if (p->config.activity) p->config.activity(response.status,p->config.context);
  }
  RCHTTPMessageClear(&request); RCHTTPMessageClear(&response);
  pthread_mutex_lock(&p->mutex);
  close(connection->socket);
  cursor=&p->requests; while (*cursor && *cursor!=connection) cursor=&(*cursor)->next;
  if (*cursor) *cursor=connection->next;
  p->active--; pthread_cond_broadcast(&p->condition);
  pthread_mutex_unlock(&p->mutex);
  free(connection); return NULL;
}
static void *Listen(void *context)
{
  RCDAVProxy *p=context;
  while (!Stopping(p)) {
    fd_set set; struct timeval timeout={1,0}; int fd;
    RCRequest *connection; pthread_t thread;
    FD_ZERO(&set); FD_SET(p->listener,&set);
    if (select(p->listener+1,&set,NULL,NULL,&timeout)<=0) continue;
    fd=accept(p->listener,NULL,NULL); if (fd<0) continue;
#ifdef SO_NOSIGPIPE
    { int one=1; setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof(one)); }
#endif
    connection=calloc(1,sizeof(*connection));
    pthread_mutex_lock(&p->mutex);
    if (!connection || p->stopping || p->active>=RC_DAV_CONNECTIONS) {
      pthread_mutex_unlock(&p->mutex); free(connection); close(fd); continue;
    }
    connection->proxy=p; connection->socket=fd;
    connection->next=p->requests; p->requests=connection; p->active++;
    if (pthread_create(&thread,NULL,Serve,connection)!=0) {
      p->requests=connection->next; p->active--; close(fd); free(connection);
    } else pthread_detach(thread);
    pthread_mutex_unlock(&p->mutex);
  }
  return NULL;
}
RCDAVProxy *RCDAVProxyStart(const RCDAVProxyConfig *config,RCError *error)
{
  RCDAVProxy *p; struct sockaddr_in address; socklen_t size=sizeof(address);
  char *plain=NULL,*probe=NULL; int n; size_t length;
  RCErrorClear(error);
  if (!config || !config->upstreamURL || !config->allowedHostSuffix ||
      !config->certificatePath || !config->username || !*config->username ||
      !config->password || !*config->password || !config->localPassword ||
      strlen(config->localPassword)<16 || strlen(config->localPassword)>256) {
    RCErrorSet(error,1,"Incomplete DAV proxy configuration"); return NULL;
  }
  p=calloc(1,sizeof(*p)); if (!p) return NULL;
  p->listener=-1;
  pthread_mutex_init(&p->mutex,NULL); pthread_cond_init(&p->condition,NULL);
  p->config=*config;
#define COPY(field) p->config.field=strdup(config->field)
  COPY(upstreamURL); COPY(allowedHostSuffix); COPY(certificatePath);
  COPY(username); COPY(password); COPY(localPassword);
#undef COPY
  if (!p->config.upstreamURL || !p->config.allowedHostSuffix || !p->config.certificatePath ||
      !p->config.username || !p->config.password || !p->config.localPassword) goto failed;
  length=strlen(config->localPassword)+7;
  plain=malloc(length+1); p->authorization=calloc(1,4*((length+2)/3)+7);
  if (!plain || !p->authorization) goto failed;
  n=sprintf(plain,"rcloud:%s",config->localPassword);
  strcpy(p->authorization,"Basic ");
  EVP_EncodeBlock((unsigned char *)p->authorization+6,(const unsigned char *)plain,n);
  memset(plain,0,length); free(plain); plain=NULL;
  p->listener=socket(AF_INET,SOCK_STREAM,0);
  if (p->listener<0 || p->listener>=FD_SETSIZE) goto failed;
  { int one=1; if (setsockopt(p->listener,SOL_SOCKET,SO_REUSEADDR,&one,sizeof(one))) goto failed; }
  memset(&address,0,sizeof(address)); address.sin_family=AF_INET;
  address.sin_addr.s_addr=htonl(INADDR_LOOPBACK); address.sin_port=htons(config->localPort);
  if (bind(p->listener,(struct sockaddr *)&address,sizeof(address)) ||
      getsockname(p->listener,(struct sockaddr *)&address,&size) || listen(p->listener,8)) goto failed;
  p->config.localPort=ntohs(address.sin_port);
  snprintf(p->origin,sizeof(p->origin),"http://127.0.0.1:%u",p->config.localPort);
  p->route.upstreamURL=p->config.upstreamURL; p->route.allowedHostSuffix=p->config.allowedHostSuffix;
  p->route.localOrigin=p->origin;
  if (!RCDAVRouteToRemote(&p->route,"/",&probe,error)) goto failed;
  free(probe); probe=NULL; xmlInitParser();
  if (pthread_create(&p->thread,NULL,Listen,p)) goto failed;
  p->started=1; return p;
failed:
  if (plain) { memset(plain,0,length); free(plain); }
  free(probe);
  RCErrorSet(error,1,"Could not start loopback DAV listener; check credentials and port availability");
  RCDAVProxyStop(p); return NULL;
}
static pthread_once_t checkInitialization=PTHREAD_ONCE_INIT;
static int checkInitialized;
static void InitializeCheck(void)
{ xmlInitParser(); checkInitialized=curl_global_init(CURL_GLOBAL_DEFAULT)==CURLE_OK; }
int RCDAVProxyCheck(unsigned short port,const char *password,
    const char *certificatePath,RCError *error)
{
  static const char query[]="<d:propfind xmlns:d=\"DAV:\"><d:prop><d:current-user-principal/></d:prop></d:propfind>";
  CURL *curl=NULL; struct curl_slist *headers=NULL;
  RCHTTPMessage response; xmlDoc *doc=NULL; xmlXPathContext *context=NULL;
  xmlXPathObject *nodes=NULL; long status=0; int ok=0; char url[80];
  memset(&response,0,sizeof(response)); RCErrorClear(error);
  pthread_once(&checkInitialization,InitializeCheck);
  if (!checkInitialized || !password || !certificatePath || !(curl=curl_easy_init())) goto done;
  snprintf(url,sizeof(url),"http://127.0.0.1:%u/",port);
  if (!AddCurlHeader(&headers,"Depth","0") || !AddCurlHeader(&headers,"Content-Type","application/xml")) goto done;
#define CHECK_SET(option,value) do { if (curl_easy_setopt(curl,option,value)!=CURLE_OK) goto done; } while (0)
  CHECK_SET(CURLOPT_CAINFO,certificatePath);
  CHECK_SET(CURLOPT_URL,url); CHECK_SET(CURLOPT_PROXY,"");
  CHECK_SET(CURLOPT_PROTOCOLS,(long)CURLPROTO_HTTP);
  CHECK_SET(CURLOPT_FOLLOWLOCATION,0L); CHECK_SET(CURLOPT_NOSIGNAL,1L);
  CHECK_SET(CURLOPT_TIMEOUT,20L); CHECK_SET(CURLOPT_CONNECTTIMEOUT,5L);
  CHECK_SET(CURLOPT_USERNAME,"rcloud"); CHECK_SET(CURLOPT_PASSWORD,password);
  CHECK_SET(CURLOPT_HTTPAUTH,(long)CURLAUTH_BASIC);
  CHECK_SET(CURLOPT_POSTFIELDS,query); CHECK_SET(CURLOPT_POSTFIELDSIZE,(long)strlen(query));
  CHECK_SET(CURLOPT_CUSTOMREQUEST,"PROPFIND"); CHECK_SET(CURLOPT_HTTPHEADER,headers);
  CHECK_SET(CURLOPT_WRITEFUNCTION,ReceiveBody); CHECK_SET(CURLOPT_WRITEDATA,&response);
#undef CHECK_SET
  if (curl_easy_perform(curl)!=CURLE_OK ||
      curl_easy_getinfo(curl,CURLINFO_RESPONSE_CODE,&status)!=CURLE_OK || status!=207) goto done;
  doc=xmlReadMemory((const char *)response.body,(int)response.length,NULL,NULL,
      XML_PARSE_NONET|XML_PARSE_NOERROR|XML_PARSE_NOWARNING);
  if (!doc || doc->intSubset || doc->extSubset || !(context=xmlXPathNewContext(doc))) goto done;
  nodes=xmlXPathEvalExpression(BAD_CAST "//*[local-name()='propstat' and namespace-uri()='DAV:'][contains(*[local-name()='status'], ' 200 ')]/*[local-name()='prop']/*[local-name()='current-user-principal']/*[local-name()='href']",context);
  ok=nodes && nodes->nodesetval && nodes->nodesetval->nodeNr>0;
done:
  if (nodes) xmlXPathFreeObject(nodes);
  if (context) xmlXPathFreeContext(context);
  if (doc) xmlFreeDoc(doc);
  RCHTTPMessageClear(&response); curl_slist_free_all(headers);
  if (curl) curl_easy_cleanup(curl);
  if (!ok) RCErrorSet(error,1,"DAV connection check failed");
  return ok;
}
unsigned short RCDAVProxyPort(const RCDAVProxy *p)
{ return p ? p->config.localPort : 0; }
void RCDAVProxyRequestStop(RCDAVProxy *p)
{
  RCRequest *r;
  if (!p) return;
  pthread_mutex_lock(&p->mutex); p->stopping=1;
  if (p->listener>=0) shutdown(p->listener,SHUT_RDWR);
  for (r=p->requests; r; r=r->next) shutdown(r->socket,SHUT_RDWR);
  pthread_mutex_unlock(&p->mutex);
}
void RCDAVProxyStop(RCDAVProxy *p)
{
  if (!p) return;
  RCDAVProxyRequestStop(p);
  if (p->started) pthread_join(p->thread,NULL);
  pthread_mutex_lock(&p->mutex);
  while (p->active) pthread_cond_wait(&p->condition,&p->mutex);
  pthread_mutex_unlock(&p->mutex);
  if (p->listener>=0) close(p->listener);
#define FREE_SECRET(field) do { if (p->field) { volatile char *c=(volatile char *)p->field; size_t n=strlen(p->field); while (n--) *c++=0; free((void *)p->field); } } while (0)
  FREE_SECRET(config.password); FREE_SECRET(config.localPassword); FREE_SECRET(authorization);
#undef FREE_SECRET
  free((void *)p->config.username); free((void *)p->config.upstreamURL);
  free((void *)p->config.allowedHostSuffix); free((void *)p->config.certificatePath);
  pthread_cond_destroy(&p->condition); pthread_mutex_destroy(&p->mutex); free(p);
}
