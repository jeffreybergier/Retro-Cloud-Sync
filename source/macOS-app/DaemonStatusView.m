#import "RCSettingsPresentation.h"
//
//  DaemonStatusView.m
//  RetroCloudSync
//

#import "DaemonStatusView.h"

#import "RCServiceController.h"
#import "RCConfiguration.h"
#import <AltivecCocoa/AIFontAwesome.h>
#import "XPAppKit.h"
#include <signal.h>
#include <errno.h>

@interface DaemonStatusView (Private)
- (void)componentChanged:(id)sender;
- (void)serviceButtonClicked:(id)sender;
- (void)updateServiceStatus:(NSTimer *)timer;
- (void)updateSyncStatus;
- (void)setServiceStatus:(NSString *)message severity:(NSString *)severity
                  paused:(BOOL)paused;
- (void)stopServiceInBackground:(id)unused;
- (void)stopServiceFinished:(NSString *)errorMessage;
@end

static NSTextField *RCStatusLabel(NSView *view, NSRect frame)
{
  NSTextField *label=[[[NSTextField alloc] initWithFrame:frame] autorelease];
  [label setBezeled:NO]; [label setDrawsBackground:NO]; [label setEditable:NO];
  [label setSelectable:YES];
  [[label cell] setWraps:YES];
  [[label cell] setScrollable:NO];
  [label setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [view addSubview:label]; return label;
}
/* Muted headings and fixed line heights shared by all status sections. */
static NSAttributedString *RCStatusRows(NSArray *rows)
{
  NSMutableAttributedString *text=[[[NSMutableAttributedString alloc] init] autorelease];
  unsigned int i;
  for(i=0;i<[rows count];i++) {
    BOOL isHeading=(i%2)==0;
    NSMutableParagraphStyle *paragraph=[[[NSMutableParagraphStyle alloc] init] autorelease];
    [paragraph setMinimumLineHeight:16];
    [paragraph setMaximumLineHeight:16];
    [paragraph setParagraphSpacing:!isHeading && i+1<[rows count] ? 6 : 0];
    [paragraph setLineBreakMode:NSLineBreakByTruncatingTail];
    NSDictionary *attributes=[NSDictionary dictionaryWithObjectsAndKeys:
        isHeading ? [NSFont boldSystemFontOfSize:11] : [NSFont systemFontOfSize:12],NSFontAttributeName,
        isHeading ? [NSColor darkGrayColor] : [NSColor controlTextColor],NSForegroundColorAttributeName,
        paragraph,NSParagraphStyleAttributeName,nil];
    NSString *row=[rows objectAtIndex:i];
    if(i+1<[rows count]) row=[row stringByAppendingString:@"\n"];
    [text appendAttributedString:[[[NSAttributedString alloc] initWithString:row
        attributes:attributes] autorelease]];
  }
  return text;
}
static NSAttributedString *RCStatusDetails(NSString *message, NSString *last,
                                          NSString *heading, NSString *detail,
                                          BOOL cache)
{
  return RCStatusRows([NSArray arrayWithObjects:@"Status",message,
      cache ? @"Last successful cache refresh" : @"Last successful sync",last,heading,detail,nil]);
}
static NSImage *RCStatusIcon(NSString *severity, BOOL paused, CGFloat scale)
{
  BOOL red=[severity isEqual:@"red"], green=[severity isEqual:@"green"];
  AIFontAwesomeIcon glyph=paused ? AIFAPause : red ? AIFACircleXmark : green ? AIFACircleCheck : AIFATriangleExclamation;
  NSImage *source=[AIFontAwesome imageForIcon:glyph style:AIFontAwesomeStyleSolid
      iconSize:18 canvasSize:24 scale:scale<1.0 ? 1.0 : scale];
  NSImage *image=[[[NSImage alloc] initWithSize:NSMakeSize(24,24)] autorelease];
  [image lockFocus];
  [source drawAtPoint:NSZeroPoint fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1];
  NSColor *color=red ? [NSColor colorWithCalibratedRed:0.78 green:0.12 blue:0.12 alpha:1] :
      green ? [NSColor colorWithCalibratedRed:0.12 green:0.55 blue:0.22 alpha:1] :
      [NSColor colorWithCalibratedRed:0.78 green:0.57 blue:0.03 alpha:1];
  [color set]; NSRectFillUsingOperation(NSMakeRect(0,0,24,24),NSCompositeSourceIn);
  [image unlockFocus]; return image;
}
static NSString *RCStatusDate(id value)
{
  if(![value isKindOfClass:[NSDate class]]) return @"Not yet synced";
  NSDateFormatter *formatter=[[[NSDateFormatter alloc] init] autorelease];
  [formatter setFormatterBehavior:NSDateFormatterBehavior10_4];
  [formatter setDateStyle:NSDateFormatterShortStyle]; [formatter setTimeStyle:NSDateFormatterShortStyle];
  return [formatter stringFromDate:value];
}

@implementation DaemonStatusView

- (id)initWithFrame:(NSRect)frame;
{
  self = [super initWithFrame:frame];
  if (self != nil) {
    NSBox *serviceBox;
    NSButton *serviceButton;
    const float boxHeight = 142;
    const float buttonWidth = 190;
    NSRect boxFrame = NSMakeRect(8,NSHeight(frame)-8-boxHeight,
                                NSWidth(frame)-16,boxHeight);
    serviceController_ = [[RCServiceController alloc] init];
    serviceBox = [[[NSBox alloc] initWithFrame:boxFrame] autorelease];
    [serviceBox setTitle:@"Daemon"];
    [serviceBox setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [self addSubview:serviceBox];

    NSView *content = [serviceBox contentView];
    float width = NSWidth([content bounds]);
    serviceIcon_ = [[[NSImageView alloc]
        initWithFrame:NSMakeRect(6,86,24,24)] autorelease];
    [serviceIcon_ setAutoresizingMask:NSViewMinYMargin];
    [content addSubview:serviceIcon_];
    statusLabel_ = [RCStatusLabel(content,
        NSMakeRect(36,4,width-42-buttonWidth-4,110)) retain];
    [self setServiceStatus:@"Stopped" severity:@"yellow" paused:YES];

    serviceButton = [[NSButton alloc]
        initWithFrame:NSMakeRect(width-6-buttonWidth,82,buttonWidth,26)];
    [serviceButton setTitle:@"Enable rCloud"];
    [serviceButton setButtonType:NSSwitchButton];
    [serviceButton setTarget:self];
    [serviceButton setAction:@selector(serviceButtonClicked:)];
    [serviceButton setAutoresizingMask:NSViewMinXMargin | NSViewMinYMargin];
    [content addSubview:serviceButton];
    serviceButton_ = serviceButton;
    mailButton_=[[NSButton alloc] initWithFrame:NSMakeRect(width-6-buttonWidth,50,buttonWidth,26)];
    syncButton_=[[NSButton alloc] initWithFrame:NSMakeRect(width-6-buttonWidth,18,buttonWidth,26)];
    [mailButton_ setTitle:@"Enable Mail proxy"];
    [syncButton_ setTitle:RCSyncServicesSupported() ? @"Enable Sync" : @"Enable cache downloads"];
    NSButton *buttons[]={mailButton_,syncButton_};
    int controlIndex;
    for(controlIndex=0;controlIndex<2;controlIndex++) {
      NSButton *button=buttons[controlIndex];
      [button setButtonType:NSSwitchButton]; [button setTarget:self];
      [button setAction:@selector(componentChanged:)];
      [button setAutoresizingMask:NSViewMinXMargin | NSViewMinYMargin];
      [content addSubview:button];
    }

    const float sectionGap = 8;
    const float sectionHeight = 145;
    int i;
    for(i=0;i<2;i++) {
      NSBox *box=[[[NSBox alloc] initWithFrame:NSMakeRect(8,
          NSMinY(boxFrame)-(i+1)*(sectionHeight+sectionGap),
          NSWidth(frame)-16,sectionHeight)] autorelease];
      [box setTitle:i==0 ? @"Contacts" : @"Calendars"];
      [box setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin]; [self addSubview:box];
      NSView *content=[box contentView]; float width=NSWidth([content bounds]);
      syncIcon_[i]=[[[NSImageView alloc] initWithFrame:NSMakeRect(6,89,24,24)] autorelease];
      [syncIcon_[i] setAutoresizingMask:NSViewMinYMargin]; [content addSubview:syncIcon_[i]];
      syncDetails_[i]=RCStatusLabel(content,NSMakeRect(36,3,width-42,114));

    }
    [self startUpdating];
  }
  return self;
}

- (void)dealloc;
{
  [statusTimer_ invalidate];
  [statusTimer_ release];
  [serviceButton_ setTarget:nil];
  [serviceButton_ release];
  [mailButton_ setTarget:nil]; [mailButton_ release];
  [syncButton_ setTarget:nil]; [syncButton_ release];
  [statusLabel_ release];
  [serviceController_ release];
  [super dealloc];
}

- (void)viewDidMoveToWindow;
{
  [super viewDidMoveToWindow];
  [self updateServiceStatus:nil];
}

- (void)startUpdating;
{
  if (statusTimer_ != nil) {
    return;
  }
  [self updateServiceStatus:nil];
  statusTimer_ = [[NSTimer scheduledTimerWithTimeInterval:2.0
                                                   target:self
                                                 selector:@selector(updateServiceStatus:)
                                                 userInfo:nil
                                                  repeats:YES] retain];
}

- (void)stopUpdating;
{
  [statusTimer_ invalidate];
  [statusTimer_ release];
  statusTimer_ = nil;
}

- (void)serviceButtonClicked:(id)sender;
{
  NSString *errorMessage = nil;
  BOOL succeeded;

  (void)sender;
  [serviceButton_ setEnabled:NO];
  if (!serviceRunning_) {
    [self setServiceStatus:@"Starting..." severity:@"yellow" paused:NO];
    [statusLabel_ display];
    succeeded = [serviceController_ startServiceWithError:&errorMessage];
  } else {
    stopInProgress_=YES;
    [self setServiceStatus:@"Stopping…" severity:@"yellow" paused:NO];
    [NSThread detachNewThreadSelector:@selector(stopServiceInBackground:) toTarget:self withObject:nil];
    return;
  }

  if (!succeeded) {
    [self setServiceStatus:@"Error" severity:@"red" paused:NO];
    NSRunAlertPanel(@"Retro Cloud Sync", @"%@", @"OK", nil, nil,
        errorMessage != nil ? errorMessage : @"Unknown service error");
    [self setServiceStatus:@"Error" severity:@"red" paused:NO];
  } else {
    serviceRunning_ = !serviceRunning_;
    [self setServiceStatus:serviceRunning_ ? @"Running" : @"Stopped"
        severity:serviceRunning_ ? @"green" : @"yellow" paused:!serviceRunning_];
    [serviceButton_ setState:serviceRunning_ ? NSOnState : NSOffState];
  }
  [serviceButton_ setEnabled:YES];
  [self updateServiceStatus:nil];
}

- (void)componentChanged:(id)sender;
{
  NSString *error=nil;
  NSDictionary *loaded=[RCConfiguration loadConfigurationWithError:&error];
  if(loaded) {
    NSMutableDictionary *configuration=[[loaded mutableCopy] autorelease];
    if(sender==mailButton_) {
      NSMutableDictionary *mail=[[[configuration objectForKey:@"MailProxy"] mutableCopy] autorelease];
      if([mail isKindOfClass:[NSMutableDictionary class]]) {
        [mail setObject:[NSNumber numberWithBool:[mailButton_ state]==NSOnState] forKey:@"Enabled"];
        [configuration setObject:mail forKey:@"MailProxy"];
      } else error=@"Mail settings could not be read.";
    } else [configuration setObject:[NSNumber numberWithBool:[syncButton_ state]!=NSOnState] forKey:@"SyncPaused"];
    if(!error && [RCConfiguration saveConfiguration:configuration error:&error] &&
        [serviceController_ isServiceRunning]) {
      if([serviceController_ stopServiceWithError:&error]) [serviceController_ startServiceWithError:&error];
    }
  }
  if(error) NSRunAlertPanel(@"Retro Cloud Sync",@"%@",@"OK",nil,nil,error);
  [self updateServiceStatus:nil];
}

- (void)stopServiceInBackground:(id)unused;
{
  (void)unused;
  NSAutoreleasePool *pool=[[NSAutoreleasePool alloc] init];
  RCServiceController *controller=[[RCServiceController alloc] init];
  NSString *error=nil;
  @try {
    if(![controller stopServiceWithError:&error] && !error) error=@"Could not stop the daemon";
  } @catch(NSException *exception) { error=@"Could not complete the stop request"; }
  [self performSelectorOnMainThread:@selector(stopServiceFinished:) withObject:error waitUntilDone:NO];
  [controller release]; [pool release];
}
- (void)stopServiceFinished:(NSString *)errorMessage;
{
  stopInProgress_=NO;
  [self updateServiceStatus:nil];
  [serviceButton_ setEnabled:YES];
  if(errorMessage) NSRunAlertPanel(@"Retro Cloud Sync",@"%@",@"OK",nil,nil,errorMessage);
}

- (void)updateServiceStatus:(NSTimer *)timer;
{
  (void)timer;
  [self updateSyncStatus];
  serviceRunning_ = [serviceController_ isServiceRunning];
  NSDictionary *configuration=[RCConfiguration loadConfigurationWithError:NULL];
  NSDictionary *mail=[configuration objectForKey:@"MailProxy"];
  [mailButton_ setState:![mail objectForKey:@"Enabled"] || [[mail objectForKey:@"Enabled"] boolValue] ? NSOnState : NSOffState];
  [syncButton_ setState:[[configuration objectForKey:@"SyncPaused"] boolValue] ? NSOffState : NSOnState];
  [mailButton_ setEnabled:configuration && serviceRunning_ && !stopInProgress_];
  [syncButton_ setEnabled:configuration && serviceRunning_ && !stopInProgress_];
  if(stopInProgress_) { [self setServiceStatus:@"Stopping…" severity:@"yellow" paused:NO]; return; }
  if (serviceRunning_) {
    [self setServiceStatus:@"Running" severity:@"green" paused:NO];
    [serviceButton_ setState:NSOnState];
  } else {
    [self setServiceStatus:@"Stopped" severity:@"yellow" paused:YES];
    [serviceButton_ setState:NSOffState];
  }
}

- (void)setServiceStatus:(NSString *)message severity:(NSString *)severity
                  paused:(BOOL)paused;
{
  NSString *path=[[[RCConfiguration configurationPath] stringByDeletingLastPathComponent]
      stringByAppendingPathComponent:@"Status.plist"];
  NSDictionary *snapshot=[NSDictionary dictionaryWithContentsOfFile:path];
  NSAttributedString *details = RCStatusRows(
      [NSArray arrayWithObjects:@"Status",message,@"CardDAV",RCDAVStatusText(snapshot,NO),
          @"CalDAV",RCDAVStatusText(snapshot,YES),nil]);
  [statusLabel_ setAttributedStringValue:details];
  [statusLabel_ setToolTip:[details string]];
  [serviceIcon_ setImage:RCStatusIcon(severity,paused,RCWindowBackingScale([self window]))];
}

- (void)updateSyncStatus;
{
  NSString *path=[[[RCConfiguration configurationPath] stringByDeletingLastPathComponent]
      stringByAppendingPathComponent:@"Status.plist"];
  NSDictionary *snapshot=[NSDictionary dictionaryWithContentsOfFile:path];
  BOOL live=RCStatusIsLive(snapshot) && [serviceController_ isServiceRunning];
  int i;
  for(i=0;i<2;i++) {
    id entry=[snapshot objectForKey:i==0 ? @"Contacts" : @"Calendars"];
    NSDictionary *s=[entry isKindOfClass:[NSDictionary class]] ? entry : nil;
    NSString *phase=[s objectForKey:@"Phase"], *code=[s objectForKey:@"ErrorCode"];
    BOOL disabled=[phase isEqual:@"Disabled"];
    NSString *message=RCStatusText(s,live);
    [syncIcon_[i] setImage:RCStatusIcon(live && !disabled ? [s objectForKey:@"Severity"] : @"yellow",!live || disabled,RCWindowBackingScale([self window]))];
    id next=[s objectForKey:@"NextAttempt"]; long pending=[[s objectForKey:@"PendingCount"] longValue];
    BOOL cache=RCStatusIsCache(s);
    NSString *heading=code ? @"Next retry" : cache ? @"Next download" : @"Next sync";
    NSString *detail=disabled ? @"Disabled" : !live ? @"Not scheduled" : @"Waiting for schedule";
    if(live && !disabled && [next isKindOfClass:[NSDate class]])
      detail=RCStatusDate(next);
    if(pending>0) {
      heading=@"Changes";
      detail=RCStatusChangesText(s);
    }
    NSString *progress=[s objectForKey:@"Progress"];
    if(live && [progress length]) { heading=@"Progress"; detail=progress; }
    id last=[s objectForKey:cache ? @"LastCacheSuccess" : @"LastSuccess"];
    NSAttributedString *details=RCStatusDetails(message,
        last ? RCStatusDate(last) : cache ? @"Not yet downloaded" : @"Not yet synced",heading,detail,cache);
    [syncDetails_[i] setAttributedStringValue:details];
    [syncDetails_[i] setToolTip:[details string]];
  }
}
@end
