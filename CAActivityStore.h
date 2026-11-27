#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CAActivityStore : NSObject

/// Returns current desktop turns, unanswered native async forms within those
/// turns, and up to two recently completed top-level chats when fewer than two
/// turns are active. Historical questions are not scanned.
/// Activity dictionaries contain thread, turn, state, and observed keys, with
/// an optional display label. A nil result means the local metadata store is
/// unavailable or unsupported; an empty array means no activity was found.
+ (nullable NSArray<NSDictionary<NSString *, id> *> *)activitiesAtHome:(NSURL *)codexHome
                                                             launchDate:(NSDate *)launchDate;

@end

NS_ASSUME_NONNULL_END
