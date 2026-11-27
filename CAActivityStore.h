#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CAActivityStore : NSObject

/// Returns only current desktop turns and unanswered native async forms within
/// those turns. Completed turns and historical questions are not scanned.
/// A nil result means the local metadata store is unavailable or unsupported;
/// an empty array means no activity was found.
+ (nullable NSArray<NSDictionary<NSString *, id> *> *)activitiesAtHome:(NSURL *)codexHome
                                                             launchDate:(NSDate *)launchDate;

@end

NS_ASSUME_NONNULL_END
