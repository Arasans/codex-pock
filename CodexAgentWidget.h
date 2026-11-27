#import <AppKit/AppKit.h>

@interface CodexAgentWidget : NSObject

+ (NSString *)identifier;
- (instancetype)init;
- (NSString *)customizationLabel;
- (NSView *)view;

@end
