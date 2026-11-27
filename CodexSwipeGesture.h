#import <Foundation/Foundation.h>

// Six points separates a swipe from normal tap drift on the 30-point-high Touch Bar.
static inline NSInteger CodexSwipeDelta(CGFloat horizontalTravel, CGFloat verticalTravel, BOOL isFlipped) {
    CGFloat horizontal = fabs(horizontalTravel);
    CGFloat vertical = fabs(verticalTravel);
    if (MAX(horizontal, vertical) < 6.0 || horizontal == vertical) return 0;
    if (horizontal > vertical) return horizontalTravel < 0.0 ? 1 : -1;
    CGFloat visualVertical = isFlipped ? -verticalTravel : verticalTravel;
    return visualVertical > 0.0 ? 1 : -1;
}

typedef struct {
    NSPoint start;
    NSPoint peak;
    BOOL active;
} CodexTouchGesture;

typedef NS_ENUM(NSInteger, CodexTouchGestureResult) {
    CodexTouchGestureIgnored,
    CodexTouchGestureTap,
    CodexTouchGestureSwipe
};

static inline void CodexTouchGestureBegin(CodexTouchGesture *gesture, NSPoint point) {
    gesture->start = point;
    gesture->peak = NSZeroPoint;
    gesture->active = YES;
}

static inline void CodexTouchGestureMove(CodexTouchGesture *gesture, NSPoint point) {
    if (!gesture->active) return;
    CGFloat dx = point.x - gesture->start.x;
    CGFloat dy = point.y - gesture->start.y;
    if (fabs(dx) > fabs(gesture->peak.x)) gesture->peak.x = dx;
    if (fabs(dy) > fabs(gesture->peak.y)) gesture->peak.y = dy;
}

static inline CodexTouchGestureResult CodexTouchGestureEnd(CodexTouchGesture *gesture, NSPoint point, BOOL isFlipped, NSInteger *delta) {
    if (!gesture->active) return CodexTouchGestureIgnored;
    CodexTouchGestureMove(gesture, point);
    gesture->active = NO;
    *delta = CodexSwipeDelta(gesture->peak.x, gesture->peak.y, isFlipped);
    if (*delta != 0) return CodexTouchGestureSwipe;
    return MAX(fabs(gesture->peak.x), fabs(gesture->peak.y)) < 6.0 ? CodexTouchGestureTap : CodexTouchGestureIgnored;
}

static inline void CodexTouchGestureCancel(CodexTouchGesture *gesture) {
    gesture->active = NO;
}
