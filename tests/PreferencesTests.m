#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <assert.h>
#import "../CAPreferences.h"
#import "../CACodexPreferencesController.m"

static NSString *testSuite;

@interface NSUserDefaults (CAPreferencesTests)
- (instancetype)ca_test_initWithSuiteName:(NSString *)suiteName;
@end

@implementation NSUserDefaults (CAPreferencesTests)
- (instancetype)ca_test_initWithSuiteName:(NSString *)suiteName {
    return [self ca_test_initWithSuiteName:[suiteName isEqualToString:@"local.arasans.pock.CodexAgent"] ? testSuite : suiteName];
}
@end

static NSView *findView(NSView *view, Class type, NSString *label) {
    if ([view isKindOfClass:type] && [view.accessibilityLabel isEqualToString:label]) return view;
    for (NSView *child in view.subviews) {
        NSView *found = findView(child, type, label);
        if (found) return found;
    }
    return nil;
}

int main(void) {
    @autoreleasepool {
        testSuite = [@"local.arasans.pock.CodexAgent.test." stringByAppendingString:NSUUID.UUID.UUIDString];
        Method original = class_getInstanceMethod(NSUserDefaults.class, @selector(initWithSuiteName:));
        Method replacement = class_getInstanceMethod(NSUserDefaults.class, @selector(ca_test_initWithSuiteName:));
        method_exchangeImplementations(original, replacement);
        NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:testSuite];
        [defaults removePersistentDomainForName:testSuite];

        @try {
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:@"Info.plist"];
            assert([info[@"PKWidgetPreferenceClass"] isEqualToString:NSStringFromClass(CACodexPreferencesController.class)]);
            assert([CACodexPreferencesController isSubclassOfClass:NSViewController.class]);
            assert([CACodexPreferencesController respondsToSelector:@selector(nibName)]);
            assert([[CACodexPreferencesController nibName] isEqualToString:@""]);

            CAResetPreferences();
            CACodexPreferencesController *controller = [[CACodexPreferencesController alloc] initWithNibName:[CACodexPreferencesController nibName] bundle:[NSBundle bundleForClass:CACodexPreferencesController.class]];
            NSView *root = controller.view;
            root.frame = NSMakeRect(0, 0, 457, 308);
            [root layoutSubtreeIfNeeded];

            NSPopUpButton *poll = (id)findView(root, NSPopUpButton.class, @"Status check interval");
            NSPopUpButton *duration = (id)findView(root, NSPopUpButton.class, @"Time to show each chat");
            NSButton *cycle = (id)findView(root, NSButton.class, @"Automatically cycle through chats");
            assert(poll && duration && cycle);
            assert(findView(root, NSColorWell.class, @"Working status color"));
            assert(findView(root, NSColorWell.class, @"Ready status color"));
            assert(findView(root, NSColorWell.class, @"Question status color"));
            assert(findView(root, NSColorWell.class, @"Needs approval status color"));
            assert(findView(root, NSColorWell.class, @"Auto-review status color"));
            assert(!duration.enabled);

            NSMutableArray<NSView *> *pending = [NSMutableArray arrayWithObject:root];
            while (pending.count) {
                NSView *view = pending.lastObject;
                [pending removeLastObject];
                NSRect frame = [view convertRect:view.bounds toView:root];
                if (view != root && !NSIsEmptyRect(frame)) {
                    assert(NSMinX(frame) >= -1 && NSMinY(frame) >= -1);
                    assert(NSMaxX(frame) <= NSWidth(root.bounds) + 1);
                    assert(NSMaxY(frame) <= NSHeight(root.bounds) + 1);
                }
                [pending addObjectsFromArray:view.subviews];
            }

            [poll selectItemAtIndex:2];
            [poll sendAction:poll.action to:poll.target];
            cycle.state = NSControlStateValueOn;
            [cycle sendAction:cycle.action to:cycle.target];
            [duration selectItemAtIndex:2];
            [duration sendAction:duration.action to:duration.target];
            NSColorWell *working = (id)findView(root, NSColorWell.class, @"Working status color");
            working.color = [NSColor colorWithSRGBRed:0.1 green:0.2 blue:0.3 alpha:1];
            [working sendAction:working.action to:working.target];

            assert(CAPollInterval() == 5 && CAAutoCycle() && CACycleInterval() == 10);
            assert([defaults objectForKey:@"pollInterval"] && [defaults objectForKey:@"cycleInterval"]);
            assert([defaults boolForKey:@"autoCycle"]);
            assert(([[defaults arrayForKey:@"color.working"] isEqual:@[@0.1, @0.2, @0.3]]));

            CACodexPreferencesController *reloaded = [CACodexPreferencesController new];
            (void)reloaded.view;
            assert(reloaded.pollPopup.selectedItem.representedObject && [reloaded.pollPopup.selectedItem.representedObject integerValue] == 5);
            assert(reloaded.cycleCheckbox.state == NSControlStateValueOn && reloaded.cycleDurationPopup.enabled);
            [reloaded reset];
            assert(CAPollInterval() == 2 && CACycleInterval() == 5 && !CAAutoCycle());
            assert(![defaults objectForKey:@"pollInterval"] && ![defaults objectForKey:@"cycleInterval"] && ![defaults objectForKey:@"autoCycle"]);
            assert([defaults arrayForKey:@"color.working"] == nil);
            assert(reloaded.pollPopup.selectedItem.representedObject && [reloaded.pollPopup.selectedItem.representedObject integerValue] == 2);
            assert(!reloaded.cycleDurationPopup.enabled);
            puts("OK: metadata, controls, 457x308 layout, isolated persistence, reload and reset");
        } @finally {
            [defaults removePersistentDomainForName:testSuite];
        }
    }
}
