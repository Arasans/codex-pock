#import "../CodexSwipeGesture.h"
#import <assert.h>
#import <stdio.h>

int main(void) {
    @autoreleasepool {
        CodexTouchGesture gesture = {0};
        NSInteger delta = 0;
        CodexTouchGestureBegin(&gesture, NSMakePoint(20.0, 20.0));
        assert(CodexTouchGestureEnd(&gesture, NSMakePoint(23.0, 22.0), NO, &delta) == CodexTouchGestureTap);
        assert(delta == 0);

        CodexTouchGestureBegin(&gesture, NSMakePoint(20.0, 20.0));
        CodexTouchGestureMove(&gesture, NSMakePoint(5.0, 20.0));
        assert(CodexTouchGestureEnd(&gesture, NSMakePoint(22.0, 21.0), NO, &delta) == CodexTouchGestureSwipe);
        assert(delta == 1); // Left: next, even when release drifts back.

        CodexTouchGestureBegin(&gesture, NSMakePoint(20.0, 20.0));
        assert(CodexTouchGestureEnd(&gesture, NSMakePoint(30.0, 20.0), NO, &delta) == CodexTouchGestureSwipe);
        assert(delta == -1); // Right: previous.

        CodexTouchGestureBegin(&gesture, NSMakePoint(20.0, 20.0));
        assert(CodexTouchGestureEnd(&gesture, NSMakePoint(20.0, 30.0), NO, &delta) == CodexTouchGestureSwipe);
        assert(delta == 1);
        CodexTouchGestureBegin(&gesture, NSMakePoint(20.0, 20.0));
        assert(CodexTouchGestureEnd(&gesture, NSMakePoint(20.0, 30.0), YES, &delta) == CodexTouchGestureSwipe);
        assert(delta == -1);

        CodexTouchGestureBegin(&gesture, NSMakePoint(0.0, 0.0));
        CodexTouchGestureMove(&gesture, NSMakePoint(8.0, 8.0));
        assert(CodexTouchGestureEnd(&gesture, NSMakePoint(8.0, 8.0), NO, &delta) == CodexTouchGestureIgnored);
        assert(delta == 0);

        CodexTouchGestureBegin(&gesture, NSMakePoint(0.0, 0.0));
        CodexTouchGestureMove(&gesture, NSMakePoint(-12.0, 0.0));
        assert(CodexTouchGestureEnd(&gesture, NSMakePoint(-12.0, 0.0), NO, &delta) == CodexTouchGestureSwipe);
        assert(delta == 1); // An unambiguous off-edge cancellation can navigate, never tap.

        CodexTouchGestureBegin(&gesture, NSMakePoint(0.0, 0.0));
        CodexTouchGestureCancel(&gesture);
        assert(CodexTouchGestureEnd(&gesture, NSMakePoint(30.0, 0.0), NO, &delta) == CodexTouchGestureIgnored);
        puts("OK: raw responder tap/swipe state, peak displacement, off-edge release, cancellation");
    }
}
