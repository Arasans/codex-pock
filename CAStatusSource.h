#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface CAStatusSource : NSObject
@property (nonatomic, readonly, nullable) NSString *targetThread;
- (instancetype)initWithUpdate:(void (^)(NSString *state))update;
- (void)start;
- (void)stop;
@end
NS_ASSUME_NONNULL_END
