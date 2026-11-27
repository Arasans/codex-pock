#import "CAStatusSource.h"
#import "CAActivityStore.h"
#import <AppKit/AppKit.h>

static BOOL hasTrackedRequests(id entries, BOOL currentFormat) {
    if (![entries isKindOfClass:NSArray.class]) return NO;
    for (id entry in entries) {
        if (![entry isKindOfClass:NSString.class]) continue;
        if (([entry hasPrefix:@"id:"] && [entry length] > 3) ||
            (currentFormat && [entry hasPrefix:@"sha256:"] && [entry length] == 71)) return YES;
    }
    return NO;
}

// A v1 random fallback could never identify a particular completed tool call.
static NSArray<NSDictionary *> *sessionRows(NSArray<NSDictionary *> *activities, NSURL *requests) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *activity in activities) {
        NSString *thread = activity[@"thread"];
        if (![[NSUUID alloc] initWithUUIDString:thread]) continue;
        NSString *state = activity[@"state"];
        BOOL finished = [state isEqual:@"ready"];
        if (!finished && ![state isEqual:@"working"] && ![state isEqual:@"question"]) continue;
        double observed = [activity[@"observed"] doubleValue];
        NSURL *marker = [requests URLByAppendingPathComponent:
                         [thread.lowercaseString stringByAppendingPathExtension:@"json"]];
        NSData *data = finished ? nil : [NSData dataWithContentsOfURL:marker];
        NSDictionary *record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if ([record isKindOfClass:NSDictionary.class] && [activity[@"turn"] length] &&
            [record[@"turn"] isEqual:activity[@"turn"]]) {
            BOOL currentFormat = [record[@"schemaVersion"] isEqual:@2];
            if (hasTrackedRequests(record[@"permissions"], currentFormat)) state = @"permission";
            else if (hasTrackedRequests(record[@"questions"], currentFormat)) state = @"question";
            if ([record[@"updatedAt"] isKindOfClass:NSNumber.class])
                observed = MAX(observed, [record[@"updatedAt"] doubleValue]);
        }
        NSInteger priority = finished ? -1 : 0;
        if ([state isEqual:@"question"]) priority = 1;
        if ([state isEqual:@"permission"]) priority = 2;
        [rows addObject:@{@"thread": thread, @"label": activity[@"label"] ?: @"",
                          @"state": state, @"priority": @(priority), @"observed": @(observed)}];
    }
    // Navigation follows creation order for UUIDv7 chat IDs, independent of changing status.
    [rows sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"thread" ascending:YES]]];
    return rows;
}

@interface CAStatusSource ()
@property (nonatomic, copy) void (^update)(NSString *);
@property (nonatomic, copy) NSArray<NSDictionary *> *sessions;
@property (nonatomic, copy) NSString *pinnedThread;
@property (nonatomic, copy) NSArray *lastPresentation;
@property (nonatomic) NSUInteger selectedIndex;
@property (nonatomic, strong) dispatch_source_t timer;
@property (nonatomic) NSUInteger generation;
@end

@implementation CAStatusSource
- (instancetype)initWithUpdate:(void (^)(NSString *))update {
    self = [super init];
    if (self) _update = [update copy];
    return self;
}

- (NSUInteger)sessionCount { return self.sessions.count; }
- (NSDictionary *)selection {
    return self.selectedIndex < self.sessionCount ? self.sessions[self.selectedIndex] : nil;
}
- (NSString *)targetThread { return self.selection[@"thread"]; }
- (NSString *)sessionLabel { return self.selection[@"label"]; }

- (NSUInteger)attentionCount {
    NSUInteger count = 0;
    for (NSDictionary *row in self.sessions)
        if ([row[@"priority"] integerValue] > 0 && ![row[@"thread"] isEqual:self.targetThread]) ++count;
    return count;
}

- (void)publishWithFallback:(NSString *)fallback {
    NSString *state = self.selection[@"state"] ?: fallback;
    NSArray *visible = @[state, self.targetThread ?: @"", self.sessionLabel ?: @"",
                         @(self.selectedIndex), @(self.sessionCount), @(self.attentionCount)];
    if (![self.lastPresentation isEqual:visible]) {
        self.lastPresentation = visible;
        self.update(state);
    }
}

- (void)acceptRows:(NSArray<NSDictionary *> *)rows fallback:(NSString *)fallback {
    self.sessions = rows;
    NSUInteger pin = self.pinnedThread ? [[rows valueForKey:@"thread"] indexOfObject:self.pinnedThread] : NSNotFound;
    if (pin != NSNotFound && pin < rows.count) {
        self.selectedIndex = pin;
    } else {
        if (![fallback isEqual:@"unknown"]) self.pinnedThread = nil;
        NSUInteger best = 0;
        for (NSUInteger i = 1; i < rows.count; ++i) {
            NSDictionary *row = rows[i], *leader = rows[best];
            NSComparisonResult rank = [row[@"priority"] compare:leader[@"priority"]];
            if (rank == NSOrderedDescending ||
                (rank == NSOrderedSame && [row[@"observed"] compare:leader[@"observed"]] != NSOrderedAscending))
                best = i;
        }
        self.selectedIndex = best;
    }
    [self publishWithFallback:fallback];
}

- (void)cycleBy:(NSInteger)delta {
    NSInteger count = (NSInteger)self.sessionCount;
    if (count <= 1 || delta == 0) return;
    self.selectedIndex = ((NSInteger)self.selectedIndex + delta % count + count) % count;
    self.pinnedThread = self.targetThread;
    [self publishWithFallback:@"ready"];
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
            NSArray *activities = app.launchDate ?
                [CAActivityStore activitiesAtHome:home launchDate:app.launchDate] : nil;
            NSString *fallback = !app ? @"offline" : (activities ? @"ready" : @"unknown");
            NSArray *rows = sessionRows(activities, requests);
            dispatch_async(dispatch_get_main_queue(), ^{
                CAStatusSource *source = weakSelf;
                if (!source || source.generation != generation) return;
                [source acceptRows:rows fallback:fallback];
            });
        }
    });
    dispatch_resume(self.timer);
}

- (void)stop {
    ++_generation;
    if (self.timer) dispatch_source_cancel(self.timer);
    self.timer = nil;
    self.lastPresentation = nil;
    self.sessions = nil;
    self.pinnedThread = nil;
    self.selectedIndex = 0;
}

- (void)dealloc {
    if (_timer) dispatch_source_cancel(_timer);
}
@end
