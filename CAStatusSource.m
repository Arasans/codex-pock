#import "CAStatusSource.h"
#import "CAActivityStore.h"
#import "CAApprovalRouting.h"
#import "CAPreferences.h"
#import <AppKit/AppKit.h>

typedef NS_ENUM(NSUInteger, CARequestPresence) {
    CANoRequest, CAToolRequest, CAManualRequest
};

static CARequestPresence trackedRequests(id entries, BOOL currentFormat) {
    CARequestPresence result = CANoRequest;
    if (![entries isKindOfClass:NSArray.class]) return result;
    for (NSString *entry in entries) {
        if (![entry isKindOfClass:NSString.class]) continue;
        BOOL manual = currentFormat && [entry hasPrefix:@"manual:"];
        NSString *key = manual ? [entry substringFromIndex:7] : entry;
        if (([key hasPrefix:@"id:"] && key.length > 3) ||
            (currentFormat && [key hasPrefix:@"sha256:"] && key.length == 71)) {
            if (manual) return CAManualRequest;
            result = CAToolRequest;
        }
    }
    return result;
}

static void removeResolvedPermissionIDs(NSMutableArray *permissions, BOOL currentFormat,
                                        NSString *codexHomePath, NSString *thread, NSString *turn) {
    if (!permissions.count || !codexHomePath.length) return;
    NSMutableArray *ids = [NSMutableArray array];
    for (id entry in permissions) {
        if (![entry isKindOfClass:NSString.class]) continue;
        NSString *key = currentFormat && [entry hasPrefix:@"manual:"] ? [entry substringFromIndex:7] : entry;
        if ([key hasPrefix:@"id:"] && key.length > 3) [ids addObject:[key substringFromIndex:3]];
    }
    if (!ids.count) return;
    sqlite3 *db = NULL;
    NSString *path = [codexHomePath stringByAppendingPathComponent:@"thread_history_1.sqlite"];
    if (sqlite3_open_v2(path.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL) == SQLITE_OK) {
        sqlite3_busy_timeout(db, 100);
        // A command can exist before approval. A live process or terminal tool status resolves that request.
        const char *sql =
            "SELECT item_id FROM thread_items WHERE thread_id=?1 AND turn_id=?2 "
            "AND item_id IN (SELECT value FROM json_each(?3)) "
            "AND item_type IN ('commandExecution','fileChange','mcpToolCall') "
            "AND (json_extract(item_json,'$.status') IN ('completed','failed') "
            "OR (item_type IN ('commandExecution','fileChange') AND json_extract(item_json,'$.status')='declined') "
            "OR (item_type='commandExecution' AND json_extract(item_json,'$.status')='inProgress' "
            "AND json_type(item_json,'$.processId')='text' AND length(json_extract(item_json,'$.processId'))>0))";
        sqlite3_stmt *statement = NULL;
        if (sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK) {
            NSData *json = [NSJSONSerialization dataWithJSONObject:ids options:0 error:NULL];
            sqlite3_bind_text(statement, 1, thread.UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(statement, 2, turn.UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(statement, 3, json.bytes, (int)json.length, SQLITE_TRANSIENT);
            while (sqlite3_step(statement) == SQLITE_ROW) {
                NSString *identifier = [NSString stringWithUTF8String:(const char *)sqlite3_column_text(statement, 0)];
                [permissions removeObject:[@"id:" stringByAppendingString:identifier]];
                if (currentFormat) [permissions removeObject:[@"manual:id:" stringByAppendingString:identifier]];
            }
        }
        sqlite3_finalize(statement);
    }
    sqlite3_close(db);
}

// A human request can precede the turn index. Verify the latest lifecycle event in this chat's rollout.
static BOOL CAUnindexedManualTurnIsActive(NSURL *home, NSString *thread, NSString *turn) {
    NSString *path = CAApprovalRolloutPath(home.path, thread);
    __block BOOL active = NO;
    CAReadRolloutLines(path, -1, ^BOOL(const uint8_t *line, NSUInteger length) {
        if (!memmem(line, length, "\"task_started\"", sizeof("\"task_started\"") - 1) &&
            !memmem(line, length, "\"task_complete\"", sizeof("\"task_complete\"") - 1) &&
            !memmem(line, length, "\"turn_aborted\"", sizeof("\"turn_aborted\"") - 1)) return NO;
        id record = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:length] options:0 error:NULL];
        if (![record isKindOfClass:NSDictionary.class] || ![record[@"type"] isEqual:@"event_msg"]) return NO;
        id payload = record[@"payload"];
        if (![payload isKindOfClass:NSDictionary.class]) return NO;
        if ([payload[@"type"] isEqual:@"task_started"]) active = [payload[@"turn_id"] isEqual:turn];
        else if (([payload[@"type"] isEqual:@"task_complete"] || [payload[@"type"] isEqual:@"turn_aborted"]) &&
                 (!payload[@"turn_id"] || [payload[@"turn_id"] isEqual:turn])) active = NO;
        return NO;
    });
    return active;
}

// A v1 random fallback could never identify a particular completed tool call.
static NSArray<NSDictionary *> *sessionRows(NSArray<NSDictionary *> *activities, NSURL *requests, NSURL *codexHome) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *activity in activities) {
        NSString *thread = activity[@"thread"];
        if (![[NSUUID alloc] initWithUUIDString:thread]) continue;
        NSString *state = activity[@"state"];
        BOOL unread = [state isEqual:@"ready"];
        if (!unread && ![state isEqual:@"working"] && ![state isEqual:@"question"]) continue;
        double observed = [activity[@"observed"] doubleValue];
        NSURL *marker = [requests URLByAppendingPathComponent:
                         [thread.lowercaseString stringByAppendingPathExtension:@"json"]];
        NSData *data = unread ? nil : [NSData dataWithContentsOfURL:marker];
        NSDictionary *record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![record isKindOfClass:NSDictionary.class]) record = nil;
        BOOL currentFormat = [record[@"schemaVersion"] isEqual:@2];
        NSString *turn = [record[@"turn"] isKindOfClass:NSString.class] ? record[@"turn"] : nil;
        BOOL currentTurn = turn.length && [activity[@"turn"] isEqual:turn];
        if (!currentTurn && turn.length && ![activity[@"turn"] length] && codexHome.isFileURL &&
            trackedRequests(record[@"permissions"], currentFormat) == CAManualRequest)
            currentTurn = CAUnindexedManualTurnIsActive(codexHome, thread, turn);
        if (currentTurn) {
            NSMutableArray *permissions = [record[@"permissions"] isKindOfClass:NSArray.class] ?
                [record[@"permissions"] mutableCopy] : [NSMutableArray array];
            removeResolvedPermissionIDs(permissions, currentFormat, codexHome.path, thread, turn);
            CARequestPresence permission = trackedRequests(permissions, currentFormat);
            if (permission == CAManualRequest || (permission == CAToolRequest &&
                [CAApprovalTurnReviewer(codexHome.path, thread, turn, nil) isEqual:@"user"])) state = @"permission";
            else if (trackedRequests(record[@"questions"], currentFormat) != CANoRequest) state = @"question";
            if ([record[@"updatedAt"] isKindOfClass:NSNumber.class])
                observed = MAX(observed, [record[@"updatedAt"] doubleValue]);
        }
        if ([state isEqual:@"working"] && [activity[@"autoReview"] boolValue]) state = @"reviewing";
        NSInteger priority = unread ? -1 : 0;
        if ([state isEqual:@"reviewing"]) priority = 1;
        if ([state isEqual:@"question"]) priority = 2;
        if ([state isEqual:@"permission"]) priority = 3;
        [rows addObject:@{@"thread": thread, @"label": activity[@"label"] ?: @"",
                          @"state": state, @"priority": @(priority), @"observed": @(observed)}];
    }
    [rows sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL aUnread = [a[@"state"] isEqual:@"ready"], bUnread = [b[@"state"] isEqual:@"ready"];
        if (aUnread != bUnread) return aUnread ? NSOrderedDescending : NSOrderedAscending;
        if (aUnread) {
            NSComparisonResult recency = [b[@"observed"] compare:a[@"observed"]];
            if (recency != NSOrderedSame) return recency;
        }
        return [a[@"thread"] compare:b[@"thread"]];
    }];
    return rows;
}

@interface CAStatusSource ()
@property (nonatomic, copy) void (^update)(NSString *);
@property (nonatomic, copy) NSArray<NSDictionary *> *sessions;
@property (nonatomic, copy) NSString *pinnedThread;
@property (nonatomic, copy) NSArray *lastPresentation;
@property (nonatomic) NSUInteger selectedIndex;
@property (nonatomic, strong) dispatch_source_t timer;
@property (nonatomic, strong) dispatch_source_t cycleTimer;
@property (nonatomic, strong) id preferencesObserver;
@property (nonatomic) NSInteger pollInterval;
@property (nonatomic) NSInteger cycleInterval;
@property (nonatomic) BOOL autoCycle;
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
        if ([row[@"priority"] integerValue] >= 2 && ![row[@"thread"] isEqual:self.targetThread]) ++count;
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
    if ([self shouldCycle] != (self.cycleTimer != nil)) [self restartCycleTimer];
}

- (void)cycleBy:(NSInteger)delta {
    NSInteger count = (NSInteger)self.sessionCount;
    if (count <= 1 || delta == 0) return;
    self.selectedIndex = ((NSInteger)self.selectedIndex + delta % count + count) % count;
    self.pinnedThread = self.targetThread;
    [self publishWithFallback:@"idle"];
    [self restartCycleTimer];
}

- (BOOL)shouldCycle {
    return self.timer && self.autoCycle && self.sessionCount > 1;
}

- (void)restartCycleTimer {
    if (![self shouldCycle]) {
        if (self.cycleTimer) dispatch_source_cancel(self.cycleTimer);
        self.cycleTimer = nil;
        return;
    }
    if (!self.cycleTimer) {
        self.cycleTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(self.cycleTimer, ^{ [weakSelf cycleBy:1]; });
        dispatch_resume(self.cycleTimer);
    }
    // A swipe or a timed advance starts a full dwell period on the new chat.
    dispatch_source_set_timer(self.cycleTimer, dispatch_time(DISPATCH_TIME_NOW, self.cycleInterval * NSEC_PER_SEC),
                              DISPATCH_TIME_FOREVER, 100 * NSEC_PER_MSEC);
}

- (void)preferencesChanged {
    NSInteger pollInterval = MAX(1, CAPollInterval());
    NSInteger cycleInterval = MAX(1, CACycleInterval());
    BOOL autoCycle = CAAutoCycle();
    if (pollInterval != self.pollInterval) {
        self.pollInterval = pollInterval;
        if (self.timer) dispatch_source_set_timer(self.timer, dispatch_time(DISPATCH_TIME_NOW, pollInterval * NSEC_PER_SEC),
                                                 pollInterval * NSEC_PER_SEC, 200 * NSEC_PER_MSEC);
    }
    if (cycleInterval != self.cycleInterval || autoCycle != self.autoCycle) {
        self.cycleInterval = cycleInterval;
        self.autoCycle = autoCycle;
        [self restartCycleTimer];
    }
}

- (void)start {
    if (self.timer) return;
    __weak typeof(self) weakSelf = self;
    self.preferencesObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:CAPreferencesDidChangeNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *note) { [weakSelf preferencesChanged]; }];
    [self preferencesChanged];
    NSUInteger generation = ++_generation;
    NSString *path = NSProcessInfo.processInfo.environment[@"CODEX_HOME"];
    NSURL *home = [path isAbsolutePath] ? [NSURL fileURLWithPath:path isDirectory:YES] :
        [NSFileManager.defaultManager.homeDirectoryForCurrentUser URLByAppendingPathComponent:@".codex"];
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    NSURL *requests = [support URLByAppendingPathComponent:@"CodexPock/requests"];
    dispatch_queue_t queue = dispatch_queue_create("local.arasans.pock.codex.status", DISPATCH_QUEUE_SERIAL);
    self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(self.timer, DISPATCH_TIME_NOW, self.pollInterval * NSEC_PER_SEC, 200 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(self.timer, ^{
        @autoreleasepool {
            NSRunningApplication *app = [NSRunningApplication
                runningApplicationsWithBundleIdentifier:@"com.openai.codex"].firstObject;
            NSArray *activities = app.launchDate ?
                [CAActivityStore activitiesAtHome:home launchDate:app.launchDate] : nil;
            NSString *fallback = !app ? @"offline" : (activities ? @"idle" : @"unknown");
            NSArray *rows = sessionRows(activities, requests, home);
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
    if (self.cycleTimer) dispatch_source_cancel(self.cycleTimer);
    self.cycleTimer = nil;
    if (self.preferencesObserver) [NSNotificationCenter.defaultCenter removeObserver:self.preferencesObserver];
    self.preferencesObserver = nil;
    self.lastPresentation = nil;
    self.sessions = nil;
    self.pinnedThread = nil;
    self.selectedIndex = 0;
}

- (void)dealloc {
    if (_timer) dispatch_source_cancel(_timer);
    if (_cycleTimer) dispatch_source_cancel(_cycleTimer);
    if (_preferencesObserver) [NSNotificationCenter.defaultCenter removeObserver:_preferencesObserver];
}
@end
