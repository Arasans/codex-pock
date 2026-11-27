#import "../CodexAgentWidget.m"
#import <assert.h>
#import <objc/runtime.h>
#import <stdio.h>

@interface MockTouch : NSTouch
@property (nonatomic, copy) NSString *mockIdentity;
@property (nonatomic) NSPoint mockLocation;
@property (nonatomic) NSTouchPhase mockPhase;
@property (nonatomic) NSTouchType mockType;
@end

@implementation MockTouch
- (id)identity { return self.mockIdentity; }
- (NSPoint)locationInView:(NSView *)view { (void)view; return self.mockLocation; }
- (NSTouchType)type { return self.mockType; }
- (NSTouchPhase)phase { return self.mockPhase; }
@end

@interface MockEvent : NSEvent
@property (nonatomic, copy) NSArray<MockTouch *> *mockTouches;
@end

@implementation MockEvent
- (NSEventType)type { return NSEventTypeDirectTouch; }
- (NSSet<NSTouch *> *)touchesMatchingPhase:(NSTouchPhase)phase inView:(NSView *)view {
    (void)view;
    NSMutableSet *result = [NSMutableSet set];
    for (MockTouch *touch in self.mockTouches)
        if (phase == NSTouchPhaseAny || (touch.mockPhase & phase) != 0) [result addObject:touch];
    return result;
}
@end

@interface TestStatusButton : CodexStatusButton
@property (nonatomic) NSUInteger openedCount;
@property (nonatomic, copy) NSString *openedThread;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *cycles;
@end

@implementation TestStatusButton
- (void)openCodexForThread:(NSString *)thread { self.openedThread = thread; ++self.openedCount; }
- (void)cycleSessionBy:(NSInteger)delta { [self.cycles addObject:@(delta)]; }
@end

static void NoopSourceStart(id self, SEL selector) { (void)self; (void)selector; }

static MockTouch *Touch(NSString *identity, NSPoint point, NSTouchPhase phase) {
    MockTouch *touch = [MockTouch new];
    touch.mockIdentity = identity;
    touch.mockLocation = point;
    touch.mockPhase = phase;
    touch.mockType = NSTouchTypeDirect;
    return touch;
}

static MockEvent *Event(NSArray<MockTouch *> *touches) {
    MockEvent *event = [MockEvent new];
    event.mockTouches = touches;
    return event;
}

static void Begin(TestStatusButton *button, MockTouch *touch) {
    touch.mockPhase = NSTouchPhaseBegan;
    [button touchesBeganWithEvent:(NSEvent *)Event(@[touch])];
}

static void Move(TestStatusButton *button, MockTouch *touch, NSPoint point) {
    touch.mockLocation = point;
    touch.mockPhase = NSTouchPhaseMoved;
    [button touchesMovedWithEvent:(NSEvent *)Event(@[touch])];
}

static void End(TestStatusButton *button, MockTouch *touch, NSPoint point) {
    touch.mockLocation = point;
    touch.mockPhase = NSTouchPhaseEnded;
    [button touchesEndedWithEvent:(NSEvent *)Event(@[touch])];
}

int main(void) {
    @autoreleasepool {
        Method start = class_getInstanceMethod(CAStatusSource.class, @selector(start));
        method_setImplementation(start, (IMP)NoopSourceStart);
        [NSApplication sharedApplication];

        NSView *host = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 40)];
        TestStatusButton *button = [[TestStatusButton alloc] initWithFrame:NSMakeRect(0, 0, 150, 30)];
        button.cycles = [NSMutableArray array];
        [host addSubview:button];

        MockTouch *touch = Touch(@"one", NSMakePoint(30, 15), NSTouchPhaseBegan);
        [button.statusSource setValue:@[@{@"thread": @"first"}] forKey:@"sessions"];
        Begin(button, touch);
        [button.statusSource setValue:@[@{@"thread": @"second"}] forKey:@"sessions"];
        End(button, touch, NSMakePoint(32, 16));
        assert([button.openedThread isEqual:@"first"]);
        assert(button.openedCount == 1 && button.cycles.count == 0);

        touch = Touch(@"two", NSMakePoint(140, 15), NSTouchPhaseBegan);
        Begin(button, touch);
        Move(button, touch, NSMakePoint(120, 15));
        End(button, touch, NSMakePoint(155, 16)); // Release just beyond the button's right edge.
        assert(button.openedCount == 1 && button.cycles.count == 1 && button.cycles.lastObject.integerValue == 1);

        touch = Touch(@"three", NSMakePoint(30, 15), NSTouchPhaseBegan);
        Begin(button, touch);
        End(button, touch, NSMakePoint(42, 15));
        assert(button.openedCount == 1 && button.cycles.count == 2 && button.cycles.lastObject.integerValue == -1);

        touch = Touch(@"four", NSMakePoint(30, 15), NSTouchPhaseBegan);
        Begin(button, touch);
        Move(button, touch, NSMakePoint(10, 15));
        touch.mockPhase = NSTouchPhaseCancelled;
        [button touchesCancelledWithEvent:(NSEvent *)Event(@[touch])];
        assert(button.openedCount == 1 && button.cycles.count == 3 && button.cycles.lastObject.integerValue == 1);

        touch = Touch(@"five", NSMakePoint(30, 15), NSTouchPhaseBegan);
        Begin(button, touch);
        touch.mockPhase = NSTouchPhaseCancelled;
        [button touchesCancelledWithEvent:(NSEvent *)Event(@[touch])];
        assert(button.openedCount == 1 && button.cycles.count == 3);

        MockTouch *first = Touch(@"six", NSMakePoint(30, 15), NSTouchPhaseBegan);
        MockTouch *second = Touch(@"seven", NSMakePoint(30, 15), NSTouchPhaseBegan);
        [button touchesBeganWithEvent:(NSEvent *)Event(@[first, second])];
        assert(button.openedCount == 1 && button.cycles.count == 3);

        puts("OK: real NSButton responder methods; tap once; swipe/cancel cycle without opening");
    }
}
