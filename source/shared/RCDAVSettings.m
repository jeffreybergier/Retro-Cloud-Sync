#import "RCDAVSettings.h"
#import <AltivecCore/AltivecCore.h>
#include "RCICloudCredentials.h"
#include "RCDAVProxy.h"
#include <Security/Security.h>
#include <openssl/rand.h>
#include <string.h>

NSDictionary *RCDAVDefaultSettings(void)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:
      [NSNumber numberWithBool:NO],@"ContactsEnabled",
      [NSNumber numberWithBool:NO],@"CalendarsEnabled",
      [NSNumber numberWithInt:8843],@"ContactsPort",
      [NSNumber numberWithInt:8844],@"CalendarsPort",nil];
}
NSDictionary *RCDAVSettings(NSDictionary *configuration)
{
  id value=[configuration objectForKey:@"DAVProxy"];
  if (!value) return RCDAVDefaultSettings();
  return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}
NSString *RCDAVSettingsError(NSDictionary *settings,NSDictionary *mail)
{
  if (![settings isKindOfClass:[NSDictionary class]]) return @"DAV settings must be a dictionary.";
  NSArray *keys=[NSArray arrayWithObjects:@"ContactsPort",@"CalendarsPort",nil];
  NSUInteger i;
  for (i=0; i<2; i++) {
    id enabled=[settings objectForKey:i ? @"CalendarsEnabled" : @"ContactsEnabled"];
    id port=[settings objectForKey:[keys objectAtIndex:i]];
    if (![enabled isKindOfClass:[NSNumber class]] ||
        ([enabled intValue]!=0 && [enabled intValue]!=1) ||
        [enabled doubleValue]!=[enabled intValue] ||
        ![port isKindOfClass:[NSNumber class]] || [port intValue]<1024 ||
        [port intValue]>65535 || [port doubleValue]!=[port intValue])
      return @"DAV ports must be whole numbers from 1024 to 65535.";
    if ([mail isKindOfClass:[NSDictionary class]]) {
      NSEnumerator *services=[[NSArray arrayWithObjects:@"IMAP",@"SMTP",nil] objectEnumerator];
      NSString *service;
      while ((service=[services nextObject])) {
        id values=[mail objectForKey:service];
        if ([values isKindOfClass:[NSDictionary class]] &&
            [[values objectForKey:@"LocalPort"] intValue]==[port intValue])
          return @"Mail and DAV need distinct local ports.";
      }
    }
  }
  if ([[settings objectForKey:@"ContactsPort"] isEqual:[settings objectForKey:@"CalendarsPort"]])
    return @"Contacts and Calendars need different DAV ports.";
  return nil;
}
NSString *RCDAVSetupInstructions(NSDictionary *settings,BOOL calendars)
{
  int port=[[settings objectForKey:calendars ? @"CalendarsPort" : @"ContactsPort"] intValue];
  return [NSString stringWithFormat:
      @"Add a generic %@ account in the system account settings, not an iCloud account.\n\n"
       "Server: 127.0.0.1\nPort: %d\nSSL: off (loopback only)\n"
       "Account URL: http://127.0.0.1:%d/\nUsername: rcloud\n"
       "Password: use Copy Local Password in rCloud, NOT your Apple password.\n\n"
       "Save your iCloud account in Sync, enable this connection, and start rCloud first. "
       "Native account edits can update iCloud. Cache-only mode does not make this account read-only. "
       "Stopping rCloud stops the connection; it does not remove the account. "
       "Compatibility with real accounts still needs device testing.",
      calendars ? @"CalDAV" : @"CardDAV",port,port];
}
NSString *RCDAVLocalPassword(NSString *account,NSString *daemonPath,
    BOOL create,NSString **message)
{
  char *password=NULL; size_t length=0; RCError error;
  NSString *result=nil;
  if (message) *message=nil;
  if (![account length]) {
    if (message) *message=@"Save your iCloud account in Sync first.";
    return nil;
  }
  if (RCDAVLocalCredentialsCopyPassword([account UTF8String],&password,&length,&error)) {
    if (length>=16 && length<=256 && strlen(password)==length)
      result=[[[NSString alloc] initWithBytes:password length:length encoding:NSUTF8StringEncoding] autorelease];
    RCICloudCredentialsClearPassword(password,length);
    if (!result && message) *message=@"The saved local DAV password is invalid.";
    return result;
  }
  if (!create || error.code!=errSecItemNotFound) {
    if (message) *message=@"Local DAV password unavailable. Set up the connection and check Keychain access.";
    return nil;
  }
  {
    unsigned char random[32]; char text[65]; size_t i;
    if (RAND_bytes(random,sizeof(random))!=1) {
      if (message) *message=@"Could not generate a secure local password.";
      return nil;
    }
    for (i=0; i<sizeof(random); i++) sprintf(text+i*2,"%02x",random[i]);
    memset(random,0,sizeof(random));
    if (RCDAVLocalCredentialsSave([account UTF8String],text,64,
        [daemonPath fileSystemRepresentation],&error)) result=[NSString stringWithUTF8String:text];
    else if (message) *message=@"Could not save the local DAV password in Keychain.";
    memset(text,0,sizeof(text));
  }
  return result;
}

static BOOL connectionCheckRunning;
@implementation RCDAVConnectionCheck
+ (void)checkPort:(unsigned short)port account:(NSString *)account
          target:(id)target selector:(SEL)selector;
{
  @synchronized(self) {
    if (connectionCheckRunning) {
      [target performSelector:selector withObject:@"A connection check is already running."];
      return;
    }
    connectionCheckRunning=YES;
  }
  RCDAVConnectionCheck *check=[[self alloc] init];
  check->target_=[target retain]; check->selector_=selector;
  check->account_=[account copy]; check->port_=port;
  [NSThread detachNewThreadSelector:@selector(run) toTarget:check withObject:nil];
  [check release];
}
- (void)run;
{
  NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
  NSString *message=nil;
  NSString *password=RCDAVLocalPassword(account_,nil,NO,&message);
  RCError error;
  if (password) {
    if (RCDAVProxyCheck(port_,[password UTF8String],AltivecCoreCertPath(),&error))
      message=@"DAV discovery succeeded through rCloud. This checks the connection, not native account setup or complete synchronization.";
    else message=@"Connection check failed. Start rCloud, enable this DAV connection, and check its status and Log. Verify your saved iCloud password.";
  }
  [self performSelectorOnMainThread:@selector(finish:) withObject:message waitUntilDone:YES];
  [pool drain];
}
- (void)finish:(NSString *)message;
{
  @synchronized([RCDAVConnectionCheck class]) { connectionCheckRunning=NO; }
  [target_ performSelector:selector_ withObject:message];
  /* A closed pane's last reference must be released on the UI thread. */
  [target_ release]; target_=nil;
}
- (void)dealloc;
{ [target_ release]; [account_ release]; [super dealloc]; }
@end
