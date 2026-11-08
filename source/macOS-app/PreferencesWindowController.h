//
//  PreferencesWindowController.h
//  RetroCloudSync
//

#import <AppKit/AppKit.h>

@class DaemonStatusView;
@class ConnectionsView;
@class ContactsView;
@class DaemonLogView;

@interface PreferencesWindowController : NSWindowController
#if defined(__LP64__)
    <NSWindowDelegate, NSToolbarDelegate>
#endif
{
 @private
  DaemonStatusView *daemonStatusView_;
  ConnectionsView *mailServerView_;
  ContactsView *contactsView_;
  DaemonLogView *daemonLogView_;
  NSToolbar *toolbar_;
  NSImage *daemonToolbarImage_;
  NSImage *mailToolbarImage_;
  NSImage *contactsToolbarImage_;
  NSImage *logToolbarImage_;
  NSView *visibleView_;
}
- (void)showPreferencePane:(NSString *)identifier;
@end
