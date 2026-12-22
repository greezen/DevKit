#import "mouse.h"

enum { Intervals = 32 };

static CGPoint pathPoint(NSArray *pair) {
    return CGPointMake([pair[0] doubleValue], [pair[1] doubleValue]);
}

static CGFloat distanceBetween(CGPoint a, CGPoint b) {
    return hypot(a.x - b.x, a.y - b.y);
}

static CGPoint interpolate(CGPoint a, CGPoint b, CGFloat fraction) {
    return CGPointMake(a.x + (b.x - a.x) * fraction, a.y + (b.y - a.y) * fraction);
}

// Equalize the lengths of two straight strokes at a clear turn. A short second
// stroke should still distinguish "down then right" from a straight drag.
static void balanceTurn(CGPoint *p, CGFloat length) {
    int corner = 0;
    CGFloat bend = 0;
    CGPoint start = p[0], end = p[Intervals];
    for (int i = 1; i < Intervals; i++) {
        CGFloat error = distanceBetween(p[i], interpolate(start, end, (CGFloat)i / Intervals));
        if (error > bend) {
            corner = i;
            bend = error;
        }
    }
    if (bend < length * 0.1 || corner < 6 || corner > Intervals - 6) return;

    CGPoint turn = p[corner];
    for (int i = 1; i < Intervals; i++) {
        CGPoint line = i < corner ? interpolate(start, turn, (CGFloat)i / corner)
                                  : interpolate(turn, end, (CGFloat)(i - corner) / (Intervals - corner));
        if (distanceBetween(p[i], line) > length * 0.07) return; // Curves and letters.
    }
    start = interpolate(turn, start, (CGFloat)Intervals / (2 * corner));
    end = interpolate(turn, end, (CGFloat)Intervals / (2 * (Intervals - corner)));
    for (int i = 0; i <= Intervals / 2; i++) {
        p[i] = interpolate(start, turn, (CGFloat)(2 * i) / Intervals);
        p[Intervals - i] = interpolate(end, turn, (CGFloat)(2 * i) / Intervals);
    }
}

// Sample by distance traveled, independent of drag speed and event frequency.
static BOOL samplePath(NSArray *path, CGPoint *p) {
    if (path.count < 2) return NO;
    CGFloat length = 0;
    CGPoint previous = pathPoint(path.firstObject);
    for (NSUInteger i = 1; i < path.count; i++) {
        CGPoint next = pathPoint(path[i]);
        length += distanceBetween(previous, next);
        previous = next;
    }
    if (!isfinite(length) || length <= 0) return NO;

    p[Intervals] = previous;
    p[0] = previous = pathPoint(path.firstObject);
    int sample = 1;
    CGFloat traveled = 0;
    for (NSUInteger i = 1; i < path.count; i++) {
        CGPoint next = pathPoint(path[i]);
        CGFloat segment = distanceBetween(previous, next);
        if (segment == 0) continue;
        while (sample < Intervals && length * sample / Intervals <= traveled + segment) {
            p[sample] = interpolate(previous, next, (length * sample / Intervals - traveled) / segment);
            sample++;
        }
        traveled += segment;
        previous = next;
    }
    if (sample != Intervals) return NO;
    balanceTurn(p, length);
    CGPoint center = CGPointZero;
    for (int i = 0; i <= Intervals; i++) {
        center.x += p[i].x / (Intervals + 1);
        center.y += p[i].y / (Intervals + 1);
    }
    for (int i = 0; i <= Intervals; i++) {
        p[i].x -= center.x;
        p[i].y -= center.y;
    }
    return YES;
}

// With span zero, compare locations. With a positive span, compare the
// direction of movement across each small group of consecutive samples.
static CGFloat similarity(const CGPoint *left, const CGPoint *right, int span) {
    CGFloat dot = 0, aa = 0, bb = 0;
    for (int i = span; i <= Intervals; i++) {
        CGPoint x = left[i], y = right[i];
        if (span) {
            x.x -= left[i - span].x;
            x.y -= left[i - span].y;
            y.x -= right[i - span].x;
            y.y -= right[i - span].y;
        }
        dot += x.x * y.x + x.y * y.y;
        aa += x.x * x.x + x.y * x.y;
        bb += y.x * y.x + y.y * y.y;
    }
    return aa > 0 && bb > 0 ? dot / sqrt(aa * bb) : -1;
}

CGFloat DKMouseDistance(NSArray *a, NSArray *b) {
    CGPoint left[Intervals + 1], right[Intervals + 1];
    if (!samplePath(a, left) || !samplePath(b, right)) return INFINITY;

    // Average the two squared distances. Straight drags meet halfway between
    // the eight compass rays, at a chord length of 2 sin(π/16) on a unit circle.
    CGFloat position = similarity(left, right, 0);
    CGFloat direction = similarity(left, right, 4);
    return sqrt(MAX(0, 2 - position - direction)) / (2 * sin(M_PI / 16));
}
