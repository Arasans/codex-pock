#import "CodexAgentWidget.h"
#import "CAStatusSource.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static NSString * const CodexWidgetUnknownState = @"unknown";

static NSColor *CodexStatusColor(NSString *state) {
    if ([state isEqualToString:@"working"]) return [NSColor colorWithSRGBRed:0.30 green:0.70 blue:1.00 alpha:1.0];
    if ([state isEqualToString:@"ready"]) return [NSColor colorWithSRGBRed:0.32 green:0.90 blue:0.58 alpha:1.0];
    if ([state isEqualToString:@"question"]) return [NSColor colorWithSRGBRed:1.00 green:0.72 blue:0.30 alpha:1.0];
    if ([state isEqualToString:@"permission"]) return [NSColor colorWithSRGBRed:1.00 green:0.82 blue:0.28 alpha:1.0];
    return [NSColor colorWithSRGBRed:0.66 green:0.70 blue:0.76 alpha:1.0];
}

@interface CodexStatusButton : NSButton
@property (nonatomic, copy) NSString *activityState;
@property (nonatomic, copy) NSString *statusLabel;
@property (nonatomic, strong) CAStatusSource *statusSource;
@property (nonatomic, strong) NSColor *statusColor;
@end

@implementation CodexStatusButton

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    self.buttonType = NSButtonTypeMomentaryLight;
    self.bezelStyle = NSBezelStyleRegularSquare;
    self.bordered = NO;
    self.focusRingType = NSFocusRingTypeNone;
    self.imagePosition = NSImageLeft;
    self.imageHugsTitle = YES;
    self.wantsLayer = YES;
    self.image = [self dotImageWithColor:CodexStatusColor(CodexWidgetUnknownState)];
    self.target = self;
    self.action = @selector(openCodex:);
    self.activityState = CodexWidgetUnknownState;
    self.statusLabel = @"Unknown";
    self.statusColor = CodexStatusColor(self.activityState);
    __weak typeof(self) weakSelf = self;
    self.statusSource = [[CAStatusSource alloc] initWithUpdate:^(NSString *state) {
        [weakSelf applyState:state];
    }];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self
                                                       selector:@selector(accessibilityDisplayOptionsChanged:)
                                                           name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification
                                                         object:nil];
    [self.statusSource start];
    [self applyState:CodexWidgetUnknownState];
    return self;
}

- (NSImage *)dotImageWithColor:(NSColor *)color {
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(8.0, 8.0)];
    [image lockFocus];
    [color setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(0.0, 0.0, 8.0, 8.0)] fill];
    [image unlockFocus];
    image.template = NO;
    return image;
}

- (NSSize)intrinsicContentSize {
    NSFont *font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightSemibold];
    NSString *title = [NSString stringWithFormat:@"Codex · %@", self.statusLabel];
    NSSize titleSize = [title sizeWithAttributes:@{NSFontAttributeName: font}];
    return NSMakeSize(8.0 + 8.0 + titleSize.width + 8.0, 30.0);
}

- (void)accessibilityDisplayOptionsChanged:(NSNotification *)notification {
    (void)notification;
    [self applyState:self.activityState];
}

- (void)applyState:(NSString *)state {
    NSString *normalized = [[state stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if (normalized.length == 0) normalized = CodexWidgetUnknownState;
    self.activityState = normalized;

    NSDictionary<NSString *, NSString *> *labels = @{
        @"working": @"Working",
        @"ready": @"Ready",
        @"question": @"Question",
        @"permission": @"Permission needed",
        @"offline": @"Offline",
        @"unknown": @"Unknown"
    };
    self.statusLabel = labels[normalized] ?: labels[CodexWidgetUnknownState];
    self.statusColor = CodexStatusColor(normalized);
    self.image = [self dotImageWithColor:self.statusColor];

    NSFont *font = [NSFont systemFontOfSize:12.0 weight:NSFontWeightSemibold];
    NSAttributedString *title = [[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"Codex · %@", self.statusLabel]
                                                                attributes:@{NSFontAttributeName: font,
                                                                             NSForegroundColorAttributeName: NSColor.whiteColor}];
    self.attributedTitle = title;
    self.accessibilityLabel = [NSString stringWithFormat:@"Codex. %@.", self.statusLabel];
    self.accessibilityHelp = @"Click to open Codex.";
    self.toolTip = [NSString stringWithFormat:@"Codex · %@", self.statusLabel];
    [self invalidateIntrinsicContentSize];

    [self.layer removeAnimationForKey:@"codex-pulse"];
    BOOL shouldPulse = [normalized isEqualToString:@"working"] && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if (shouldPulse) {
        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @1.0;
        pulse.toValue = @0.45;
        pulse.duration = 0.9;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [self.layer addAnimation:pulse forKey:@"codex-pulse"];
    }
}

- (void)openCodex:(id)sender {
    (void)sender;
    NSString *bundleID = @"com.openai.codex";
    NSURL *appURL = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundleID];
    if (!appURL) return;

    NSString *thread = self.statusSource.targetThread;
    NSRegularExpression *uuid = [NSRegularExpression regularExpressionWithPattern:@"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$" options:0 error:nil];
    BOOL isUUID = thread.length > 0 && [uuid numberOfMatchesInString:thread options:0 range:NSMakeRange(0, thread.length)] == 1;
    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
    configuration.activates = YES;
    configuration.addsToRecentItems = NO;

    NSURL *newThreadURL = [NSURL URLWithString:@"codex://threads/new"];
    void (^openNewThread)(void) = ^{
        [NSWorkspace.sharedWorkspace openURLs:@[newThreadURL] withApplicationAtURL:appURL configuration:configuration
                             completionHandler:^(NSRunningApplication *application, NSError *error) {
            (void)application;
            if (error) {
                [NSWorkspace.sharedWorkspace openApplicationAtURL:appURL configuration:configuration completionHandler:nil];
            }
        }];
    };
    if (isUUID) {
        NSURL *deepLink = [NSURL URLWithString:[NSString stringWithFormat:@"codex://threads/%@", thread]];
        [NSWorkspace.sharedWorkspace openURLs:@[deepLink] withApplicationAtURL:appURL configuration:configuration
                             completionHandler:^(NSRunningApplication *application, NSError *error) {
            (void)application;
            if (error) openNewThread();
        }];
    } else {
        openNewThread();
    }
}

- (void)dealloc {
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self
                                                               name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification
                                                             object:nil];
    [self.statusSource stop];
}

@end

@interface CodexAgentWidget ()
@property (nonatomic, strong) CodexStatusButton *statusButton;
@end

@implementation CodexAgentWidget

+ (void)load {
    // Pock loads its private PockKit framework before instantiating widget principal classes.
    Protocol *widgetProtocol = objc_getProtocol("PKWidget");
    if (widgetProtocol) class_addProtocol(self, widgetProtocol);
}

+ (NSString *)identifier { return @"local.arasans.pock.CodexAgent"; }

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _statusButton = [[CodexStatusButton alloc] initWithFrame:NSMakeRect(0, 0, 150, 30)];
    return self;
}

- (NSString *)customizationLabel { return @"Codex Status"; }
- (NSView *)view { return self.statusButton; }

@end
