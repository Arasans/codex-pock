#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "CAPreferences.h"

@interface CACodexPreferencesController : NSViewController
@property (nonatomic, strong) NSPopUpButton *pollPopup;
@property (nonatomic, strong) NSPopUpButton *cycleDurationPopup;
@property (nonatomic, strong) NSButton *cycleCheckbox;
@property (nonatomic, copy) NSArray<NSColorWell *> *colorWells;
@end

@implementation CACodexPreferencesController

+ (void)load {
    Protocol *preferencesProtocol = objc_getProtocol("PKWidgetPreferences");
    if (preferencesProtocol) class_addProtocol(self, preferencesProtocol);
}

+ (NSString *)nibName { return @""; }

- (void)loadView {
    NSView *root = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 390, 300)];
    NSStackView *content = [NSStackView new];
    content.orientation = NSUserInterfaceLayoutOrientationVertical;
    content.alignment = NSLayoutAttributeLeading;
    content.spacing = 10;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20],
        [content.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20],
        [content.topAnchor constraintEqualToAnchor:root.topAnchor constant:20],
        [content.bottomAnchor constraintLessThanOrEqualToAnchor:root.bottomAnchor constant:-20]
    ]];

    NSStackView *(^row)(NSString *, NSView *) = ^NSStackView *(NSString *title, NSView *control) {
        NSTextField *label = [NSTextField labelWithString:title];
        label.accessibilityElement = YES;
        label.accessibilityLabel = title;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [label.widthAnchor constraintEqualToConstant:190].active = YES;
        NSStackView *line = [NSStackView stackViewWithViews:@[label, control]];
        line.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        line.alignment = NSLayoutAttributeCenterY;
        line.spacing = 12;
        line.distribution = NSStackViewDistributionFill;
        return line;
    };

    NSPopUpButton *(^popup)(NSArray<NSNumber *> *, NSInteger) = ^NSPopUpButton *(NSArray<NSNumber *> *values, NSInteger selected) {
        NSPopUpButton *button = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        for (NSNumber *value in values) {
            NSString *title = [NSString stringWithFormat:@"%ld %@", (long)value.integerValue, value.integerValue == 1 ? @"second" : @"seconds"];
            [button addItemWithTitle:title];
            button.lastItem.representedObject = value;
        }
        [button selectItemAtIndex:[values indexOfObject:@(selected)]];
        return button;
    };

    NSPopUpButton *poll = popup(CAPollIntervals(), CAPollInterval());
    self.pollPopup = poll;
    poll.accessibilityLabel = @"Status check interval";
    poll.target = self;
    poll.action = @selector(pollIntervalChanged:);
    [content addArrangedSubview:row(@"Check status every", poll)];

    NSButton *cycle = [NSButton checkboxWithTitle:@"Automatically cycle through chats" target:self action:@selector(cycleChanged:)];
    self.cycleCheckbox = cycle;
    cycle.state = CAAutoCycle() ? NSControlStateValueOn : NSControlStateValueOff;
    cycle.accessibilityLabel = cycle.title;
    [content addArrangedSubview:cycle];

    NSPopUpButton *duration = popup(CACycleIntervals(), CACycleInterval());
    self.cycleDurationPopup = duration;
    duration.accessibilityLabel = @"Time to show each chat";
    duration.target = self;
    duration.action = @selector(cycleIntervalChanged:);
    duration.enabled = CAAutoCycle();
    [content addArrangedSubview:row(@"Show each chat for", duration)];

    NSMutableArray<NSColorWell *> *colorWells = [NSMutableArray array];
    for (NSArray<NSString *> *entry in @[@[@"Working", @"working"], @[@"Ready", @"ready"],
                                           @[@"Question", @"question"], @[@"Needs approval", @"permission"],
                                           @[@"Auto-review", @"reviewing"]]) {
        NSColorWell *well = [NSColorWell new];
        [well.widthAnchor constraintEqualToConstant:56].active = YES;
        [well.heightAnchor constraintEqualToConstant:23].active = YES;
        well.color = CAStatusColor(entry[1]);
        well.accessibilityLabel = [NSString stringWithFormat:@"%@ status color", entry[0]];
        well.target = self;
        well.action = @selector(statusColorChanged:);
        well.identifier = entry[1];
        [colorWells addObject:well];
        [content addArrangedSubview:row(entry[0], well)];
    }
    self.colorWells = colorWells;

    self.view = root;
}

- (void)pollIntervalChanged:(NSPopUpButton *)sender {
    CASetPollInterval([sender.selectedItem.representedObject integerValue]);
}

- (void)cycleChanged:(NSButton *)sender {
    BOOL enabled = sender.state == NSControlStateValueOn;
    CASetAutoCycle(enabled);
    _cycleDurationPopup.enabled = enabled;
}

- (void)cycleIntervalChanged:(NSPopUpButton *)sender {
    CASetCycleInterval([sender.selectedItem.representedObject integerValue]);
}

- (void)statusColorChanged:(NSColorWell *)sender {
    CASetStatusColor(sender.identifier, sender.color);
}

- (void)reset {
    CAResetPreferences();
    [self.pollPopup selectItemAtIndex:[CAPollIntervals() indexOfObject:@(CAPollInterval())]];
    [self.cycleDurationPopup selectItemAtIndex:[CACycleIntervals() indexOfObject:@(CACycleInterval())]];
    self.cycleCheckbox.state = CAAutoCycle() ? NSControlStateValueOn : NSControlStateValueOff;
    self.cycleDurationPopup.enabled = CAAutoCycle();
    for (NSColorWell *well in self.colorWells) well.color = CAStatusColor(well.identifier);
}

@end
