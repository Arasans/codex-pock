#import "../CAStatusSource.m"
#import <assert.h>

NSNotificationName const CAPreferencesDidChangeNotification = @"CAPreferencesDidChangeNotification";
static NSInteger pollSeconds = 5;
static NSInteger cycleSeconds = 1;
static BOOL cycleEnabled = YES;
NSInteger CAPollInterval(void) { return pollSeconds; }
NSInteger CACycleInterval(void) { return cycleSeconds; }
BOOL CAAutoCycle(void) { return cycleEnabled; }

int main(void) {
    @autoreleasepool {
        CAStatusSource *source = [[CAStatusSource alloc] initWithUpdate:^(NSString *state) {}];
        [source preferencesChanged];
        assert(source.pollInterval == 5 && source.cycleInterval == 1 && source.autoCycle);

        source.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(source.timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        dispatch_resume(source.timer);
        NSDictionary *a = @{ @"thread":@"20000000-0000-4000-8000-000000000001", @"state":@"working", @"priority":@0, @"observed":@1 };
        NSDictionary *b = @{ @"thread":@"20000000-0000-4000-8000-000000000002", @"state":@"working", @"priority":@0, @"observed":@2 };
        [source acceptRows:@[a, b] fallback:@"idle"];
        dispatch_source_t initialCycleTimer = source.cycleTimer;
        assert(initialCycleTimer);

        [source preferencesChanged]; // A color-only notification has unchanged effective timer values.
        assert(source.cycleTimer == initialCycleTimer && source.pollInterval == 5);
        NSString *displayed = source.targetThread;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
        while ([source.targetThread isEqual:displayed] && deadline.timeIntervalSinceNow > 0)
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        assert(![source.targetThread isEqual:displayed]); // The real timer advances without opening a chat.
        pollSeconds = 10; // An unrelated preference edit keeps the current dwell timer.
        [source preferencesChanged];
        assert(source.pollInterval == 10 && source.cycleTimer == initialCycleTimer);

        NSString *first = source.targetThread;
        [source cycleBy:1]; // Same transition used by the timed event.
        assert(![source.targetThread isEqual:first]);
        NSString *cycledSelection = source.targetThread;
        [source acceptRows:@[b, a] fallback:@"idle"];
        assert([source.targetThread isEqual:cycledSelection]);

        cycleEnabled = NO;
        [source preferencesChanged];
        assert(!source.cycleTimer);
        NSString *manualSelection = source.targetThread;
        [source acceptRows:@[a, b] fallback:@"idle"];
        assert([source.targetThread isEqual:manualSelection]);

        cycleEnabled = YES;
        [source preferencesChanged];
        [source acceptRows:@[a] fallback:@"idle"];
        assert(!source.cycleTimer);
        [source stop];
        assert(!source.timer && !source.cycleTimer);
        puts("OK: preference refresh, timer configuration, poll selection stability, disabled and single-chat behavior");
    }
}
