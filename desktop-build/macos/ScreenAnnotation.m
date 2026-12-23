#import "ScreenAnnotation.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>

/* ============================================================
   屏幕批注（macOS）
   参考 MacPen 的原生覆盖层思路：
   · 一块覆盖所有屏幕的透明无边框窗口（.screenSaver 层级），负责画墨迹
   · 一个独立的悬浮工具栏面板（层级再高 1 级），批注与间歇期都常驻屏幕
   · 刚进入模式时处于穿透态（待批注），点任意画笔 / 橡皮自动开始批注
   · 「停止批注」/ Esc 结束会话并把黑板窗口放回来
   ============================================================ */

static const CGFloat kAnnoToolbarHeight = 52.0;
static const CGFloat kAnnoToolbarCorner = 26.0;
static const CGFloat kAnnoToolbarItemHeight = 38.0;
static const CGFloat kAnnoToolbarItemY = 7.0;

static const UInt32 kAnnoForwardedScrollMarker = 0x454E3130; /* 'EN10' */

static NSColor *EN10AnnoColor(uint32_t rgb, CGFloat alpha)
{
    return [NSColor colorWithSRGBRed:((rgb >> 16) & 0xFF) / 255.0
                               green:((rgb >> 8) & 0xFF) / 255.0
                                blue:(rgb & 0xFF) / 255.0
                               alpha:alpha];
}

static NSRect EN10AnnoVirtualScreenFrame(void)
{
    NSRect frame = NSZeroRect;
    BOOL hasFrame = NO;
    for (NSScreen *screen in NSScreen.screens) {
        if (!hasFrame) {
            frame = screen.frame;
            hasFrame = YES;
        } else {
            frame = NSUnionRect(frame, screen.frame);
        }
    }
    if (!hasFrame || NSIsEmptyRect(frame)) {
        frame = NSMakeRect(0, 0, 1440, 900);
    }
    return frame;
}

/* ========== 笔与墨迹 ========== */

@interface EN10AnnoPen : NSObject
@property (nonatomic, strong) NSColor *color;
@property (nonatomic, assign) CGFloat width;
@property (nonatomic, assign) CGFloat alpha;
- (EN10AnnoPen *)copyWithWidth:(CGFloat)width;
@end

@implementation EN10AnnoPen
+ (instancetype)penWithColor:(NSColor *)color width:(CGFloat)width alpha:(CGFloat)alpha
{
    EN10AnnoPen *pen = [[EN10AnnoPen alloc] init];
    pen.color = color;
    pen.width = width;
    pen.alpha = alpha;
    return pen;
}
- (EN10AnnoPen *)copyWithWidth:(CGFloat)width
{
    return [EN10AnnoPen penWithColor:self.color width:width alpha:self.alpha];
}
@end

static NSArray<EN10AnnoPen *> *EN10AnnoDefaultPalette(void)
{
    static NSArray<EN10AnnoPen *> *palette;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        palette = @[
            [EN10AnnoPen penWithColor:EN10AnnoColor(0xFF453A, 1.0) width:4.0 alpha:1.0],   /* 红 */
            [EN10AnnoPen penWithColor:EN10AnnoColor(0xFFD60A, 1.0) width:4.5 alpha:1.0],   /* 黄 */
            [EN10AnnoPen penWithColor:EN10AnnoColor(0x2DC360, 1.0) width:4.0 alpha:1.0],   /* 品牌绿 */
            [EN10AnnoPen penWithColor:EN10AnnoColor(0x0A84FF, 1.0) width:4.0 alpha:1.0],   /* 蓝 */
            [EN10AnnoPen penWithColor:EN10AnnoColor(0xFFFFFF, 1.0) width:4.0 alpha:1.0],   /* 白 */
            [EN10AnnoPen penWithColor:EN10AnnoColor(0xFF9F0A, 1.0) width:18.0 alpha:0.45], /* 橙色荧光笔 */
            [EN10AnnoPen penWithColor:EN10AnnoColor(0xBF5AF2, 1.0) width:18.0 alpha:0.45]  /* 紫色荧光笔 */
        ];
    });
    return palette;
}

@interface EN10AnnoStroke : NSObject
@property (nonatomic, strong) NSMutableArray<NSValue *> *points;
@property (nonatomic, strong) EN10AnnoPen *pen;
@end

@implementation EN10AnnoStroke
- (instancetype)init
{
    self = [super init];
    if (self) {
        _points = [NSMutableArray array];
    }
    return self;
}
@end

static void EN10AnnoDrawStroke(EN10AnnoStroke *stroke)
{
    NSArray<NSValue *> *points = stroke.points;
    if (points.count == 0) return;
    EN10AnnoPen *pen = stroke.pen;

    if (points.count == 1) {
        NSPoint p = points[0].pointValue;
        CGFloat d = MAX(1.5, pen.width);
        NSRect dot = NSMakeRect(p.x - d / 2.0, p.y - d / 2.0, d, d);
        [[pen.color colorWithAlphaComponent:pen.alpha] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
        return;
    }

    NSBezierPath *path = [NSBezierPath bezierPath];
    path.lineCapStyle = NSLineCapStyleRound;
    path.lineJoinStyle = NSLineJoinStyleRound;
    path.lineWidth = MAX(1.2, pen.width);
    [path moveToPoint:points[0].pointValue];

    if (points.count == 2) {
        [path lineToPoint:points[1].pointValue];
    } else {
        /* 与 MacPen 相同：相邻采样点取中点做二次曲线，转折更顺滑 */
        for (NSUInteger i = 1; i + 1 < points.count; i++) {
            NSPoint current = points[i].pointValue;
            NSPoint next = points[i + 1].pointValue;
            NSPoint mid = NSMakePoint((current.x + next.x) / 2.0, (current.y + next.y) / 2.0);
            [path curveToPoint:mid controlPoint1:current controlPoint2:current];
        }
        [path lineToPoint:points.lastObject.pointValue];
    }

    [[pen.color colorWithAlphaComponent:pen.alpha] setStroke];
    [path stroke];
}

/* ========== 控制器内部接口（供画布与工具栏调用） ========== */

@class EN10AnnoCanvasView;
@class EN10AnnoToolbarPanel;
@class EN10AnnoToolbarView;

@interface EN10ScreenAnnotationController () <NSWindowDelegate>
@property (nonatomic, weak, readwrite, nullable) NSWindow *mainWindow;
@property (nonatomic, assign, readwrite, getter=isActive) BOOL active;
@property (nonatomic, assign, readwrite) BOOL capturing;
@property (nonatomic, assign, readwrite) NSInteger penIndex;
@property (nonatomic, assign, readwrite) BOOL eraserSelected;
@property (nonatomic, assign, readwrite) BOOL inkVisible;
@property (nonatomic, assign) CGFloat brushScale;
@property (nonatomic, strong, readwrite) NSArray<EN10AnnoPen *> *palette;
@property (nonatomic, strong) NSWindow *overlayWindow;
@property (nonatomic, strong) EN10AnnoCanvasView *canvasView;
@property (nonatomic, strong) EN10AnnoToolbarPanel *toolbarPanel;
@property (nonatomic, strong) EN10AnnoToolbarView *toolbarView;
@property (nonatomic, assign) BOOL hasBuiltWindows;
- (BOOL)hasStrokes;
- (void)selectPenFromToolbar:(NSInteger)index;
- (void)selectEraserFromToolbar;
- (void)widthDownFromToolbar;
- (void)widthUpFromToolbar;
- (void)undoFromToolbar;
- (void)clearFromToolbar;
- (void)toggleInkFromToolbar;
- (void)togglePassthroughFromToolbar;
- (void)stopFromToolbar;
- (void)canvasStrokesDidChange;
@end

/* ========== 画布：全屏透明批注层 ========== */

@interface EN10AnnoWindow : NSWindow
@end

@implementation EN10AnnoWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface EN10AnnoCanvasView : NSView
@property (nonatomic, weak) EN10ScreenAnnotationController *controller;
@property (nonatomic, assign) BOOL capturing;
@property (nonatomic, assign) BOOL inkVisible;
@property (nonatomic, assign) BOOL usingEraser;
@property (nonatomic, assign) NSInteger penIndex;
@property (nonatomic, assign) CGFloat brushScale;
@property (nonatomic, strong, readonly) NSMutableArray<EN10AnnoStroke *> *strokes;
- (void)resetInk;
- (BOOL)hasAnyStroke;
- (void)undoLastStroke;
- (void)clearInk;
- (void)selectPenIndex:(NSInteger)index;
- (void)selectEraserTool;
- (void)applyCurrentCursor;
- (void)notifyStrokesChanged;
@end

@interface EN10AnnoCanvasView ()
@property (nonatomic, strong, readwrite) NSMutableArray<EN10AnnoStroke *> *strokes;
@property (nonatomic, strong) EN10AnnoStroke *currentStroke;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSCursor *> *cursorCache;
@property (nonatomic, strong) NSTrackingArea *trackingArea;
@end

@implementation EN10AnnoCanvasView

- (instancetype)initWithFrame:(NSRect)frameRect
{
    self = [super initWithFrame:frameRect];
    if (self) {
        _strokes = [NSMutableArray array];
        _cursorCache = [NSMutableDictionary dictionary];
        _inkVisible = YES;
        _penIndex = 0;
        _brushScale = 1.0;
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor clearColor].CGColor;
    }
    return self;
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)isOpaque { return NO; }

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (self.trackingArea) [self removeTrackingArea:self.trackingArea];
    NSTrackingAreaOptions opts = NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                 NSTrackingActiveAlways | NSTrackingInVisibleRect;
    self.trackingArea = [[NSTrackingArea alloc] initWithRect:self.bounds options:opts owner:self userInfo:nil];
    [self addTrackingArea:self.trackingArea];
}

- (void)resetInk
{
    [self.strokes removeAllObjects];
    self.currentStroke = nil;
    self.inkVisible = YES;
    [self setNeedsDisplay:YES];
}

- (BOOL)hasAnyStroke
{
    return self.strokes.count > 0 || self.currentStroke != nil;
}

- (void)undoLastStroke
{
    if (self.strokes.count == 0) return;
    [self.strokes removeLastObject];
    [self notifyStrokesChanged];
    [self setNeedsDisplay:YES];
}

- (void)clearInk
{
    if (self.strokes.count == 0 && self.currentStroke == nil) return;
    [self.strokes removeAllObjects];
    self.currentStroke = nil;
    [self notifyStrokesChanged];
    [self setNeedsDisplay:YES];
}

- (void)notifyStrokesChanged
{
    [self.controller canvasStrokesDidChange];
}

- (void)selectPenIndex:(NSInteger)index
{
    NSInteger count = (NSInteger)self.controller.palette.count;
    if (count <= 0) return;
    self.penIndex = MAX(0, MIN(count - 1, index));
    self.usingEraser = NO;
    [self applyCurrentCursor];
    [self setNeedsDisplay:YES];
}

- (void)selectEraserTool
{
    self.usingEraser = YES;
    [self applyCurrentCursor];
    [self setNeedsDisplay:YES];
}

- (EN10AnnoPen *)currentPen
{
    NSArray<EN10AnnoPen *> *palette = self.controller.palette;
    if (palette.count == 0) return nil;
    NSInteger idx = MAX(0, MIN((NSInteger)palette.count - 1, self.penIndex));
    return palette[(NSUInteger)idx];
}

/* ---- 光标：笔用带颜色圆环，橡皮用黑白圆环 ---- */

- (NSCursor *)ringCursorWithColor:(NSColor *)color diameter:(CGFloat)diameter
{
    diameter = MAX(16.0, MIN(56.0, diameter));
    NSColor *rgb = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] ?: color;
    NSString *key = [NSString stringWithFormat:@"ring-%.1f-%.0f-%.0f-%.0f",
                     diameter, rgb.redComponent * 255.0, rgb.greenComponent * 255.0, rgb.blueComponent * 255.0];
    NSCursor *cached = self.cursorCache[key];
    if (cached) return cached;

    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(diameter, diameter)];
    [image lockFocus];
    NSRect outer = NSMakeRect(1.5, 1.5, diameter - 3.0, diameter - 3.0);
    NSBezierPath *shadow = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(outer, -1.0, -1.0)];
    [[NSColor colorWithWhite:0.0 alpha:0.38] setStroke];
    shadow.lineWidth = 3.0;
    [shadow stroke];
    NSBezierPath *white = [NSBezierPath bezierPathWithOvalInRect:outer];
    [[NSColor whiteColor] setStroke];
    white.lineWidth = 2.0;
    [white stroke];
    NSBezierPath *inner = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(outer, 2.2, 2.2)];
    [[color colorWithAlphaComponent:1.0] setStroke];
    inner.lineWidth = 1.6;
    [inner stroke];
    NSRect dot = NSMakeRect(diameter / 2.0 - 1.1, diameter / 2.0 - 1.1, 2.2, 2.2);
    [[NSColor whiteColor] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    [image unlockFocus];

    NSCursor *cursor = [[NSCursor alloc] initWithImage:image hotSpot:NSMakePoint(diameter / 2.0, diameter / 2.0)];
    if (cursor) self.cursorCache[key] = cursor;
    return cursor ?: [NSCursor crosshairCursor];
}

- (NSCursor *)cursorForCurrentTool
{
    if (self.usingEraser) {
        return [self ringCursorWithColor:[NSColor colorWithWhite:0.1 alpha:1.0] diameter:26.0];
    }
    EN10AnnoPen *pen = [self currentPen];
    if (!pen) return [NSCursor crosshairCursor];
    CGFloat diameter = MAX(20.0, MIN(48.0, pen.width * self.brushScale + 10.0));
    return [self ringCursorWithColor:pen.color diameter:diameter];
}

- (void)resetCursorRects
{
    [super resetCursorRects];
    if (self.capturing) {
        [self addCursorRect:self.bounds cursor:[self cursorForCurrentTool]];
    }
}

- (void)applyCurrentCursor
{
    [self.window invalidateCursorRectsForView:self];
    if (self.capturing) {
        [[self cursorForCurrentTool] set];
    }
}

/* ---- 绘制 ---- */

- (void)drawRect:(NSRect)dirtyRect
{
    NSGraphicsContext *graphicsContext = [NSGraphicsContext currentContext];
    CGContextRef cg = graphicsContext ? [graphicsContext CGContext] : NULL;
    if (cg) {
        CGContextClearRect(cg, dirtyRect);
        CGContextSetAllowsAntialiasing(cg, true);
        CGContextSetShouldAntialias(cg, true);
    }
    if (!self.inkVisible) return;
    for (EN10AnnoStroke *stroke in self.strokes) {
        EN10AnnoDrawStroke(stroke);
    }
    if (self.currentStroke) {
        EN10AnnoDrawStroke(self.currentStroke);
    }
}

/* ---- 输入 ---- */

- (CGFloat)widthForEvent:(NSEvent *)event baseWidth:(CGFloat)baseWidth
{
    CGFloat pressure = MAX(event.pressure, 0.15);
    return MAX(1.2, baseWidth * self.brushScale * (0.62 + pressure * 0.28));
}

static CGFloat EN10AnnoDistanceToSegment(NSPoint p, NSPoint a, NSPoint b)
{
    CGFloat vx = b.x - a.x, vy = b.y - a.y;
    CGFloat wx = p.x - a.x, wy = p.y - a.y;
    CGFloat len2 = vx * vx + vy * vy;
    CGFloat t = len2 > 0.0 ? MAX(0.0, MIN(1.0, (wx * vx + wy * vy) / len2)) : 0.0;
    CGFloat cx = a.x + t * vx, cy = a.y + t * vy;
    return hypot(p.x - cx, p.y - cy);
}

- (void)eraseAtPoint:(NSPoint)point
{
    CGFloat radius = 18.0;
    NSIndexSet *toRemove = [self.strokes indexesOfObjectsPassingTest:^BOOL(EN10AnnoStroke *stroke, NSUInteger idx, BOOL *stop) {
        NSArray<NSValue *> *pts = stroke.points;
        if (pts.count == 1) {
            NSPoint sample = pts[0].pointValue;
            return hypot(sample.x - point.x, sample.y - point.y) <= radius;
        }
        for (NSUInteger i = 0; i + 1 < pts.count; i++) {
            if (EN10AnnoDistanceToSegment(point, pts[i].pointValue, pts[i + 1].pointValue) <= radius) return YES;
        }
        return NO;
    }];
    if (toRemove.count > 0) {
        [self.strokes removeObjectsAtIndexes:toRemove];
        [self notifyStrokesChanged];
    }
}

- (void)mouseDown:(NSEvent *)event
{
    if (!self.capturing) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (self.usingEraser) {
        [self eraseAtPoint:point];
    } else {
        EN10AnnoPen *pen = [self currentPen];
        if (!pen) return;
        EN10AnnoStroke *stroke = [[EN10AnnoStroke alloc] init];
        stroke.pen = [pen copyWithWidth:[self widthForEvent:event baseWidth:pen.width]];
        [stroke.points addObject:[NSValue valueWithPoint:point]];
        self.currentStroke = stroke;
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    if (!self.capturing) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (self.usingEraser) {
        [self eraseAtPoint:point];
    } else if (self.currentStroke) {
        NSValue *last = self.currentStroke.points.lastObject;
        if (!last || hypot(point.x - last.pointValue.x, point.y - last.pointValue.y) > 0.4) {
            [self.currentStroke.points addObject:[NSValue valueWithPoint:point]];
        }
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event
{
    if (!self.capturing) return;
    if (self.currentStroke) {
        if (self.currentStroke.points.count > 0) {
            [self.strokes addObject:self.currentStroke];
        }
        self.currentStroke = nil;
        [self notifyStrokesChanged];
    }
    [self setNeedsDisplay:YES];
}

- (void)scrollWheel:(NSEvent *)event
{
    if (!self.capturing || self.currentStroke != nil || !self.window) {
        [super scrollWheel:event];
        return;
    }
    CGEventRef cg = [event CGEvent];
    if (!cg) return;
    if (CGEventGetIntegerValueField(cg, kCGEventSourceUserData) == kAnnoForwardedScrollMarker) return;
    CGEventRef copy = CGEventCreateCopy(cg);
    if (!copy) return;
    CGEventSetIntegerValueField(copy, kCGEventSourceUserData, kAnnoForwardedScrollMarker);

    __weak typeof(self) weakSelf = self;
    self.window.ignoresMouseEvents = YES;
    CGEventPost(kCGHIDEventTap, copy);
    CFRelease(copy);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.04 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        EN10AnnoCanvasView *strongSelf = weakSelf;
        if (strongSelf.window) {
            strongSelf.window.ignoresMouseEvents = !strongSelf.capturing;
        }
    });
}

- (void)keyDown:(NSEvent *)event
{
    if (event.keyCode == 53) { /* Esc：停止批注 */
        [self.controller stopFromToolbar];
        return;
    }
    if (event.modifierFlags & NSEventModifierFlagCommand) {
        NSString *lower = event.charactersIgnoringModifiers.lowercaseString;
        if ([lower isEqualToString:@"z"]) {
            [self.controller undoFromToolbar];
            return;
        }
    }
    NSString *chars = event.charactersIgnoringModifiers;
    if ([chars isEqualToString:@"["]) {
        [self.controller widthDownFromToolbar];
        return;
    }
    if ([chars isEqualToString:@"]"]) {
        [self.controller widthUpFromToolbar];
        return;
    }
    if ([chars isEqualToString:@"e"] || [chars isEqualToString:@"E"]) {
        [self.controller selectEraserFromToolbar];
        return;
    }
    if (chars.length == 1) {
        NSInteger number = [chars integerValue];
        if (number >= 1 && number <= (NSInteger)self.controller.palette.count) {
            [self.controller selectPenFromToolbar:number - 1];
            return;
        }
    }
    [super keyDown:event];
}

@end

/* ========== 悬浮工具栏 ========== */

typedef NS_ENUM(NSInteger, EN10AnnoTBItemKind) {
    EN10AnnoTBItemStatus,
    EN10AnnoTBItemPen,
    EN10AnnoTBItemWidthDown,
    EN10AnnoTBItemWidthUp,
    EN10AnnoTBItemEraser,
    EN10AnnoTBItemUndo,
    EN10AnnoTBItemClear,
    EN10AnnoTBItemInk,
    EN10AnnoTBItemPassThrough,
    EN10AnnoTBItemStop,
};

@interface EN10AnnoTBItem : NSObject
@property (nonatomic, assign) EN10AnnoTBItemKind kind;
@property (nonatomic, assign) NSInteger penIndex;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, assign) NSRect rect;
@end

@implementation EN10AnnoTBItem
@end

@interface EN10AnnoToolbarPanel : NSPanel
@end

@implementation EN10AnnoToolbarPanel
/* 工具栏只负责点按：永远不抢覆盖层的 key 状态，Esc 才能继续送给画布 */
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

static CGFloat EN10AnnoToolbarWidthForPenCount(NSInteger penCount)
{
    /* 与 rebuildItems 的间距严格对应：固定项 660 + 每支笔 30 */
    return 660.0 + 30.0 * MAX(0, penCount);
}

@interface EN10AnnoToolbarView : NSView
@property (nonatomic, weak) EN10ScreenAnnotationController *controller;
@property (nonatomic, strong) NSArray<EN10AnnoTBItem *> *items;
@property (nonatomic, assign) NSInteger hoveredIndex;
@property (nonatomic, assign) NSInteger pressedIndex;
@property (nonatomic, assign) NSInteger flashedIndex;
@property (nonatomic, strong) NSTrackingArea *trackingArea;
- (NSSize)preferredSize;
@end

@implementation EN10AnnoToolbarView

- (instancetype)initWithFrame:(NSRect)frameRect
{
    self = [super initWithFrame:frameRect];
    if (self) {
        _hoveredIndex = -1;
        _pressedIndex = -1;
        _flashedIndex = -1;
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor clearColor].CGColor;
    }
    return self;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)isOpaque { return NO; }

- (NSSize)preferredSize
{
    NSInteger penCount = (NSInteger)self.controller.palette.count;
    return NSMakeSize(EN10AnnoToolbarWidthForPenCount(penCount), kAnnoToolbarHeight);
}

- (void)rebuildItems
{
    if (self.controller.palette.count == 0) {
        self.items = @[];
        return;
    }
    NSMutableArray<EN10AnnoTBItem *> *items = [NSMutableArray array];
    CGFloat x = 12.0; /* 左侧内边距 */
    CGFloat y = kAnnoToolbarItemY;
    CGFloat h = kAnnoToolbarItemHeight;

    EN10AnnoTBItem *status = [[EN10AnnoTBItem alloc] init];
    status.kind = EN10AnnoTBItemStatus;
    status.label = self.controller.capturing ? @"批注中" : (self.controller.hasStrokes ? @"点笔继续批注" : @"点笔开始批注");
    status.rect = NSMakeRect(x, y, 128.0, h);
    [items addObject:status];
    x += 128.0 + 8.0;

    for (NSUInteger i = 0; i < self.controller.palette.count; i++) {
        EN10AnnoTBItem *pen = [[EN10AnnoTBItem alloc] init];
        pen.kind = EN10AnnoTBItemPen;
        pen.penIndex = (NSInteger)i;
        pen.label = [NSString stringWithFormat:@"画笔 %lu", (unsigned long)(i + 1)];
        pen.rect = NSMakeRect(x, y, 30.0, h);
        [items addObject:pen];
        x += 30.0;
    }
    x += 8.0;

    EN10AnnoTBItem *widthDown = [[EN10AnnoTBItem alloc] init];
    widthDown.kind = EN10AnnoTBItemWidthDown;
    widthDown.label = @"细";
    widthDown.rect = NSMakeRect(x, y, 32.0, h);
    [items addObject:widthDown];
    x += 32.0 + 4.0;

    EN10AnnoTBItem *widthUp = [[EN10AnnoTBItem alloc] init];
    widthUp.kind = EN10AnnoTBItemWidthUp;
    widthUp.label = @"粗";
    widthUp.rect = NSMakeRect(x, y, 32.0, h);
    [items addObject:widthUp];
    x += 32.0 + 8.0;

    EN10AnnoTBItem *eraser = [[EN10AnnoTBItem alloc] init];
    eraser.kind = EN10AnnoTBItemEraser;
    eraser.label = @"橡皮";
    eraser.rect = NSMakeRect(x, y, 50.0, h);
    [items addObject:eraser];
    x += 50.0 + 4.0;

    EN10AnnoTBItem *undo = [[EN10AnnoTBItem alloc] init];
    undo.kind = EN10AnnoTBItemUndo;
    undo.label = @"撤销";
    undo.rect = NSMakeRect(x, y, 50.0, h);
    [items addObject:undo];
    x += 50.0 + 4.0;

    EN10AnnoTBItem *clear = [[EN10AnnoTBItem alloc] init];
    clear.kind = EN10AnnoTBItemClear;
    clear.label = @"清空";
    clear.rect = NSMakeRect(x, y, 50.0, h);
    [items addObject:clear];
    x += 50.0 + 8.0;

    EN10AnnoTBItem *ink = [[EN10AnnoTBItem alloc] init];
    ink.kind = EN10AnnoTBItemInk;
    ink.label = self.controller.inkVisible ? @"隐藏墨迹" : @"显示墨迹";
    ink.rect = NSMakeRect(x, y, 76.0, h);
    [items addObject:ink];
    x += 76.0 + 4.0;

    EN10AnnoTBItem *pass = [[EN10AnnoTBItem alloc] init];
    pass.kind = EN10AnnoTBItemPassThrough;
    pass.label = self.controller.capturing ? @"穿透" : @"穿透中";
    pass.rect = NSMakeRect(x, y, 76.0, h);
    [items addObject:pass];
    x += 76.0 + 8.0;

    EN10AnnoTBItem *stop = [[EN10AnnoTBItem alloc] init];
    stop.kind = EN10AnnoTBItemStop;
    stop.label = @"停止批注";
    stop.rect = NSMakeRect(x, y, 86.0, h);
    [items addObject:stop];

    self.items = items;
}

- (BOOL)itemEnabled:(EN10AnnoTBItem *)item
{
    if (item.kind == EN10AnnoTBItemUndo || item.kind == EN10AnnoTBItemClear) {
        return self.controller.hasStrokes;
    }
    return YES;
}

- (NSInteger)indexAtPoint:(NSPoint)point
{
    [self rebuildItems];
    for (NSUInteger i = 0; i < self.items.count; i++) {
        if (NSPointInRect(point, self.items[i].rect)) return (NSInteger)i;
    }
    return -1;
}

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (self.trackingArea) [self removeTrackingArea:self.trackingArea];
    NSTrackingAreaOptions opts = NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                                 NSTrackingActiveAlways | NSTrackingInVisibleRect;
    self.trackingArea = [[NSTrackingArea alloc] initWithRect:self.bounds options:opts owner:self userInfo:nil];
    [self addTrackingArea:self.trackingArea];
}

- (void)mouseMoved:(NSEvent *)event
{
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self indexAtPoint:point];
    if (idx != self.hoveredIndex) {
        self.hoveredIndex = idx;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseEntered:(NSEvent *)event
{
    [self mouseMoved:event];
}

- (void)mouseExited:(NSEvent *)event
{
    if (self.hoveredIndex != -1) {
        self.hoveredIndex = -1;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseDown:(NSEvent *)event
{
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self indexAtPoint:point];
    if (idx < 0) {
        [self.window performWindowDragWithEvent:event];
        return;
    }
    EN10AnnoTBItem *item = self.items[(NSUInteger)idx];
    if (item.kind == EN10AnnoTBItemStatus) {
        /* 状态文字不是按钮，按住它也能拖动工具栏 */
        [self.window performWindowDragWithEvent:event];
        return;
    }
    if (![self itemEnabled:item]) return;
    self.pressedIndex = idx;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    if (self.pressedIndex < 0) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self indexAtPoint:point];
    if (idx != self.hoveredIndex) {
        self.hoveredIndex = idx;
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseUp:(NSEvent *)event
{
    NSInteger pressed = self.pressedIndex;
    self.pressedIndex = -1;
    if (pressed < 0) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self indexAtPoint:point];
    if (idx != pressed) {
        [self setNeedsDisplay:YES];
        return;
    }
    [self rebuildItems];
    if (pressed >= (NSInteger)self.items.count) return;
    EN10AnnoTBItem *item = self.items[(NSUInteger)pressed];
    if (![self itemEnabled:item]) return;

    self.flashedIndex = pressed;
    [self setNeedsDisplay:YES];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.14 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        EN10AnnoToolbarView *strongSelf = weakSelf;
        if (strongSelf.flashedIndex == pressed) {
            strongSelf.flashedIndex = -1;
            [strongSelf setNeedsDisplay:YES];
        }
    });

    EN10ScreenAnnotationController *controller = self.controller;
    switch (item.kind) {
        case EN10AnnoTBItemPen:
            [controller selectPenFromToolbar:item.penIndex];
            break;
        case EN10AnnoTBItemWidthDown:
            [controller widthDownFromToolbar];
            break;
        case EN10AnnoTBItemWidthUp:
            [controller widthUpFromToolbar];
            break;
        case EN10AnnoTBItemEraser:
            [controller selectEraserFromToolbar];
            break;
        case EN10AnnoTBItemUndo:
            [controller undoFromToolbar];
            break;
        case EN10AnnoTBItemClear:
            [controller clearFromToolbar];
            break;
        case EN10AnnoTBItemInk:
            [controller toggleInkFromToolbar];
            break;
        case EN10AnnoTBItemPassThrough:
            [controller togglePassthroughFromToolbar];
            break;
        case EN10AnnoTBItemStop:
            [controller stopFromToolbar];
            break;
        case EN10AnnoTBItemStatus:
            break;
    }
}

/* ---- 绘制工具栏 ---- */

- (void)drawText:(NSString *)text inRect:(NSRect)rect font:(NSFont *)font color:(NSColor *)color
{
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.alignment = NSTextAlignmentCenter;
    para.lineBreakMode = NSLineBreakByClipping;
    NSDictionary *attrs = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSParagraphStyleAttributeName: para
    };
    NSSize size = [text sizeWithAttributes:attrs];
    NSRect drawRect = NSMakeRect(rect.origin.x,
                                 rect.origin.y + (rect.size.height - size.height) / 2.0,
                                 rect.size.width,
                                 size.height);
    [text drawInRect:drawRect withAttributes:attrs];
}

- (void)drawRoundedBackground:(NSRect)rect color:(NSColor *)color radius:(CGFloat)radius
{
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
}

- (void)drawRect:(NSRect)dirtyRect
{
    if (!self.controller) return;
    [self rebuildItems];

    /* 细描边：压在任意桌面 / 应用上都能看清工具栏边界 */
    NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5)
                                                           xRadius:kAnnoToolbarCorner
                                                           yRadius:kAnnoToolbarCorner];
    [[NSColor colorWithWhite:1.0 alpha:0.16] setStroke];
    border.lineWidth = 1.0;
    [border stroke];

    NSFont *buttonFont = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold];
    NSFont *statusFont = [NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium];
    BOOL capturing = self.controller.capturing;
    BOOL hasStrokes = self.controller.hasStrokes;

    for (NSUInteger i = 0; i < self.items.count; i++) {
        EN10AnnoTBItem *item = self.items[i];
        NSRect rect = item.rect;
        BOOL hovered = (self.hoveredIndex == (NSInteger)i);
        BOOL pressed = (self.pressedIndex == (NSInteger)i);
        BOOL flashed = (self.flashedIndex == (NSInteger)i);

        if (item.kind == EN10AnnoTBItemStatus) {
            /* 状态：圆点 + 提示文字。待批注为橙色，批注中为品牌绿 */
            NSColor *dotColor = capturing ? EN10AnnoColor(0x2DC360, 0.95) : EN10AnnoColor(0xFF9F0A, 0.95);
            NSRect dotRect = NSMakeRect(rect.origin.x + 6.0, NSMidY(rect) - 4.0, 8.0, 8.0);
            [dotColor setFill];
            [[NSBezierPath bezierPathWithOvalInRect:dotRect] fill];
            NSDictionary *attrs = @{
                NSFontAttributeName: statusFont,
                NSForegroundColorAttributeName: [NSColor colorWithWhite:1.0 alpha:0.78]
            };
            NSString *text = item.label;
            NSSize tsz = [text sizeWithAttributes:attrs];
            NSPoint tp = NSMakePoint(NSMaxX(dotRect) + 6.0, NSMidY(rect) - tsz.height / 2.0);
            [text drawAtPoint:tp withAttributes:attrs];
            continue;
        }

        if (item.kind == EN10AnnoTBItemPen) {
            if (hovered || pressed) {
                [self drawRoundedBackground:NSInsetRect(rect, 1.0, 6.0)
                                      color:[NSColor colorWithWhite:1.0 alpha:(pressed ? 0.22 : 0.14)]
                                     radius:9.0];
            }
            EN10AnnoPen *pen = self.controller.palette[(NSUInteger)item.penIndex];
            BOOL selected = (self.controller.penIndex == item.penIndex) && !self.controller.eraserSelected;
            CGFloat dotDiameter = 18.0;
            NSRect dotRect = NSMakeRect(NSMidX(rect) - dotDiameter / 2.0,
                                        NSMidY(rect) - dotDiameter / 2.0,
                                        dotDiameter, dotDiameter);
            [[pen.color colorWithAlphaComponent:MAX(pen.alpha, 0.86)] setFill];
            NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:dotRect];
            [dot fill];
            if (selected) {
                NSRect ringRect = NSInsetRect(dotRect, -4.0, -4.0);
                NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:ringRect];
                [[NSColor whiteColor] setStroke];
                ring.lineWidth = 2.0;
                [ring stroke];
            }
            continue;
        }

        BOOL enabled = YES;
        if (item.kind == EN10AnnoTBItemUndo || item.kind == EN10AnnoTBItemClear) {
            enabled = hasStrokes;
        }

        if (item.kind == EN10AnnoTBItemStop) {
            NSRect r = NSInsetRect(rect, 1.0, 4.0);
            NSColor *bg = pressed ? EN10AnnoColor(0xD70015, 1.0)
                                  : (hovered ? EN10AnnoColor(0xFF5449, 1.0) : EN10AnnoColor(0xFF453A, 0.92));
            [self drawRoundedBackground:r color:bg radius:12.0];
            /* 停止方块 + 文字 */
            NSRect sq = NSMakeRect(NSMidX(rect) - 31.0, NSMidY(rect) - 3.5, 7.0, 7.0);
            [[NSColor whiteColor] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:sq xRadius:1.5 yRadius:1.5] fill];
            NSDictionary *attrs = @{
                NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold],
                NSForegroundColorAttributeName: [NSColor whiteColor]
            };
            [item.label drawAtPoint:NSMakePoint(NSMidX(rect) - 20.0, NSMidY(rect) - [item.label sizeWithAttributes:attrs].height / 2.0)
                     withAttributes:attrs];
            continue;
        }

        BOOL amberActive = NO;
        if (item.kind == EN10AnnoTBItemPassThrough && !capturing) amberActive = YES;
        if (item.kind == EN10AnnoTBItemInk && !self.controller.inkVisible) amberActive = YES;

        NSColor *textColor;
        NSColor *bgColor = nil;
        if (!enabled) {
            textColor = [NSColor colorWithWhite:1.0 alpha:0.30];
        } else if (pressed || flashed) {
            bgColor = EN10AnnoColor(0x2DC360, 0.88);
            textColor = [NSColor whiteColor];
        } else if (hovered) {
            bgColor = amberActive ? EN10AnnoColor(0xFF9F0A, 0.30) : [NSColor colorWithWhite:1.0 alpha:0.15];
            textColor = amberActive ? EN10AnnoColor(0xFFC15C, 1.0) : [NSColor colorWithWhite:1.0 alpha:0.96];
        } else if (amberActive) {
            bgColor = EN10AnnoColor(0xFF9F0A, 0.20);
            textColor = EN10AnnoColor(0xFFC15C, 1.0);
        } else {
            textColor = [NSColor colorWithWhite:1.0 alpha:0.90];
        }

        if (bgColor) {
            [self drawRoundedBackground:NSInsetRect(rect, 1.0, 4.0) color:bgColor radius:12.0];
        }
        [self drawText:item.label inRect:rect font:buttonFont color:textColor];
    }
}

@end

/* ========== 控制器 ========== */

@implementation EN10ScreenAnnotationController

- (instancetype)initWithMainWindow:(NSWindow *)window
{
    self = [super init];
    if (self) {
        _mainWindow = window;
        _palette = EN10AnnoDefaultPalette();
        _penIndex = 0;
        _eraserSelected = NO;
        _inkVisible = YES;
        _brushScale = 1.0;
        _capturing = NO;
    }
    return self;
}

- (BOOL)hasStrokes
{
    return self.canvasView.hasAnyStroke;
}

- (void)ensureWindows
{
    if (self.hasBuiltWindows) return;
    self.hasBuiltWindows = YES;

    /* 1) 全屏透明覆盖层 */
    NSRect virtualFrame = EN10AnnoVirtualScreenFrame();
    EN10AnnoWindow *overlay = [[EN10AnnoWindow alloc] initWithContentRect:virtualFrame
                                                                styleMask:NSWindowStyleMaskBorderless
                                                                  backing:NSBackingStoreBuffered
                                                                    defer:NO];
    overlay.opaque = NO;
    overlay.backgroundColor = [NSColor clearColor];
    overlay.hasShadow = NO;
    overlay.level = NSScreenSaverWindowLevel;
    overlay.ignoresMouseEvents = YES;
    overlay.hidesOnDeactivate = NO;
    overlay.releasedWhenClosed = NO;
    overlay.acceptsMouseMovedEvents = YES;
    overlay.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                 NSWindowCollectionBehaviorFullScreenAuxiliary |
                                 NSWindowCollectionBehaviorStationary;
    self.overlayWindow = overlay;

    EN10AnnoCanvasView *canvas = [[EN10AnnoCanvasView alloc] initWithFrame:NSMakeRect(0, 0, virtualFrame.size.width, virtualFrame.size.height)];
    canvas.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    canvas.controller = self;
    overlay.contentView = canvas;
    self.canvasView = canvas;

    /* 2) 悬浮工具栏：层级压在覆盖层之上，批注与间歇期都常驻屏幕 */
    NSInteger penCount = (NSInteger)self.palette.count;
    NSSize toolbarSize = NSMakeSize(EN10AnnoToolbarWidthForPenCount(penCount), kAnnoToolbarHeight);
    EN10AnnoToolbarPanel *panel = [[EN10AnnoToolbarPanel alloc] initWithContentRect:NSMakeRect(0, 0, toolbarSize.width, toolbarSize.height)
                                                                          styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                                            backing:NSBackingStoreBuffered
                                                                              defer:NO];
    panel.opaque = NO;
    panel.backgroundColor = [NSColor clearColor];
    panel.hasShadow = YES;
    panel.level = (NSWindowLevel)(NSScreenSaverWindowLevel + 1);
    panel.hidesOnDeactivate = NO;
    panel.releasedWhenClosed = NO;
    panel.becomesKeyOnlyIfNeeded = YES;
    panel.acceptsMouseMovedEvents = YES;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorStationary;
    panel.delegate = self;
    self.toolbarPanel = panel;

    NSVisualEffectView *effect = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, toolbarSize.width, toolbarSize.height)];
    effect.material = NSVisualEffectMaterialHUDWindow;
    effect.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    effect.state = NSVisualEffectStateActive;
    effect.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    effect.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    effect.wantsLayer = YES;
    effect.layer.cornerRadius = kAnnoToolbarCorner;
    effect.layer.masksToBounds = YES;

    EN10AnnoToolbarView *toolbarView = [[EN10AnnoToolbarView alloc] initWithFrame:effect.bounds];
    toolbarView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    toolbarView.controller = self;
    [effect addSubview:toolbarView];
    panel.contentView = effect;
    self.toolbarView = toolbarView;
}

- (void)start
{
    if (self.active) {
        if (self.onActiveChange) self.onActiveChange(YES);
        return;
    }
    [self ensureWindows];

    self.active = YES;
    self.capturing = NO;           /* 待批注：点笔后自动开始批注 */
    self.penIndex = 0;
    self.eraserSelected = NO;
    self.inkVisible = YES;
    self.brushScale = 1.0;

    [self.canvasView resetInk];
    self.canvasView.capturing = NO;
    self.canvasView.inkVisible = YES;
    self.canvasView.brushScale = 1.0;
    [self.canvasView selectPenIndex:self.penIndex];

    NSRect virtualFrame = EN10AnnoVirtualScreenFrame();
    [self.overlayWindow setFrame:virtualFrame display:YES];
    self.overlayWindow.ignoresMouseEvents = YES;
    [self.overlayWindow orderFrontRegardless];

    [self positionAndShowToolbar];
    [self refreshToolbar];

    /* 收起黑板窗口，让屏幕内容露出来；悬浮工具栏不受影响 */
    [self.mainWindow orderOut:nil];

    if (self.onActiveChange) self.onActiveChange(YES);
}

- (void)enterPassthrough
{
    if (!self.active) return;
    if (self.capturing) {
        [self pauseCapturing];
    }
}

- (void)stop
{
    if (!self.active) return;
    self.active = NO;
    self.capturing = NO;

    [self saveToolbarPosition];
    [self.overlayWindow orderOut:nil];
    [self.toolbarPanel orderOut:nil];
    self.overlayWindow.ignoresMouseEvents = YES;
    [self.canvasView resetInk];
    self.canvasView.capturing = NO;

    [self.mainWindow makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    if (self.onActiveChange) self.onActiveChange(NO);
}

- (void)positionAndShowToolbar
{
    NSSize size = self.toolbarView.preferredSize;
    NSRect savedRect = NSZeroRect;
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"EN10ScreenToolbarFrame"];
    if (saved.length > 0) savedRect = NSRectFromString(saved);

    BOOL valid = NO;
    if (!NSIsEmptyRect(savedRect) && fabs(savedRect.size.width - size.width) < 2.0) {
        savedRect.size = size;
        for (NSScreen *screen in NSScreen.screens) {
            NSRect usable = NSInsetRect(screen.visibleFrame, -80.0, -40.0);
            if (NSIntersectsRect(savedRect, usable)) { valid = YES; break; }
        }
    }

    NSScreen *targetScreen = self.mainWindow.screen ?: [NSScreen mainScreen];
    NSRect visible = targetScreen.visibleFrame;
    if (!valid) {
        savedRect.origin = NSMakePoint(NSMidX(visible) - size.width / 2.0,
                                       NSMinY(visible) + 20.0);
    }
    if (savedRect.origin.x < NSMinX(visible) + 8.0) savedRect.origin.x = NSMinX(visible) + 8.0;
    if (savedRect.origin.x + size.width > NSMaxX(visible) - 8.0) {
        savedRect.origin.x = MAX(NSMinX(visible) + 8.0, NSMaxX(visible) - size.width - 8.0);
    }
    if (savedRect.origin.y < NSMinY(visible) + 8.0) savedRect.origin.y = NSMinY(visible) + 8.0;
    if (savedRect.origin.y + size.height > NSMaxY(visible) - 8.0) {
        savedRect.origin.y = MAX(NSMinY(visible) + 8.0, NSMaxY(visible) - size.height - 8.0);
    }

    [self.toolbarPanel setFrame:NSMakeRect(round(savedRect.origin.x), round(savedRect.origin.y), size.width, size.height)
                        display:YES];
    [self.toolbarPanel orderFrontRegardless];
}

- (void)saveToolbarPosition
{
    if (!self.toolbarPanel) return;
    NSString *value = NSStringFromRect(self.toolbarPanel.frame);
    [[NSUserDefaults standardUserDefaults] setObject:value forKey:@"EN10ScreenToolbarFrame"];
}

- (void)windowDidMove:(NSNotification *)notification
{
    if (notification.object == self.toolbarPanel) {
        [self saveToolbarPosition];
    }
}

- (void)refreshToolbar
{
    [self.toolbarView setNeedsDisplay:YES];
}

/* ---- 状态切换 ---- */

- (void)beginCapturing
{
    self.capturing = YES;
    self.canvasView.capturing = YES;
    self.overlayWindow.ignoresMouseEvents = NO;
    [NSApp activateIgnoringOtherApps:YES];
    [self.overlayWindow makeKeyAndOrderFront:nil];
    [self.overlayWindow makeFirstResponder:self.canvasView];
    [self.canvasView applyCurrentCursor];
    [self refreshToolbar];
}

- (void)pauseCapturing
{
    self.capturing = NO;
    self.canvasView.capturing = NO;
    self.overlayWindow.ignoresMouseEvents = YES;
    /* 覆盖层与工具栏保持原样：墨迹仍可见，工具栏仍留在屏幕上 */
    [self refreshToolbar];
}

/* ---- 工具栏 / 键盘动作 ---- */

- (void)selectPenFromToolbar:(NSInteger)index
{
    if (self.palette.count == 0) return;
    NSInteger safe = MAX(0, MIN((NSInteger)self.palette.count - 1, index));
    self.penIndex = safe;
    self.eraserSelected = NO;
    [self.canvasView selectPenIndex:safe];
    [self beginCapturing];
}

- (void)selectEraserFromToolbar
{
    self.eraserSelected = YES;
    [self.canvasView selectEraserTool];
    [self beginCapturing];
}

- (void)widthDownFromToolbar
{
    self.brushScale = MAX(0.35, self.brushScale * 0.85);
    self.canvasView.brushScale = self.brushScale;
    [self.canvasView applyCurrentCursor];
    [self refreshToolbar];
}

- (void)widthUpFromToolbar
{
    self.brushScale = MIN(3.0, self.brushScale * 1.18);
    self.canvasView.brushScale = self.brushScale;
    [self.canvasView applyCurrentCursor];
    [self refreshToolbar];
}

- (void)undoFromToolbar
{
    [self.canvasView undoLastStroke];
    [self refreshToolbar];
}

- (void)clearFromToolbar
{
    [self.canvasView clearInk];
    [self refreshToolbar];
}

- (void)toggleInkFromToolbar
{
    self.inkVisible = !self.inkVisible;
    self.canvasView.inkVisible = self.inkVisible;
    [self refreshToolbar];
}

- (void)togglePassthroughFromToolbar
{
    if (self.capturing) {
        [self pauseCapturing];
    } else {
        [self beginCapturing];
    }
}

- (void)stopFromToolbar
{
    [self stop];
}

- (void)canvasStrokesDidChange
{
    [self refreshToolbar];
}

@end