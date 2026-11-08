#import <Foundation/Foundation.h>
/* Shared AppKit/UIKit configuration and explicit setup actions. These helpers
   do not start listeners or access native contact/calendar stores. */
NSDictionary *RCDAVDefaultSettings(void);
/* Defaults when absent; nil for a malformed DAVProxy dictionary. */
NSDictionary *RCDAVSettings(NSDictionary *configuration);
NSString *RCDAVSettingsError(NSDictionary *settings, NSDictionary *mail);
NSString *RCDAVSetupInstructions(NSDictionary *settings, BOOL calendars);
/* Keychain operation, only from an explicit UI setup action. Returns an
   autoreleased local password; creates one only on an actual not-found result.
   Mac callers must first install the daemon and supply its absolute path. */
NSString *RCDAVLocalPassword(NSString *account, NSString *daemonPath,
    BOOL create, NSString **error);
/* Call on the UI thread. One check at a time; retains the target until its
   main-thread completion selector receives a bounded, non-sensitive result.
   Releases the target on the UI thread. No UI thread network operations. */
@interface RCDAVConnectionCheck : NSObject {
 @private
  id target_;
  SEL selector_;
  NSString *account_;
  unsigned short port_;
}
+ (void)checkPort:(unsigned short)port account:(NSString *)account
          target:(id)target selector:(SEL)selector;
@end
