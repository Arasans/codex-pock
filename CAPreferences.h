#import <AppKit/AppKit.h>

extern NSNotificationName const CAPreferencesDidChangeNotification;
NSArray<NSNumber *> *CAPollIntervals(void);
NSArray<NSNumber *> *CACycleIntervals(void);
NSInteger CAPollInterval(void);
NSInteger CACycleInterval(void);
BOOL CAAutoCycle(void);
NSColor *CAStatusColor(NSString *state);
void CASetPollInterval(NSInteger seconds);
void CASetCycleInterval(NSInteger seconds);
void CASetAutoCycle(BOOL enabled);
void CASetStatusColor(NSString *state, NSColor *color);
void CAResetPreferences(void);
