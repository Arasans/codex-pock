#import "CAStatusSource.h"
#import "CAActivityStore.h"
#import <AppKit/AppKit.h>

// Only match request markers to the exact turn reported by the running desktop app.
static NSDictionary *currentStatus(NSArray<NSDictionary *> *activities, NSURL *requests) {
    if (!activities) return @{@"state": @"unknown"};
    NSDictionary *best = @{@"state": @"ready"};
    NSInteger bestPriority = 0;
    double newest = 0;
    for (NSDictionary *activity in activities) {
        NSString *thread = activity[@"thread"];
        if (![[NSUUID alloc] initWithUUIDString:thread]) continue;
        NSString *state = activity[@"state"];
        if (![state isEqual:@"working"] && ![state isEqual:@"question"]) continue;
        double observed = [activity[@"observed"] doubleValue];
        NSURL *marker = [requests URLByAppendingPathComponent:
                         [thread.lowercaseString stringByAppendingPathExtension:@"json"]];
        NSData *data = [NSData dataWithContentsOfURL:marker];
        NSDictionary *record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if ([record isKindOfClass:NSDictionary.class] && [activity[@"turn"] length] &&
            [record[@"turn"] isEqual:activity[@"turn"]]) {
            NSArray *permissions = record[@"permissions"];
            NSArray *questions = record[@"questions"];
            if ([permissions isKindOfClass:NSArray.class] && permissions.count) state = @"permission";
            else if ([questions isKindOfClass:NSArray.class] && questions.count) state = @"question";
            if ([record[@"updatedAt"] isKindOfClass:NSNumber.class])
                observed = MAX(observed, [record[@"updatedAt"] doubleValue]);
        }
        NSInteger priority = [state isEqual:@"permission"] ? 3 : ([state isEqual:@"question"] ? 2 : 1);
        BOOL sameTime = priority == bestPriority && observed == newest;
        if (priority > bestPriority || (priority == bestPriority && observed > newest) ||
            (sameTime && [thread compare:best[@"thread"]] == NSOrderedDescending)) {
            best = @{@"state": state, @"thread": thread};
            bestPriority = priority;
            newest = observed;
        }
    }
    return best;
}

@interface CAStatusSource ()
@property (nonatomic, copy) void (^update)(NSString *);
@property (nonatomic, copy) NSString *targetThread;
@property (nonatomic, copy) NSString *lastState;
@property (nonatomic, strong) dispatch_source_t timer;
@property (nonatomic) NSUInteger generation;
@end

@implementation CAStatusSource
- (instancetype)initWithUpdate:(void (^)(NSString *))update {
    self = [super init];
    if (self) _update = [update copy];
    return self;
}

- (void)start {
    if (self.timer) return;
    NSUInteger generation = ++_generation;
    NSString *path = NSProcessInfo.processInfo.environment[@"CODEX_HOME"];
    NSURL *home = [path isAbsolutePath] ? [NSURL fileURLWithPath:path isDirectory:YES] :
        [NSFileManager.defaultManager.homeDirectoryForCurrentUser URLByAppendingPathComponent:@".codex"];
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    NSURL *requests = [support URLByAppendingPathComponent:@"CodexPock/requests"];
    dispatch_queue_t queue = dispatch_queue_create("local.arasans.pock.codex.status", DISPATCH_QUEUE_SERIAL);
    self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(self.timer, DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC, 200 * NSEC_PER_MSEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(self.timer, ^{
        @autoreleasepool {
            NSRunningApplication *app = [NSRunningApplication
                runningApplicationsWithBundleIdentifier:@"com.openai.codex"].firstObject;
            NSDictionary *status = @{@"state": @"offline"};
            if (app) {
                NSDate *launch = app.launchDate;
                status = launch ? currentStatus([CAActivityStore activitiesAtHome:home launchDate:launch], requests)
                                : @{@"state": @"unknown"};
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                CAStatusSource *source = weakSelf;
                if (!source || source.generation != generation) return;
                source.targetThread = status[@"thread"];
                if (![source.lastState isEqual:status[@"state"]]) {
                    source.lastState = status[@"state"];
                    source.update(source.lastState);
                }
            });
        }
    });
    dispatch_resume(self.timer);
}

- (void)stop {
    ++_generation;
    if (self.timer) dispatch_source_cancel(self.timer);
    self.timer = nil;
    self.lastState = nil;
    self.targetThread = nil;
}

- (void)dealloc {
    if (_timer) dispatch_source_cancel(_timer);
}
@end
