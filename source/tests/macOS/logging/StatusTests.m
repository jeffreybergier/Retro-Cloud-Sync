#import "RCStatus.h"
#import "RCSettingsPresentation.h"
#include <sys/stat.h>
#include <unistd.h>
#include <stdlib.h>
#define CHECK(x) do { if(!(x)) { fprintf(stderr,"Status test failed at line %d\n",__LINE__); return 0; } } while(0)
static NSDictionary *Read(NSString *path) { return [[NSDictionary dictionaryWithContentsOfFile:path] objectForKey:@"Contacts"]; }
int RCStatusTests(void)
{
  CHECK(RCMailFieldError(@"0",NO,YES)!=nil);
  CHECK(RCMailFieldError(@"65536",NO,NO)!=nil);
  CHECK(RCMailFieldError(@"1024",NO,YES)==nil);
  CHECK(RCMailFieldError(@"65535",NO,YES)==nil);
  CHECK(RCMailFieldError(@"1.5",NO,NO)!=nil);
  CHECK(RCMailFieldError(@"https://icloud.com",YES,NO)!=nil);
  CHECK(RCMailFieldError(@"imap.mail.me.com",YES,NO)==nil);
  CHECK([RCIntervalText(1) isEqual:@"1 minute"] && [RCIntervalText(300) isEqual:@"300 minutes"]);
  NSDictionary *photo=[NSDictionary dictionaryWithObject:@"Photos" forKey:@"Phase"];
  CHECK([RCStatusText(photo,YES) isEqual:@"Checking contact photos…"]);
  CHECK([RCStatusText(photo,NO) isEqual:@"Paused — background service stopped"]);
  CHECK([RCStatusErrorText(@"Credentials") isEqual:@"Saved password unavailable — check Keychain"]);
  CHECK(RCStatusIsLive([NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:getpid()],@"PID",[NSNumber numberWithBool:YES],@"Running",nil]));
  CHECK(!RCStatusIsLive([NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithInt:getpid()],@"PID",[NSNumber numberWithBool:NO],@"Running",nil]));
  char directory[]="StatusTests-XXXXXX";
  CHECK(mkdtemp(directory));
  NSString *root=[NSString stringWithUTF8String:directory];
  NSString *config=[root stringByAppendingPathComponent:@"Configuration.plist"];
  NSString *path=[root stringByAppendingPathComponent:@"Status.plist"];
  NSMutableDictionary *settings=[NSMutableDictionary dictionaryWithObjectsAndKeys:@"first",@"Username",@"TwoWay",@"ContactsSyncMode",@"Disabled",@"CalendarsSyncMode",nil];
  NSDictionary *configuration=[NSDictionary dictionaryWithObject:settings forKey:@"Contacts"];
  RCWriteJournal j; memset(&j,0,sizeof(j)); j.account=1;
  CHECK(sqlite3_open(":memory:",&j.db)==SQLITE_OK);
  RCStatusStart(config,configuration);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"Waiting"]);
  RCStatusFinish(@"Contacts",&j,YES);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"UpToDate"]);
  NSDate *last=[Read(path) objectForKey:@"LastSuccess"];
  CHECK(last);
  RCStatusPhase(@"Contacts",@"Waiting"); RCStatusFailure(@"Contacts",@"Download");
  RCStatusPhase(@"Contacts",@"Applying"); RCStatusFinish(@"Contacts",&j,YES);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"Error"]);
  CHECK([[Read(path) objectForKey:@"LastSuccess"] isEqual:last]);
  RCStatusSchedule(60);
  CHECK([[Read(path) objectForKey:@"NextAttempt"] isKindOfClass:[NSDate class]]);
  CHECK(sqlite3_exec(j.db,"CREATE TABLE two_way_attention(account_id INTEGER); INSERT INTO two_way_attention VALUES(1); INSERT INTO two_way_attention VALUES(2)",NULL,NULL,NULL)==SQLITE_OK);
  RCStatusPhase(@"Contacts",@"Waiting"); RCStatusFinish(@"Contacts",&j,YES);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"Attention"]);
  CHECK([[Read(path) objectForKey:@"PendingCount"] intValue]==1);
  CHECK(sqlite3_exec(j.db,"DELETE FROM two_way_attention; CREATE TABLE write_operations(account_id INTEGER,state TEXT); INSERT INTO write_operations VALUES(1,'applied'),(2,'conflict')",NULL,NULL,NULL)==SQLITE_OK);
  RCStatusPhase(@"Contacts",@"Waiting"); RCStatusFinish(@"Contacts",&j,NO);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"Uploaded"]);
  CHECK([[Read(path) objectForKey:@"UploadedCount"] intValue]==1);
  CHECK([[Read(path) objectForKey:@"LastSuccess"] isEqual:last]);
  CHECK([RCStatusText(Read(path),YES) isEqual:@"Uploaded to iCloud"]);
  CHECK([RCStatusChangesText(Read(path)) rangeOfString:@"No action needed"].location!=NSNotFound);
  CHECK(sqlite3_exec(j.db,"INSERT INTO two_way_attention VALUES(1)",NULL,NULL,NULL)==SQLITE_OK);
  RCStatusFinish(@"Contacts",&j,NO);
  CHECK([RCStatusText(Read(path),YES) isEqual:@"1 change uploaded to iCloud; 1 item needs attention"]);
  CHECK(sqlite3_exec(j.db,"UPDATE write_operations SET state='acknowledged'; DELETE FROM two_way_attention",NULL,NULL,NULL)==SQLITE_OK);
  RCStatusFinish(@"Contacts",&j,YES);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"UpToDate"]);
  CHECK([[Read(path) objectForKey:@"UploadedCount"] intValue]==0);
  last=[Read(path) objectForKey:@"LastSuccess"];
  RCStatusStop(); CHECK(![[[NSDictionary dictionaryWithContentsOfFile:path] objectForKey:@"Running"] boolValue]);
  RCStatusStart(config,configuration); CHECK([[Read(path) objectForKey:@"LastSuccess"] isEqual:last]);
  [settings setObject:@"second" forKey:@"Username"]; RCStatusStart(config,configuration);
  CHECK(![Read(path) objectForKey:@"LastSuccess"]);
  [settings setObject:@"CacheOnly" forKey:@"ContactsSyncMode"];
  RCStatusStart(config,configuration);
  CHECK([[Read(path) objectForKey:@"Mode"] isEqual:@"CacheOnly"]);
  RCStatusCacheFinish(@"Contacts",NO);
  CHECK(![Read(path) objectForKey:@"LastCacheSuccess"]);
  RCStatusPhase(@"Contacts",@"Waiting"); RCStatusCacheFinish(@"Contacts",YES);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"Cached"]);
  CHECK([Read(path) objectForKey:@"LastCacheSuccess"]);
  CHECK(![Read(path) objectForKey:@"LastSuccess"]);
  CHECK([RCStatusText(Read(path),YES) isEqual:@"Cache refreshed — system apps unchanged"]);
  NSDate *cacheLast=[Read(path) objectForKey:@"LastCacheSuccess"];
  RCStatusPhase(@"Contacts",@"Waiting"); RCStatusFailure(@"Contacts",@"Download");
  RCStatusCacheFinish(@"Contacts",YES);
  CHECK([[Read(path) objectForKey:@"LastCacheSuccess"] isEqual:cacheLast]);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"Error"]);
  [settings setObject:@"TwoWay" forKey:@"ContactsSyncMode"]; RCStatusStart(config,configuration);
  CHECK(![Read(path) objectForKey:@"LastSuccess"]);
  CHECK([[Read(path) objectForKey:@"LastCacheSuccess"] isEqual:cacheLast]);
  RCStatusProxy(@"CardDAVProxy",@"Listening",207);
  CHECK([RCDAVStatusText([NSDictionary dictionaryWithContentsOfFile:path],NO) rangeOfString:@"207"].location!=NSNotFound);
  struct stat st; CHECK(stat([path fileSystemRepresentation],&st)==0 && (st.st_mode&0777)==0600);
  /* A broken optional table must not report success. */
  CHECK(sqlite3_exec(j.db,"DROP TABLE two_way_attention; CREATE TABLE two_way_attention(broken INTEGER)",NULL,NULL,NULL)==SQLITE_OK);
  RCStatusFinish(@"Contacts",&j,YES); CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"Attention"]);
  RCStopRequested=1;
  RCStatusFailure(@"Contacts",@"Download"); RCStatusSchedule(60);
  CHECK([[Read(path) objectForKey:@"Phase"] isEqual:@"Stopping"]);
  CHECK(![Read(path) objectForKey:@"ErrorCode"] && ![Read(path) objectForKey:@"NextAttempt"]);
  RCStatusStop(); RCStopRequested=0;
  sqlite3_close(j.db); unlink([path fileSystemRepresentation]); rmdir(directory);
  return 1;
}
