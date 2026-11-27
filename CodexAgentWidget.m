#import "CodexAgentWidget.h"
#import "CAStatusSource.h"
#import "CAPreferences.h"
#import "CodexSwipeGesture.h"
#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <objc/runtime.h>

static const CGFloat CodexMultiChatWidth = 150.0;
static NSString * const CodexWidgetUnknownState = @"unknown";
static os_log_t CodexTouchBarGestureLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ log = os_log_create("local.arasans.pock.CodexAgentWidget", "TouchBarGestures"); });
    return log;
}

@interface CodexStatusButton : NSButton
@property (nonatomic, copy) NSString *activityState;
@property (nonatomic, copy) NSString *statusLabel;
@property (nonatomic, strong) CAStatusSource *statusSource;
@property (nonatomic, strong) NSColor *statusColor;
@property (nonatomic) BOOL suppressButtonAction;
@property (nonatomic, strong) id directTouchIdentity;
@property (nonatomic, copy) NSString *touchThread;
@property (nonatomic) CodexTouchGesture directTouchGesture;
- (void)openCodexForThread:(NSString *)thread;
- (void)cycleSessionBy:(NSInteger)delta;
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
    self.image = [self dotImageWithColor:CAStatusColor(CodexWidgetUnknownState)];
    self.target = self;
    self.action = @selector(openCodex:);
    self.allowedTouchTypes = NSTouchTypeMaskDirect;
    self.activityState = CodexWidgetUnknownState;
    self.statusLabel = @"Unknown";
    self.statusColor = CAStatusColor(self.activityState);
    __weak typeof(self) weakSelf = self;
    self.statusSource = [[CAStatusSource alloc] initWithUpdate:^(NSString *state) {
        [weakSelf applyState:state];
    }];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self
                                                       selector:@selector(accessibilityDisplayOptionsChanged:)
                                                           name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification
                                                         object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(preferencesChanged:)
                                                 name:CAPreferencesDidChangeNotification object:nil];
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
    if (self.statusSource.sessionCount) return NSMakeSize(CodexMultiChatWidth, 30.0);
    CGFloat width = [self measuredWidthOfText:self.attributedTitle.string ?: [NSString stringWithFormat:@"Codex · %@", self.statusLabel] font:font];
    return NSMakeSize(24.0 + width, 30.0);
}

- (CGFloat)measuredWidthOfText:(NSString *)text font:(NSFont *)font {
    NSAttributedString *attributed = [[NSAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName: font}];
    return ceil([attributed boundingRectWithSize:NSMakeSize(10000.0, 100.0)
                                         options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading].size.width);
}

- (NSString *)text:(NSString *)text truncatedToWidth:(CGFloat)width font:(NSFont *)font {
    if (width <= 0.0) return @"";
    if ([self measuredWidthOfText:text font:font] <= width) return text;
    NSMutableString *prefix = [NSMutableString string];
    for (NSUInteger index = 0; index < text.length;) {
        NSRange cluster = [text rangeOfComposedCharacterSequenceAtIndex:index];
        NSString *candidate = [[prefix stringByAppendingString:[text substringWithRange:cluster]] stringByAppendingString:@"…"];
        if ([self measuredWidthOfText:candidate font:font] > width) break;
        [prefix appendString:[text substringWithRange:cluster]];
        index = NSMaxRange(cluster);
    }
    return prefix.length ? [prefix stringByAppendingString:@"…"] : @"…";
}

- (void)preferencesChanged:(NSNotification *)notification {
    NSColor *color = CAStatusColor(self.activityState);
    if (![color isEqual:self.statusColor]) {
        self.statusColor = color;
        self.image = [self dotImageWithColor:color];
    }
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
        @"idle": @"No unread",
        @"question": @"Question",
        @"permission": @"Needs approval",
        @"reviewing": @"Auto-review",
        @"offline": @"Offline",
        @"unknown": @"Unknown"
    };
    self.statusLabel = labels[normalized] ?: labels[CodexWidgetUnknownState];
    self.statusColor = CAStatusColor(normalized);
    self.image = [self dotImageWithColor:self.statusColor];

    [self showSessionAtIndex:self.statusSource.selectedIndex total:self.statusSource.sessionCount attention:self.statusSource.attentionCount label:self.statusSource.sessionLabel];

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

- (void)showSessionAtIndex:(NSUInteger)index total:(NSUInteger)total attention:(NSUInteger)attention label:(NSString *)label {
    NSFont *font = [NSFont systemFontOfSize:total ? 11.0 : 12.0 weight:NSFontWeightSemibold];
    NSString *title;
    if (total == 0) {
        title = [NSString stringWithFormat:@"Codex · %@", self.statusLabel];
    } else {
        CGFloat titleWidth = CodexMultiChatWidth - 24.0;
        NSString *position = total > 1 ? [NSString stringWithFormat:@"%lu/%lu · ", (unsigned long)index + 1, (unsigned long)total] : @"";
        NSString *name = label.length ? label : @"Codex";
        NSString *shortName = [self text:name truncatedToWidth:titleWidth - [self measuredWidthOfText:position font:font] font:font];
        NSString *firstLine = [position stringByAppendingString:shortName];
        NSString *badge = attention ? [NSString stringWithFormat:@" · !%lu", (unsigned long)attention] : @"";
        CGFloat statusWidth = titleWidth - [self measuredWidthOfText:badge font:font];
        NSString *shortStatus = [self text:self.statusLabel truncatedToWidth:statusWidth font:font];
        title = [NSString stringWithFormat:@"%@\n%@%@", firstLine, shortStatus, badge];
    }
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.lineBreakMode = NSLineBreakByClipping;
    self.attributedTitle = [[NSAttributedString alloc] initWithString:title
                                                           attributes:@{NSFontAttributeName: font,
                                                                        NSForegroundColorAttributeName: NSColor.whiteColor,
                                                                        NSParagraphStyleAttributeName: paragraph}];
    [self invalidateIntrinsicContentSize];
    [self refreshSessionSummaryAtIndex:index total:total attention:attention label:label];
}

- (void)refreshSessionSummaryAtIndex:(NSUInteger)index total:(NSUInteger)total attention:(NSUInteger)attention label:(NSString *)label {
    NSString *position = total > 1 ? [NSString stringWithFormat:@" Chat %lu of %lu.", (unsigned long)index + 1, (unsigned long)total] : @"";
    NSString *alert = attention == 1 ? @" 1 other chat needs attention." : (attention > 1 ? [NSString stringWithFormat:@" %lu other chats need attention.", (unsigned long)attention] : @"");
    self.accessibilityLabel = [NSString stringWithFormat:@"%@. %@.%@%@", label.length ? label : @"Codex", self.statusLabel, position, alert];
    self.accessibilityHelp = @"Tap to open this chat. Swipe left or right to change chats.";
    self.toolTip = self.accessibilityLabel;
}

- (NSSet<NSTouch *> *)directTouchesInEvent:(NSEvent *)event phase:(NSTouchPhase)phase {
    NSSet<NSTouch *> *touches = [event touchesMatchingPhase:phase inView:nil];
    NSMutableSet<NSTouch *> *directTouches = [NSMutableSet set];
    for (NSTouch *touch in touches) if (touch.type == NSTouchTypeDirect) [directTouches addObject:touch];
    return directTouches;
}

- (void)cancelDirectTouchWithEvent:(NSEvent *)event {
    os_log_debug(CodexTouchBarGestureLog(), "touch cancel event=%ld", (long)event.type);
    self.suppressButtonAction = YES;
    [super touchesCancelledWithEvent:event];
    self.directTouchIdentity = nil;
    CodexTouchGestureCancel(&_directTouchGesture);
    dispatch_async(dispatch_get_main_queue(), ^{ self.suppressButtonAction = NO; });
}

- (void)touchesBeganWithEvent:(NSEvent *)event {
    NSSet<NSTouch *> *touches = [self directTouchesInEvent:event phase:NSTouchPhaseTouching];
    if (self.directTouchGesture.active || touches.count != 1) {
        [self cancelDirectTouchWithEvent:event];
        return;
    }
    NSTouch *touch = touches.anyObject;
    self.directTouchIdentity = touch.identity;
    self.touchThread = self.statusSource.targetThread;
    CodexTouchGestureBegin(&_directTouchGesture, [touch locationInView:self.superview]);
    os_log_debug(CodexTouchBarGestureLog(), "touch begin event=%ld", (long)event.type);
    [super touchesBeganWithEvent:event];
}

- (void)touchesMovedWithEvent:(NSEvent *)event {
    if (!self.directTouchGesture.active) { [super touchesMovedWithEvent:event]; return; }
    NSSet<NSTouch *> *touches = [self directTouchesInEvent:event phase:NSTouchPhaseTouching];
    if (touches.count != 1) { [self cancelDirectTouchWithEvent:event]; return; }
    NSTouch *touch = touches.anyObject;
    if (![touch.identity isEqual:self.directTouchIdentity]) { [self cancelDirectTouchWithEvent:event]; return; }
    CodexTouchGestureMove(&_directTouchGesture, [touch locationInView:self.superview]);
    [super touchesMovedWithEvent:event];
}

- (void)touchesEndedWithEvent:(NSEvent *)event {
    if (!self.directTouchGesture.active) { [super touchesEndedWithEvent:event]; return; }
    NSSet<NSTouch *> *ended = [self directTouchesInEvent:event phase:NSTouchPhaseEnded];
    NSSet<NSTouch *> *stillTouching = [self directTouchesInEvent:event phase:NSTouchPhaseTouching];
    NSTouch *touch = nil;
    for (NSTouch *candidate in ended) if ([candidate.identity isEqual:self.directTouchIdentity]) { touch = candidate; break; }
    if (!touch || ended.count != 1 || stillTouching.count != 0) { [self cancelDirectTouchWithEvent:event]; return; }

    NSInteger delta = 0;
    CodexTouchGestureResult result = CodexTouchGestureEnd(&_directTouchGesture, [touch locationInView:self.superview], self.superview.isFlipped, &delta);
    os_log_debug(CodexTouchBarGestureLog(), "touch end event=%ld dx=%.1f dy=%.1f", (long)event.type, self.directTouchGesture.peak.x, self.directTouchGesture.peak.y);

    self.suppressButtonAction = YES;
    [super touchesEndedWithEvent:event];
    self.directTouchIdentity = nil;
    if (delta != 0) [self cycleSessionBy:delta];
    else if (result == CodexTouchGestureTap) [self openCodexForThread:self.touchThread];
    dispatch_async(dispatch_get_main_queue(), ^{ self.suppressButtonAction = NO; });
}

- (void)touchesCancelledWithEvent:(NSEvent *)event {
    if (!self.directTouchGesture.active) { [super touchesCancelledWithEvent:event]; return; }
    NSTouch *touch = nil;
    for (NSTouch *candidate in [self directTouchesInEvent:event phase:NSTouchPhaseCancelled]) {
        if ([candidate.identity isEqual:self.directTouchIdentity]) { touch = candidate; break; }
    }
    NSPoint finalPoint = touch ? [touch locationInView:self.superview] : NSMakePoint(self.directTouchGesture.start.x + self.directTouchGesture.peak.x,
                                                                                     self.directTouchGesture.start.y + self.directTouchGesture.peak.y);
    NSInteger delta = 0;
    CodexTouchGestureEnd(&_directTouchGesture, finalPoint, self.superview.isFlipped, &delta);
    os_log_debug(CodexTouchBarGestureLog(), "touch cancel event=%ld dx=%.1f dy=%.1f", (long)event.type,
                 self.directTouchGesture.peak.x, self.directTouchGesture.peak.y);
    self.suppressButtonAction = YES;
    [super touchesCancelledWithEvent:event];
    self.directTouchIdentity = nil;
    if (delta != 0) [self cycleSessionBy:delta];
    dispatch_async(dispatch_get_main_queue(), ^{ self.suppressButtonAction = NO; });
}

- (void)cycleSessionBy:(NSInteger)delta {
    [self.statusSource cycleBy:delta];
    os_log_debug(CodexTouchBarGestureLog(), "browse delta=%ld index=%lu count=%lu",
                 (long)delta, (unsigned long)self.statusSource.selectedIndex, (unsigned long)self.statusSource.sessionCount);
}

- (void)openCodex:(id)sender {
    (void)sender;
    if (self.directTouchGesture.active || self.suppressButtonAction) return;
    [self openCodexForThread:self.statusSource.targetThread];
}

- (void)openCodexForThread:(NSString *)thread {
    NSString *bundleID = @"com.openai.codex";
    NSURL *appURL = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundleID];
    if (!appURL) return;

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

- (NSArray<NSAccessibilityCustomAction *> *)accessibilityCustomActions {
    return @[[[NSAccessibilityCustomAction alloc] initWithName:@"Previous chat" target:self selector:@selector(accessibilityPreviousChat:)],
             [[NSAccessibilityCustomAction alloc] initWithName:@"Next chat" target:self selector:@selector(accessibilityNextChat:)]];
}

- (BOOL)accessibilityPreviousChat:(id)sender { (void)sender; [self cycleSessionBy:-1]; return YES; }
- (BOOL)accessibilityNextChat:(id)sender { (void)sender; [self cycleSessionBy:1]; return YES; }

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
