#import <AppKit/AppKit.h>
@class MailServerView;
@interface ConnectionsView : NSView {
 @private
  NSPopUpButton *section_;
  MailServerView *mail_;
  NSView *dav_;
  NSButton *enabled_[2];
  NSTextField *ports_[2];
  NSTextField *status_[2];
  BOOL draft_;
}
- (void)reloadSettings;
@end
