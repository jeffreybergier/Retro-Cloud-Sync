#import "RCConnectionsTable.h"
#import "RCMailTable.h"
#import "RCIOSConfiguration.h"
#import "RCDAVSettings.h"
#import "RCSettingsPresentation.h"

static NSDictionary *Configuration(void)
{
  if ([[NSFileManager defaultManager] fileExistsAtPath:RCIOSConfigPath()])
    return [NSDictionary dictionaryWithContentsOfFile:RCIOSConfigPath()];
  return [NSDictionary dictionaryWithContentsOfFile:[[NSBundle mainBundle]
      pathForResource:@"Config.example" ofType:@"plist"]];
}
@interface RCDAVTable : UITableViewController <UITextFieldDelegate,UIAlertViewDelegate> {
  BOOL calendars_;
  UISwitch *enabled_;
  UITextField *port_;
  UITableViewCell *controlCells_[2];
  UIAlertView *confirmation_;
}
- (id)initForCalendars:(BOOL)calendars;
@end
@implementation RCDAVTable
- (id)initForCalendars:(BOOL)calendars;
{
  if ((self=[super initWithStyle:UITableViewStyleGrouped])) calendars_=calendars;
  return self;
}
- (void)viewDidLoad;
{
  [super viewDidLoad]; [self setTitle:calendars_ ? @"Calendar Connection" : @"Contacts Connection"];
  NSDictionary *settings=RCDAVSettings(Configuration());
  if (![settings isKindOfClass:[NSDictionary class]]) settings=RCDAVDefaultSettings();
  /* Reuse owned controls after an iOS 5 view unload, preserving unsaved edits. */
  if (!enabled_) {
    enabled_=[[UISwitch alloc] init];
    [enabled_ setOn:[[settings objectForKey:calendars_ ? @"CalendarsEnabled" : @"ContactsEnabled"] boolValue]];
    [enabled_ setAccessibilityLabel:@"Enable DAV connection"];
  }
  if (!port_) {
    port_=[[UITextField alloc] initWithFrame:CGRectMake(0,0,110,32)];
    [port_ setKeyboardType:UIKeyboardTypeNumberPad]; [port_ setDelegate:self];
    [port_ setText:[[settings objectForKey:calendars_ ? @"CalendarsPort" : @"ContactsPort"] description]];
    [port_ setContentVerticalAlignment:UIControlContentVerticalAlignmentCenter];
  }
  [[self navigationItem] setRightBarButtonItem:[[[UIBarButtonItem alloc]
      initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(save)] autorelease]];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)table;
{ (void)table; return 2; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section;
{ (void)table; return section ? 5 : 2; }
- (NSString *)tableView:(UITableView *)table titleForHeaderInSection:(NSInteger)section;
{ (void)table; return section ? @"Native Account Setup" : @"Loopback DAV Proxy"; }
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section;
{
  (void)table;
  return section ? @"Save settings first. Native account edits can update iCloud, even when Sync is Cache only or Disabled. Real-account and iPhone testing remain outstanding." :
      @"Local listener only. Save the iCloud account in Sync; use a separate local password in the native account. Cache downloads are independent.";
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path;
{
  (void)table;
  UITableViewCell *cell=[[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil] autorelease];
  if (![path section]) {
    [[cell textLabel] setText:[path row] ? @"Local port" : @"Enable connection"];
    unsigned int index=[path row]!=0;
    [controlCells_[index] setAccessoryView:nil];
    [controlCells_[index] release]; controlCells_[index]=[cell retain];
    [cell setAccessoryView:index ? (UIView *)port_ : (UIView *)enabled_];
    [cell setSelectionStyle:UITableViewCellSelectionStyleNone];
  } else {
    NSArray *labels=@[@"Setup Instructions",@"Copy Account URL",@"Copy Local Password",@"Test Connection",@"Refresh Status"];
    [[cell textLabel] setText:[labels objectAtIndex:[path row]]];
    if ([path row]==4) {
      NSDictionary *snapshot=[NSDictionary dictionaryWithContentsOfFile:[RCIOSSettingsDirectory stringByAppendingPathComponent:@"Status.plist"]];
      [[cell detailTextLabel] setText:RCDAVStatusText(snapshot,calendars_)];
      [[cell detailTextLabel] setNumberOfLines:2];
    }
  }
  return cell;
}
- (void)showMessage:(NSString *)message;
{ RCIOSMessage(@"DAV Connection",message); [[self tableView] reloadData]; }
- (BOOL)hasSavedSettings;
{
  NSDictionary *settings=RCDAVSettings(Configuration());
  if (![settings isKindOfClass:[NSDictionary class]] ||
      [[settings objectForKey:calendars_ ? @"CalendarsPort" : @"ContactsPort"] intValue]!=[[port_ text] intValue] ||
      [[settings objectForKey:calendars_ ? @"CalendarsEnabled" : @"ContactsEnabled"] boolValue]!=[enabled_ isOn]) {
    [self showMessage:@"Save DAV settings first."]; return NO;
  }
  return YES;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path;
{
  [table deselectRowAtIndexPath:path animated:YES];
  if (![path section]) return;
  if ([path row]==4) { [table reloadData]; return; }
  [[self view] endEditing:YES];
  if (![self hasSavedSettings]) return;
  NSDictionary *configuration=Configuration();
  NSDictionary *settings=RCDAVSettings(configuration);
  NSString *account=[[configuration objectForKey:@"Contacts"] objectForKey:@"Username"];
  int port=[[settings objectForKey:calendars_ ? @"CalendarsPort" : @"ContactsPort"] intValue];
  if ([path row]==0) [self showMessage:RCDAVSetupInstructions(settings,calendars_)];
  else if ([path row]==1) {
    [[UIPasteboard generalPasteboard] setString:[NSString stringWithFormat:@"http://127.0.0.1:%d/",port]];
    [self showMessage:@"Account URL copied."];
  } else if ([path row]==2) {
    NSString *error=nil;
    NSString *password=RCDAVLocalPassword(account,nil,YES,&error);
    if (password) {
      [[UIPasteboard generalPasteboard] setString:password];
      [self showMessage:@"Local DAV password copied, not your Apple password. Paste it into the native account, then replace the clipboard contents when finished."];
    } else [self showMessage:error];
  } else [RCDAVConnectionCheck checkPort:port account:account target:self selector:@selector(showMessage:)];
}
- (void)save;
{
  if (confirmation_) return;
  [[self view] endEditing:YES];
  NSDictionary *settings=RCDAVSettings(Configuration());
  if ([enabled_ isOn] && (![settings isKindOfClass:[NSDictionary class]] ||
      ![[settings objectForKey:calendars_ ? @"CalendarsEnabled" : @"ContactsEnabled"] boolValue])) {
    confirmation_=[[UIAlertView alloc] initWithTitle:@"Enable native DAV?"
        message:@"Edits and deletions in the native account can change iCloud. Cache only is not read-only DAV. Use disposable data until testing is complete."
        delegate:self cancelButtonTitle:@"Cancel" otherButtonTitles:@"Enable",nil];
    [confirmation_ show];
  } else [self commit];
}
- (void)alertView:(UIAlertView *)alert clickedButtonAtIndex:(NSInteger)index;
{
  [alert setDelegate:nil]; [confirmation_ autorelease]; confirmation_=nil;
  if (index==1) [self commit];
}
- (void)commit;
{
  NSDictionary *loaded=Configuration();
  if (!loaded || ![RCDAVSettings(loaded) isKindOfClass:[NSDictionary class]]) {
    [self showMessage:@"Configuration could not be read; nothing changed."]; return;
  }
  NSString *error=RCMailFieldError([port_ text],NO,YES);
  if (error) { [self showMessage:error]; return; }
  NSMutableDictionary *settings=[[RCDAVSettings(loaded) mutableCopy] autorelease];
  [settings setObject:[NSNumber numberWithBool:[enabled_ isOn]] forKey:calendars_ ? @"CalendarsEnabled" : @"ContactsEnabled"];
  [settings setObject:[NSNumber numberWithInt:[[port_ text] intValue]] forKey:calendars_ ? @"CalendarsPort" : @"ContactsPort"];
  error=RCDAVSettingsError(settings,[loaded objectForKey:@"MailProxy"]);
  if (error) { [self showMessage:error]; return; }
  if ([enabled_ isOn] && !RCDAVLocalPassword([[loaded objectForKey:@"Contacts"] objectForKey:@"Username"],nil,YES,&error)) {
    [self showMessage:error]; return;
  }
  NSMutableDictionary *configuration=[[loaded mutableCopy] autorelease];
  [configuration setObject:settings forKey:@"DAVProxy"];
  [configuration setObject:[NSDate date] forKey:@"SettingsUpdatedAt"];
  [self showMessage:RCIOSSaveConfiguration(configuration) ? @"DAV settings saved. Start rCloud in Status, then configure the native account." : @"Could not save settings."];
}
- (BOOL)textFieldShouldReturn:(UITextField *)field;
{ [field resignFirstResponder]; return YES; }
- (void)dealloc;
{
  [confirmation_ setDelegate:nil];
  [confirmation_ dismissWithClickedButtonIndex:0 animated:NO]; [confirmation_ release];
  [port_ setDelegate:nil];
  unsigned int i;
  for (i=0; i<2; i++) { [controlCells_[i] setAccessoryView:nil]; [controlCells_[i] release]; }
  [port_ release]; [enabled_ release]; [super dealloc];
}
@end

@implementation RCConnectionsTable
- (id)init;
{ return [super initWithStyle:UITableViewStyleGrouped]; }
- (void)viewDidLoad;
{ [super viewDidLoad]; [self setTitle:@"Connections"]; }
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section;
{ (void)table; (void)section; return 3; }
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path;
{
  (void)table;
  UITableViewCell *cell=[[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil] autorelease];
  [[cell textLabel] setText:[@[@"Mail",@"Contacts (CardDAV)",@"Calendars (CalDAV)"] objectAtIndex:[path row]]];
  [[cell detailTextLabel] setText:[path row] ? @"Native account setup and connection" : @"IMAP and SMTP proxy settings"];
  [cell setAccessoryType:UITableViewCellAccessoryDisclosureIndicator]; return cell;
}
- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path;
{
  [table deselectRowAtIndexPath:path animated:YES];
  UIViewController *screen=[path row] ? (UIViewController *)[[RCDAVTable alloc] initForCalendars:[path row]==2] : [[RCMailTable alloc] init];
  [[self navigationController] pushViewController:screen animated:YES]; [screen release];
}
@end
