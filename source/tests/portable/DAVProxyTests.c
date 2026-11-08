#include "RCDAVProxy.h"
#include "RCSyncMode.h"
#ifdef __APPLE__
#include <AltivecCore/curl/curl.h>
#else
#include <curl/curl.h>
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"DAV proxy assertion line %d: %s\n",__LINE__,#x); exit(1); } } while (0)
static volatile sig_atomic_t stop;
static void Stop(int s) { (void)s; stop=1; }
static void Request(const char *wire,int expected,const char *body)
{
  int fds[2],status; RCHTTPMessage message;
  memset(&message,0,sizeof(message));
  CHECK(socketpair(AF_UNIX,SOCK_STREAM,0,fds)==0);
  CHECK(write(fds[0],wire,strlen(wire))==(ssize_t)strlen(wire));
  shutdown(fds[0],SHUT_WR);
  status=RCHTTPReadRequest(fds[1],&message); CHECK(status==expected);
  if (body) CHECK(message.length==strlen(body) && !memcmp(message.body,body,message.length));
  RCHTTPMessageClear(&message); close(fds[0]); close(fds[1]);
}
static void LifecycleTests(void)
{
  RCDAVProxyConfig config; RCDAVProxy *proxy; RCError error;
  struct sockaddr_in address; int fd; char request[160],reply[1024]; ssize_t n;
  memset(&config,0,sizeof(config));
  config.upstreamURL="https://contacts.icloud.com/"; config.allowedHostSuffix=".icloud.com";
  config.certificatePath="unused-no-network.pem"; config.username="synthetic";
  config.password="synthetic"; config.localPassword="local-secret-0123456789";
  proxy=RCDAVProxyStart(&config,&error); CHECK(proxy);
  config.localPort=RCDAVProxyPort(proxy);
  memset(&address,0,sizeof(address)); address.sin_family=AF_INET;
  address.sin_port=htons(config.localPort); address.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
  fd=socket(AF_INET,SOCK_STREAM,0); CHECK(fd>=0);
  CHECK(connect(fd,(struct sockaddr *)&address,sizeof(address))==0);
  sprintf(request,"GET / HTTP/1.1\r\nHost: 127.0.0.1:%u\r\n\r\n",config.localPort);
  CHECK(write(fd,request,strlen(request))==(ssize_t)strlen(request));
  do { n=read(fd,reply,sizeof(reply)); } while (n>0);
  CHECK(n==0); close(fd); RCDAVProxyStop(proxy);
  /* Settings changes must restart immediately despite TCP TIME_WAIT. */
  proxy=RCDAVProxyStart(&config,&error); CHECK(proxy);
  fd=socket(AF_INET,SOCK_STREAM,0); CHECK(fd>=0);
  CHECK(connect(fd,(struct sockaddr *)&address,sizeof(address))==0);
  /* An idle client cannot keep shutdown blocked until the request timeout. */
  RCDAVProxyStop(proxy); close(fd);
}
static void UnitTests(void)
{
  RCDAVRoute r={"https://contacts.icloud.com/",".icloud.com","http://127.0.0.1:8843"};
  RCError error; char *text=NULL; unsigned char *xml=NULL; size_t length=0;
  const char *blocked[]={"//evil.invalid/path","/dav/evilicloud.com/a","/dav/icloud.com.evil.invalid/a",
      "/dav/p01.icloud.com:444/a","/dav/user@p01.icloud.com/a","/dav/127.0.0.1/a",
      "http://127.0.0.1:8844/a","http://localhost.evil.invalid:8843/a",
      "http://user@127.0.0.1:8843/a","/dav/p01.icloud.com/a#fragment","/dav/p01.icloud.com/%0d%0a"};
  size_t i;
  CHECK(RCSyncModeParse("CacheOnly")==RCModeCacheOnly);
  CHECK(!RCSyncModePublishes(RCModeCacheOnly));
  CHECK(RCSyncModeAllowed(RCModeCacheOnly,0));
  CHECK(!RCSyncModeAllowed(RCModeOneWay,0) && !RCSyncModeAllowed(RCModeTwoWay,0));
  CHECK(RCSyncModeAllowed(RCModeOneWay,1) && RCSyncModeAllowed(RCModeTwoWay,1));
  CHECK(!RCSyncModeAllowed(RCModeInvalid,1));
  CHECK(RCSyncServicesSupportedVersion(10,4) && RCSyncServicesSupportedVersion(10,6));
  CHECK(!RCSyncServicesSupportedVersion(10,7) && !RCSyncServicesSupportedVersion(11,0));
  CHECK(RCDAVRouteToLocal(&r,"https://p01.contacts.icloud.com/123/","card.vcf?x=1&y=2",&text,&error));
  CHECK(!strcmp(text,"http://127.0.0.1:8843/dav/p01.contacts.icloud.com/123/card.vcf?x=1&y=2"));
  CHECK(RCDAVRouteToRemote(&r,text,(char **)&xml,&error));
  CHECK(!strcmp((char *)xml,"https://p01.contacts.icloud.com/123/card.vcf?x=1&y=2"));
  free(text); free(xml); text=NULL; xml=NULL;
  CHECK(RCDAVRouteToRemote(&r,"/",&text,&error)); CHECK(!strcmp(text,r.upstreamURL)); free(text); text=NULL;
  for (i=0; i<sizeof(blocked)/sizeof(*blocked)-1; i++)
    CHECK(!RCDAVRouteToRemote(&r,blocked[i],&text,&error) && !text);
  /* Percent-encoded delimiters remain encoded, never HTTP header syntax. */
  CHECK(RCDAVRouteToRemote(&r,blocked[i],&text,&error)); CHECK(strstr(text,"%0d%0a")); free(text); text=NULL;
  {
    const char *input="<D:multistatus xmlns:D='DAV:' xmlns:C='urn:ietf:params:xml:ns:caldav'><D:response><D:href>/123/a.ics</D:href><D:propstat><D:prop><D:sync-token>https://opaque.invalid/token</D:sync-token><C:calendar-data>EXDATE:20260101T120000Z\nURL:https://unchanged.invalid/</C:calendar-data><C:calendar-user-address-set><D:href>mailto:person@example.invalid</D:href></C:calendar-user-address-set></D:prop></D:propstat></D:response></D:multistatus>";
    CHECK(RCDAVRouteXML(&r,"https://p01.icloud.com/123/",1,input,strlen(input),&xml,&length,&error));
    CHECK(strstr((char *)xml,"http://127.0.0.1:8843/dav/p01.icloud.com/123/a.ics"));
    CHECK(strstr((char *)xml,"https://opaque.invalid/token"));
    CHECK(strstr((char *)xml,"EXDATE:20260101T120000Z\nURL:https://unchanged.invalid/"));
    CHECK(strstr((char *)xml,"mailto:person@example.invalid")); free(xml); xml=NULL;
    input="<!DOCTYPE x [<!ENTITY e SYSTEM 'file:///etc/passwd'>]><x>&e;</x>";
    CHECK(!RCDAVRouteXML(&r,r.upstreamURL,1,input,strlen(input),&xml,&length,&error));
    input="<d:multistatus xmlns:d='DAV:'><d:href>https://evil.invalid/</d:href></d:multistatus>";
    CHECK(!RCDAVRouteXML(&r,r.upstreamURL,1,input,strlen(input),&xml,&length,&error));
    input="<bad";
    CHECK(!RCDAVRouteXML(&r,r.upstreamURL,1,input,strlen(input),&xml,&length,&error));
    input="<d:report xmlns:d='DAV:'><d:href>card.vcf?x=1&amp;y=2</d:href></d:report>";
    CHECK(RCDAVRouteXML(&r,"https://p01.icloud.com/123/",0,input,strlen(input),&xml,&length,&error));
    CHECK(strstr((char *)xml,"https://p01.icloud.com/123/card.vcf?x=1&amp;y=2")); free(xml); xml=NULL;
    input="<d:report xmlns:d='DAV:'><d:href>/123/card.vcf?x=1&amp;y=2</d:href></d:report>";
    CHECK(RCDAVRouteXML(&r,"https://p01.icloud.com/123/",1,input,strlen(input),&xml,&length,&error));
    CHECK(strstr((char *)xml,"http://127.0.0.1:8843/dav/p01.icloud.com/123/card.vcf?x=1&amp;y=2")); free(xml); xml=NULL;
  }
  CHECK(RCDAVRouteIf(&r,"<http://127.0.0.1:8843/dav/p01.icloud.com/a> ([\"etag\"]) (<opaquelocktoken:unchanged>)",&text,&error));
  CHECK(!strcmp(text,"<https://p01.icloud.com/a> ([\"etag\"]) (<opaquelocktoken:unchanged>)")); free(text);
  CHECK(RCDAVRouteIf(&r,"(<https://opaque.invalid/lock>)",&text,&error));
  CHECK(!strcmp(text,"(<https://opaque.invalid/lock>)")); free(text); text=NULL;
  CHECK(!RCDAVRouteIf(&r,"<http://127.0.0.1:8843/a> ([\"etag\"]) <broken",&text,&error));
  Request("PUT /a HTTP/1.1\r\nHost: localhost:8843\r\nContent-Length: 3\r\n\r\nabc",0,"abc");
  Request("PUT /a HTTP/1.1\r\nHost: localhost:8843\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nab\r\n1;extension=value\r\nc\r\n0\r\n\r\n",0,"abc");
  Request("GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n",400,NULL);
  Request("GET / HTTP/1.1\r\nHost : a\r\n\r\n",400,NULL);
  Request("PUT / HTTP/1.1\r\nHost: a\r\nContent-Length: 0\r\nTransfer-Encoding: chunked\r\n\r\n",400,NULL);
  Request("PUT / HTTP/1.1\r\nHost: a\r\nContent-Length: +2\r\n\r\nab",413,NULL);
  Request("PUT / HTTP/1.1\r\nHost: a\r\nContent-Length: 99999999999999999999999\r\n\r\n",413,NULL);
  Request("PUT / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: gzip, chunked\r\n\r\n",501,NULL);
  Request("GET / HTTP/1.1\r\nHost: a\r\n Folded: b\r\n\r\n",400,NULL);
  Request("GET http://evil.invalid/ HTTP/1.1\r\nHost: a\r\n\r\n",400,NULL);
  Request("GET //evil.invalid/ HTTP/1.1\r\nHost: a\r\n\r\n",400,NULL);
  Request("GET / HTTP/1.1\nHost: a\n\n",400,NULL);
  LifecycleTests();
  printf("DAV routes, opaque data, XML safety, HTTP framing and sync modes passed. Legacy publication supported here: %d\n",RCSyncServicesSupported());
}
int main(int argc,char **argv)
{
  signal(SIGPIPE,SIG_IGN); signal(SIGTERM,Stop); signal(SIGINT,Stop);
  CHECK(curl_global_init(CURL_GLOBAL_DEFAULT)==CURLE_OK);
  if (argc==4 && !strcmp(argv[1],"--serve")) {
    RCDAVProxyConfig config; RCDAVProxy *proxy; RCError error;
    memset(&config,0,sizeof(config));
    config.upstreamURL=argv[2]; config.certificatePath=argv[3];
    config.allowedHostSuffix="localhost"; config.username="synthetic";
    config.password="upstream-secret"; config.localPassword="local-secret-0123456789";
    proxy=RCDAVProxyStart(&config,&error); CHECK(proxy);
    printf("PORT %u PID %ld\n",RCDAVProxyPort(proxy),(long)getpid()); fflush(stdout);
    while (!stop) sleep(1);
    RCDAVProxyStop(proxy);
  } else if (argc==4 && !strcmp(argv[1],"--check")) {
    RCError error;
    CHECK(RCDAVProxyCheck((unsigned short)atoi(argv[2]),"local-secret-0123456789",argv[3],&error));
  } else { CHECK(argc==1); UnitTests(); }
  curl_global_cleanup(); return 0;
}
