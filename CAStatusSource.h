#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface CAStatusSource : NSObject
@property (nonatomic, readonly, nullable) NSString *targetThread;
@property (nonatomic, readonly, nullable) NSString *sessionLabel;
@property (nonatomic, readonly) NSUInteger sessionCount;
@property (nonatomic, readonly) NSUInteger selectedIndex;
@property (nonatomic, readonly) NSUInteger attentionCount;
- (void)cycleBy:(NSInteger)delta;
- (instancetype)initWithUpdate:(void (^)(NSString *state))update;
- (void)start;
- (void)stop;
@end
NS_ASSUME_NONNULL_END
