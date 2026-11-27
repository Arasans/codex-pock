#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CAActivityStore : NSObject

/// Returns live desktop turns and unarchived local chats in the sidebar’s unread list.
/// Activity dictionaries contain thread, state, and observed keys, a turn ID for live turns, and
/// an optional display label. A nil result means the local metadata store is
/// unavailable or unsupported; an empty array means no activity was found.
+ (nullable NSArray<NSDictionary<NSString *, id> *> *)activitiesAtHome:(NSURL *)codexHome
                                                             launchDate:(NSDate *)launchDate;

@end

NS_ASSUME_NONNULL_END
