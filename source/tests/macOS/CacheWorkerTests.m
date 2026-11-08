/* Exercise the real account worker with synthetic committed downloads.
   No Keychain, network, native contacts/calendars, or Sync Services calls.
   The portable suites separately exercise the actual DAV download parsers. */
#define main RCTestDaemonMain
#define RCCurrentSyncBackend RCTestBackend
#define RCICloudCredentialsCopyPassword RCTestPassword
#define RCCardDAVMirrorFetch RCTestContactsFetch
#define RCCalDAVMirrorFetchSince RCTestCalendarsFetch
#define RCContactPhotoRefresh RCTestPhotos
#define RCTwoWayRunWrites RCTestWrites
#define RCCalendarStorePruneHistory RCTestPrune
#include "../../macOS-daemon/main.m"
#undef main
#define CHECK(x) do { if (!(x)) { fprintf(stderr,"Cache worker assertion line %d: %s\n",__LINE__,#x); exit(1); } } while (0)
static int nativeCalls,writeCalls,pruneCalls,failDownload;
static RCSyncWorker *activeWorker;
const RCSyncBackend *RCTestBackend(void) { nativeCalls++; return NULL; }
int RCTestPassword(const char *u,char **p,size_t *n,RCError *e)
{ (void)u; RCErrorClear(e); *p=strdup("synthetic-password"); *n=strlen(*p); return 1; }
int RCTestWrites(RCWriteJournal *j,RCHTTPClient *h,const char *t,RCError *e)
{ (void)j; (void)h; (void)t; (void)e; writeCalls++; return 0; }
int RCTestPrune(RCCalendarStore *s,RCError *e)
{ (void)s; (void)e; pruneCalls++; return 0; }
BOOL RCTestPhotos(RCContactStore *s,RCHTTPClient *h,RCContactPhotoProgress p,void *c,RCError *e)
{ (void)s; (void)h; (void)p; (void)c; (void)e; return YES; }
int RCTestContactsFetch(const RCCardDAVMirrorConfig *config,RCContactStore *store,
    RCCardDAVMirrorResult *result,RCError *error)
{
  const char *body="BEGIN:VCARD\r\nVERSION:3.0\r\nUID:cache-test\r\nFN:Cache Only\r\nX-UNKNOWN:retained\r\nEND:VCARD\r\n";
  long long run,collection; int invalid=0;
  CHECK(config->password && !strcmp(config->password,"synthetic-password"));
  memset(result,0,sizeof(*result)); result->downloadedResourceCount=1;
  CHECK(RCContactStoreBeginRun(store,&run,error));
  CHECK(RCContactStoreGetCollection(store,"https://fixture.invalid/contacts/","Synthetic",&collection,error));
  CHECK(RCContactStoreSaveResource(store,collection,run,"https://fixture.invalid/contacts/a.vcf",
      failDownload ? "\"failed\"" : "\"base\"",(const unsigned char *)body,strlen(body),&invalid,error));
  CHECK(!invalid && RCContactStoreFinishCollection(store,collection,run,error));
  CHECK(RCContactStoreFinishRun(store,run,!failDownload,failDownload ? "Synthetic failure" : NULL,error));
  if (failDownload) RCErrorSet(error,1,"Synthetic download failure");
  return !failDownload;
}
int RCTestCalendarsFetch(const RCCardDAVMirrorConfig *config,RCCalendarStore *store,
    const char *since,RCCardDAVMirrorResult *result,RCError *error)
{
  const char *body="BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:cache-event\r\nDTSTART:20260101T120000Z\r\nDTEND:20260101T130000Z\r\nRRULE:FREQ=DAILY;COUNT=3\r\nEXDATE:20260102T120000Z\r\nSUMMARY:Cache only\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n";
  RCDAVCollection collection; long long identifier;
  CHECK(config->password && since && strlen(since)==16);
  memset(&collection,0,sizeof(collection)); collection.url="https://fixture.invalid/calendar/";
  collection.displayName="Synthetic";
  memset(result,0,sizeof(*result)); result->collectionCount=1; result->downloadedResourceCount=1;
  CHECK(RCCalendarStoreBeginScopedRun(store,1,error));
  CHECK(RCCalendarStoreCollection(store,&collection,&identifier,error));
  CHECK(RCCalendarStoreSave(store,identifier,"https://fixture.invalid/calendar/a.ics",
      failDownload ? "\"failed\"" : "\"base\"",(const unsigned char *)body,strlen(body),error));
  CHECK(RCCalendarStoreFinishRun(store,!failDownload,failDownload ? "Synthetic failure" : NULL,error)==!failDownload);
  if (failDownload) RCErrorSet(error,1,"Synthetic download failure");
  pthread_mutex_lock(&activeWorker->mutex); activeWorker->shouldStop=1;
  pthread_cond_signal(&activeWorker->condition); pthread_mutex_unlock(&activeWorker->mutex);
  return !failDownload;
}
static long Scalar(NSString *path,const char *sql)
{
  sqlite3 *db=NULL; sqlite3_stmt *q=NULL; long value;
  CHECK(sqlite3_open_v2([path fileSystemRepresentation],&db,SQLITE_OPEN_READONLY,NULL)==SQLITE_OK);
  CHECK(sqlite3_prepare_v2(db,sql,-1,&q,NULL)==SQLITE_OK && sqlite3_step(q)==SQLITE_ROW);
  value=sqlite3_column_int(q,0); sqlite3_finalize(q); sqlite3_close(db); return value;
}
int main(int argc,char **argv)
{
  if (argc==3 && !strcmp(argv[1],"--read-credentials")) return RCTestDaemonMain(argc,argv);
  CHECK(argc==2);
  NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
  NSString *directory=[NSString stringWithUTF8String:argv[1]];
  NSString *configPath=[directory stringByAppendingPathComponent:@"Configuration.plist"];
  NSString *statusPath=[directory stringByAppendingPathComponent:@"Status.plist"];
  NSDictionary *settings=[NSDictionary dictionaryWithObjectsAndKeys:
      @"offline-cache",@"Username",@"CacheOnly",@"ContactsSyncMode",@"CacheOnly",@"CalendarsSyncMode",
      @"https://contacts.icloud.com",@"ServiceURL",[NSNumber numberWithInt:60],@"SyncIntervalSeconds",
      [NSNumber numberWithInt:1],@"CalendarHistoryYears",nil];
  NSDictionary *configuration=[NSDictionary dictionaryWithObject:settings forKey:@"Contacts"];
  CHECK([configuration writeToFile:configPath atomically:YES]);
  RCStatusStart(configPath,configuration);
  CHECK(curl_global_init(CURL_GLOBAL_DEFAULT)==CURLE_OK);
  NSDate *last=NULL;
  for (failDownload=0; failDownload<2; failDownload++) {
    RCSyncWorker worker; activeWorker=&worker;
    CHECK(RCSyncWorkerStart(&worker,configuration,directory,configPath));
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:30]; BOOL done=NO;
    while (!done && [deadline timeIntervalSinceNow]>0) {
      pthread_mutex_lock(&worker.mutex); done=worker.shouldStop; pthread_mutex_unlock(&worker.mutex);
      usleep(10000);
    }
    CHECK(done); RCSyncWorkerStop(&worker);
    NSDictionary *snapshot=[NSDictionary dictionaryWithContentsOfFile:statusPath];
    NSDictionary *contacts=[snapshot objectForKey:@"Contacts"],*calendars=[snapshot objectForKey:@"Calendars"];
    CHECK([[contacts objectForKey:@"Phase"] isEqual:failDownload ? @"Error" : @"Cached"]);
    CHECK([[calendars objectForKey:@"Phase"] isEqual:failDownload ? @"Error" : @"Cached"]);
    CHECK(![contacts objectForKey:@"LastSuccess"] && ![calendars objectForKey:@"LastSuccess"]);
    if (!failDownload) last=[[contacts objectForKey:@"LastCacheSuccess"] retain];
    else CHECK([[contacts objectForKey:@"LastCacheSuccess"] isEqual:last]);
    CHECK(nativeCalls==0 && writeCalls==0 && pruneCalls==0);
    NSArray *files=[NSArray arrayWithObjects:@"Contacts.sqlite",@"Calendar.sqlite",nil];
    NSEnumerator *e=[files objectEnumerator]; NSString *file;
    while ((file=[e nextObject])) {
      NSString *path=[directory stringByAppendingPathComponent:file];
      CHECK(Scalar(path,"SELECT generation FROM accounts")==1);
      CHECK(Scalar(path,"SELECT published_generation FROM accounts")==0);
      CHECK(Scalar(path,"SELECT count(*) FROM write_operations")==0);
      CHECK(Scalar(path,"SELECT count(*) FROM write_bases")==0);
    }
  }
  [last release]; RCStatusStop(); curl_global_cleanup();
  if (!RCSyncServicesSupported()) {
    NSString *unused=[directory stringByAppendingPathComponent:@"unsupported-native.sqlite"];
    char *arguments[]={argv[0],"--test-syncservices",(char *)[unused fileSystemRepresentation],"missing-client.plist",NULL};
    CHECK(RCTestDaemonMain(4,arguments)==1);
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:unused]);
  }
  puts("PASS: real cache worker commits downloads, preserves failed inventories, and never selects native stores, publishes, uploads, or prunes history.");
  [pool drain]; return 0;
}
