#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CAActivityStore : NSObject

/// Returns live desktop turns and unarchived local chats in the sidebar’s unread list.
/// Activity dictionaries contain thread, state, and observed keys, a turn ID for live turns, an
/// optional display label, and an optional autoReview boolean for an active Guardian review.
/// Returns nil when the local store is unavailable or unsupported, or an empty array when no chats qualify.
+ (nullable NSArray<NSDictionary<NSString *, id> *> *)activitiesAtHome:(NSURL *)codexHome
                                                             launchDate:(NSDate *)launchDate;

@end

NS_ASSUME_NONNULL_END
