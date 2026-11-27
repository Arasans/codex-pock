#import "CAPreferences.h"

NSNotificationName const CAPreferencesDidChangeNotification = @"local.arasans.pock.CodexAgent.preferencesChanged";

static NSUserDefaults *CAWidgetDefaults(void) {
    static NSUserDefaults *defaults;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defaults = [[NSUserDefaults alloc] initWithSuiteName:@"local.arasans.pock.CodexAgent"];
    });
    return defaults;
}

NSArray<NSNumber *> *CAPollIntervals(void) { return @[@1, @2, @5, @10, @30]; }
NSArray<NSNumber *> *CACycleIntervals(void) { return @[@3, @5, @10, @15, @30]; }

static NSInteger CAStoredInterval(NSString *key, NSArray *choices, NSInteger fallback) {
    id value = [CAWidgetDefaults() objectForKey:key];
    return value && [choices containsObject:value] ? [value integerValue] : fallback;
}

NSInteger CAPollInterval(void) { return CAStoredInterval(@"pollInterval", CAPollIntervals(), 2); }
NSInteger CACycleInterval(void) { return CAStoredInterval(@"cycleInterval", CACycleIntervals(), 5); }
BOOL CAAutoCycle(void) { return [CAWidgetDefaults() boolForKey:@"autoCycle"]; }

static NSDictionary<NSString *, NSArray<NSNumber *> *> *CADefaultColors(void) {
    return @{@"working": @[@0.30, @0.70, @1.00], @"ready": @[@0.32, @0.90, @0.58],
             @"question": @[@1.00, @0.72, @0.30], @"permission": @[@1.00, @0.82, @0.28],
             @"reviewing": @[@0.75, @0.60, @1.00]};
}

NSColor *CAStatusColor(NSString *state) {
    NSArray *rgb = CADefaultColors()[state];
    if (!rgb) return [NSColor colorWithSRGBRed:0.66 green:0.70 blue:0.76 alpha:1.0];
    NSArray *stored = [CAWidgetDefaults() arrayForKey:[@"color." stringByAppendingString:state]];
    if (stored.count == 3) {
        BOOL valid = YES;
        for (id component in stored) {
            if (![component isKindOfClass:NSNumber.class] || !isfinite([component doubleValue]) ||
                [component doubleValue] < 0 || [component doubleValue] > 1) valid = NO;
        }
        if (valid) rgb = stored;
    }
    return [NSColor colorWithSRGBRed:[rgb[0] doubleValue] green:[rgb[1] doubleValue] blue:[rgb[2] doubleValue] alpha:1.0];
}

static void CANotifyPreferenceChange(void) {
    [NSNotificationCenter.defaultCenter postNotificationName:CAPreferencesDidChangeNotification object:nil];
}

static void CAStorePreference(NSString *key, id value) {
    if ([[CAWidgetDefaults() objectForKey:key] isEqual:value]) return;
    [CAWidgetDefaults() setObject:value forKey:key];
    CANotifyPreferenceChange();
}

void CASetPollInterval(NSInteger seconds) {
    if ([CAPollIntervals() containsObject:@(seconds)]) CAStorePreference(@"pollInterval", @(seconds));
}

void CASetCycleInterval(NSInteger seconds) {
    if ([CACycleIntervals() containsObject:@(seconds)]) CAStorePreference(@"cycleInterval", @(seconds));
}

void CASetAutoCycle(BOOL enabled) { CAStorePreference(@"autoCycle", @(enabled)); }

void CASetStatusColor(NSString *state, NSColor *color) {
    if (!CADefaultColors()[state]) return;
    NSColor *rgb = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (rgb) CAStorePreference([@"color." stringByAppendingString:state],
                               @[@(rgb.redComponent), @(rgb.greenComponent), @(rgb.blueComponent)]);
}

void CAResetPreferences(void) {
    NSUserDefaults *defaults = CAWidgetDefaults();
    for (NSString *key in @[@"pollInterval", @"cycleInterval", @"autoCycle"]) [defaults removeObjectForKey:key];
    for (NSString *state in CADefaultColors()) [defaults removeObjectForKey:[@"color." stringByAppendingString:state]];
    CANotifyPreferenceChange();
}
