#import "../../src-tauri/src/mouse/drawing.m"
#include <assert.h>

static NSArray *point(CGFloat x, CGFloat y) {
    return @[@(x), @(y)];
}

int main(void) {
    @autoreleasepool {
        NSArray *start = point(0, 0);
        NSArray *downRight = @[start, point(0, 50), point(50, 50)];
        NSArray *diagonal = @[start, point(1, 1)];
        NSArray *down = @[start, point(0, 1)];

        // All eight directions are distinct, even across monitor boundaries.
        for (int i = 0; i < 8; i++) {
            CGFloat angle = M_PI_4 * i;
            NSArray *stroke = @[point(-500, 90), point(-500 + cos(angle) * 300, 90 + sin(angle) * 300)];
            for (int j = 0; j < 8; j++) {
                NSArray *candidate = @[start, point(cos(M_PI_4 * j), sin(M_PI_4 * j))];
                assert((DKMouseDistance(stroke, candidate) <= 1) == (i == j));
            }
        }
        // Different lengths and speeds, jitter, a rounded corner and repeated samples.
        NSArray *drawn = @[point(4, 7), point(3, 10), point(3, 10), point(4, 100),
                           point(9, 110), point(50, 112)];
        assert(DKMouseDistance(drawn, downRight) <= 1);
        assert(DKMouseDistance(drawn, down) > 1);
        assert(DKMouseDistance(drawn, diagonal) > 1);
        assert(DKMouseDistance(diagonal, downRight) > 1);
        assert(DKMouseDistance(downRight, @[start, point(1, 0), point(1, 1)]) > 1);
        NSArray *returning = @[start, point(0, 80), point(0, 60), point(0, 18)];
        assert(DKMouseDistance(returning, @[start, point(0, 20), start]) <= 1);
        assert(DKMouseDistance(returning, down) > 1);

        NSArray *letterZ = @[start, point(10, 0), point(0, 10), point(10, 10)];
        NSArray *userZ = @[point(-80, 120), point(-32, 122), point(20, 122), point(-76, 226), point(21, 223)];
        assert(DKMouseDistance(userZ, letterZ) <= 1);
        assert(DKMouseDistance(userZ, letterZ.reverseObjectEnumerator.allObjects) > 1);
        assert(DKMouseDistance(userZ, diagonal) > 1);
        // Similar centroids, but reversing along the top and bottom edges
        // makes this an I, not a Z.
        NSArray *letterI = @[start, point(6, 0), point(3, 0), point(3, 10), point(0, 10), point(6, 10)];
        assert(DKMouseDistance(letterI, @[start, point(8, 0), point(0, 10), point(8, 10)]) > 1);
        assert(DKMouseDistance(@[], letterZ) > 1);
        assert(DKMouseDistance(@[start], letterZ) > 1);
        assert(DKMouseDistance(@[start, start], down) > 1);
    }
}
