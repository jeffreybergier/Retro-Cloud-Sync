#include "RCDAVRoute.h"
#include "RCHTTPMessage.h"
#ifdef __APPLE__
#include <AltivecCore/curl/curl.h>
#else
#include <curl/curl.h>
#endif
#include <libxml/parser.h>
#include <libxml/tree.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <limits.h>

static int HostAllowed(const char *host,const char *suffix)
{
  size_t h=strlen(host),s=suffix ? strlen(suffix) : 0;
  if (!s || strchr(host,':') || strstr(host,"..")) return 0;
  return *suffix=='.' ? h>s && !strcasecmp(host+h-s,suffix) : !strcasecmp(host,suffix);
}
static int SafeText(const char *s)
{
  const unsigned char *p=(const unsigned char *)s;
  if (!s || strlen(s)>8192) return 0;
  for (; *p; p++) if (*p<=32 || *p==127 || *p=='\\') return 0;
  return 1;
}
static int Validate(const RCDAVRoute *r,CURLU *url)
{
  char *scheme=NULL,*host=NULL,*port=NULL,*basePort=NULL,*fragment=NULL;
  CURLU *base=curl_url();
  int ok=base && curl_url_set(base,CURLUPART_URL,r->upstreamURL,CURLU_DISALLOW_USER)==CURLUE_OK &&
      curl_url_get(url,CURLUPART_SCHEME,&scheme,0)==CURLUE_OK && !strcasecmp(scheme,"https") &&
      curl_url_get(url,CURLUPART_HOST,&host,0)==CURLUE_OK && HostAllowed(host,r->allowedHostSuffix) &&
      curl_url_get(url,CURLUPART_PORT,&port,CURLU_DEFAULT_PORT)==CURLUE_OK &&
      curl_url_get(base,CURLUPART_PORT,&basePort,CURLU_DEFAULT_PORT)==CURLUE_OK && !strcmp(port,basePort) &&
      curl_url_get(url,CURLUPART_FRAGMENT,&fragment,0)!=CURLUE_OK;
  curl_free(scheme); curl_free(host); curl_free(port); curl_free(basePort); curl_free(fragment);
  if (base) curl_url_cleanup(base);
  return ok;
}
static int Finish(CURLU *url,char **out)
{
  char *text=NULL;
  if (curl_url_get(url,CURLUPART_URL,&text,0)!=CURLUE_OK) return 0;
  *out=strdup(text); curl_free(text); return *out!=NULL;
}
int RCDAVRouteToRemote(const RCDAVRoute *r,const char *local,char **out,RCError *e)
{
  CURLU *url=curl_url(),*incoming=NULL;
  char *scheme=NULL,*host=NULL,*port=NULL,*expectedPort=NULL,*path=NULL,*query=NULL,*fragment=NULL;
  const char *relative=local;
  int ok=0;
  *out=NULL;
  if (!url || !SafeText(local)) goto done;
  if (*local!='/') {
    CURLU *origin=curl_url();
    incoming=curl_url();
    if (!origin || !incoming || curl_url_set(origin,CURLUPART_URL,r->localOrigin,CURLU_DISALLOW_USER)!=CURLUE_OK ||
        curl_url_get(origin,CURLUPART_PORT,&expectedPort,CURLU_DEFAULT_PORT)!=CURLUE_OK) {
      if (origin) curl_url_cleanup(origin);
      goto done;
    }
    curl_url_cleanup(origin);
    if (curl_url_set(incoming,CURLUPART_URL,local,CURLU_DISALLOW_USER)!=CURLUE_OK ||
        curl_url_get(incoming,CURLUPART_SCHEME,&scheme,0)!=CURLUE_OK || strcasecmp(scheme,"http") ||
        curl_url_get(incoming,CURLUPART_HOST,&host,0)!=CURLUE_OK ||
        (strcmp(host,"127.0.0.1") && strcasecmp(host,"localhost")) ||
        curl_url_get(incoming,CURLUPART_PORT,&port,CURLU_DEFAULT_PORT)!=CURLUE_OK || strcmp(port,expectedPort) ||
        curl_url_get(incoming,CURLUPART_FRAGMENT,&fragment,0)==CURLUE_OK ||
        curl_url_get(incoming,CURLUPART_PATH,&path,0)!=CURLUE_OK) goto done;
    curl_url_get(incoming,CURLUPART_QUERY,&query,0);
    relative=path;
  }
  if (*relative!='/' || relative[1]=='/' || strchr(relative,'#')) goto done;
  if (!strncmp(relative,"/dav/",5)) {
    const char *end=strchr(relative+5,'/');
    char authority[512],*remote;
    size_t length=end ? (size_t)(end-relative-5) : 0;
    if (!end || !length || length>=sizeof(authority)) goto done;
    memcpy(authority,relative+5,length); authority[length]=0;
    if (strchr(authority,'@') || strchr(authority,'%') || strchr(authority,'?')) goto done;
    remote=malloc(strlen(relative)+16);
    if (!remote) goto done;
    sprintf(remote,"https://%s%s",authority,end);
    ok=curl_url_set(url,CURLUPART_URL,remote,CURLU_DISALLOW_USER)==CURLUE_OK;
    free(remote); if (!ok) goto done; ok=0;
  } else {
    if (curl_url_set(url,CURLUPART_URL,r->upstreamURL,CURLU_DISALLOW_USER)!=CURLUE_OK ||
        curl_url_set(url,CURLUPART_URL,relative,CURLU_DISALLOW_USER)!=CURLUE_OK) goto done;
  }
  if (query && curl_url_set(url,CURLUPART_QUERY,query,0)!=CURLUE_OK) goto done;
  if (!Validate(r,url)) goto done;
  ok=Finish(url,out);
done:
  curl_free(scheme); curl_free(host); curl_free(port); curl_free(expectedPort);
  curl_free(path); curl_free(query); curl_free(fragment);
  if (incoming) curl_url_cleanup(incoming);
  if (url) curl_url_cleanup(url);
  if (!ok) RCErrorSet(e,1,"Refused DAV destination");
  return ok;
}
int RCDAVRouteToLocal(const RCDAVRoute *r,const char *base,const char *href,char **out,RCError *e)
{
  CURLU *url=curl_url();
  char *host=NULL,*port=NULL,*path=NULL,*query=NULL;
  int ok=0;
  *out=NULL;
  if (!url || !SafeText(base) || !SafeText(href) ||
      curl_url_set(url,CURLUPART_URL,base,CURLU_DISALLOW_USER)!=CURLUE_OK ||
      curl_url_set(url,CURLUPART_URL,href,CURLU_DISALLOW_USER)!=CURLUE_OK || !Validate(r,url) ||
      curl_url_get(url,CURLUPART_HOST,&host,0)!=CURLUE_OK ||
      curl_url_get(url,CURLUPART_PATH,&path,0)!=CURLUE_OK) goto done;
  curl_url_get(url,CURLUPART_PORT,&port,0);
  curl_url_get(url,CURLUPART_QUERY,&query,0);
  *out=malloc(strlen(r->localOrigin)+strlen(host)+strlen(path)+
      (port ? strlen(port)+1 : 0)+(query ? strlen(query)+1 : 0)+7);
  if (!*out) goto done;
  sprintf(*out,"%s/dav/%s%s%s%s%s%s",r->localOrigin,host,
      port ? ":" : "",port ? port : "",path,query ? "?" : "",query ? query : "");
  ok=1;
done:
  curl_free(host); curl_free(port); curl_free(path); curl_free(query);
  if (url) curl_url_cleanup(url);
  if (!ok) RCErrorSet(e,1,"Refused upstream DAV URL");
  return ok;
}
static int RemoteHref(const RCDAVRoute *r,const char *base,const char *href,
    char **out,RCError *e)
{
  CURLU *url=curl_url(); char *localBase=NULL,*resolved=NULL; int ok=0;
  if (!url || !SafeText(href)) goto done;
  if (!strncasecmp(href,"https:",6)) {
    if (curl_url_set(url,CURLUPART_URL,href,CURLU_DISALLOW_USER)==CURLUE_OK && Validate(r,url))
      ok=Finish(url,out);
    goto done;
  }
  if (RCDAVRouteToLocal(r,base,base,&localBase,e) &&
      curl_url_set(url,CURLUPART_URL,localBase,CURLU_DISALLOW_USER)==CURLUE_OK &&
      curl_url_set(url,CURLUPART_URL,href,CURLU_DISALLOW_USER)==CURLUE_OK &&
      Finish(url,&resolved)) ok=RCDAVRouteToRemote(r,resolved,out,e);
done:
  free(localBase); free(resolved); if (url) curl_url_cleanup(url);
  return ok;
}
static int RewriteNodes(const RCDAVRoute *r,const char *base,int local,
    xmlNode *node,int depth,RCError *e)
{
  if (depth>128) return 0;
  for (; node; node=node->next) {
    if (node->type==XML_ELEMENT_NODE && node->ns &&
        xmlStrEqual(node->ns->href,BAD_CAST "DAV:") && xmlStrEqual(node->name,BAD_CAST "href")) {
      xmlNode *child;
      for (child=node->children; child; child=child->next)
        if (child->type==XML_ELEMENT_NODE) return 0;
      xmlChar *text=xmlNodeGetContent(node);
      char *mapped=NULL;
      int ok=0;
      if (!text) return 0;
      /* Scheduling addresses and UUID principals are not transport URLs. */
      if (!strncasecmp((const char *)text,"mailto:",7) || !strncasecmp((const char *)text,"urn:",4)) ok=1;
      else {
        ok=local ? RCDAVRouteToLocal(r,base,(const char *)text,&mapped,e) :
            RemoteHref(r,base,(const char *)text,&mapped,e);
        if (ok) {
          xmlNode *replacement=xmlNewText(BAD_CAST mapped);
          if (!replacement) ok=0;
          else { xmlNodeSetContent(node,NULL); xmlAddChild(node,replacement); }
        }
      }
      free(mapped); xmlFree(text); if (!ok) return 0;
    } else if (!RewriteNodes(r,base,local,node->children,depth+1,e)) return 0;
  }
  return 1;
}
int RCDAVRouteXML(const RCDAVRoute *r,const char *base,int local,
    const void *bytes,size_t length,unsigned char **out,size_t *outLength,RCError *e)
{
  xmlDoc *doc=NULL; xmlChar *result=NULL; int n=0,ok=0;
  *out=NULL; *outLength=0;
  if (length>RC_HTTP_BODY_LIMIT || length>INT_MAX) goto done;
  doc=xmlReadMemory(bytes,(int)length,NULL,NULL,XML_PARSE_NONET|XML_PARSE_NOERROR|XML_PARSE_NOWARNING);
  if (!doc || doc->intSubset || doc->extSubset ||
      !RewriteNodes(r,base,local,xmlDocGetRootElement(doc),0,e)) goto done;
  xmlDocDumpMemoryEnc(doc,&result,&n,"UTF-8");
  if (!result || n<0 || (size_t)n>RC_HTTP_BODY_LIMIT) goto done;
  *out=malloc((size_t)n+1); if (!*out) goto done;
  memcpy(*out,result,(size_t)n); (*out)[n]=0; *outLength=(size_t)n; ok=1;
done:
  if (result) xmlFree(result);
  if (doc) xmlFreeDoc(doc);
  if (!ok) RCErrorSet(e,1,"Invalid or unsupported DAV XML");
  return ok;
}
int RCDAVRouteIf(const RCDAVRoute *r,const char *value,char **out,RCError *e)
{
  RCHTTPMessage buffer; const char *p=value,*scan=value,*close;
  int ok=0,depth=0;
  memset(&buffer,0,sizeof(buffer)); *out=NULL;
  while (*scan) {
    if (*scan=='(') depth++;
    else if (*scan==')') { if (--depth<0) goto done; }
    else if (*scan=='[') {
      close=strchr(scan,']'); if (!close) goto done;
      scan=close;
    } else if (*scan=='<') {
      close=strchr(scan+1,'>'); if (!close) goto done;
      /* Tokens inside condition lists are opaque, even when URI-shaped. */
      if (!depth) {
        char *token=malloc((size_t)(close-scan)),*mapped=NULL;
        if (!token) goto done;
        memcpy(token,scan+1,(size_t)(close-scan-1)); token[close-scan-1]=0;
        if (!RCDAVRouteToRemote(r,token,&mapped,e)) { free(token); goto done; }
        free(token);
        ok=RCHTTPAppendBody(&buffer,p,(size_t)(scan-p+1)) &&
            RCHTTPAppendBody(&buffer,mapped,strlen(mapped)) && RCHTTPAppendBody(&buffer,">",1);
        free(mapped); if (!ok) goto done;
        ok=0; p=close+1;
      }
      scan=close;
    }
    scan++;
  }
  if (depth) { ok=0; goto done; }
  ok=RCHTTPAppendBody(&buffer,p,strlen(p));
  if (ok) { *out=(char *)buffer.body; buffer.body=NULL; }
done:
  RCHTTPMessageClear(&buffer);
  if (!ok) RCErrorSet(e,1,"Invalid DAV If header");
  return ok;
}
