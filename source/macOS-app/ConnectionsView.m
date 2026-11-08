#import "ConnectionsView.h"
#import "MailServerView.h"
#import "RCConfiguration.h"
#import "RCServiceController.h"
#import "RCDAVSettings.h"
#import "RCSettingsPresentation.h"

static NSTextField *Label(NSView *view,NSString *text,NSRect frame)
{
  NSTextField *label=[[[NSTextField alloc] initWithFrame:frame] autorelease];
  [label setBezeled:NO]; [label setDrawsBackground:NO]; [label setEditable:NO];
  [label setSelectable:YES]; [label setStringValue:text];
  [label setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin];
  [view addSubview:label]; return label;
}
static NSButton *Button(NSView *view,NSString *title,NSRect frame,id target,SEL action,int tag)
{
  NSButton *button=[[[NSButton alloc] initWithFrame:frame] autorelease];
  [button setTitle:title]; [button setBezelStyle:NSRoundedBezelStyle];
  [button setTarget:target]; [button setAction:action]; [button setTag:tag];
  [button setAutoresizingMask:NSViewMinYMargin]; [view addSubview:button]; return button;
}
@interface ConnectionsView (Private)
- (void)sectionChanged:(id)sender;
- (void)refresh:(id)sender;
- (void)showMessage:(NSString *)message;
@end

@implementation ConnectionsView
- (id)initWithFrame:(NSRect)frame;
{
  if ((self=[super initWithFrame:frame])) {
    section_=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(8,NSHeight(frame)-34,240,26) pullsDown:NO];
    [section_ addItemWithTitle:@"Mail"];
    [section_ addItemWithTitle:@"Contacts & Calendars (DAV)"];
    [section_ setTarget:self]; [section_ setAction:@selector(sectionChanged:)];
    [section_ setAutoresizingMask:NSViewMinYMargin]; [self addSubview:section_];
    NSRect content=NSMakeRect(0,0,NSWidth(frame),NSHeight(frame)-38);
    mail_=[[MailServerView alloc] initWithFrame:content];
    [mail_ setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    dav_=[[NSView alloc] initWithFrame:content];
    [dav_ setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
    unsigned int i;
    for (i=0; i<2; i++) {
      CGFloat top=NSHeight(content)-8-i*136;
      NSBox *box=[[[NSBox alloc] initWithFrame:NSMakeRect(8,top-128,NSWidth(frame)-16,128)] autorelease];
      [box setTitle:i ? @"Calendars — CalDAV" : @"Contacts — CardDAV"];
      [box setAutoresizingMask:NSViewWidthSizable|NSViewMinYMargin]; [dav_ addSubview:box];
      enabled_[i]=[Button(dav_,@"Enable connection",NSMakeRect(20,top-45,190,24),self,@selector(changed:),i) retain];
      [enabled_[i] setButtonType:NSSwitchButton];
      Label(dav_,@"Local port:",NSMakeRect(NSWidth(frame)-180,top-43,88,20));
      ports_[i]=[[NSTextField alloc] initWithFrame:NSMakeRect(NSWidth(frame)-88,top-43,64,22)];
      [ports_[i] setDelegate:(id)self];
      [ports_[i] setAutoresizingMask:NSViewMinXMargin|NSViewMinYMargin]; [dav_ addSubview:ports_[i]];
      status_[i]=Label(dav_,@"Not started",NSMakeRect(20,top-72,NSWidth(frame)-40,22));
      Button(dav_,@"Setup Instructions…",NSMakeRect(16,top-112,170,28),self,@selector(setup:),i);
      Button(dav_,@"Test Connection",NSMakeRect(190,top-112,150,28),self,@selector(test:),i);
    }
    CGFloat y=NSHeight(content)-310;
    Button(dav_,@"Copy Local Password",NSMakeRect(16,y,180,28),self,@selector(copyPassword:),0);
    Button(dav_,@"Save DAV",NSMakeRect(200,y,100,28),self,@selector(save:),0);
    Button(dav_,@"Refresh Status",NSMakeRect(304,y,140,28),self,@selector(refresh:),0);
    Label(dav_,@"Loopback only (127.0.0.1). Native account edits can update iCloud.\nCache downloads are independent; Cache only is not a read-only DAV account.\nUse Sync to save the iCloud account. Real-account testing is still required.",
        NSMakeRect(16,y-76,NSWidth(frame)-32,70));
    [self sectionChanged:nil];
  }
  return self;
}
- (void)sectionChanged:(id)sender;
{
  (void)sender;
  [mail_ removeFromSuperview]; [dav_ removeFromSuperview];
  [self addSubview:[section_ indexOfSelectedItem]==0 ? (NSView *)mail_ : dav_];
  [self reloadSettings];
}
- (void)changed:(id)sender;
{ (void)sender; draft_=YES; }
- (void)controlTextDidChange:(NSNotification *)notification;
{ (void)notification; draft_=YES; }
- (void)showMessage:(NSString *)message;
{
  NSRunAlertPanel(@"rCloud Connections",@"%@",@"OK",nil,nil,message ?: @"Connection unavailable.");
  [self refresh:nil];
}
- (void)reloadSettings;
{
  [mail_ reloadSettings];
  NSDictionary *configuration=[RCConfiguration loadConfigurationWithError:NULL];
  NSDictionary *settings=RCDAVSettings(configuration);
  if (![settings isKindOfClass:[NSDictionary class]]) return;
  unsigned int i;
  for (i=0; i<2; i++) if (!draft_) {
    [enabled_[i] setState:[[settings objectForKey:i ? @"CalendarsEnabled" : @"ContactsEnabled"] boolValue] ? NSOnState : NSOffState];
    /* NSNumber-backed cells add locale grouping on newer AppKit. Ports must
       stay plain decimal text, matching validation and native setup values. */
    [ports_[i] setStringValue:[NSString stringWithFormat:@"%d",
        [[settings objectForKey:i ? @"CalendarsPort" : @"ContactsPort"] intValue]]];
  }
  [self refresh:nil];
}
- (void)refresh:(id)sender;
{
  (void)sender;
  NSString *path=[[[RCConfiguration configurationPath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Status.plist"];
  NSDictionary *snapshot=[NSDictionary dictionaryWithContentsOfFile:path];
  unsigned int i;
  for (i=0; i<2; i++) [status_[i] setStringValue:RCDAVStatusText(snapshot,i!=0)];
}
- (NSString *)localPasswordCreating:(BOOL)create;
{
  NSString *error=nil;
  NSDictionary *configuration=[RCConfiguration loadConfigurationWithError:&error];
  if (!configuration) { [self showMessage:error]; return nil; }
  RCServiceController *service=[[[RCServiceController alloc] init] autorelease];
  if (create && ![[NSFileManager defaultManager] fileExistsAtPath:[service installedDaemonPath]] &&
      ![service prepareServiceFilesWithError:&error]) { [self showMessage:error]; return nil; }
  NSString *password=RCDAVLocalPassword([[configuration objectForKey:@"Contacts"] objectForKey:@"Username"],
      [service installedDaemonPath],create,&error);
  if (!password) [self showMessage:error];
  return password;
}
- (void)copyPassword:(id)sender;
{
  (void)sender;
  NSString *password=[self localPasswordCreating:YES];
  if (!password) return;
  NSPasteboard *pasteboard=[NSPasteboard generalPasteboard];
  [pasteboard declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
  [pasteboard setString:password forType:NSStringPboardType];
  [self showMessage:@"Local DAV password copied. Paste it into the native account settings, then replace the clipboard contents when finished. Your Apple password was not copied."];
}
- (void)setup:(id)sender;
{
  if (draft_) { [self showMessage:@"Save DAV settings before setting up the native account."]; return; }
  NSDictionary *configuration=[RCConfiguration loadConfigurationWithError:NULL];
  [self showMessage:RCDAVSetupInstructions(RCDAVSettings(configuration),[sender tag]!=0)];
}
- (void)test:(id)sender;
{
  if (draft_) { [self showMessage:@"Save DAV settings before testing."]; return; }
  NSDictionary *configuration=[RCConfiguration loadConfigurationWithError:NULL];
  NSDictionary *settings=RCDAVSettings(configuration);
  unsigned int index=[sender tag]!=0;
  [status_[index] setStringValue:@"Testing connection…"];
  [RCDAVConnectionCheck checkPort:[[settings objectForKey:index ? @"CalendarsPort" : @"ContactsPort"] intValue]
      account:[[configuration objectForKey:@"Contacts"] objectForKey:@"Username"]
      target:self selector:@selector(showMessage:)];
}
- (void)save:(id)sender;
{
  (void)sender; [[self window] makeFirstResponder:nil];
  NSString *error=nil;
  NSDictionary *loaded=[RCConfiguration loadConfigurationWithError:&error];
  if (!loaded) { [self showMessage:error]; return; }
  NSMutableDictionary *settings=[[RCDAVDefaultSettings() mutableCopy] autorelease];
  unsigned int i; BOOL enabling=NO,any=NO;
  for (i=0; i<2; i++) {
    NSString *enabledKey=i ? @"CalendarsEnabled" : @"ContactsEnabled";
    NSString *portKey=i ? @"CalendarsPort" : @"ContactsPort";
    error=RCMailFieldError([ports_[i] stringValue],NO,YES);
    if (error) { [self showMessage:error]; return; }
    BOOL enabled=[enabled_[i] state]==NSOnState;
    any|=enabled; enabling|=enabled && ![[RCDAVSettings(loaded) objectForKey:enabledKey] boolValue];
    [settings setObject:[NSNumber numberWithBool:enabled] forKey:enabledKey];
    [settings setObject:[NSNumber numberWithInt:[ports_[i] intValue]] forKey:portKey];
  }
  error=RCDAVSettingsError(settings,[loaded objectForKey:@"MailProxy"]);
  if (error) { [self showMessage:error]; return; }
  if (enabling && NSRunAlertPanel(@"Enable native DAV connections?",
      @"Edits and deletions in the native account can change iCloud. Cache-only mode does not make DAV read-only. Start with disposable data until real-account testing is complete.",
      @"Enable",@"Cancel",nil)!=NSAlertDefaultReturn) return;
  if (any && ![self localPasswordCreating:YES]) return;
  NSMutableDictionary *configuration=[[loaded mutableCopy] autorelease];
  [configuration setObject:settings forKey:@"DAVProxy"];
  if (![RCConfiguration saveConfiguration:configuration error:&error]) { [self showMessage:error]; return; }
  draft_=NO;
  RCServiceController *service=[[[RCServiceController alloc] init] autorelease];
  if ([service isServiceRunning] &&
      (![service stopServiceWithError:&error] || ![service startServiceWithError:&error])) [self showMessage:error];
  [self reloadSettings];
}
- (void)dealloc;
{
  [section_ setTarget:nil]; [section_ release];
  unsigned int i;
  for (i=0; i<2; i++) { [ports_[i] setDelegate:nil]; [ports_[i] release]; [enabled_[i] release]; }
  [mail_ release]; [dav_ release]; [super dealloc];
}
@end
