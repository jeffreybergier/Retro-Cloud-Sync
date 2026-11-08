#import <TargetConditionals.h>
#import "RCPlatformDate.h"
#import "RCSyncBackend.h"
#import "RCStatus.h"
#include "RCSyncFollowup.h"
#include "RCSyncMode.h"
#include "RCDAVProxy.h"
#import "RCDAVSettings.h"
#import "RCCalendarOperations.h"
#import "RCContactPhoto.h"
#import "RCLogger.h"
//
//  main.m
//  RetroCloudSyncDaemon
//

#import <Foundation/Foundation.h>
#import <AltivecCore/AltivecCore.h>
#include <libxml/parser.h>

#include "RCMailProxy.h"
#include "RCCardDAVMirror.h"
#include "RCICloudCredentials.h"
#if !TARGET_OS_IPHONE
#include "RCSyncServicesBridge.h"
#endif
#include "RCCalDAVMirror.h"
#if !TARGET_OS_IPHONE
#include "RCCalendarSyncServicesBridge.h"
#endif
#import "RCTwoWayNative.h"

#include <Security/Security.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/stat.h>
#include <sys/select.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>

static NSString *RCResourceDirectory(NSString *dataDirectory) {
#if TARGET_OS_IPHONE
  (void)dataDirectory; return [[NSBundle mainBundle] bundlePath];
#else
  return dataDirectory;
#endif
}
static NSString * const kRCCertificateName = @"cacert.pem";
static NSString * const kRCSyncClientDescriptionName = @"SyncClient.plist";

static const unsigned short kRCIMAPLocalPort = 1143;
static const char kRCIMAPServer[] = "imap.mail.me.com";
static const unsigned short kRCIMAPServerPort = 993;
static const unsigned short kRCSMTPLocalPort = 1587;
static const char kRCSMTPServer[] = "smtp.mail.me.com";
static const unsigned short kRCSMTPServerPort = 587;

static volatile sig_atomic_t gShouldKeepRunning = 1;
#if TARGET_OS_IPHONE
static volatile sig_atomic_t gTerminationRequested = 0;
#endif

typedef struct {
  pthread_t thread;
  pthread_mutex_t mutex;
  pthread_cond_t condition;
  int started;
  int shouldStop;
  unsigned int interval;
  char *username;
  char *configurationPath;
  char *serviceURL;
  char *databasePath;
  char *certificatePath;
  char *syncClientDescriptionPath;
  char *calendarDatabasePath;
  char *calendarDescriptionPath;
  int contactsEnabled;
  int contactsTwoWay;
  int contactsCacheOnly;
  int calendarsCacheOnly;
  int calendarsTwoWay;
  int calendarsEnabled;
  int calendarHistoryYears;
} RCSyncWorker;

static char *RCCopyCString(const char *string)
{
  size_t length;
  char *copy;

  if (string == NULL)
    return NULL;
  length = strlen(string);
  copy = (char *)malloc(length + 1);
  if (copy != NULL)
    memcpy(copy, string, length + 1);
  return copy;
}

static void RCContactProgress(RCLogLevel level, const char *message, void *context)
{
  (void)context;
  if (message != NULL)
    RCLoggerC(level, "Contacts", "Download", "%s", message);
}

static void RCPhotoProgress(NSUInteger completed, NSUInteger total, void *context)
{
  NSTimeInterval *last=(NSTimeInterval *)context;
  NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
  if(completed==0 || completed==total || now-*last>=1.0) {
    RCStatusProgress(@"Contacts",completed,total);
    *last=now;
  }
}

static void RCCalendarProgress(RCLogLevel level, const char *message, void *context)
{
  (void)context;
  if (message)
    RCLoggerC(level, "Calendars", "Download", "%s", message);
}

static NSString *RCSyncModeFromConfiguration(NSDictionary *configuration,
                                             NSString *modeKey,
                                             NSString *legacyEnabledKey,
                                             BOOL legacyValueIsRequired)
{
  id mode = [configuration objectForKey:modeKey];
  id enabled;

  if (mode != nil) {
    if ([mode isKindOfClass:[NSString class]] &&
        RCSyncModeAllowed(RCSyncModeParse([mode UTF8String]),
                         RCSyncServicesSupported())) {
      return mode;
    }
    return nil;
  }
  enabled = [configuration objectForKey:legacyEnabledKey];
  if (enabled == nil && !legacyValueIsRequired)
    return @"Disabled";
  if (![enabled isKindOfClass:[NSNumber class]])
    return nil;
  if ([enabled boolValue] && !RCSyncServicesSupported()) return nil;
  return [enabled boolValue] ? @"OneWay" : @"Disabled";
}

static long RCVerifiedWriteCount(RCWriteJournal *journal)
{
  sqlite3_stmt *q=NULL; long count=0;
  if(sqlite3_prepare_v2(journal->db,"SELECT count(*) FROM write_operations WHERE account_id=? AND state IN ('applied','acknowledged')",-1,&q,NULL)==SQLITE_OK) {
    sqlite3_bind_int64(q,1,journal->account);
    if(sqlite3_step(q)==SQLITE_ROW) count=sqlite3_column_int64(q,0);
  }
  sqlite3_finalize(q); q=NULL;
  /* Legacy calendar MOVE/MKCALENDAR writes use their own journal. The table
     may not exist until calendar operations have first been initialized. */
  if(sqlite3_prepare_v2(journal->db,"SELECT count(*) FROM calendar_actions WHERE account_id=? AND state='done'",-1,&q,NULL)==SQLITE_OK) {
    sqlite3_bind_int64(q,1,journal->account);
    if(sqlite3_step(q)==SQLITE_ROW) count+=sqlite3_column_int64(q,0);
  }
  sqlite3_finalize(q); return count;
}
static BOOL RCRunAccountWrites(RCWriteJournal *journal, RCSyncWorker *worker,
                               const char *password, BOOL calendars, RCContactStore *contacts)
{
  RCHTTPClientConfig config;
  RCError error;
  RCHTTPClient *http;
  if (!password || RCStopRequested) return NO;
  long verifiedBefore=RCVerifiedWriteCount(journal);
  NSString *service=calendars ? @"Calendars" : @"Contacts";
  RCStatusPhase(service,@"Uploading");
  memset(&config,0,sizeof(config)); RCErrorClear(&error);
  config.username=worker->username; config.password=password;
  config.certificatePath=worker->certificatePath;
  config.allowedHostSuffix=".icloud.com";
  http=RCHTTPClientCreate(&config,&error);
  if (!http || RCTwoWayRunWrites(journal,http,calendars ? "text/calendar; charset=utf-8" :
      "text/vcard; charset=utf-8",&error)<0) {
    RCStatusFailure(service,@"Upload");
    RCLogger(RCLogWarning, NULL, "Upload", @"Outgoing pass failed; queued changes remain pending: %s",error.message);
  }
  long verifiedCalendar=0;
  if (http && calendars && !RCCalendarRunOperations(journal,http,&verifiedCalendar,&error)) {
    RCStatusFailure(service,@"Upload");
    RCLogger(RCLogWarning,"Calendars","Upload",@"Calendar operation pending: %s",error.message);
  }
  if (http && contacts && !RCContactPhotoRefreshWrites(contacts,http,&error)) {
    RCStatusFailure(service,@"Upload");
    RCLogger(RCLogWarning,"Contacts","Upload",@"Uploaded photo verification pending: %s",error.message);
  }
  RCHTTPClientDestroy(http);
  return verifiedCalendar>0 || RCVerifiedWriteCount(journal)>verifiedBefore;
}

/* Changing back to one-way must not publish over a still-journaled local edit.
   Disabled mode simply pauses everything, including the outgoing writer. */
static BOOL RCHasPendingWrites(RCWriteJournal *journal)
{
  sqlite3_stmt *query=NULL;
  int step=SQLITE_ERROR;
  if (sqlite3_prepare_v2(journal->db,"SELECT 1 FROM write_operations WHERE account_id=? "
      "AND state NOT IN ('acknowledged','cancelled') LIMIT 1",-1,&query,NULL)==SQLITE_OK) {
    sqlite3_bind_int64(query,1,journal->account); step=sqlite3_step(query);
  }
  sqlite3_finalize(query); query=NULL;
  if(step!=SQLITE_DONE) return YES;
  if(sqlite3_prepare_v2(journal->db,"SELECT 1 FROM sqlite_master WHERE type='table' AND name='calendar_actions'",-1,&query,NULL)!=SQLITE_OK) return YES;
  step=sqlite3_step(query); sqlite3_finalize(query); query=NULL;
  if(step==SQLITE_DONE) return NO;
  if(step!=SQLITE_ROW || sqlite3_prepare_v2(journal->db,"SELECT 1 FROM calendar_actions WHERE account_id=? AND state<>'done' LIMIT 1",-1,&query,NULL)!=SQLITE_OK) return YES;
  sqlite3_bind_int64(query,1,journal->account); step=sqlite3_step(query); sqlite3_finalize(query);
  return step!=SQLITE_DONE;
}

/* Keychain can block in a system authorization dialog. Run only that read in
   a disposable copy of this same executable (preserving its Keychain ACL).
   It has no sync stores or sessions. Its stdout is a private pipe, never a log. */
static BOOL RCCopyCredentialForWorker(RCSyncWorker *worker, char **password,
                                    size_t *length, RCError *error, BOOL local)
{
#if TARGET_OS_IPHONE
  /* SecItem reads do not present the Mac login-Keychain ACL dialog. */
  if(RCCheckCancellation(error)) return NO;
  NSDictionary *current=[NSDictionary dictionaryWithContentsOfFile:[NSString stringWithUTF8String:worker->configurationPath]];
  id settings=[current objectForKey:@"Contacts"];
  id username=[settings isKindOfClass:[NSDictionary class]] ? [settings objectForKey:@"Username"] : nil;
  if(![username isKindOfClass:[NSString class]] ||
      [username caseInsensitiveCompare:[NSString stringWithUTF8String:worker->username]]!=NSOrderedSame) {
    RCErrorSet(error,1,"Account configuration changed; restart the daemon"); return NO;
  }
  return local ? RCDAVLocalCredentialsCopyPassword(worker->username,password,length,error) :
      RCICloudCredentialsCopyPassword(worker->username,password,length,error);
#else
  NSTask *task=[[[NSTask alloc] init] autorelease];
  NSPipe *pipe=[NSPipe pipe];
  NSString *directory=[[NSString stringWithUTF8String:worker->databasePath] stringByDeletingLastPathComponent];
  [task setLaunchPath:[directory stringByAppendingPathComponent:@"rcloudd"]];
  [task setArguments:[NSArray arrayWithObjects:local ? @"--read-local-dav-credentials" : @"--read-credentials",
      [NSString stringWithUTF8String:worker->configurationPath],nil]];
  [task setStandardOutput:pipe]; [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
  char *buffer=calloc(4097,1); size_t used=0; BOOL ok=NO, launched=NO;
  *password=NULL; *length=0;
  if(!buffer) { RCErrorSet(error,1,"Could not allocate credential buffer"); return NO; }
  @try {
    if(!RCStopRequested) {
      [task launch]; launched=YES;
      int fd=[[pipe fileHandleForReading] fileDescriptor];
      fcntl(fd,F_SETFL,fcntl(fd,F_GETFL,0)|O_NONBLOCK);
      time_t deadline=time(NULL)+60;
      while(!RCStopRequested && used<4096 && time(NULL)<deadline) {
        fd_set reads; FD_ZERO(&reads); FD_SET(fd,&reads);
        struct timeval timeout={0,100000};
        int ready=select(fd+1,&reads,NULL,NULL,&timeout);
        if(ready<0 && errno!=EINTR) break;
        if(ready<=0) continue;
        ssize_t n=read(fd,buffer+used,4096-used);
        if(n>0) used+=n;
        else if(n==0) { [task waitUntilExit]; ok=[task terminationStatus]==0 && used>0; break; }
        else if(errno!=EAGAIN && errno!=EINTR) break;
      }
    }
  } @catch(NSException *exception) { ok=NO; }
  if(launched && [task isRunning]) {
    /* Only the read-only credential helper is killed, never a sync worker. */
    kill([task processIdentifier],SIGKILL); [task waitUntilExit];
  }
  if(ok) {
    NSDictionary *current=[NSDictionary dictionaryWithContentsOfFile:[NSString stringWithUTF8String:worker->configurationPath]];
    id settings=[current objectForKey:@"Contacts"];
    id username=[settings isKindOfClass:[NSDictionary class]] ? [settings objectForKey:@"Username"] : nil;
    if(![username isKindOfClass:[NSString class]] ||
        [username caseInsensitiveCompare:[NSString stringWithUTF8String:worker->username]]!=NSOrderedSame) ok=NO;
  }
  if(RCStopRequested) ok=NO;
  if(ok) { buffer[used]=0; *password=buffer; *length=used; }
  else { RCICloudCredentialsClearPassword(buffer,4097); if(!RCCheckCancellation(error)) RCErrorSet(error,1,"Saved password unavailable"); }
  return ok;
#endif
}

static BOOL RCCopyPasswordForWorker(RCSyncWorker *worker, char **password,
                                    size_t *length, RCError *error)
{ return RCCopyCredentialForWorker(worker,password,length,error,NO); }

static int RCReadCredentialsHelper(const char *configurationPath,BOOL local)
{
  struct stat output;
  /* Refuse terminal/file output so this private transport cannot print secrets
     to the daemon's configured log or an interactive shell. */
  if(fstat(STDOUT_FILENO,&output)!=0 || !S_ISFIFO(output.st_mode)) return 1;
  NSDictionary *configuration=[NSDictionary dictionaryWithContentsOfFile:[NSString stringWithUTF8String:configurationPath]];
  id contacts=[configuration objectForKey:@"Contacts"];
  id username=[contacts isKindOfClass:[NSDictionary class]] ? [contacts objectForKey:@"Username"] : nil;
  if(![username isKindOfClass:[NSString class]]) return 1;
  char *password=NULL; size_t length=0,offset=0; RCError error;
  if(!(local ? RCDAVLocalCredentialsCopyPassword([username UTF8String],&password,&length,&error) :
      RCICloudCredentialsCopyPassword([username UTF8String],&password,&length,&error))) return 1;
  while(offset<length) {
    ssize_t n=write(STDOUT_FILENO,password+offset,length-offset);
    if(n<0 && errno==EINTR) continue;
    if(n<=0) break;
    offset+=n;
  }
  RCICloudCredentialsClearPassword(password,length);
  return offset==length ? 0 : 1;
}

/* Startup runs off the main run loop: Keychain authorization must not block
   Mail or UI status. Configuration is borrowed until this worker is joined. */
typedef struct {
  pthread_t thread;
  int started;
  NSDictionary *configuration;
  RCSyncWorker credentials;
  RCDAVProxy *listeners[2];
} RCDAVWorker;

static void RCDAVActivity(int response,void *context)
{
  NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
  NSString *service=(NSString *)context;
  RCStatusProxy(service,@"Listening",response);
  RCLogger(response>=400 ? RCLogWarning : RCLogDebug,[service UTF8String],
      "Request",@"Local client received HTTP %d",response);
  [pool drain];
}
static void *RCDAVWorkerMain(void *context)
{
  RCDAVWorker *worker=context;
  NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
  NSDictionary *settings=RCDAVSettings(worker->configuration);
  char *password=NULL,*local=NULL; size_t length=0,localLength=0;
  RCError error; RCErrorClear(&error);
  BOOL credentials=RCCopyCredentialForWorker(&worker->credentials,&password,&length,&error,NO) &&
      RCCopyCredentialForWorker(&worker->credentials,&local,&localLength,&error,YES);
  unsigned int i;
  for (i=0; i<2 && !RCStopRequested; i++) {
    NSString *name=i ? @"CalDAVProxy" : @"CardDAVProxy";
    if (![[settings objectForKey:i ? @"CalendarsEnabled" : @"ContactsEnabled"] boolValue]) continue;
    if (!credentials || strlen(password)!=length || strlen(local)!=localLength) {
      RCStatusProxy(name,@"Credentials",0);
      RCLogger(RCLogWarning,[name UTF8String],"Startup",@"Saved iCloud or local DAV password unavailable; use Connections to set up the account");
      continue;
    }
    RCDAVProxyConfig config; memset(&config,0,sizeof(config));
    config.localPort=[[settings objectForKey:i ? @"CalendarsPort" : @"ContactsPort"] intValue];
    config.upstreamURL=i ? "https://caldav.icloud.com/" : "https://contacts.icloud.com/";
    config.allowedHostSuffix=".icloud.com";
    config.certificatePath=worker->credentials.certificatePath;
    config.username=worker->credentials.username;
    config.password=password; config.localPassword=local;
    config.activity=RCDAVActivity; config.context=name;
    worker->listeners[i]=RCDAVProxyStart(&config,&error);
    RCStatusProxy(name,worker->listeners[i] ? @"Listening" : @"Configuration",0);
    RCLogger(worker->listeners[i] ? RCLogInfo : RCLogError,[name UTF8String],"Startup",
        worker->listeners[i] ? @"Loopback DAV listener ready on port %u" : @"Could not start loopback DAV listener on port %u",config.localPort);
  }
  RCICloudCredentialsClearPassword(password,length);
  RCICloudCredentialsClearPassword(local,localLength);
  [pool drain]; return NULL;
}
static void RCDAVWorkerStop(RCDAVWorker *worker)
{
  unsigned int i;
  if (worker->started) pthread_join(worker->thread,NULL);
  for (i=0; i<2; i++) RCDAVProxyRequestStop(worker->listeners[i]);
  for (i=0; i<2; i++) RCDAVProxyStop(worker->listeners[i]);
  free(worker->credentials.username); free(worker->credentials.databasePath);
  free(worker->credentials.configurationPath); free(worker->credentials.certificatePath);
  memset(worker,0,sizeof(*worker));
}
static void RCDAVWorkerStart(RCDAVWorker *worker,NSDictionary *configuration,
    NSString *directory,NSString *configurationPath,NSString *certificatePath)
{
  NSDictionary *settings=RCDAVSettings(configuration);
  NSString *error=RCDAVSettingsError(settings,[configuration objectForKey:@"MailProxy"]);
  id account=[configuration objectForKey:@"Contacts"];
  id username=[account isKindOfClass:[NSDictionary class]] ? [account objectForKey:@"Username"] : nil;
  if (!error && ![[settings objectForKey:@"ContactsEnabled"] boolValue] &&
      ![[settings objectForKey:@"CalendarsEnabled"] boolValue]) return;
  if (![username isKindOfClass:[NSString class]] || ![username length]) error=@"Save an iCloud account before enabling DAV.";
  if (!error) {
    worker->configuration=configuration;
    worker->credentials.username=RCCopyCString([username UTF8String]);
    worker->credentials.configurationPath=RCCopyCString([configurationPath fileSystemRepresentation]);
    worker->credentials.databasePath=RCCopyCString([[directory stringByAppendingPathComponent:@"Contacts.sqlite"] fileSystemRepresentation]);
    worker->credentials.certificatePath=RCCopyCString([certificatePath fileSystemRepresentation]);
    if (worker->credentials.username && worker->credentials.configurationPath &&
        worker->credentials.databasePath && worker->credentials.certificatePath &&
        pthread_create(&worker->thread,NULL,RCDAVWorkerMain,worker)==0) {
      worker->started=1; return;
    }
    RCDAVWorkerStop(worker); error=@"Could not start DAV worker.";
  }
  RCLogger(RCLogError,"DAV","Startup",@"%@",error);
  RCStatusProxy(@"CardDAVProxy",@"Configuration",0);
  RCStatusProxy(@"CalDAVProxy",@"Configuration",0);
}

static int RCStopSQL(void *unused)
{
  (void)unused; return RCStopRequested != 0;
}

static void *RCSyncWorkerMain(void *context)
{
  RCSyncWorker *worker = (RCSyncWorker *)context;
  unsigned long poll = 0;
  int followup=0;

  NSAutoreleasePool *accessPool=[[NSAutoreleasePool alloc] init];
  BOOL needsPublication=(worker->contactsEnabled && !worker->contactsCacheOnly) ||
      (worker->calendarsEnabled && !worker->calendarsCacheOnly);
  const RCSyncBackend *backend=needsPublication ? RCCurrentSyncBackend() : NULL;
  if (backend) backend->requestAccess(
      worker->contactsEnabled && !worker->contactsCacheOnly,
      worker->calendarsEnabled && !worker->calendarsCacheOnly);
  [accessPool release];

  /* This per-user LaunchAgent runs in the graphical login session. Keep
     Keychain interaction enabled: on Leopard, disabling it can reject even
     an unlocked item's pre-authorized reader with errSecAuthFailed. */
  for (;;) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    char *password = NULL;
    size_t passwordLength = 0;
    RCContactStore *store = NULL;
    RCCardDAVMirrorConfig mirrorConfig;
    RCCardDAVMirrorResult result;
    RCContactStoreStatistics statistics;
    long syncRecordCount = 0;
    RCError error;
    struct timespec wakeTime;
    int shouldStop;
    BOOL contactsFetched=NO, calendarsFetched=NO, uploaded=NO;
    NSTimeInterval started = [NSDate timeIntervalSinceReferenceDate];

    pthread_mutex_lock(&worker->mutex);
    shouldStop = worker->shouldStop;
    pthread_mutex_unlock(&worker->mutex);
    if (shouldStop) {
      [pool release];
      break;
    }

    RCLoggerSetContext("Account", ++poll);
    RCLogger(RCLogDebug, NULL, "Poll", @"Starting poll");
    if(worker->contactsEnabled) RCStatusPhase(@"Contacts",@"Waiting");
    if(worker->calendarsEnabled) RCStatusPhase(@"Calendars",@"Waiting");
    RCErrorClear(&error);
    if (!RCCopyPasswordForWorker(worker, &password, &passwordLength, &error) && !RCStopRequested) {
      if(worker->contactsEnabled) RCStatusFailure(@"Contacts",@"Credentials");
      if(worker->calendarsEnabled) RCStatusFailure(@"Calendars",@"Credentials");
      RCLogger(RCLogWarning, "Account", "Credentials", @"Downloads and uploads skipped; saved password unavailable: %s", error.message);
    }
    if (worker->contactsEnabled && !RCStopRequested) {
      RCLoggerSetContext("Contacts", poll);
      RCErrorClear(&error);
      if(!worker->contactsCacheOnly &&
          (!backend || !backend->waitForAccess(YES,&error))) {
        if(!RCStopRequested) {
          RCStatusFailure(@"Contacts",@"Access");
          RCLogger(RCLogWarning,"Contacts","Access",@"Sync skipped: %s",error.message);
        }
        goto contacts_finished;
      }
      store = RCContactStoreOpen(worker->databasePath, worker->username, &error);
      if (store == NULL) {
        RCStatusFailure(@"Contacts",@"Database");
        RCLogger(RCLogError, "Contacts", "Database", @"Could not open database; Contacts skipped this poll: %s", error.message);
      } else {
        RCWriteJournal journal=RCContactStoreWriteJournal(store);
        if (worker->contactsTwoWay) RCRunAccountWrites(&journal,worker,password,NO,store);
        if(RCStopRequested) goto contacts_finished;
        memset(&mirrorConfig, 0, sizeof(mirrorConfig));
        mirrorConfig.serviceURL = worker->serviceURL;
        mirrorConfig.username = worker->username;
        mirrorConfig.password = password;
        mirrorConfig.certificatePath = worker->certificatePath;
        mirrorConfig.allowedHostSuffix = ".icloud.com";
        mirrorConfig.progress = RCContactProgress;
        RCStatusPhase(@"Contacts",@"Downloading");
        if (password != NULL) {
          if ((contactsFetched=RCCardDAVMirrorFetch(&mirrorConfig, store, &result, &error)) &&
              RCContactStoreGetStatistics(store, &statistics, &error)) {
            RCLogger(RCLogInfo, "Contacts", "Download", @"Download complete: %ld resources downloaded, %ld unchanged this poll; "
                  @"stored totals: %ld available, %ld remotely absent, %ld invalid resources",
                  result.downloadedResourceCount, result.unchangedResourceCount,
                  statistics.availableCount, statistics.missingCount,
                  statistics.parseErrorCount);
          } else if(!RCStopRequested) {
            RCStatusFailure(@"Contacts",contactsFetched ? @"Database" : @"Download");
            RCLogger(RCLogError, "Contacts", "Download", @"%s failed: %s", contactsFetched ? "Reading download statistics" : "Download", error.message);
          }
        }
        if (contactsFetched) {
          RCStatusPhase(@"Contacts",@"Photos");
          RCLogger(RCLogInfo,"Contacts","Photos",@"Checking contact photos");
          NSTimeInterval photoProgressTime=0;
          RCHTTPClientConfig photoConfig; memset(&photoConfig,0,sizeof(photoConfig));
          photoConfig.username=worker->username; photoConfig.password=password;
          photoConfig.certificatePath=worker->certificatePath; photoConfig.allowedHostSuffix=".icloud.com";
          photoConfig.maximumResponseBytes=16U*1024U*1024U;
          RCHTTPClient *photos=RCHTTPClientCreate(&photoConfig,&error);
          if (!photos || !RCContactPhotoRefresh(store,photos,RCPhotoProgress,&photoProgressTime,&error)) {
            contactsFetched=NO;
            RCLogger(RCLogWarning,"Contacts","Download",@"Contact photo download pending: %s",error.message);
          }
          if(contactsFetched) RCLogger(RCLogInfo,"Contacts","Photos",@"Contact photos complete");
          RCHTTPClientDestroy(photos);
        }
        if (RCStopRequested) goto contacts_finished;
        if (worker->contactsCacheOnly) {
          if (password && !contactsFetched) RCStatusFailure(@"Contacts",@"Download");
          RCStatusCacheFinish(@"Contacts", contactsFetched);
          goto contacts_finished;
        }
        if (!backend) {
          RCStatusFailure(@"Contacts",@"Configuration");
          goto contacts_finished;
        }
        /* A failed fetch (or locked Keychain) must not prevent retrying the
           last committed mirror. The bridge refuses a never-completed mirror. */
        if(password && !contactsFetched) RCStatusFailure(@"Contacts",@"Download");
        RCStatusPhase(@"Contacts",@"Applying");
        RCErrorClear(&error);
        BOOL exported;
        if (worker->contactsTwoWay) {
          exported=contactsFetched && backend->syncContacts(store,worker->syncClientDescriptionPath,YES,&syncRecordCount,&error);
          if (!contactsFetched) RCErrorSet(&error,1,"Skipped: two-way local application requires a successful download");
          if (exported) uploaded |= RCRunAccountWrites(&journal,worker,password,NO,store);
        } else if (RCHasPendingWrites(&journal)) {
          exported=NO; RCErrorSet(&error,1,"Pending outgoing changes must be resolved before one-way publication");
        } else {
          if (!contactsFetched) RCLogger(RCLogInfo, "Contacts", "Apply", @"Attempting local application from the last committed download");
          exported=backend->syncContacts(store,worker->syncClientDescriptionPath,NO,&syncRecordCount,&error);
        }
        if(RCStopRequested) goto contacts_finished;
        if(!exported && contactsFetched) RCStatusFailure(@"Contacts",@"Apply");
        RCStatusFinish(@"Contacts",&journal,contactsFetched && exported && syncRecordCount>=0);
        if (exported && syncRecordCount<0) {
          RCLogger(RCLogInfo, "Contacts", "Apply", @"Applied eligible records to local apps; see status for uploaded changes and pending items");
        } else if (exported) {
          RCLogger(RCLogInfo, "Contacts", "Apply", @"Local application complete: %ld records in native snapshot", syncRecordCount);
        } else if (worker->contactsTwoWay && !contactsFetched) {
          RCLogger(RCLogWarning, "Contacts", "Apply", @"Skipped: two-way local application requires a successful download");
        } else {
          RCLogger(RCLogError, "Contacts", "Apply", @"Local application failed: %s", error.message);
        }
      }
    }
contacts_finished:
    RCContactStoreClose(store);
    if (worker->calendarsEnabled && !RCStopRequested) {
      RCCalendarStore *calendarStore;
      RCLoggerSetContext("Calendars", poll);
      RCErrorClear(&error);
      if(!worker->calendarsCacheOnly &&
          (!backend || !backend->waitForAccess(NO,&error))) {
        if(!RCStopRequested) {
          RCStatusFailure(@"Calendars",@"Access");
          RCLogger(RCLogWarning,"Calendars","Access",@"Sync skipped: %s",error.message);
        }
        goto calendar_skipped;
      }
      calendarStore =
          RCCalendarStoreOpen(worker->calendarDatabasePath, worker->username, &error);
      if (calendarStore == NULL) {
        RCStatusFailure(@"Calendars",@"Database");
        RCLogger(RCLogError, "Calendars", "Database", @"Could not open database; Calendars skipped this poll: %s", error.message);
      } else {
        RCWriteJournal journal=RCCalendarStoreWriteJournal(calendarStore);
        if (worker->calendarsTwoWay) RCRunAccountWrites(&journal,worker,password,YES,NULL);
        if(RCStopRequested) goto calendar_finished;
        memset(&mirrorConfig, 0, sizeof(mirrorConfig));
        mirrorConfig.serviceURL = "https://caldav.icloud.com";
        mirrorConfig.username = worker->username;
        mirrorConfig.password = password;
        mirrorConfig.certificatePath = worker->certificatePath;
        mirrorConfig.allowedHostSuffix = ".icloud.com";
        mirrorConfig.progress = RCCalendarProgress;
        RCStatusPhase(@"Calendars",@"Downloading");
        if (password != NULL) {
          char historyStart[17];
          const char *today = [[[NSDate date] rc_descriptionWithCalendarFormat:@"%Y%m%d"
              timeZone:[NSTimeZone timeZoneForSecondsFromGMT:0] locale:nil] UTF8String];
          if ((worker->calendarHistoryYears == 0 ||
               RCCalDAVHistoryStart(today, worker->calendarHistoryYears, historyStart, &error)) &&
              (calendarsFetched=RCCalDAVMirrorFetchSince(&mirrorConfig, calendarStore,
                  worker->calendarHistoryYears ? historyStart : NULL, &result, &error)))
            RCLogger(RCLogInfo, "Calendars", "Download", @"Download complete: %ld calendars, %ld resources downloaded, %ld "
                  @"resources unchanged this poll",
                  result.collectionCount, result.downloadedResourceCount,
                  result.unchangedResourceCount);
          else if(!RCStopRequested)
            RCLogger(RCLogError, "Calendars", "Download", @"Download failed: %s", error.message);
        }
        if (RCStopRequested) goto calendar_finished;
        if(password && !calendarsFetched) RCStatusFailure(@"Calendars",@"Download");
        if (worker->calendarsCacheOnly) {
          /* Retain out-of-scope bodies: no native publication or history
             compaction is implied by a completed cache download. */
          RCStatusCacheFinish(@"Calendars", calendarsFetched);
          goto calendar_finished;
        }
        if (!backend) {
          RCStatusFailure(@"Calendars",@"Configuration");
          goto calendar_finished;
        }
        RCStatusPhase(@"Calendars",@"Applying");
        RCErrorClear(&error);
        BOOL exported;
        if (worker->calendarsTwoWay) {
          exported=calendarsFetched && backend->syncCalendars(calendarStore,worker->calendarDescriptionPath,YES,&syncRecordCount,&error);
          if (!calendarsFetched) RCErrorSet(&error,1,"Skipped: two-way local application requires a successful download");
          if (exported) uploaded |= RCRunAccountWrites(&journal,worker,password,YES,NULL);
        } else if (RCHasPendingWrites(&journal)) {
          exported=NO; RCErrorSet(&error,1,"Pending outgoing changes must be resolved before one-way publication");
        } else {
          if (!calendarsFetched) RCLogger(RCLogInfo, "Calendars", "Apply", @"Attempting local application from the last committed download");
          exported=backend->syncCalendars(calendarStore,worker->calendarDescriptionPath,NO,&syncRecordCount,&error);
        }
        if(RCStopRequested) goto calendar_finished;
        if(!exported && calendarsFetched) RCStatusFailure(@"Calendars",@"Apply");
        RCStatusFinish(@"Calendars",&journal,calendarsFetched && exported && syncRecordCount>=0);
        if (exported && syncRecordCount<0) {
          RCLogger(RCLogInfo, "Calendars", "Apply", @"Applied eligible records to local apps; see status for uploaded changes and pending items");
        } else if (exported) {
          RCLogger(RCLogInfo, "Calendars", "Apply", @"Local application complete: %ld records in native snapshot",
                syncRecordCount);
          /* History compaction can be lengthy, but it has no remote effects.
             Interrupt only this maintenance phase, not journal checkpoints. */
          sqlite3_progress_handler(calendarStore->db,1000,RCStopSQL,NULL);
          if (!RCStopRequested && !RCCalendarStorePruneHistory(calendarStore, &error) && !RCStopRequested) {
            RCStatusFailure(@"Calendars",@"Database");
            RCLogger(RCLogError, "Calendars", "Database", @"Calendar history cleanup failed: %s", error.message);
          }
          sqlite3_progress_handler(calendarStore->db,0,NULL,NULL);
        } else if (worker->calendarsTwoWay && !calendarsFetched)
          RCLogger(RCLogWarning, "Calendars", "Apply", @"Skipped: two-way local application requires a successful download");
        else
          RCLogger(RCLogError, "Calendars", "Apply", @"Local application failed: %s", error.message);
calendar_finished:
        RCCalendarStoreClose(calendarStore);
      }
    }
calendar_skipped:
    if (RCStopRequested) {
      RCICloudCredentialsClearPassword(password,passwordLength);
      [pool release];
      break;
    }
    unsigned int delay=RCSyncFollowupDelay(uploaded,&followup,worker->interval);
    RCLoggerSetContext("Account", poll);
    if(!delay) RCLogger(RCLogInfo,NULL,"Poll",@"Verified uploads; running one immediate reconciliation poll");
    RCLogger(RCLogInfo, NULL, "Poll", @"Finished in %.1fs; next poll in %us",
        [NSDate timeIntervalSinceReferenceDate] - started, delay);
    RCStatusSchedule(delay);
    RCICloudCredentialsClearPassword(password, passwordLength);
    [pool release];

    wakeTime.tv_sec = time(NULL) + delay;
    wakeTime.tv_nsec = 0;
    pthread_mutex_lock(&worker->mutex);
    if (!worker->shouldStop && delay) {
      pthread_cond_timedwait(&worker->condition, &worker->mutex, &wakeTime);
    }
    shouldStop = worker->shouldStop;
    pthread_mutex_unlock(&worker->mutex);
    if (shouldStop)
      break;
  }
  return NULL;
}

static BOOL RCSyncWorkerStart(RCSyncWorker *worker, NSDictionary *configuration,
                              NSString *daemonDirectory, NSString *configurationPath)
{
  NSDictionary *contacts = [configuration objectForKey:@"Contacts"];
  NSString *username;
  NSString *serviceURL;
  NSNumber *interval;
  id historyYears;
  NSString *contactsSyncMode;
  NSString *calendarsSyncMode;
  NSString *databasePath;
  NSString *certificatePath;
  NSString *syncClientDescriptionPath;

  memset(worker, 0, sizeof(*worker));
  if (contacts == nil || [[configuration objectForKey:@"SyncPaused"] boolValue]) {
    RCLogger(RCLogInfo, "Contacts", "Startup", @"Sync is disabled");
    RCLogger(RCLogInfo, "Calendars", "Startup", @"Sync is disabled");
    return YES;
  }
  if (![contacts isKindOfClass:[NSDictionary class]])
    { RCLogger(RCLogError, "Account", "Startup", @"Contacts configuration must be a dictionary; sync cannot start"); return NO; }
  contactsSyncMode =
      RCSyncModeFromConfiguration(contacts, @"ContactsSyncMode", @"Enabled", YES);
  calendarsSyncMode = RCSyncModeFromConfiguration(contacts, @"CalendarsSyncMode",
                                                  @"CalendarsEnabled", NO);
  if (contactsSyncMode == nil || calendarsSyncMode == nil) {
    RCLogger(RCLogError, "Account", "Startup", @"Unsupported sync mode: use Disabled or CacheOnly on iOS and Mac OS X 10.7+. OneWay/TwoWay require Mac OS X 10.4–10.6.");
    return NO;
  }
  worker->contactsTwoWay = [contactsSyncMode isEqualToString:@"TwoWay"];
  worker->calendarsTwoWay = [calendarsSyncMode isEqualToString:@"TwoWay"];
  worker->contactsCacheOnly = [contactsSyncMode isEqualToString:@"CacheOnly"];
  worker->calendarsCacheOnly = [calendarsSyncMode isEqualToString:@"CacheOnly"];
  worker->contactsEnabled = ![contactsSyncMode isEqualToString:@"Disabled"];
  worker->calendarsEnabled = ![calendarsSyncMode isEqualToString:@"Disabled"];
  historyYears = [contacts objectForKey:@"CalendarHistoryYears"];
  worker->calendarHistoryYears = historyYears == nil ? 2 :
      ([historyYears isKindOfClass:[NSNumber class]] ? [historyYears intValue] : -1);
  if (worker->calendarHistoryYears < 0 || worker->calendarHistoryYears > 2 ||
      (historyYears != nil && [historyYears isKindOfClass:[NSNumber class]] &&
       [historyYears doubleValue] != worker->calendarHistoryYears)) {
    RCLogger(RCLogError, "Calendars", "Startup", @"Calendar history must be 0 (all history), 1, or 2 years");
    return NO;
  }

  if (!worker->contactsEnabled)
    RCLogger(RCLogInfo, "Contacts", "Startup", @"Sync is disabled");
  if (!worker->calendarsEnabled)
    RCLogger(RCLogInfo, "Calendars", "Startup", @"Sync is disabled");
  if (!worker->contactsEnabled && !worker->calendarsEnabled)
    return YES;
  username = [contacts objectForKey:@"Username"];
  serviceURL = [contacts objectForKey:@"ServiceURL"];
  interval = [contacts objectForKey:@"SyncIntervalSeconds"];
  if (![username isKindOfClass:[NSString class]] || [username length] == 0 ||
      ![serviceURL isKindOfClass:[NSString class]] ||
      ![serviceURL isEqualToString:@"https://contacts.icloud.com"] ||
      ![interval isKindOfClass:[NSNumber class]] || [interval unsignedIntValue] < 60 ||
      [interval unsignedIntValue] > 604800 || [username UTF8String] == NULL ||
      [serviceURL UTF8String] == NULL) {
    RCLogger(RCLogError, "Account", "Startup", @"Account configuration is invalid; sync cannot start");
    return NO;
  }
  databasePath = [daemonDirectory stringByAppendingPathComponent:@"Contacts.sqlite"];
  certificatePath = [RCResourceDirectory(daemonDirectory) stringByAppendingPathComponent:kRCCertificateName];
  syncClientDescriptionPath =
      [daemonDirectory stringByAppendingPathComponent:kRCSyncClientDescriptionName];
  worker->username = RCCopyCString([username UTF8String]);
  worker->configurationPath = RCCopyCString([configurationPath fileSystemRepresentation]);
  worker->serviceURL = RCCopyCString([serviceURL UTF8String]);
  worker->databasePath = RCCopyCString([databasePath fileSystemRepresentation]);
  worker->certificatePath = RCCopyCString([certificatePath fileSystemRepresentation]);
  worker->syncClientDescriptionPath =
      RCCopyCString([syncClientDescriptionPath fileSystemRepresentation]);
  worker->calendarDatabasePath = RCCopyCString([[daemonDirectory
      stringByAppendingPathComponent:@"Calendar.sqlite"] fileSystemRepresentation]);
  worker->calendarDescriptionPath = RCCopyCString(
      [[daemonDirectory stringByAppendingPathComponent:@"CalendarSyncClient.plist"]
          fileSystemRepresentation]);
  set_zone_directory([[RCResourceDirectory(daemonDirectory) stringByAppendingPathComponent:@"zoneinfo"]
      fileSystemRepresentation]);
  worker->interval = [interval unsignedIntValue];
  RCLogger(RCLogInfo, "Account", "Startup",
      @"Contacts=%@, Calendars=%@, interval=%us, calendar history=%@",
      contactsSyncMode, calendarsSyncMode, worker->interval,
      worker->calendarHistoryYears ? [NSString stringWithFormat:@"%d years", worker->calendarHistoryYears] : @"all");
  if (worker->configurationPath == NULL || worker->username == NULL || worker->serviceURL == NULL ||
      worker->databasePath == NULL || worker->certificatePath == NULL ||
      worker->syncClientDescriptionPath == NULL ||
      worker->calendarDatabasePath == NULL || worker->calendarDescriptionPath == NULL) {
    RCLogger(RCLogError, "Daemon", "Startup", @"Could not allocate sync worker configuration");
    goto failed;
  }
  pthread_mutex_init(&worker->mutex, NULL);
  pthread_cond_init(&worker->condition, NULL);
  if (pthread_create(&worker->thread, NULL, RCSyncWorkerMain, worker) != 0) {
    RCLogger(RCLogError, "Daemon", "Startup", @"Could not start the account sync worker");
    pthread_cond_destroy(&worker->condition);
    pthread_mutex_destroy(&worker->mutex);
    goto failed;
  }
  worker->started = 1;
  return YES;

failed:
  free(worker->configurationPath);
  free(worker->username);
  free(worker->serviceURL);
  free(worker->databasePath);
  free(worker->certificatePath);
  free(worker->syncClientDescriptionPath);
  free(worker->calendarDatabasePath);
  free(worker->calendarDescriptionPath);
  memset(worker, 0, sizeof(*worker));
  return NO;
}

static void RCSyncWorkerStop(RCSyncWorker *worker)
{
  if (worker->started) {
    pthread_mutex_lock(&worker->mutex);
    worker->shouldStop = 1;
    pthread_cond_signal(&worker->condition);
    pthread_mutex_unlock(&worker->mutex);
    pthread_join(worker->thread, NULL);
    pthread_cond_destroy(&worker->condition);
    pthread_mutex_destroy(&worker->mutex);
  }
  free(worker->configurationPath);
  free(worker->username);
  free(worker->serviceURL);
  free(worker->databasePath);
  free(worker->certificatePath);
  free(worker->syncClientDescriptionPath);
  free(worker->calendarDatabasePath);
  free(worker->calendarDescriptionPath);
  memset(worker, 0, sizeof(*worker));
}

static void HandleTerminationSignal(int signalNumber)
{
  (void)signalNumber;
#if TARGET_OS_IPHONE
  gTerminationRequested = 1;
#endif
  RCStopRequested = 1;
  gShouldKeepRunning = 0;
}

static BOOL RCLoadServiceConfiguration(NSDictionary *mailProxy,
                                       NSString *serviceKey,
                                       const char *serviceName,
                                       RCMailProxyMode mode,
                                       RCMailProxyConfig *config)
{
  NSDictionary *service = [mailProxy objectForKey:serviceKey];
  NSNumber *localPort;
  NSNumber *remotePort;
  NSString *remoteHost;
  NSCharacterSet *invalidHostCharacters =
      [NSCharacterSet characterSetWithCharactersInString:@" /:\\"];

  if (![service isKindOfClass:[NSDictionary class]]) {
    RCLogger(RCLogError, "Mail", "Startup", @"%@ mail proxy settings are missing", serviceKey);
    return NO;
  }
  localPort = [service objectForKey:@"LocalPort"];
  remotePort = [service objectForKey:@"RemotePort"];
  remoteHost = [service objectForKey:@"RemoteHost"];
  if (![localPort isKindOfClass:[NSNumber class]] ||
      [localPort intValue] < 1024 || [localPort intValue] > 65535 ||
      ![remotePort isKindOfClass:[NSNumber class]] ||
      [remotePort intValue] < 1 || [remotePort intValue] > 65535 ||
      ![remoteHost isKindOfClass:[NSString class]] ||
      [remoteHost length] == 0 ||
      [remoteHost rangeOfCharacterFromSet:invalidHostCharacters].location !=
          NSNotFound ||
      [remoteHost rangeOfCharacterFromSet:
          [NSCharacterSet whitespaceAndNewlineCharacterSet]].location !=
          NSNotFound ||
      [remoteHost UTF8String] == NULL) {
    RCLogger(RCLogError, "Mail", "Startup", @"%@ mail proxy settings are invalid", serviceKey);
    return NO;
  }
  config->serviceName = serviceName;
  config->localPort = (unsigned short)[localPort intValue];
  config->remoteHost = [remoteHost UTF8String];
  config->remotePort = (unsigned short)[remotePort intValue];
  config->mode = mode;
  return YES;
}

static NSDictionary *RCLoadMailConfiguration(NSString *path,
                                               RCMailProxyConfig *configs)
{
  NSDictionary *configuration =
      [[NSDictionary alloc] initWithContentsOfFile:path];
  NSNumber *version;
  NSDictionary *mailProxy;

  if (configuration == nil) {
    RCLogger(RCLogError, "Mail", "Startup", @"Could not read mail proxy configuration at %@", path);
    return nil;
  }
  version = [configuration objectForKey:@"ConfigurationVersion"];
  mailProxy = [configuration objectForKey:@"MailProxy"];
  if (![version isKindOfClass:[NSNumber class]] || [version intValue] != 1 ||
      ![mailProxy isKindOfClass:[NSDictionary class]] ||
      !RCLoadServiceConfiguration(mailProxy, @"IMAP", "IMAP",
                                  kRCMailProxyImplicitTLS, &configs[0]) ||
      !RCLoadServiceConfiguration(mailProxy, @"SMTP", "SMTP",
                                  kRCMailProxySMTPStartTLS, &configs[1]) ||
      configs[0].localPort == configs[1].localPort) {
    RCLogger(RCLogError, "Daemon", "Startup", @"Mail proxy configuration is invalid");
    [configuration release];
    return nil;
  }
  return configuration;
}

static void RCUseDefaultMailConfiguration(RCMailProxyConfig *configs)
{
  configs[0].serviceName = "IMAP";
  configs[0].localPort = kRCIMAPLocalPort;
  configs[0].remoteHost = kRCIMAPServer;
  configs[0].remotePort = kRCIMAPServerPort;
  configs[0].mode = kRCMailProxyImplicitTLS;
  configs[1].serviceName = "SMTP";
  configs[1].localPort = kRCSMTPLocalPort;
  configs[1].remoteHost = kRCSMTPServer;
  configs[1].remotePort = kRCSMTPServerPort;
  configs[1].mode = kRCMailProxySMTPStartTLS;
}

int main(int argc, char *argv[])
{
  NSAutoreleasePool *processPool;
  NSPort *keepAlivePort;

  NSString *daemonDirectory;
  NSString *certificatePath;
  NSString *configurationPath = nil;
  NSDictionary *configuration = nil;
  RCMailProxyConfig mailConfigs[2];
  RCMailProxy *mailProxy;
  RCSyncWorker syncWorker;
  RCDAVWorker davWorker;
  memset(&davWorker,0,sizeof(davWorker));

  if(argc==3 && (!strcmp(argv[1],"--read-credentials") || !strcmp(argv[1],"--read-local-dav-credentials"))) {
    NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
    int result=RCReadCredentialsHelper(argv[2],!strcmp(argv[1],"--read-local-dav-credentials"));
    [pool release]; return result;
  }

  signal(SIGINT, HandleTerminationSignal);
  signal(SIGTERM, HandleTerminationSignal);
  signal(SIGPIPE, SIG_IGN);

  processPool = [[NSAutoreleasePool alloc] init];
  memset(&syncWorker, 0, sizeof(syncWorker));
  if ((argc == 4 && strcmp(argv[1], "--export-recovery") == 0) ||
      (argc == 3 && strcmp(argv[1], "--inspect-recovery") == 0)) {
    sqlite3 *database=NULL;
    sqlite3_stmt *statement=NULL;
    RCError error;
    int ok=0;
    RCErrorClear(&error);
    if (sqlite3_open_v2(argv[2],&database,SQLITE_OPEN_READONLY,NULL)!=SQLITE_OK) {
      RCErrorSet(&error,1,"Could not open recovery database read-only");
    } else if (argc==4) {
      ok=RCWriteJournalBackup(database,argv[3],&error);
      if (ok) printf("Recovery snapshot exported.\n");
    } else if (sqlite3_prepare_v2(database,
        "SELECT o.id,o.kind,o.state,COALESCE(a.reason,'') FROM write_operations o "
        "LEFT JOIN write_attention a ON a.operation_id=o.id "
        "WHERE o.state NOT IN ('acknowledged','cancelled') ORDER BY o.id",
        -1,&statement,NULL)==SQLITE_OK) {
      int step;
      puts("Operation Kind State Attention");
      while ((step=sqlite3_step(statement))==SQLITE_ROW)
        printf("%lld %s %s %s\n",sqlite3_column_int64(statement,0),
            sqlite3_column_text(statement,1),sqlite3_column_text(statement,2),
            sqlite3_column_text(statement,3));
      ok=step==SQLITE_DONE;
      if (!ok) RCErrorSet(&error,1,"Could not inspect recovery operations");
      sqlite3_finalize(statement); statement=NULL;
      if (ok && sqlite3_prepare_v2(database,"SELECT reason,count(*) FROM two_way_attention GROUP BY reason",
          -1,&statement,NULL)==SQLITE_OK) {
        puts("Deferred native changes (reason/count)");
        while ((step=sqlite3_step(statement))==SQLITE_ROW)
          printf("%s %d\n",sqlite3_column_text(statement,0),sqlite3_column_int(statement,1));
        if (step!=SQLITE_DONE) { ok=0; RCErrorSet(&error,1,"Could not inspect native attention state"); }
      }
      sqlite3_finalize(statement); statement=NULL;
      if (ok && sqlite3_prepare_v2(database,"SELECT kind,state,count(*) FROM calendar_actions WHERE state<>'done' GROUP BY kind,state",-1,&statement,NULL)==SQLITE_OK) {
        puts("Calendar operations (kind/state/count)");
        while((step=sqlite3_step(statement))==SQLITE_ROW) printf("%s %s %d\n",sqlite3_column_text(statement,0),sqlite3_column_text(statement,1),sqlite3_column_int(statement,2));
        if(step!=SQLITE_DONE) { ok=0; RCErrorSet(&error,1,"Could not inspect calendar operations"); }
      }
      sqlite3_finalize(statement); statement=NULL;
      if (ok && sqlite3_prepare_v2(database,"SELECT root_id,fields FROM two_way_pending_fields ORDER BY account_id,root_id",
          -1,&statement,NULL)==SQLITE_OK) {
        puts("Pending native fields (root/record/fields)");
        @try {
          while ((step=sqlite3_step(statement))==SQLITE_ROW) {
            NSDictionary *fields=[NSKeyedUnarchiver unarchiveObjectWithData:[NSData dataWithBytes:
                sqlite3_column_blob(statement,1) length:sqlite3_column_bytes(statement,1)]];
            NSEnumerator *ids=[[[fields allKeys] sortedArrayUsingSelector:@selector(compare:)] objectEnumerator]; NSString *identifier;
            while ((identifier=[ids nextObject])) printf("%s %s %s\n",sqlite3_column_text(statement,0),
                [identifier UTF8String],[[[fields objectForKey:identifier] componentsJoinedByString:@", "] UTF8String]);
          }
          if (step!=SQLITE_DONE) { ok=0; RCErrorSet(&error,1,"Could not inspect pending native fields"); }
        } @catch (NSException *exception) {
          (void)exception; ok=0; RCErrorSet(&error,1,"Could not decode pending native fields");
        }
      }
    } else RCErrorSet(&error,1,"Database has no current recovery journal");
    sqlite3_finalize(statement);
    if (database) sqlite3_close(database);
    if (!ok) fprintf(stderr,"%s\n",error.message);
    [processPool release]; return ok ? 0 : 1;
  }
#if !TARGET_OS_IPHONE
  if (argc>1 && !RCSyncServicesSupported() &&
      (!strcmp(argv[1],"--test-calendar-syncservices") ||
       !strcmp(argv[1],"--unregister-calendar-test-client") ||
       !strcmp(argv[1],"--test-syncservices") ||
       !strcmp(argv[1],"--unregister-syncservices-test-client"))) {
    RCLogger(RCLogError,"Daemon","Test",@"Sync Services requires Mac OS X 10.4–10.6");
    [processPool release]; return 1;
  }
  if (argc == 4 && strcmp(argv[1], "--test-calendar-syncservices") == 0) {
    RCError error;
    RCCalendarStore *store=RCCalendarStoreOpen(argv[2],"calendar-test",&error);
    long count=0;
    int ok=store && RCSyncServicesPushCalendars(store,argv[3],1,&count,&error);
    if (ok) RCLogger(RCLogInfo, "Calendars", "Test", @"Calendar test export complete: %ld records",count);
    else RCLogger(RCLogError, "Calendars", "Test", @"Calendar test export failed: %s",error.message);
    RCCalendarStoreClose(store); [processPool release]; return ok?0:1;
  }
  if (argc == 2 && strcmp(argv[1], "--unregister-calendar-test-client") == 0) {
    RCError error; int ok=RCSyncServicesUnregisterCalendarTestClient(&error);
    if (!ok) RCLogger(RCLogError, "Calendars", "Test", @"Calendar test cleanup failed: %s",error.message);
    [processPool release]; return ok?0:1;
  }
  if (argc == 4 && strcmp(argv[1], "--test-syncservices") == 0) {
    RCContactStore *store;
    RCError error;
    long recordCount = 0;
    int status;

    RCErrorClear(&error);
    store = RCContactStoreOpen(argv[2], "syncservices-test", &error);
    status = store != NULL && RCSyncServicesPushTestContacts(
        store, argv[3], &recordCount, &error);
    if (status) {
      RCLogger(RCLogInfo, "Contacts", "Apply", @"Local application complete: %ld records in native snapshot", recordCount);
    } else {
      RCLogger(RCLogError, "Contacts", "Apply", @"Local application failed: %s", error.message);
    }
    RCContactStoreClose(store);
    [processPool release];
    return status ? 0 : 1;
  }
  if (argc == 2 &&
      strcmp(argv[1], "--unregister-syncservices-test-client") == 0) {
    RCError error;
    int status;

    RCErrorClear(&error);
    status = RCSyncServicesUnregisterTestClient(&error);
    if (!status) {
      RCLogger(RCLogError, "Daemon", "Test", @"Could not unregister Sync Services test client: %s",
            error.message);
    }
    [processPool release];
    return status ? 0 : 1;
  }
#endif
  if (argc == 3 && strcmp(argv[1], "--config") == 0) {
    configurationPath = [NSString stringWithUTF8String:argv[2]];
    if (configurationPath == nil) {
      RCLogger(RCLogError, "Daemon", "Startup", @"The configuration path is not valid UTF-8");
      [processPool release];
      return 1;
    }
    configuration = RCLoadMailConfiguration(configurationPath, mailConfigs);
    if (configuration == nil) {
      [processPool release];
      return 1;
    }
  } else if (argc == 1) {
    RCUseDefaultMailConfiguration(mailConfigs);
  } else {
    RCLogger(RCLogError, "Daemon", "Startup", @"Usage: rcloudd [--config path] | "
           "--inspect-recovery database | --export-recovery database new-snapshot | "
           "--test-syncservices database client-description | "
           "--unregister-syncservices-test-client");
    [processPool release];
    return 1;
  }
  if (curl_global_init(CURL_GLOBAL_DEFAULT) != CURLE_OK) {
    RCLogger(RCLogError, "Daemon", "Startup", @"Could not initialize AltivecCore libcurl");
    [configuration release];
    [processPool release];
    return 1;
  }

  /* Initialize legacy libxml before either downloader or proxy threads. */
  xmlInitParser();
#if TARGET_OS_IPHONE
  daemonDirectory = [configurationPath stringByDeletingLastPathComponent];
#else
  daemonDirectory = [[NSString stringWithUTF8String:argv[0]] stringByDeletingLastPathComponent];
#endif
  certificatePath = [RCResourceDirectory(daemonDirectory)
      stringByAppendingPathComponent:kRCCertificateName];
  id mailSetting=[[configuration objectForKey:@"MailProxy"] objectForKey:@"Enabled"];
#if TARGET_OS_IPHONE
  /* Existing iOS configurations do not silently start new listeners. */
  BOOL mailEnabled=mailSetting ? [mailSetting boolValue] : NO;
#else
  /* Preserve the historical Mac default when upgrading old configurations. */
  BOOL mailEnabled=mailSetting ? [mailSetting boolValue] : YES;
#endif
#if TARGET_OS_IPHONE
  BOOL paused=[[configuration objectForKey:@"ServicePaused"] boolValue];
#else
  BOOL paused=NO;
#endif
  mailEnabled=mailEnabled && !paused;
  mailProxy = mailEnabled ? RCMailProxyStart(mailConfigs, 2,
      [certificatePath fileSystemRepresentation]) : NULL;
  if (mailEnabled && mailProxy == NULL) {
    curl_global_cleanup();
    [configuration release];
    [processPool release];
    return 1;
  }
  RCStatusStart(configurationPath,configuration);
  if(paused) { RCStatusStopping(); RCStatusStop(); }
  if (configuration != nil && !paused) {
    RCDAVWorkerStart(&davWorker,configuration,daemonDirectory,configurationPath,certificatePath);
    if (!RCSyncWorkerStart(&syncWorker, configuration, daemonDirectory, configurationPath)) {
      RCLogger(RCLogError, "Account", "Startup", @"Sync initialization failed; mail proxy remains available");
      RCStatusFailure(@"Contacts",@"Configuration");
      RCStatusFailure(@"Calendars",@"Configuration");
    }
  }
  keepAlivePort = [[NSPort port] retain];
  [[NSRunLoop currentRunLoop] addPort:keepAlivePort
                              forMode:NSDefaultRunLoopMode];
  RCLogger(RCLogInfo, "Daemon", "Startup", @"Ready");

#if TARGET_OS_IPHONE
  BOOL reloadConfiguration=NO;
#endif
  while (gShouldKeepRunning) {
    NSAutoreleasePool *iterationPool;
    NSDate *wakeDate;

    iterationPool = [[NSAutoreleasePool alloc] init];
    wakeDate = [NSDate dateWithTimeIntervalSinceNow:1.0];
    [[NSRunLoop currentRunLoop] runUntilDate:wakeDate];
#if TARGET_OS_IPHONE
    /* Settings are replaced atomically by UIKit; finish durable work before reload. */
    NSDictionary *latest=[NSDictionary dictionaryWithContentsOfFile:configurationPath];
    if(latest && ![latest isEqual:configuration] && !gTerminationRequested) {
      reloadConfiguration=YES;
      RCStopRequested=1;
      gShouldKeepRunning=0;
    }
#endif
    [iterationPool release];
  }

  [[NSRunLoop currentRunLoop] removePort:keepAlivePort
                                 forMode:NSDefaultRunLoopMode];
  [keepAlivePort release];
  RCLogger(RCLogInfo, "Daemon", "Shutdown", @"Stop requested; waiting for active work");
  RCStatusStopping();
  RCMailProxyRequestStop(mailProxy);
  RCDAVWorkerStop(&davWorker);
  RCSyncWorkerStop(&syncWorker);
  RCStatusStop();
  RCMailProxyStopForExit(mailProxy);

  RCLogger(RCLogInfo, "Daemon", "Shutdown", @"Stopped");
  curl_global_cleanup();
  [configuration release];
  [processPool release];

#if TARGET_OS_IPHONE
  /* launchd restarts a settings reload, but not an intentional SIGTERM stop. */
  if(reloadConfiguration && !gTerminationRequested) return 75;
#endif
  return 0;
}
