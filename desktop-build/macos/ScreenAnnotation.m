#import "ScreenAnnotation.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>

/* ============================================================
   屏幕批注（macOS）
   参考 MacPen 的原生覆盖层思路，同时让工具栏 / 二级面板与
   黑板模式保持同一套视觉与交互：
   · 全屏透明覆盖层窗口（.screenSaver 层级）负责画墨迹
   · 独立悬浮底栏（层级 +1）：画笔 / 橡皮 / 撤销 / 清空 + 三个停止按钮
   · 画笔、橡皮的调整放在二级面板（和黑板 .tp / #submenu 同款）
   · 笔锋（压力 / 速度模拟 + 收锋）与橡皮（destination-out）移植自黑板绘制引擎
   · 多指并行书写、手掌/大接触面手势橡皮、接触面积自适应阈值与逐指压力平滑
   · 底栏与黑板一样采用 iPad 式液态玻璃视觉（高光 / 内缘 / 折射 / 玻璃指示块）
   · 批注与间歇期工具栏都常驻屏幕；停止批注分三种：保留 / 清屏 / 返回黑板
   ============================================================ */

static const CGFloat kAnnoToolbarHeight = 56.0;
static const CGFloat kAnnoToolbarCorner = 28.0;
static const CGFloat kAnnoToolbarPadding = 4.0;
static const CGFloat kAnnoToolItemW = 56.0;
static const CGFloat kAnnoToolItemH = 48.0;
static const CGFloat kAnnoDividerMargin = 5.0;

/* 与黑板 TP_COLORS 完全一致：黑、白、品牌绿、红、黄、蓝、紫、橙 */
static const NSInteger kAnnoDefaultColorIndex = 3; /* #ff0000 红 */

static NSColor *EN10AnnoRGBA(CGFloat r, CGFloat g, CGFloat b, CGFloat a)
{
    return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

static NSColor *EN10AnnoWhite(CGFloat alpha)
{
    return [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:alpha];
}

static NSColor *EN10AnnoColorFromHex(NSString *hex, CGFloat alpha)
{
    NSString *clean = hex;
    if ([clean hasPrefix:@"#"]) clean = [clean substringFromIndex:1];
    unsigned int value = 0;
    if (![[NSScanner scannerWithString:clean] scanHexInt:&value]) {
        const char *utf8 = clean.UTF8String;
        if (utf8) value = (unsigned int)strtoul(utf8, NULL, 16);
    }
    return EN10AnnoRGBA((value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF, alpha);
}

static NSArray<NSString *> *EN10AnnoPaletteHexes(void)
{
    static NSArray<NSString *> *list;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[@"#000000", @"#ffffff", @"#2DC360", @"#ff0000",
                 @"#ffff00", @"#0000ff", @"#800080", @"#ffa500"];
    });
    return list;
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

/* 主窗口收起 / 批注底栏点击后，必须真正把 App 拉回前台：
   macOS 14+ 的 activateIgnoringOtherApps: 已基本失效，App 停在后台时
   真实鼠标第一次点击与非激活态的触屏/数位板事件都送不到透明覆盖层；
   合成 CGEvent（直接注入 HID）却能穿过这一层，造成“脚本能画、真鼠标不行”。 */
static void EN10AnnoActivateApplication(void)
{
    NSRunningApplication *current = [NSRunningApplication currentApplication];
    if (current) {
        [current activateWithOptions:(NSApplicationActivateAllWindows |
                                      NSApplicationActivateIgnoringOtherApps)];
    }
    if (@available(macOS 14.0, *)) {
        [NSApp activate];
    } else {
        [NSApp activateIgnoringOtherApps:YES];
    }
}

/* ========== Font Awesome 图标（复用应用内置的 fa-solid-900.ttf） ========== */

enum {
    EN10FAIconPen        = 0xF304,
    EN10FAIconEraser     = 0xF12D,
    EN10FAIconUndo       = 0xF0E2,
    EN10FAIconTrash      = 0xF1F8,
    EN10FAIconPause      = 0xF04C,
    EN10FAIconBroom      = 0xF51A,
    EN10FAIconArrowLeft  = 0xF060,
    EN10FAIconPin        = 0xF08D,
    EN10FAIconClose      = 0xF00D,
    EN10FAIconHand       = 0xF256
};

static NSString *EN10AnnoIconString(uint32_t codepoint)
{
    if (codepoint > 0xFFFF) {
        uint32_t v = codepoint - 0x10000;
        unichar ch[2] = {(unichar)(0xD800 + (v >> 10)), (unichar)(0xDC00 + (v & 0x3FF))};
        return [NSString stringWithCharacters:ch length:2];
    }
    unichar ch[1] = {(unichar)codepoint};
    return [NSString stringWithCharacters:ch length:1];
}

static NSFont *EN10AnnoFAFont(CGFloat size)
{
    static CGFontRef cgFont = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        NSBundle *bundle = [NSBundle mainBundle];
        for (NSString *dir in @[@"www/src/vendor/fa/webfonts", @"www/vendor/fa/webfonts",
                                @"src/vendor/fa/webfonts", @"vendor/fa/webfonts"]) {
            NSString *p = [bundle pathForResource:@"fa-solid-900" ofType:@"ttf" inDirectory:dir];
            if (p.length) [candidates addObject:p];
            NSString *res = [bundle.resourcePath stringByAppendingPathComponent:
                             [dir stringByAppendingPathComponent:@"fa-solid-900.ttf"]];
            if (res.length) [candidates addObject:res];
        }
        NSString *cwd = fm.currentDirectoryPath;
        if (cwd.length) {
            [candidates addObject:[cwd stringByAppendingPathComponent:@"web/src/vendor/fa/webfonts/fa-solid-900.ttf"]];
            [candidates addObject:[cwd stringByAppendingPathComponent:@"vendor/fa/webfonts/fa-solid-900.ttf"]];
        }
        NSString *path = nil;
        for (NSString *c in candidates) {
            if ([fm fileExistsAtPath:c]) { path = c; break; }
        }
        if (path.length == 0) return;
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) return;
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
        if (!provider) return;
        cgFont = CGFontCreateWithDataProvider(provider);
        CGDataProviderRelease(provider);
    });
    if (cgFont) {
        CTFontRef ct = CTFontCreateWithGraphicsFont(cgFont, size, NULL, NULL);
        if (ct) {
            NSFont *font = (__bridge_transfer NSFont *)ct;
            if (font) return font;
        }
    }
    return [NSFont systemFontOfSize:size weight:NSFontWeightSemibold];
}

static void EN10AnnoDrawText(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                             NSTextAlignment alignment, CGFloat kern)
{
    if (text.length == 0) return;
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.alignment = alignment;
    para.lineBreakMode = NSLineBreakByClipping;
    NSMutableDictionary *attrs = [@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSParagraphStyleAttributeName: para
    } mutableCopy];
    if (fabs(kern) > 0.001) attrs[NSKernAttributeName] = @(kern);
    NSSize size = [text sizeWithAttributes:attrs];
    CGFloat y = rect.origin.y + (rect.size.height - size.height) / 2.0;
    [text drawInRect:NSMakeRect(rect.origin.x, y, rect.size.width, size.height) withAttributes:attrs];
}

static void EN10AnnoDrawIcon(uint32_t codepoint, NSRect rect, NSColor *color, CGFloat size)
{
    NSFont *font = EN10AnnoFAFont(size);
    CTFontRef ct = (__bridge CTFontRef)font;
    UniChar ch = (UniChar)(codepoint & 0xFFFF);
    CGGlyph glyph = 0;
    if (ct && CTFontGetGlyphsForCharacters(ct, &ch, &glyph, 1) && glyph != 0) {
        CGRect bbox = CTFontGetBoundingRectsForGlyphs(ct, kCTFontOrientationHorizontal, &glyph, NULL, 1);
        CGContextRef cg = [NSGraphicsContext currentContext].CGContext;
        if (cg) {
            CGContextSaveGState(cg);
            CGContextSetTextMatrix(cg, CGAffineTransformIdentity);
            CGContextSetFillColorWithColor(cg, color.CGColor);
            CGPoint pos = CGPointMake(NSMidX(rect) - bbox.size.width / 2.0 - bbox.origin.x,
                                      NSMidY(rect) - bbox.size.height / 2.0 - bbox.origin.y);
            CTFontDrawGlyphs(ct, &glyph, &pos, 1, cg);
            CGContextRestoreGState(cg);
            return;
        }
    }
    NSString *fallback = EN10AnnoIconString(codepoint);
    NSDictionary *attrs = @{NSFontAttributeName: font, NSForegroundColorAttributeName: color};
    NSSize sz = [fallback sizeWithAttributes:attrs];
    [fallback drawAtPoint:NSMakePoint(NSMidX(rect) - sz.width / 2.0, NSMidY(rect) - sz.height / 2.0)
           withAttributes:attrs];
}

/* 图标绕中心旋转绘制（画笔面板图钉的 -18° 姿态） */
static void EN10AnnoDrawIconRotated(uint32_t codepoint, NSPoint center, NSColor *color, CGFloat size, CGFloat angleDeg)
{
    CGContextRef cg = [NSGraphicsContext currentContext].CGContext;
    if (!cg) return;
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, center.x, center.y);
    CGContextRotateCTM(cg, angleDeg * M_PI / 180.0);
    EN10AnnoDrawIcon(codepoint, NSMakeRect(-size, -size, size * 2.0, size * 2.0), color, size);
    CGContextRestoreGState(cg);
}

/* ========== 墨迹模型 ========== */

typedef struct {
    CGFloat x;
    CGFloat y;
    CGFloat pressure;
} EN10AnnoPt;

static inline EN10AnnoPt EN10AnnoMakePt(CGFloat x, CGFloat y, CGFloat pressure)
{
    EN10AnnoPt pt;
    pt.x = x;
    pt.y = y;
    pt.pressure = pressure;
    return pt;
}

static inline CGFloat EN10AnnoClampPressure(CGFloat pressure)
{
    if (isnan(pressure)) pressure = 0.5;
    return MAX(0.08, MIN(1.0, pressure));
}

@interface EN10AnnoStroke : NSObject
@property (nonatomic, assign) BOOL isEraser;
@property (nonatomic, strong) NSColor *color;
@property (nonatomic, assign) CGFloat thickness;
@property (nonatomic, strong) NSMutableData *points;
- (void)addPoint:(EN10AnnoPt)pt;
- (NSUInteger)pointCount;
- (const EN10AnnoPt *)pointBytes;
- (EN10AnnoPt)lastPoint;
@end

@implementation EN10AnnoStroke
- (instancetype)init
{
    self = [super init];
    if (self) {
        _points = [NSMutableData data];
        _thickness = 4.0;
    }
    return self;
}
- (void)addPoint:(EN10AnnoPt)pt
{
    [self.points appendBytes:&pt length:sizeof(pt)];
}
- (NSUInteger)pointCount
{
    return self.points.length / sizeof(EN10AnnoPt);
}
- (const EN10AnnoPt *)pointBytes
{
    return (const EN10AnnoPt *)self.points.bytes;
}
- (EN10AnnoPt)lastPoint
{
    NSUInteger count = self.pointCount;
    if (count == 0) return EN10AnnoMakePt(0, 0, 0.5);
    return self.pointBytes[count - 1];
}
@end

/* 变宽丝带笔迹：精确移植黑板 drawInkStroke（抽稀 / 起笔渐入 / 末端收锋 / 法线轮廓 / 圆帽） */
static void EN10AnnoDrawRibbon(CGContextRef cg, EN10AnnoStroke *stroke)
{
    NSUInteger count = stroke.pointCount;
    if (count == 0) return;
    const EN10AnnoPt *pts = stroke.pointBytes;
    CGFloat base = MAX(0.8, stroke.thickness);

    if (count == 1) {
        CGFloat r0 = MAX(0.7, base * (0.35 + EN10AnnoClampPressure(pts[0].pressure) * 0.55));
        CGContextBeginPath(cg);
        CGContextAddArc(cg, pts[0].x, pts[0].y, r0, 0, M_PI * 2.0, 0);
        CGContextFillPath(cg);
        return;
    }

    /* 1. 抽稀：去掉 0.4px 内的冗余采样 */
    EN10AnnoPt *q = (EN10AnnoPt *)malloc(sizeof(EN10AnnoPt) * (count + 2));
    if (!q) return;
    NSUInteger n = 0;
    q[n++] = pts[0];
    for (NSUInteger i = 1; i < count; i++) {
        EN10AnnoPt pp = pts[i];
        EN10AnnoPt *last = &q[n - 1];
        CGFloat dx = pp.x - last->x, dy = pp.y - last->y;
        if (dx * dx + dy * dy < 0.16) {
            last->pressure = EN10AnnoClampPressure(pp.pressure);
            continue;
        }
        q[n++] = pp;
    }
    if (n == 1) {
        q[1] = q[0];
        q[1].x += 0.01;
        q[1].y += 0.01;
        q[1].pressure = EN10AnnoClampPressure(q[0].pressure);
        n = 2;
    }

    CGFloat *half = (CGFloat *)malloc(sizeof(CGFloat) * n);
    CGFloat *nx = (CGFloat *)malloc(sizeof(CGFloat) * n);
    CGFloat *ny = (CGFloat *)malloc(sizeof(CGFloat) * n);
    if (!half || !nx || !ny) {
        free(q); free(half); free(nx); free(ny);
        return;
    }

    for (NSUInteger j = 0; j < n; j++) {
        CGFloat t = (CGFloat)j / (CGFloat)(n - 1);
        CGFloat taper = 1.0;
        if (t > 0.88) taper = 1.0 - ((t - 0.88) / 0.12) * 0.42;
        if (t < 0.08) taper *= 0.62 + (t / 0.08) * 0.38;
        CGFloat w = base * (0.42 + EN10AnnoClampPressure(q[j].pressure) * 0.78) * taper;
        half[j] = MAX(0.62, w / 2.0);
    }

    /* 2. 法线（中心差分） */
    for (NSUInteger m = 0; m < n; m++) {
        EN10AnnoPt a = q[m == 0 ? 0 : m - 1];
        EN10AnnoPt b = q[m + 1 >= n ? n - 1 : m + 1];
        CGFloat vx = b.x - a.x, vy = b.y - a.y;
        CGFloat len = sqrt(vx * vx + vy * vy);
        if (len < 0.0001) len = 1.0;
        nx[m] = -vy / len;
        ny[m] = vx / len;
    }

    /* 3. 轮廓：左正向 -> 右端 -> 右反向 -> 闭合 */
    CGContextBeginPath(cg);
    CGContextMoveToPoint(cg, q[0].x + nx[0] * half[0], q[0].y + ny[0] * half[0]);
    for (NSUInteger k1 = 1; k1 + 1 < n; k1++) {
        CGFloat cx1 = q[k1].x + nx[k1] * half[k1];
        CGFloat cy1 = q[k1].y + ny[k1] * half[k1];
        CGFloat ex1 = q[k1 + 1].x + nx[k1 + 1] * half[k1 + 1];
        CGFloat ey1 = q[k1 + 1].y + ny[k1 + 1] * half[k1 + 1];
        CGContextAddQuadCurveToPoint(cg, cx1, cy1, (cx1 + ex1) / 2.0, (cy1 + ey1) / 2.0);
    }
    CGContextAddLineToPoint(cg, q[n - 1].x + nx[n - 1] * half[n - 1],
                            q[n - 1].y + ny[n - 1] * half[n - 1]);
    CGContextAddLineToPoint(cg, q[n - 1].x - nx[n - 1] * half[n - 1],
                            q[n - 1].y - ny[n - 1] * half[n - 1]);
    for (NSInteger k2 = (NSInteger)n - 2; k2 > 0; k2--) {
        CGFloat cx2 = q[k2].x - nx[k2] * half[k2];
        CGFloat cy2 = q[k2].y - ny[k2] * half[k2];
        CGFloat ex2 = q[k2 - 1].x - nx[k2 - 1] * half[k2 - 1];
        CGFloat ey2 = q[k2 - 1].y - ny[k2 - 1] * half[k2 - 1];
        CGContextAddQuadCurveToPoint(cg, cx2, cy2, (cx2 + ex2) / 2.0, (cy2 + ey2) / 2.0);
    }
    CGContextClosePath(cg);
    CGContextFillPath(cg);

    /* 两端圆帽 */
    CGFloat rStart = MIN(half[0], (n > 1 ? half[1] : half[0]) * 1.05);
    CGContextBeginPath(cg);
    CGContextAddArc(cg, q[0].x, q[0].y, rStart, 0, M_PI * 2.0, 0);
    CGContextFillPath(cg);
    CGContextBeginPath(cg);
    CGContextAddArc(cg, q[n - 1].x, q[n - 1].y, half[n - 1], 0, M_PI * 2.0, 0);
    CGContextFillPath(cg);

    free(q); free(half); free(nx); free(ny);
}

static void EN10AnnoDrawStroke(CGContextRef cg, EN10AnnoStroke *stroke)
{
    if (!cg || !stroke) return;
    NSUInteger count = stroke.pointCount;
    if (count == 0) return;

    CGContextSaveGState(cg);
    CGContextSetLineCap(cg, kCGLineCapRound);
    CGContextSetLineJoin(cg, kCGLineJoinRound);
    CGContextSetAllowsAntialiasing(cg, true);
    CGContextSetShouldAntialias(cg, true);

    if (stroke.isEraser) {
        /* 与黑板一致：destination-out 擦除，支持部分擦除与撤销 */
        const EN10AnnoPt *pts = stroke.pointBytes;
        CGFloat size = MAX(1.0, stroke.thickness);
        CGContextSetBlendMode(cg, kCGBlendModeDestinationOut);
        CGContextSetRGBFillColor(cg, 0, 0, 0, 1);
        CGContextSetRGBStrokeColor(cg, 0, 0, 0, 1);
        if (count == 1) {
            CGContextFillEllipseInRect(cg, CGRectMake(pts[0].x - size / 2.0, pts[0].y - size / 2.0, size, size));
        } else {
            CGContextBeginPath(cg);
            CGContextMoveToPoint(cg, pts[0].x, pts[0].y);
            for (NSUInteger i = 1; i < count; i++) {
                CGContextAddLineToPoint(cg, pts[i].x, pts[i].y);
            }
            CGContextSetLineWidth(cg, size);
            CGContextStrokePath(cg);
        }
    } else {
        NSColor *color = [stroke.color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
        if (!color) color = stroke.color ?: [NSColor redColor];
        CGFloat r = 0, g = 0, b = 0, a = 1;
        [color getRed:&r green:&g blue:&b alpha:&a];
        CGContextSetBlendMode(cg, kCGBlendModeNormal);
        CGContextSetRGBFillColor(cg, r, g, b, a);
        EN10AnnoDrawRibbon(cg, stroke);
    }
    CGContextRestoreGState(cg);
}

/* ========== 控制器内部接口 ========== */

@class EN10AnnoCanvasView;
@class EN10AnnoToolbarView;
@class EN10AnnoPanelView;

typedef NS_ENUM(NSInteger, EN10AnnoPanelKind) {
    EN10AnnoPanelKindPen = 0,
    EN10AnnoPanelKindEraser = 1
};

typedef NS_ENUM(NSInteger, EN10AnnoTool) {
    EN10AnnoToolPen = 0,
    EN10AnnoToolEraser = 1
};

typedef NS_ENUM(NSInteger, EN10AnnoPointerKind) {
    EN10AnnoPointerMouse = 0,
    EN10AnnoPointerTouch = 1,
    EN10AnnoPointerPen = 2
};

@interface EN10ScreenAnnotationController () <NSWindowDelegate>
@property (nonatomic, weak, readwrite, nullable) NSWindow *mainWindow;
@property (nonatomic, assign, readwrite, getter=isActive) BOOL active;
@property (nonatomic, assign) BOOL capturing;
@property (nonatomic, assign) NSInteger activeStopKind;
@property (nonatomic, assign) EN10AnnoTool selectedTool;
@property (nonatomic, assign) NSInteger penColorIndex;
@property (nonatomic, assign) CGFloat penWidth;
@property (nonatomic, assign) CGFloat eraserSize;
@property (nonatomic, assign) BOOL gestureEraser;
@property (nonatomic, assign) CGFloat gestureSens;
@property (nonatomic, assign) CGFloat contactBase;
@property (nonatomic, strong) NSWindow *overlayWindow;
@property (nonatomic, strong) EN10AnnoCanvasView *canvasView;
@property (nonatomic, strong) NSPanel *toolbarPanel;
@property (nonatomic, strong) EN10AnnoToolbarView *toolbarView;
@property (nonatomic, strong) NSPanel *secondaryPanel;
@property (nonatomic, strong) EN10AnnoPanelView *panelView;
@property (nonatomic, assign) BOOL panelOpen;
@property (nonatomic, assign) BOOL panelPinned;
@property (nonatomic, assign) EN10AnnoPanelKind panelKind;
@property (nonatomic, assign) BOOL hasBuiltWindows;
@property (nonatomic, assign) BOOL pendingStartAfterFullscreenExit;
@property (nonatomic, assign) BOOL restoreFullscreenAfterAnnotation;
@property (nonatomic, assign) NSInteger toolbarAnimToken;

- (NSColor *)currentPenColor;
@property (nonatomic, assign, readonly) BOOL eraserSelected;
- (BOOL)canUndoInk;
- (BOOL)hasInk;
- (void)beginCapturing;
- (void)reassertOverlayKeyForCapturing;
- (void)pauseCapturing;
- (void)toolbarSelectPen;
- (void)toolbarSelectEraser;
- (void)toolbarUndo;
- (void)toolbarClear;
- (void)toolbarStopKeep;
- (void)toolbarStopClear;
- (void)toolbarReturnToBoard;
- (void)selectPenColorAtIndex:(NSInteger)index;
- (void)setPenWidthValue:(CGFloat)value;
- (void)setEraserSizeValue:(CGFloat)value;
- (void)setGestureEraserEnabled:(BOOL)enabled;
- (void)toggleGestureEraser;
- (void)setGestureSensitivityValue:(CGFloat)value;
- (CGFloat)gestureThreshold;
- (void)noteContactSize:(CGFloat)contactSize;
- (BOOL)shouldGestureEraseWithContactSize:(CGFloat)contactSize kind:(EN10AnnoPointerKind)kind;
- (CGFloat)gestureEraseWidthWithContactSize:(CGFloat)contactSize;
- (void)eraserPanelClearAll;
- (void)togglePanelPin;
- (void)closeSecondaryPanel;
- (void)closeTransientPanel;
- (void)canvasInkDidChange;
@end

/* ========== 画布：全屏透明批注层 ========== */

@interface EN10AnnoOverlayWindow : NSWindow
@end
@implementation EN10AnnoOverlayWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface EN10AnnoPanel : NSPanel
@end
@implementation EN10AnnoPanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

static NSString *EN10AnnoTouchKey(NSTouch *touch)
{
    if (touch.identity) return [NSString stringWithFormat:@"touch-%@", touch.identity];
    return [NSString stringWithFormat:@"touch-anon-%p", touch];
}

/* 与黑板 S.touches 中的单条记录一一对应：
   每个 pointer 独立保存平滑坐标 / 速度 / 压力 / 手势橡皮标记，互不串线 */
@interface EN10AnnoPointerRec : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, assign) EN10AnnoPointerKind kind;
@property (nonatomic, strong) EN10AnnoStroke *stroke;
@property (nonatomic, assign) CGFloat smoothX, smoothY;
@property (nonatomic, assign) CGFloat lastX, lastY;
@property (nonatomic, assign) CGFloat lastT, lastV;
@property (nonatomic, assign) BOOL gesture;
@property (nonatomic, assign) CGFloat eraseW;
@property (nonatomic, assign) CGFloat ringX, ringY;
@property (nonatomic, assign) BOOL palm;
@property (nonatomic, assign) BOOL fromTouchMouse;
@property (nonatomic, strong) NSMutableSet<NSString *> *memberKeys;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSValue *> *memberPoints;
@end
@implementation EN10AnnoPointerRec
@end

@class EN10AnnoCanvasView;

/* Sidecar / 触控屏的直接触控在 macOS 上只通过手势识别器派发（不经过 mouseDown 响应链） */
@interface EN10AnnoTouchGestureRecognizer : NSGestureRecognizer
@property (nonatomic, weak) EN10AnnoCanvasView *canvas;
@property (nonatomic, strong) NSMutableSet<NSString *> *activeKeys;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSValue *> *lastPoints;
- (instancetype)initWithCanvas:(EN10AnnoCanvasView *)canvas;
- (void)abortTracking;
@end

@interface EN10AnnoCanvasView : NSView <NSGestureRecognizerDelegate>
@property (nonatomic, weak) EN10ScreenAnnotationController *controller;
@property (nonatomic, assign) BOOL capturing;
@property (nonatomic, strong) EN10AnnoTouchGestureRecognizer *touchRecognizer;
@property (nonatomic, strong, readonly) NSMutableArray<EN10AnnoStroke *> *strokes;
@property (nonatomic, assign, readonly) BOOL canUndoInk;
@property (nonatomic, assign, readonly) BOOL hasInk;
@property (nonatomic, assign, readonly) NSUInteger activePointerCount;
- (void)resetInk;
- (void)undoStroke;
- (void)clearInkUndoable;
- (void)clearInkAndHistory;
- (void)applyCursor;
- (void)invalidateCursorCache;
- (void)finishAllActiveStrokes;
- (void)finishAllTouchStrokes;
- (NSPoint)pointForTouch:(NSTouch *)touch;

/* 统一指针输入：鼠标 / 压感笔 / 直接触控 / 测试都走这一套黑板同款算法 */
- (void)beginPointerWithID:(NSString *)key point:(NSPoint)point kind:(EN10AnnoPointerKind)kind
              contactSize:(CGFloat)contactSize timestampMs:(CGFloat)now
                 pressure:(CGFloat)nativePressure hasNativePressure:(BOOL)hasNativePressure;
- (void)movePointerWithID:(NSString *)key point:(NSPoint)point timestampMs:(CGFloat)now
                 pressure:(CGFloat)nativePressure hasNativePressure:(BOOL)hasNativePressure;
- (void)endPointerWithID:(NSString *)key point:(NSPoint)point timestampMs:(CGFloat)now;
- (void)handleDirectTouchesBegan:(NSSet<NSTouch *> *)touches timestampMs:(CGFloat)now;
- (void)handleDirectTouchesMoved:(NSSet<NSTouch *> *)touches timestampMs:(CGFloat)now;
- (void)handleDirectTouchesEnded:(NSSet<NSTouch *> *)touches timestampMs:(CGFloat)now cancelled:(BOOL)cancelled;
- (void)noteDirectTouchActivity;
@end

@interface EN10AnnoCanvasView ()
@property (nonatomic, strong, readwrite) NSMutableArray<EN10AnnoStroke *> *strokes;
@property (nonatomic, strong) NSMutableArray<NSArray<EN10AnnoStroke *> *> *history;
@property (nonatomic, assign) NSInteger historyIndex;
@property (nonatomic, strong) NSMutableDictionary<NSString *, EN10AnnoPointerRec *> *pointerRecs;
@property (nonatomic, strong) NSMutableArray<NSString *> *pointerOrder;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *touchKeyToRecKey;
@property (nonatomic, assign) NSInteger palmCounter;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSCursor *> *cursorCache;
@property (nonatomic, strong) NSTrackingArea *trackingArea;
@property (nonatomic, assign) CFTimeInterval lastDirectTouchTime;
@property (nonatomic, assign) CFTimeInterval lastTouchMouseDownTime;
@end

@implementation EN10AnnoCanvasView

- (instancetype)initWithFrame:(NSRect)frameRect
{
    self = [super initWithFrame:frameRect];
    if (self) {
        _strokes = [NSMutableArray array];
        _history = [NSMutableArray arrayWithObject:@[]];
        _historyIndex = 0;
        _pointerRecs = [NSMutableDictionary dictionary];
        _pointerOrder = [NSMutableArray array];
        _touchKeyToRecKey = [NSMutableDictionary dictionary];
        _palmCounter = 0;
        _cursorCache = [NSMutableDictionary dictionary];
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor clearColor].CGColor;
        /* 触控屏 / Sidecar 直接触控：显式声明接收直接触控，手势识别器与触摸事件才都能收到 */
        self.allowedTouchTypes = NSTouchTypeMaskDirect;
        self.wantsRestingTouches = NO;
    }
    return self;
}

- (void)dealloc
{
    if (_touchRecognizer) {
        _touchRecognizer.delegate = nil;
        _touchRecognizer.enabled = NO;
    }
}

- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)isOpaque { return NO; }

- (BOOL)canUndoInk { return self.historyIndex > 0; }
- (BOOL)hasInk { return self.strokes.count > 0; }
- (NSUInteger)activePointerCount { return self.pointerRecs.count; }

- (void)setCapturing:(BOOL)capturing
{
    if (_capturing == capturing) return;
    _capturing = capturing;
    if (!capturing) {
        /* 与黑板失焦/切页一致：把已经落下的笔迹正常收笔，不丢墨 */
        [self finishAllActiveStrokes];
        self.touchRecognizer.enabled = NO;
        [self.touchRecognizer abortTracking];
    } else {
        self.touchRecognizer.enabled = YES;
    }
}

- (void)pushHistorySnapshot
{
    if (self.historyIndex + 1 < (NSInteger)self.history.count) {
        [self.history removeObjectsInRange:NSMakeRange(self.historyIndex + 1,
                                                        self.history.count - self.historyIndex - 1)];
    }
    [self.history addObject:[self.strokes copy]];
    self.historyIndex = (NSInteger)self.history.count - 1;
}

- (void)discardActivePointers
{
    [self.pointerRecs removeAllObjects];
    [self.pointerOrder removeAllObjects];
    [self.touchKeyToRecKey removeAllObjects];
    [self.touchRecognizer abortTracking];
}

- (void)resetInk
{
    [self discardActivePointers];
    [self.strokes removeAllObjects];
    [self.history removeAllObjects];
    [self.history addObject:@[]];
    self.historyIndex = 0;
    [self setNeedsDisplay:YES];
}

- (void)undoStroke
{
    if (self.historyIndex <= 0) return;
    [self discardActivePointers];
    self.historyIndex--;
    NSArray<EN10AnnoStroke *> *snap = self.history[(NSUInteger)self.historyIndex];
    self.strokes = [snap mutableCopy];
    [self.controller canvasInkDidChange];
    [self setNeedsDisplay:YES];
}

- (void)clearInkUndoable
{
    if (self.strokes.count == 0) {
        [self discardActivePointers];
        return;
    }
    [self discardActivePointers];
    [self.strokes removeAllObjects];
    [self pushHistorySnapshot];
    [self.controller canvasInkDidChange];
    [self setNeedsDisplay:YES];
}

- (void)clearInkAndHistory
{
    [self resetInk];
    [self.controller canvasInkDidChange];
}

/* ---- 光标：画笔为十字准星；橡皮与黑板一致为圆形橡皮光标 ---- */

- (NSCursor *)eraserCursorWithDiameter:(CGFloat)diameter
{
    CGFloat dim = MAX(12.0, MIN(240.0, round(diameter)));
    NSString *key = [NSString stringWithFormat:@"eraser-%.0f", dim];
    NSCursor *cached = self.cursorCache[key];
    if (cached) return cached;

    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(dim, dim)];
    [image lockFocus];
    NSRect outer = NSMakeRect(1.0, 1.0, dim - 2.0, dim - 2.0);
    NSBezierPath *shadowPath = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(outer, -0.5, -0.5)];
    [[NSColor colorWithWhite:0.0 alpha:0.22] setStroke];
    shadowPath.lineWidth = 3.0;
    [shadowPath stroke];
    NSBezierPath *disc = [NSBezierPath bezierPathWithOvalInRect:outer];
    [[NSColor colorWithWhite:1.0 alpha:0.28] setFill];
    [disc fill];
    [[NSColor colorWithSRGBRed:0.6 green:0.6 blue:0.6 alpha:1.0] setStroke];
    disc.lineWidth = 2.0;
    [disc stroke];
    [image unlockFocus];

    NSCursor *cursor = [[NSCursor alloc] initWithImage:image hotSpot:NSMakePoint(dim / 2.0, dim / 2.0)];
    if (cursor) self.cursorCache[key] = cursor;
    return cursor ?: [NSCursor crosshairCursor];
}

- (NSCursor *)currentCursor
{
    if (self.controller.eraserSelected) {
        return [self eraserCursorWithDiameter:self.controller.eraserSize];
    }
    return [NSCursor crosshairCursor];
}

- (void)invalidateCursorCache
{
    [self.cursorCache removeAllObjects];
}

- (void)applyCursor
{
    [self.window invalidateCursorRectsForView:self];
    if (self.capturing) {
        [[self currentCursor] set];
    }
}

- (void)resetCursorRects
{
    [super resetCursorRects];
    if (self.capturing) {
        [self addCursorRect:self.bounds cursor:[self currentCursor]];
    }
}

/* ---- 绘制 ---- */

- (void)drawEraserRingForRec:(EN10AnnoPointerRec *)rec cg:(CGContextRef)cg
{
    CGFloat diameter = MAX(12.0, MIN(240.0, rec.eraseW));
    CGRect r = CGRectMake(rec.ringX - diameter / 2.0, rec.ringY - diameter / 2.0, diameter, diameter);
    CGContextSaveGState(cg);
    CGContextSetBlendMode(cg, kCGBlendModeNormal);
    CGContextSetRGBStrokeColor(cg, 0.0, 0.0, 0.0, 0.22);
    CGContextSetLineWidth(cg, 3.0);
    CGContextStrokeEllipseInRect(cg, r);
    CGContextSetRGBFillColor(cg, 1.0, 1.0, 1.0, 0.28);
    CGContextFillEllipseInRect(cg, r);
    CGContextSetRGBStrokeColor(cg, 0.6, 0.6, 0.6, 1.0);
    CGContextSetLineWidth(cg, 2.0);
    CGContextStrokeEllipseInRect(cg, r);
    CGContextRestoreGState(cg);
}

- (void)drawRect:(NSRect)dirtyRect
{
    CGContextRef cg = [NSGraphicsContext currentContext].CGContext;
    if (!cg) return;
    CGContextClearRect(cg, dirtyRect);
    CGContextSetAllowsAntialiasing(cg, true);
    CGContextSetShouldAntialias(cg, true);
    for (EN10AnnoStroke *stroke in self.strokes) {
        EN10AnnoDrawStroke(cg, stroke);
    }
    for (NSString *key in self.pointerOrder) {
        EN10AnnoPointerRec *rec = self.pointerRecs[key];
        if (rec) EN10AnnoDrawStroke(cg, rec.stroke);
    }
    /* 手势橡皮 / 触控橡皮的圆环光标，与黑板 #eraser-cursor 同款 */
    for (NSString *key in self.pointerOrder) {
        EN10AnnoPointerRec *rec = self.pointerRecs[key];
        if (!rec) continue;
        if (rec.gesture || (rec.kind == EN10AnnoPointerTouch && rec.stroke.isEraser)) {
            [self drawEraserRingForRec:rec cg:cg];
        }
    }
}

/* ---- 输入：与黑板 onDown / onMove / onUp 的压力、平滑、补点逻辑一致 ---- */

- (void)noteDirectTouchActivity
{
    self.lastDirectTouchTime = CACurrentMediaTime();
}

/* 真触控屏 / Sidecar 上，系统会把直接触控同时合成成 subtype=Touch 的鼠标事件。
   只有在直接触控真正活跃（手势识别器已拿到 NSTouch）时才忽略这些合成事件，
   避免一指画两笔；如果设备（如远程触控 / 某些触控笔驱动）只发 subtype=Touch
   的鼠标事件而没有 NSTouch，就把它当普通单指针处理，不能直接丢掉。 */
- (BOOL)shouldIgnoreTouchSynthesizedMouseEvent:(NSEvent *)event
{
    CFTimeInterval now = CACurrentMediaTime();
    EN10AnnoTouchGestureRecognizer *rec = self.touchRecognizer;
    /* activeKeys 仅在 0.5s 内确有直接触控活动时才算数，避免异常丢 touchesEnded 后永久丢掉鼠标事件 */
    BOOL directActive = (rec && rec.enabled && rec.activeKeys.count > 0 &&
                         self.lastDirectTouchTime > 0.0 && now - self.lastDirectTouchTime < 0.5);
    /* 手指按在屏幕上期间，AppKit 合成的单指鼠标事件（subtype 可能是 0 也可能是 Touch）
       全部忽略，统一交给直接触控路径，避免一笔画两遍；手指抬起后物理鼠标立刻恢复 */
    if (directActive) return YES;
    if (event.subtype != NSEventSubtypeTouch) return NO;
    BOOL recentDirect = (self.lastDirectTouchTime > 0.0 && now - self.lastDirectTouchTime < 0.18);
    return recentDirect;
}

- (BOOL)tabletPressureForEvent:(NSEvent *)event outValue:(CGFloat *)outValue
{
    if (event.subtype == NSEventSubtypeTabletPoint) {
        float pr = event.pressure;
        if (pr > 0.0f && pr <= 1.0f) {
            if (outValue) *outValue = (CGFloat)pr;
            return YES;
        }
    }
    return NO;
}

- (void)beginPointerWithID:(NSString *)key point:(NSPoint)point kind:(EN10AnnoPointerKind)kind
              contactSize:(CGFloat)contactSize timestampMs:(CGFloat)now
                 pressure:(CGFloat)nativePressure hasNativePressure:(BOOL)hasNativePressure
{
    if (!self.capturing || key.length == 0 || self.pointerRecs[key]) return;
    EN10ScreenAnnotationController *ctl = self.controller;
    if (!ctl) return;

    BOOL eraserTool = ctl.eraserSelected;
    BOOL gesture = NO;
    if (!eraserTool) {
        /* 已经有一根手指在写时，第二根落下不判手掌——否则多指书写会被当成橡皮（与黑板一致） */
        BOOL multi = self.pointerRecs.count > 0;
        if (!multi && ctl.selectedTool == EN10AnnoToolPen &&
            [ctl shouldGestureEraseWithContactSize:contactSize kind:kind]) {
            gesture = YES;
        }
        if (!gesture && ctl.selectedTool == EN10AnnoToolPen) {
            [ctl noteContactSize:contactSize];
        }
    }

    BOOL isEraser = eraserTool || gesture;
    CGFloat eraseW = gesture ? [ctl gestureEraseWidthWithContactSize:contactSize] : ctl.eraserSize;
    EN10AnnoStroke *stroke = [[EN10AnnoStroke alloc] init];
    stroke.isEraser = isEraser;
    stroke.thickness = isEraser ? eraseW : ctl.penWidth;
    stroke.color = isEraser ? [NSColor blackColor] : ctl.currentPenColor;

    CGFloat p0 = 0.5;
    if (!isEraser && kind == EN10AnnoPointerPen && hasNativePressure && nativePressure > 0) {
        p0 = EN10AnnoClampPressure(nativePressure);
    }
    [stroke addPoint:EN10AnnoMakePt(point.x, point.y, p0)];

    EN10AnnoPointerRec *rec = [[EN10AnnoPointerRec alloc] init];
    rec.key = key;
    rec.kind = kind;
    rec.stroke = stroke;
    rec.smoothX = rec.lastX = rec.ringX = point.x;
    rec.smoothY = rec.lastY = rec.ringY = point.y;
    rec.lastT = now;
    rec.lastV = 0.72;
    rec.gesture = gesture;
    rec.eraseW = eraseW;

    self.pointerRecs[key] = rec;
    [self.pointerOrder addObject:key];
    [self setNeedsDisplay:YES];
}

- (void)movePointerWithID:(NSString *)key point:(NSPoint)point timestampMs:(CGFloat)now
                 pressure:(CGFloat)nativePressure hasNativePressure:(BOOL)hasNativePressure
{
    EN10AnnoPointerRec *rec = self.pointerRecs[key];
    if (!rec) return;
    EN10AnnoStroke *el = rec.stroke;
    BOOL isEraser = el.isEraser;

    CGFloat rawDx = point.x - rec.smoothX;
    CGFloat rawDy = point.y - rec.smoothY;
    CGFloat rawDist = sqrt(rawDx * rawDx + rawDy * rawDy);
    CGFloat k = isEraser ? 0.92 : MIN(0.94, 0.62 + rawDist * 0.055);
    rec.smoothX += rawDx * k;
    rec.smoothY += rawDy * k;
    if (!isEraser && rawDist > 80) {
        rec.smoothX = point.x;
        rec.smoothY = point.y;
    }
    CGFloat sx = rec.smoothX, sy = rec.smoothY;

    CGFloat dx = sx - rec.lastX;
    CGFloat dy = sy - rec.lastY;
    CGFloat dist2 = dx * dx + dy * dy;
    if (dist2 < 0.16) return;

    if (dist2 > 900 && !isEraser) {
        NSInteger steps = MIN(6, (NSInteger)floor(sqrt(dist2) / 24.0));
        CGFloat prevP = [el pointCount] > 0 ? [el lastPoint].pressure : 0.6;
        for (NSInteger s1 = 1; s1 < steps; s1++) {
            CGFloat tt = (CGFloat)s1 / (CGFloat)steps;
            [el addPoint:EN10AnnoMakePt(rec.lastX + dx * tt, rec.lastY + dy * tt, prevP)];
        }
    }

    CGFloat dt = MAX(now - rec.lastT, 1.0);
    CGFloat speed = sqrt(dist2) / dt;
    rec.lastV = rec.lastV * 0.72 + speed * 0.28;

    CGFloat pressure;
    if (!isEraser && rec.kind == EN10AnnoPointerPen && hasNativePressure &&
        nativePressure > 0 && nativePressure != 0.5 && nativePressure < 1.0) {
        pressure = nativePressure;
    } else {
        pressure = MAX(0.42, MIN(0.94, 0.94 - rec.lastV * 0.46));
    }
    if (!isEraser && [el pointCount] > 0) {
        pressure = [el lastPoint].pressure * 0.72 + pressure * 0.28;
    }
    [el addPoint:EN10AnnoMakePt(sx, sy, pressure)];

    rec.lastX = sx;
    rec.lastY = sy;
    rec.lastT = now;
    rec.ringX = sx;
    rec.ringY = sy;
    [self setNeedsDisplay:YES];
}

- (BOOL)finishPointerKey:(NSString *)key endPoint:(NSPoint)point hasEndPoint:(BOOL)hasEndPoint
{
    EN10AnnoPointerRec *rec = self.pointerRecs[key];
    if (!rec) return NO;
    EN10AnnoStroke *el = rec.stroke;
    if (hasEndPoint) {
        EN10AnnoPt last = [el lastPoint];
        CGFloat dx = point.x - last.x, dy = point.y - last.y;
        if (dx * dx + dy * dy > 1.0) {
            [el addPoint:EN10AnnoMakePt(point.x, point.y, last.pressure)];
        }
    }
    [self.strokes addObject:el];
    [self.pointerRecs removeObjectForKey:key];
    [self.pointerOrder removeObject:key];
    NSMutableArray<NSString *> *drop = [NSMutableArray array];
    for (NSString *tk in self.touchKeyToRecKey) {
        if ([self.touchKeyToRecKey[tk] isEqualToString:key]) [drop addObject:tk];
    }
    [self.touchKeyToRecKey removeObjectsForKeys:drop];
    return YES;
}

- (void)endPointerWithID:(NSString *)key point:(NSPoint)point timestampMs:(CGFloat)now
{
    (void)now;
    BOOL committed = [self finishPointerKey:key endPoint:point hasEndPoint:YES];
    if (committed) {
        [self pushHistorySnapshot];
        [self.controller canvasInkDidChange];
    }
    [self setNeedsDisplay:YES];
}

- (void)finishAllActiveStrokes
{
    if (self.pointerRecs.count == 0) return;
    NSArray<NSString *> *keys = [self.pointerOrder copy];
    BOOL committed = NO;
    for (NSString *key in keys) {
        if ([self finishPointerKey:key endPoint:NSZeroPoint hasEndPoint:NO]) committed = YES;
    }
    [self.pointerRecs removeAllObjects];
    [self.pointerOrder removeAllObjects];
    [self.touchKeyToRecKey removeAllObjects];
    if (committed) {
        [self pushHistorySnapshot];
        [self.controller canvasInkDidChange];
    }
    [self setNeedsDisplay:YES];
}

- (void)finishAllTouchStrokes
{
    if (self.pointerRecs.count == 0) return;
    NSMutableArray<NSString *> *touchKeys = [NSMutableArray array];
    for (NSString *key in self.pointerOrder) {
        EN10AnnoPointerRec *rec = self.pointerRecs[key];
        if (rec && rec.kind == EN10AnnoPointerTouch) [touchKeys addObject:key];
    }
    BOOL committed = NO;
    for (NSString *key in touchKeys) {
        if ([self finishPointerKey:key endPoint:NSZeroPoint hasEndPoint:NO]) committed = YES;
    }
    if (committed) {
        [self pushHistorySnapshot];
        [self.controller canvasInkDidChange];
    }
    [self setNeedsDisplay:YES];
}

/* ---- 鼠标 / 数位板 / 远程触控合成的鼠标事件：统一走同一条绘制路径 ---- */

- (void)mouseDown:(NSEvent *)event
{
    if (!self.capturing) return;
    if ([self shouldIgnoreTouchSynthesizedMouseEvent:event]) return;
    /* 实际输入（App 未激活 / 覆盖层不是 key 时）先确保窗口拿到焦点，
       否则真实鼠标的第一次落笔可能被系统吞掉，而合成事件不受影响 */
    if (!NSApp.isActive) EN10AnnoActivateApplication();
    if (!self.window.isKeyWindow) [self.window makeKeyWindow];
    [self.window makeFirstResponder:self];
    [self.controller closeTransientPanel];

    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    BOOL tablet = (event.subtype == NSEventSubtypeTabletPoint);
    CGFloat nativePressure = 0.5;
    BOOL hasNative = [self tabletPressureForEvent:event outValue:&nativePressure];
    EN10AnnoPointerKind kind = (tablet && hasNative) ? EN10AnnoPointerPen : EN10AnnoPointerMouse;
    [self beginPointerWithID:@"mouse" point:point kind:kind contactSize:0.0
                  timestampMs:event.timestamp * 1000.0 pressure:nativePressure hasNativePressure:hasNative];
    self.lastTouchMouseDownTime = CACurrentMediaTime();
    if (event.subtype == NSEventSubtypeTouch) {
        EN10AnnoPointerRec *rec = self.pointerRecs[@"mouse"];
        if (rec) rec.fromTouchMouse = YES;
    }
}

- (void)mouseDragged:(NSEvent *)event
{
    if (!self.capturing || [self shouldIgnoreTouchSynthesizedMouseEvent:event]) return;
    if (!self.pointerRecs[@"mouse"]) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat nativePressure = 0.5;
    BOOL hasNative = [self tabletPressureForEvent:event outValue:&nativePressure];
    [self movePointerWithID:@"mouse" point:point timestampMs:event.timestamp * 1000.0
                   pressure:nativePressure hasNativePressure:hasNative];
}

- (void)mouseUp:(NSEvent *)event
{
    if ([self shouldIgnoreTouchSynthesizedMouseEvent:event]) {
        /* 触控合成的抬起不能留下未收笔的 mouse 记录，否则下一笔鼠标会被 beginPointer 直接挡掉 */
        if (self.pointerRecs[@"mouse"]) {
            [self dropPointerRec:@"mouse"];
            [self setNeedsDisplay:YES];
        }
        return;
    }
    if (!self.pointerRecs[@"mouse"]) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    [self endPointerWithID:@"mouse" point:point timestampMs:event.timestamp * 1000.0];
}

/* ---- 直接触控（触控屏 / Sidecar）：多指并行 + 手掌聚簇手势橡皮 ---- */

- (NSPoint)pointForTouch:(NSTouch *)touch
{
    /* macOS 27 直接触控：normalizedPosition 只对间接触控（触控板）有效，
       对触控屏 / Sidecar / 虚拟 HID 触控屏调用会直接抛 NSTouch 内部断言；
       直接用 locationInView:（文档明确只对 direct touch 有效）取视图坐标。 */
    NSPoint p = [touch locationInView:self];
    if (!isfinite(p.x) || !isfinite(p.y)) return NSZeroPoint;
    return p;
}

- (NSPoint)centroidForPalmRec:(EN10AnnoPointerRec *)rec
{
    CGFloat sx = 0.0, sy = 0.0;
    NSInteger n = 0;
    for (NSString *key in rec.memberKeys) {
        NSValue *v = rec.memberPoints[key];
        if (!v) continue;
        NSPoint p = v.pointValue;
        sx += p.x;
        sy += p.y;
        n++;
    }
    if (n == 0) return NSMakePoint(rec.ringX, rec.ringY);
    return NSMakePoint(sx / (CGFloat)n, sy / (CGFloat)n);
}

- (void)dropPointerRec:(NSString *)key
{
    [self.pointerRecs removeObjectForKey:key];
    [self.pointerOrder removeObject:key];
}

- (void)handleDirectTouchesBegan:(NSSet<NSTouch *> *)touches timestampMs:(CGFloat)now
{
    if (!self.capturing || touches.count == 0) return;
    /* 若系统先派发了合成鼠标事件、紧接着才送到 NSTouch（同一根手指），
       撤掉那笔尚未提交的合成鼠标墨迹，改由多指直接触控接管，避免画两笔 */
    EN10AnnoPointerRec *synth = self.pointerRecs[@"mouse"];
    NSPoint firstTouchPoint = NSZeroPoint;
    BOOL hasFirstTouchPoint = NO;
    for (NSTouch *touch in touches) {
        if (EN10AnnoTouchKey(touch).length > 0) {
            firstTouchPoint = [self pointForTouch:touch];
            hasFirstTouchPoint = YES;
            break;
        }
    }
    if (synth && hasFirstTouchPoint) {
        CFTimeInterval sinceMouseDown = CACurrentMediaTime() - self.lastTouchMouseDownTime;
        CGFloat dx = synth.smoothX - firstTouchPoint.x;
        CGFloat dy = synth.smoothY - firstTouchPoint.y;
        BOOL nearTouch = (dx * dx + dy * dy) <= 60.0 * 60.0;
        /* 同一根手指的合成鼠标事件可能先于 NSTouch 到达（subtype 不一定是 Touch），
           只要刚按下且落点与手指重合，就撤掉那笔尚未提交的鼠标墨迹，改由触控接管 */
        if (synth.fromTouchMouse || (sinceMouseDown >= 0.0 && sinceMouseDown < 0.35 && nearTouch)) {
            [self dropPointerRec:@"mouse"];
            [self setNeedsDisplay:YES];
        }
    }

    NSMutableArray<NSString *> *newKeys = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSValue *> *points = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSValue *> *normPoints = [NSMutableDictionary dictionary];
    NSRect bounds = self.bounds;
    CGFloat bw = MAX(1.0, NSWidth(bounds));
    CGFloat bh = MAX(1.0, NSHeight(bounds));
    for (NSTouch *touch in touches) {
        NSString *key = EN10AnnoTouchKey(touch);
        if (key.length == 0 || self.touchKeyToRecKey[key] || self.pointerRecs[key]) continue;
        [newKeys addObject:key];
        NSPoint p = [self pointForTouch:touch];
        points[key] = [NSValue valueWithPoint:p];
        normPoints[key] = [NSValue valueWithPoint:NSMakePoint(p.x / bw, p.y / bh)];
    }
    if (newKeys.count == 0) return;

    /* macOS 不公开 NSTouch 接触面积：把「同一时刻 3 个以上紧邻落点」视为手掌，
       按聚簇规模与扩散度折算等效接触面积，再走与黑板完全相同的阈值公式。 */
    BOOL noActivePointer = (self.pointerRecs.count == 0);
    if (noActivePointer && newKeys.count >= 3) {
        CGFloat minX = 1.0, maxX = 0.0, minY = 1.0, maxY = 0.0;
        for (NSString *key in newKeys) {
            NSPoint np = [normPoints[key] pointValue];
            minX = MIN(minX, np.x); maxX = MAX(maxX, np.x);
            minY = MIN(minY, np.y); maxY = MAX(maxY, np.y);
        }
        CGFloat spread = sqrt((maxX - minX) * (maxX - minX) + (maxY - minY) * (maxY - minY));
        CGFloat cs = MIN(110.0, 70.0 + 10.0 * (CGFloat)(newKeys.count - 3) + 40.0 * spread);
        if (spread <= 0.38 &&
            [self.controller shouldGestureEraseWithContactSize:cs kind:EN10AnnoPointerTouch]) {
            CGFloat cx = 0.0, cy = 0.0;
            for (NSString *key in newKeys) {
                NSPoint p = [points[key] pointValue];
                cx += p.x;
                cy += p.y;
            }
            cx /= (CGFloat)newKeys.count;
            cy /= (CGFloat)newKeys.count;
            NSString *recKey = [NSString stringWithFormat:@"palm-%ld", (long)++self.palmCounter];
            [self beginPointerWithID:recKey point:NSMakePoint(cx, cy) kind:EN10AnnoPointerTouch
                          contactSize:cs timestampMs:now pressure:0.5 hasNativePressure:NO];
            EN10AnnoPointerRec *rec = self.pointerRecs[recKey];
            if (rec && rec.gesture) {
                rec.palm = YES;
                rec.memberKeys = [NSMutableSet setWithArray:newKeys];
                rec.memberPoints = [points mutableCopy];
                for (NSString *key in newKeys) self.touchKeyToRecKey[key] = recKey;
                return;
            }
            /* 未进入手势橡皮（例如灵敏度被调低）则退回逐指绘制 */
            [self dropPointerRec:recKey];
        }
    }

    for (NSString *key in newKeys) {
        NSPoint p = [points[key] pointValue];
        [self beginPointerWithID:key point:p kind:EN10AnnoPointerTouch
                      contactSize:18.0 timestampMs:now pressure:0.5 hasNativePressure:NO];
        if (self.pointerRecs[key]) self.touchKeyToRecKey[key] = key;
    }
}

- (void)handleDirectTouchesMoved:(NSSet<NSTouch *> *)touches timestampMs:(CGFloat)now
{
    for (NSTouch *touch in touches) {
        NSString *key = EN10AnnoTouchKey(touch);
        NSString *recKey = self.touchKeyToRecKey[key];
        if (recKey.length == 0) continue;
        EN10AnnoPointerRec *rec = self.pointerRecs[recKey];
        if (!rec) continue;
        NSPoint p = [self pointForTouch:touch];
        if (rec.palm) {
            rec.memberPoints[key] = [NSValue valueWithPoint:p];
            NSPoint c = [self centroidForPalmRec:rec];
            [self movePointerWithID:recKey point:c timestampMs:now pressure:0.5 hasNativePressure:NO];
        } else {
            [self movePointerWithID:recKey point:p timestampMs:now pressure:0.5 hasNativePressure:NO];
        }
    }
}

- (void)handleDirectTouchesEnded:(NSSet<NSTouch *> *)touches timestampMs:(CGFloat)now cancelled:(BOOL)cancelled
{
    (void)cancelled; /* 黑板 touchcancel 也走 flushTouches 正常收笔 */
    BOOL committed = NO;
    for (NSTouch *touch in touches) {
        NSString *key = EN10AnnoTouchKey(touch);
        NSString *recKey = self.touchKeyToRecKey[key];
        if (recKey.length == 0) continue;
        EN10AnnoPointerRec *rec = self.pointerRecs[recKey];
        if (!rec) {
            [self.touchKeyToRecKey removeObjectForKey:key];
            continue;
        }
        NSPoint p = [self pointForTouch:touch];
        if (rec.palm) {
            if (rec.memberKeys.count == 0) {
                [self.touchKeyToRecKey removeObjectForKey:key];
                continue;
            }
            rec.memberPoints[key] = [NSValue valueWithPoint:p];
            NSPoint allCenter = [self centroidForPalmRec:rec];
            [rec.memberKeys removeObject:key];
            [self.touchKeyToRecKey removeObjectForKey:key];
            if (rec.memberKeys.count == 0) {
                if ([self finishPointerKey:recKey endPoint:allCenter hasEndPoint:YES]) committed = YES;
            } else {
                [rec.memberPoints removeObjectForKey:key];
                NSPoint remainCenter = [self centroidForPalmRec:rec];
                [self movePointerWithID:recKey point:remainCenter timestampMs:now pressure:0.5 hasNativePressure:NO];
            }
        } else {
            if ([self finishPointerKey:recKey endPoint:p hasEndPoint:YES]) committed = YES;
            [self.touchKeyToRecKey removeObjectForKey:key];
        }
    }
    if (committed) {
        [self pushHistorySnapshot];
        [self.controller canvasInkDidChange];
    }
    [self setNeedsDisplay:YES];
}

#pragma mark - NSGestureRecognizerDelegate

- (BOOL)gestureRecognizerShouldBegin:(NSGestureRecognizer *)gestureRecognizer
{
    return self.capturing;
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(NSTouch *)touch
{
    return self.capturing;
}

- (BOOL)gestureRecognizer:(NSGestureRecognizer *)gestureRecognizer shouldAttemptToRecognizeWithEvent:(NSEvent *)event
{
    /* 触控识别器只负责 direct touch；鼠标 / 触控板 / 数位板事件流完全放行给 mouseDown/Dragged/Up，
       避免自定义识别器参与鼠标事件流后占住 exclusive view 把后续鼠标拖拽吞掉 */
    if (gestureRecognizer == self.touchRecognizer) return NO;
    return YES;
}

- (void)keyDown:(NSEvent *)event
{
    if (event.keyCode == 53) { /* Esc：停止批注并保留批注（停留在屏幕） */
        [self.controller toolbarStopKeep];
        return;
    }
    if (event.modifierFlags & NSEventModifierFlagCommand) {
        NSString *lower = event.charactersIgnoringModifiers.lowercaseString;
        if ([lower isEqualToString:@"z"]) {
            [self.controller toolbarUndo];
            return;
        }
    }
    [super keyDown:event];
}

@end

/* ========== 直接触控识别器：仅接收 direct touch（鼠标/数位板仍走 mouse 事件） ========== */

@implementation EN10AnnoTouchGestureRecognizer

- (instancetype)initWithCanvas:(EN10AnnoCanvasView *)canvas
{
    self = [super initWithTarget:nil action:nil];
    if (self) {
        _canvas = canvas;
        _activeKeys = [NSMutableSet set];
        _lastPoints = [NSMutableDictionary dictionary];
        self.allowedTouchTypes = NSTouchTypeMaskDirect;
        self.delaysPrimaryMouseButtonEvents = NO;
        self.delaysSecondaryMouseButtonEvents = NO;
        self.delaysOtherMouseButtonEvents = NO;
        self.enabled = NO;
    }
    return self;
}

- (void)reset
{
    [super reset];
    [self.activeKeys removeAllObjects];
    [self.lastPoints removeAllObjects];
}

- (void)abortTracking
{
    [self.activeKeys removeAllObjects];
    [self.lastPoints removeAllObjects];
    if (self.state == NSGestureRecognizerStateBegan || self.state == NSGestureRecognizerStateChanged) {
        self.state = NSGestureRecognizerStateCancelled;
    }
}

- (NSSet<NSTouch *> *)touchesInEvent:(NSEvent *)event phase:(NSTouchPhase)phase
{
    NSSet<NSTouch *> *set = [event touchesMatchingPhase:phase inView:self.view];
    if (set.count > 0) return set;
    NSMutableSet<NSTouch *> *out = [NSMutableSet set];
    for (NSTouch *t in [event touchesForView:self.view]) {
        if ((t.phase & phase) != 0) [out addObject:t];
    }
    return out;
}

- (void)updateCachedPoints:(NSSet<NSTouch *> *)touches
{
    for (NSTouch *t in touches) {
        NSString *key = EN10AnnoTouchKey(t);
        if (key.length) self.lastPoints[key] = [NSValue valueWithPoint:[self.canvas pointForTouch:t]];
    }
}

- (NSPoint)locationInView:(nullable NSView *)view
{
    if (self.activeKeys.count == 0 || !self.canvas) return NSZeroPoint;
    CGFloat sx = 0.0, sy = 0.0;
    NSInteger n = 0;
    for (NSString *key in self.activeKeys) {
        NSValue *v = self.lastPoints[key];
        if (!v) continue;
        NSPoint p = v.pointValue;
        sx += p.x;
        sy += p.y;
        n++;
    }
    if (n == 0) return NSZeroPoint;
    NSPoint p = NSMakePoint(sx / (CGFloat)n, sy / (CGFloat)n);
    if (view && self.view && view != self.view) return [self.view convertPoint:p toView:view];
    return p;
}

- (void)touchesBeganWithEvent:(NSEvent *)event
{
    [super touchesBeganWithEvent:event];
    if (!self.canvas || !self.canvas.capturing) return;
    NSSet<NSTouch *> *began = [self touchesInEvent:event phase:NSTouchPhaseBegan];
    if (began.count == 0) return;
    [self.canvas noteDirectTouchActivity];
    for (NSTouch *t in began) {
        NSString *key = EN10AnnoTouchKey(t);
        if (key.length) [self.activeKeys addObject:key];
    }
    [self updateCachedPoints:began];
    [self.canvas handleDirectTouchesBegan:began timestampMs:event.timestamp * 1000.0];
    if (self.state == NSGestureRecognizerStatePossible) {
        self.state = NSGestureRecognizerStateBegan;
    } else if (self.state == NSGestureRecognizerStateBegan || self.state == NSGestureRecognizerStateChanged) {
        self.state = NSGestureRecognizerStateChanged;
    }
}

- (void)touchesMovedWithEvent:(NSEvent *)event
{
    [super touchesMovedWithEvent:event];
    if (!self.canvas || !self.canvas.capturing) return;
    NSSet<NSTouch *> *moved = [self touchesInEvent:event phase:NSTouchPhaseMoved];
    if (moved.count == 0) return;
    [self.canvas noteDirectTouchActivity];
    [self updateCachedPoints:moved];
    [self.canvas handleDirectTouchesMoved:moved timestampMs:event.timestamp * 1000.0];
    if (self.state == NSGestureRecognizerStateBegan || self.state == NSGestureRecognizerStateChanged) {
        self.state = NSGestureRecognizerStateChanged;
    }
}

- (void)touchesEndedWithEvent:(NSEvent *)event
{
    [super touchesEndedWithEvent:event];
    NSSet<NSTouch *> *ended = [self touchesInEvent:event phase:NSTouchPhaseEnded];
    if (ended.count > 0 && self.canvas) [self.canvas noteDirectTouchActivity];
    [self updateCachedPoints:ended];
    if (self.canvas) {
        [self.canvas handleDirectTouchesEnded:ended timestampMs:event.timestamp * 1000.0 cancelled:NO];
        if (ended.count == 0) [self.canvas finishAllTouchStrokes];
    }
    for (NSTouch *t in ended) {
        NSString *key = EN10AnnoTouchKey(t);
        [self.activeKeys removeObject:key];
        [self.lastPoints removeObjectForKey:key];
    }
    if (self.state == NSGestureRecognizerStateBegan || self.state == NSGestureRecognizerStateChanged) {
        if (ended.count == 0) [self.activeKeys removeAllObjects];
        self.state = (self.activeKeys.count == 0) ? NSGestureRecognizerStateEnded : NSGestureRecognizerStateChanged;
    }
}

- (void)touchesCancelledWithEvent:(NSEvent *)event
{
    [super touchesCancelledWithEvent:event];
    NSSet<NSTouch *> *cancelled = [self touchesInEvent:event phase:NSTouchPhaseCancelled];
    if (cancelled.count == 0) cancelled = [event touchesForView:self.view];
    if (self.canvas) {
        [self.canvas noteDirectTouchActivity];
        if (cancelled.count > 0) {
            [self.canvas handleDirectTouchesEnded:cancelled timestampMs:event.timestamp * 1000.0 cancelled:YES];
        } else {
            [self.canvas finishAllTouchStrokes];
        }
    }
    [self.activeKeys removeAllObjects];
    [self.lastPoints removeAllObjects];
    if (self.state == NSGestureRecognizerStateBegan || self.state == NSGestureRecognizerStateChanged) {
        self.state = NSGestureRecognizerStateCancelled;
    }
}

@end

/* ========== 底栏：与黑板底栏同款胶囊 + Font Awesome 图标 + 绿色指示块 ========== */

typedef NS_ENUM(NSInteger, EN10AnnoTBItemKind) {
    EN10AnnoTBItemPen = 0,
    EN10AnnoTBItemEraser,
    EN10AnnoTBItemUndo,
    EN10AnnoTBItemClear,
    EN10AnnoTBItemDivider,
    EN10AnnoTBItemStopKeep,
    EN10AnnoTBItemStopClear,
    EN10AnnoTBItemReturn
};

@interface EN10AnnoTBItem : NSObject
@property (nonatomic, assign) EN10AnnoTBItemKind kind;
@property (nonatomic, assign) uint32_t icon;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *tooltip;
@property (nonatomic, assign) NSRect rect;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL isTool;
@end
@implementation EN10AnnoTBItem
@end

static CGFloat EN10AnnoToolbarWidth(void)
{
    return kAnnoToolbarPadding * 2.0 + kAnnoToolItemW * 7.0 + kAnnoDividerMargin * 2.0 + 1.0;
}

/* ---- iPad 式「液态玻璃」底栏：多层高光 / 折射 / 内缘描边 + 玻璃指示块 ---- */

static void EN10AnnoDrawLiquidGlassCapsule(CGContextRef cg, NSRect bounds, CGFloat radius)
{
    /* iOS 26 液态玻璃（参考 xiaofangstudio/liquid-glass-web）：
       清透玻璃体（tint ≈ 0.08）+ 棱边色散 + 高光内缘 + 底部内阴影，
       避免大块灰色渐变把后面的屏幕内容糊住。 */
    CGRect r = NSRectToCGRect(NSInsetRect(bounds, 0.5, 0.5));
    CGFloat rr = MAX(2.0, radius - 0.5);
    CGPathRef capsule = CGPathCreateWithRoundedRect(r, rr, rr, NULL);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGFloat twoLocs[2] = {0.0, 1.0};
    CGFloat H = CGRectGetHeight(r);

    CGContextSaveGState(cg);
    CGContextAddPath(cg, capsule);
    CGContextClip(cg);

    /* 1) 清透主体：极薄白色染色 + 轻微竖向透光，不遮住背后桌面 */
    CGContextSetFillColorWithColor(cg, EN10AnnoWhite(0.06).CGColor);
    CGContextFillRect(cg, r);

    NSArray *bodyColors = @[
        (id)EN10AnnoWhite(0.15).CGColor,
        (id)EN10AnnoWhite(0.02).CGColor,
        (id)EN10AnnoWhite(0.0).CGColor,
        (id)EN10AnnoWhite(0.05).CGColor
    ];
    CGFloat bodyLocs[4] = {0.0, 0.22, 0.68, 1.0};
    CGGradientRef bodyGrad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)bodyColors, bodyLocs);
    CGContextDrawLinearGradient(cg, bodyGrad,
                                CGPointMake(CGRectGetMidX(r), CGRectGetMaxY(r)),
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r)), 0);
    CGGradientRelease(bodyGrad);

    /* 2) 顶部窄条镜面高光（沿棱边，而不是整块泛白） */
    NSArray *sheenColors = @[(id)EN10AnnoWhite(0.30).CGColor, (id)EN10AnnoWhite(0.0).CGColor];
    CGGradientRef sheen = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)sheenColors, twoLocs);
    CGContextSaveGState(cg);
    CGContextSetBlendMode(cg, kCGBlendModeScreen);
    CGContextDrawLinearGradient(cg, sheen,
                                CGPointMake(CGRectGetMidX(r), CGRectGetMaxY(r)),
                                CGPointMake(CGRectGetMidX(r), CGRectGetMaxY(r) - 12.0), 0);
    CGContextRestoreGState(cg);
    CGGradientRelease(sheen);

    /* 3) 底部内阴影：对应 reference 的 inset 0 -10px 25px rgba(0,0,0,.15) */
    CGFloat shadeH = MIN(24.0, H * 0.44);
    NSArray *shadeColors = @[
        (id)EN10AnnoRGBA(0, 0, 0, 0.0).CGColor,
        (id)EN10AnnoRGBA(0, 0, 0, 0.19).CGColor
    ];
    CGGradientRef shade = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)shadeColors, twoLocs);
    CGContextDrawLinearGradient(cg, shade,
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r) + shadeH),
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r)), 0);
    CGGradientRelease(shade);

    /* 4) 圆角端部的镜面反光（左右各一小片，像玻璃棱边聚光） */
    NSArray *lensColors = @[(id)EN10AnnoWhite(0.26).CGColor, (id)EN10AnnoWhite(0.0).CGColor];
    CGGradientRef lensGrad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)lensColors, twoLocs);
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, CGRectGetMinX(r) + H * 0.34, CGRectGetMaxY(r) - H * 0.22);
    CGContextScaleCTM(cg, 1.0, 0.55);
    CGContextDrawRadialGradient(cg, lensGrad, CGPointZero, 0.0, CGPointZero, H * 0.52, 0);
    CGContextRestoreGState(cg);
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, CGRectGetMaxX(r) - H * 0.34, CGRectGetMaxY(r) - H * 0.22);
    CGContextScaleCTM(cg, 1.0, 0.55);
    CGContextDrawRadialGradient(cg, lensGrad, CGPointZero, 0.0, CGPointZero, H * 0.52, 0);
    CGContextRestoreGState(cg);
    CGGradientRelease(lensGrad);

    /* 5) 棱边色散：左端偏青、右端偏暖粉，仅 3px 宽，模拟折射分光 */
    CGContextSaveGState(cg);
    CGContextAddPath(cg, capsule);
    CGContextSetLineWidth(cg, 3.2);
    CGContextReplacePathWithStrokedPath(cg);
    CGContextClip(cg);
    NSArray *dispColors = @[
        (id)EN10AnnoRGBA(120, 218, 255, 0.30).CGColor,
        (id)EN10AnnoRGBA(120, 218, 255, 0.10).CGColor,
        (id)EN10AnnoWhite(0.0).CGColor,
        (id)EN10AnnoRGBA(255, 150, 224, 0.08).CGColor,
        (id)EN10AnnoRGBA(255, 150, 224, 0.26).CGColor
    ];
    CGFloat dispLocs[5] = {0.0, 0.12, 0.38, 0.82, 1.0};
    CGGradientRef dispGrad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)dispColors, dispLocs);
    CGContextSetBlendMode(cg, kCGBlendModeScreen);
    CGContextDrawLinearGradient(cg, dispGrad,
                                CGPointMake(CGRectGetMinX(r), CGRectGetMidY(r)),
                                CGPointMake(CGRectGetMaxX(r), CGRectGetMidY(r)), 0);
    CGGradientRelease(dispGrad);
    CGContextRestoreGState(cg);

    /* 6) 棱边高光内缘：顶部最亮，腰线收暗，底部留一道反光 */
    CGContextSaveGState(cg);
    CGContextAddPath(cg, capsule);
    CGContextSetLineWidth(cg, 2.4);
    CGContextReplacePathWithStrokedPath(cg);
    CGContextClip(cg);
    NSArray *innerRimColors = @[
        (id)EN10AnnoWhite(0.58).CGColor,
        (id)EN10AnnoWhite(0.16).CGColor,
        (id)EN10AnnoWhite(0.06).CGColor,
        (id)EN10AnnoWhite(0.24).CGColor
    ];
    CGFloat innerRimLocs[4] = {0.0, 0.26, 0.70, 1.0};
    CGGradientRef innerRim = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)innerRimColors, innerRimLocs);
    CGContextDrawLinearGradient(cg, innerRim,
                                CGPointMake(CGRectGetMidX(r), CGRectGetMaxY(r)),
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r)), 0);
    CGGradientRelease(innerRim);
    CGContextRestoreGState(cg);

    CGContextRestoreGState(cg);

    /* 7) 外缘 1px 亮边：清晰勾出玻璃胶囊轮廓 */
    CGContextSaveGState(cg);
    CGContextAddPath(cg, capsule);
    CGContextSetLineWidth(cg, 1.0);
    CGContextReplacePathWithStrokedPath(cg);
    CGContextClip(cg);
    NSArray *rimColors = @[
        (id)EN10AnnoWhite(0.86).CGColor,
        (id)EN10AnnoWhite(0.30).CGColor,
        (id)EN10AnnoWhite(0.16).CGColor,
        (id)EN10AnnoWhite(0.40).CGColor
    ];
    CGFloat rimLocs[4] = {0.0, 0.30, 0.72, 1.0};
    CGGradientRef rim = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)rimColors, rimLocs);
    CGContextDrawLinearGradient(cg, rim,
                                CGPointMake(CGRectGetMidX(r), CGRectGetMaxY(r)),
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r)), 0);
    CGGradientRelease(rim);
    CGContextRestoreGState(cg);

    CGPathRelease(capsule);
    CGColorSpaceRelease(cs);
}

static void EN10AnnoDrawGlassIndicator(CGContextRef cg, NSRect ind)
{
    CGRect r = NSRectToCGRect(ind);
    CGFloat rad = r.size.height / 2.0;
    CGPathRef path = CGPathCreateWithRoundedRect(CGRectInset(r, 0.5, 0.5), rad - 0.5, rad - 0.5, NULL);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGFloat twoLocs[2] = {0.0, 0.96};

    /* 悬浮投影 + 绿色底 */
    CGContextSaveGState(cg);
    CGContextSetShadowWithColor(cg, CGSizeMake(0.0, -3.0), 9.0,
                                EN10AnnoRGBA(45, 195, 96, 0.42).CGColor);
    CGContextSetFillColorWithColor(cg, EN10AnnoRGBA(45, 195, 96, 0.92).CGColor);
    CGContextAddPath(cg, path);
    CGContextFillPath(cg);
    CGContextRestoreGState(cg);

    CGContextSaveGState(cg);
    CGContextAddPath(cg, path);
    CGContextClip(cg);

    NSArray *bodyColors = @[
        (id)EN10AnnoRGBA(112, 240, 156, 0.95).CGColor,
        (id)EN10AnnoRGBA(45, 195, 96, 0.93).CGColor,
        (id)EN10AnnoRGBA(27, 160, 76, 0.95).CGColor
    ];
    CGFloat bodyLocs[3] = {0.0, 0.46, 1.0};
    CGGradientRef body = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)bodyColors, bodyLocs);
    CGContextDrawLinearGradient(cg, body,
                                CGPointMake(CGRectGetMidX(r), CGRectGetMaxY(r)),
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r)), 0);
    CGGradientRelease(body);

    /* 顶部镜面反射 */
    NSArray *hiColors = @[(id)EN10AnnoWhite(0.52).CGColor, (id)EN10AnnoWhite(0.0).CGColor];
    CGGradientRef hi = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)hiColors, twoLocs);
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, CGRectGetMidX(r) - r.size.width * 0.12, CGRectGetMaxY(r) - 2.0);
    CGContextScaleCTM(cg, 1.0, 0.42);
    CGContextDrawRadialGradient(cg, hi, CGPointZero, 0.0, CGPointZero, r.size.width * 0.44, 0);
    CGContextRestoreGState(cg);
    CGGradientRelease(hi);

    /* 底部压暗，让玻璃块有厚度 */
    NSArray *shadeColors = @[(id)EN10AnnoRGBA(0, 72, 30, 0.30).CGColor,
                             (id)EN10AnnoRGBA(0, 72, 30, 0.0).CGColor];
    CGGradientRef shade = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)shadeColors, twoLocs);
    CGContextDrawLinearGradient(cg, shade,
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r)),
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r) + 16.0), 0);
    CGGradientRelease(shade);
    CGContextRestoreGState(cg);

    /* 内缘描边 */
    CGContextSaveGState(cg);
    CGContextAddPath(cg, path);
    CGContextSetLineWidth(cg, 1.2);
    CGContextReplacePathWithStrokedPath(cg);
    CGContextClip(cg);
    NSArray *rimColors = @[(id)EN10AnnoWhite(0.66).CGColor,
                           (id)EN10AnnoWhite(0.12).CGColor,
                           (id)EN10AnnoWhite(0.32).CGColor];
    CGFloat rimLocs[3] = {0.0, 0.55, 1.0};
    CGGradientRef rim = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)rimColors, rimLocs);
    CGContextDrawLinearGradient(cg, rim,
                                CGPointMake(CGRectGetMidX(r), CGRectGetMaxY(r)),
                                CGPointMake(CGRectGetMidX(r), CGRectGetMinY(r)), 0);
    CGGradientRelease(rim);
    CGContextRestoreGState(cg);

    CGPathRelease(path);
    CGColorSpaceRelease(cs);
}

@interface EN10AnnoToolbarView : NSView
@property (nonatomic, weak) EN10ScreenAnnotationController *controller;
@property (nonatomic, strong) NSArray<EN10AnnoTBItem *> *items;
@property (nonatomic, assign) NSInteger hoveredIndex;
@property (nonatomic, assign) NSInteger pressedIndex;
@property (nonatomic, assign) BOOL usesNativeGlass;
@property (nonatomic, strong) NSTrackingArea *trackingArea;
/* iOS 26 液态玻璃指示块：左右两条边分别用独立弹簧推进，
   移动时前缘先走、宽度被拉长再回弹，配合竖向压扁形成“液态聚拢”。 */
@property (nonatomic, assign) CGFloat indLeft;
@property (nonatomic, assign) CGFloat indRight;
@property (nonatomic, assign) CGFloat indVLeft;
@property (nonatomic, assign) CGFloat indVRight;
@property (nonatomic, assign) CGFloat indTargetLeft;
@property (nonatomic, assign) CGFloat indTargetRight;
@property (nonatomic, assign) BOOL indicatorReady;
@property (nonatomic, assign) CFTimeInterval animLastTime;
@property (nonatomic, strong) NSTimer *indicatorTimer;
@property (nonatomic, assign) NSInteger activePopIndex;
@property (nonatomic, assign) CFTimeInterval activePopStart;
@property (nonatomic, assign) NSInteger bounceIndex;
@property (nonatomic, assign) CFTimeInterval bounceStart;
@property (nonatomic, assign) BOOL bounceActive;
@property (nonatomic, assign) CGFloat pointerX;
@property (nonatomic, assign) BOOL pointerInside;
- (NSSize)preferredSize;
- (void)reloadItems;
- (void)resetIndicator;
- (void)stopIndicatorTimer;
- (void)pulseGlassBody;
- (NSRect)screenRectForKind:(EN10AnnoTBItemKind)kind;
@end

@implementation EN10AnnoToolbarView

- (instancetype)initWithFrame:(NSRect)frameRect
{
    self = [super initWithFrame:frameRect];
    if (self) {
        _hoveredIndex = -1;
        _pressedIndex = -1;
        _bounceIndex = -1;
        _activePopIndex = -1;
        _pointerInside = NO;
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor clearColor].CGColor;
    }
    return self;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)isOpaque { return NO; }

- (NSSize)preferredSize
{
    return NSMakeSize(EN10AnnoToolbarWidth(), kAnnoToolbarHeight);
}

- (void)dealloc
{
    [_indicatorTimer invalidate];
}

- (void)stopIndicatorTimer
{
    [self.indicatorTimer invalidate];
    self.indicatorTimer = nil;
    self.animLastTime = 0;
}

- (void)resetIndicator
{
    [self stopIndicatorTimer];
    self.indicatorReady = NO;
    self.indVLeft = 0;
    self.indVRight = 0;
    self.activePopIndex = -1;
    self.activePopStart = 0;
    self.bounceIndex = -1;
    self.bounceActive = NO;
    [self setNeedsDisplay:YES];
}

- (void)startIndicatorTimer
{
    if (self.indicatorTimer) return;
    self.animLastTime = CACurrentMediaTime();
    self.indicatorTimer = [NSTimer timerWithTimeInterval:1.0 / 120.0
                                                  target:self
                                                selector:@selector(indicatorTick:)
                                                userInfo:nil
                                                 repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.indicatorTimer forMode:NSRunLoopCommonModes];
}

- (NSRect)indicatorRect
{
    CGFloat w = MAX(kAnnoToolItemW * 0.72, self.indRight - self.indLeft);
    CGFloat stretch = MAX(0.0, w - kAnnoToolItemW);
    CGFloat speed = fabs(self.indVLeft + self.indVRight) * 0.5;
    /* 移动时上下略压扁、左右被前缘拉长；到站后由欠阻尼弹簧回弹，像一滴液体被吸附到按钮上 */
    CGFloat squish = MIN(4.6, stretch * 0.15 + MIN(2.2, speed * 0.0032));
    NSRect ind = NSMakeRect(self.indLeft,
                            kAnnoToolbarPadding + squish * 0.5,
                            w,
                            kAnnoToolItemH - squish);
    return ind;
}

- (CGFloat)releaseScaleYForIndex:(NSInteger)index now:(CFTimeInterval)now
{
    if (!self.bounceActive || self.bounceIndex != index) return 1.0;
    CGFloat t = (CGFloat)(now - self.bounceStart);
    if (t < 0.0) t = 0.0;
    if (t > 0.58) return 1.0;
    /* 松手后欠阻尼弹簧回弹：先略微反弹过头，再收回到 1（体积守恒：拉高时略收窄） */
    CGFloat omega = 25.0, zeta = 0.38;
    CGFloat wd = omega * sqrt(1.0 - zeta * zeta);
    CGFloat x0 = -0.075;
    CGFloat v0 = 3.6;
    CGFloat decay = exp(-zeta * omega * t);
    CGFloat y = decay * (x0 * cos(wd * t) +
                         ((v0 + zeta * omega * x0) / wd) * sin(wd * t));
    return MAX(0.90, MIN(1.085, 1.0 + y));
}

- (CGFloat)popScaleForIndex:(NSInteger)index now:(CFTimeInterval)now
{
    if (index != self.activePopIndex || self.activePopStart <= 0.0) return 1.0;
    CGFloat t = (CGFloat)(now - self.activePopStart);
    if (t < 0.0 || t > 0.5) return 1.0;
    return 1.0 + 0.17 * exp(-8.0 * t) * sin(17.0 * t);
}

- (void)indicatorTick:(NSTimer *)timer
{
    CFTimeInterval now = CACurrentMediaTime();
    if (self.animLastTime <= 0.0) self.animLastTime = now - 1.0 / 120.0;
    CGFloat dt = (CGFloat)(now - self.animLastTime);
    self.animLastTime = now;
    dt = MAX(1.0 / 240.0, MIN(1.0 / 30.0, dt));

    BOOL moving = NO;
    if (self.indicatorReady) {
        NSInteger steps = MAX(1, (NSInteger)ceil(dt / (1.0 / 240.0)));
        CGFloat h = dt / (CGFloat)steps;
        for (NSInteger i = 0; i < steps; i++) {
            CGFloat aL = -430.0 * (self.indLeft - self.indTargetLeft) - 27.0 * self.indVLeft;
            CGFloat aR = -520.0 * (self.indRight - self.indTargetRight) - 25.0 * self.indVRight;
            self.indVLeft += aL * h;
            self.indLeft += self.indVLeft * h;
            self.indVRight += aR * h;
            self.indRight += self.indVRight * h;
        }
        if (fabs(self.indLeft - self.indTargetLeft) < 0.12 &&
            fabs(self.indRight - self.indTargetRight) < 0.12 &&
            fabs(self.indVLeft) < 1.2 && fabs(self.indVRight) < 1.2) {
            self.indLeft = self.indTargetLeft;
            self.indRight = self.indTargetRight;
            self.indVLeft = 0.0;
            self.indVRight = 0.0;
        } else {
            moving = YES;
        }
    }

    BOOL popAlive = NO;
    if (self.activePopStart > 0.0) {
        if (now - self.activePopStart < 0.5) popAlive = YES;
        else self.activePopStart = 0.0;
    }
    BOOL bounceAlive = NO;
    if (self.bounceActive) {
        if (now - self.bounceStart < 0.58) bounceAlive = YES;
        else {
            self.bounceActive = NO;
            self.bounceIndex = -1;
        }
    }

    [self setNeedsDisplay:YES];
    if (!moving && !popAlive && !bounceAlive) [self stopIndicatorTimer];
}

- (EN10AnnoTBItem *)addItem:(EN10AnnoTBItemKind)kind icon:(uint32_t)icon label:(NSString *)label
                    tooltip:(NSString *)tooltip width:(CGFloat)width x:(CGFloat *)px
{
    EN10AnnoTBItem *item = [[EN10AnnoTBItem alloc] init];
    item.kind = kind;
    item.icon = icon;
    item.label = label;
    item.tooltip = tooltip;
    item.rect = NSMakeRect(*px, kAnnoToolbarPadding, width, kAnnoToolItemH);
    item.enabled = YES;
    item.isTool = (kind == EN10AnnoTBItemPen || kind == EN10AnnoTBItemEraser);
    *px += width;
    return item;
}

- (void)reloadItems
{
    if (!self.controller) return;
    NSMutableArray<EN10AnnoTBItem *> *items = [NSMutableArray array];
    CGFloat x = kAnnoToolbarPadding;

    [items addObject:[self addItem:EN10AnnoTBItemPen icon:EN10FAIconPen label:@"画笔"
                           tooltip:@"画笔（点按开始批注；再点调整颜色和粗细）" width:kAnnoToolItemW x:&x]];
    [items addObject:[self addItem:EN10AnnoTBItemEraser icon:EN10FAIconEraser label:@"橡皮"
                           tooltip:@"橡皮" width:kAnnoToolItemW x:&x]];
    [items addObject:[self addItem:EN10AnnoTBItemUndo icon:EN10FAIconUndo label:@"撤销"
                           tooltip:@"撤销" width:kAnnoToolItemW x:&x]];
    [items addObject:[self addItem:EN10AnnoTBItemClear icon:EN10FAIconTrash label:@"清空"
                           tooltip:@"清空屏幕批注" width:kAnnoToolItemW x:&x]];

    EN10AnnoTBItem *divider = [self addItem:EN10AnnoTBItemDivider icon:0 label:@"" tooltip:@""
                                       width:kAnnoDividerMargin * 2.0 + 1.0 x:&x];
    [items addObject:divider];

    [items addObject:[self addItem:EN10AnnoTBItemStopKeep icon:EN10FAIconPause label:@"停止并保留"
                           tooltip:@"停止批注并保留批注（不返回黑板）" width:kAnnoToolItemW x:&x]];
    [items addObject:[self addItem:EN10AnnoTBItemStopClear icon:EN10FAIconBroom label:@"停止并清屏"
                           tooltip:@"停止批注并清屏（不返回黑板）" width:kAnnoToolItemW x:&x]];
    [items addObject:[self addItem:EN10AnnoTBItemReturn icon:EN10FAIconArrowLeft label:@"返回黑板"
                           tooltip:@"停止批注、清屏并返回黑板" width:kAnnoToolItemW x:&x]];

    for (EN10AnnoTBItem *item in items) {
        if (item.kind == EN10AnnoTBItemUndo) item.enabled = self.controller.canUndoInk;
        else if (item.kind == EN10AnnoTBItemClear) item.enabled = self.controller.hasInk;
    }
    self.items = items;

    /* 悬停提示（三个停止按钮写清完整功能） */
    [self removeAllToolTips];
    for (EN10AnnoTBItem *item in items) {
        if (item.kind == EN10AnnoTBItemDivider || item.tooltip.length == 0) continue;
        [self addToolTipRect:item.rect owner:self userData:(__bridge void *)item];
    }

    /* 绿色液态玻璃指示块跟随当前高亮项：通常为画笔 / 橡皮，停止后停在被按下的停止按钮 */
    CGFloat targetLeft = kAnnoToolbarPadding;
    NSInteger activeIndex = -1;
    for (NSUInteger i = 0; i < items.count; i++) {
        if ([self isItemActive:items[i]]) {
            activeIndex = (NSInteger)i;
            targetLeft = items[i].rect.origin.x;
            break;
        }
    }
    CGFloat targetRight = targetLeft + kAnnoToolItemW;
    if (!self.indicatorReady) {
        self.indicatorReady = YES;
        self.indLeft = targetLeft;
        self.indRight = targetRight;
        self.indVLeft = 0.0;
        self.indVRight = 0.0;
        self.indTargetLeft = targetLeft;
        self.indTargetRight = targetRight;
    } else if (fabs(targetLeft - self.indTargetLeft) > 0.1 ||
               fabs(targetRight - self.indTargetRight) > 0.1) {
        CGFloat dx = targetLeft - self.indLeft;
        /* 前缘先出发，后缘稍慢：途中拉长、到站回弹聚拢 */
        if (dx >= 0.0) self.indVRight += dx * 2.2;
        else self.indVLeft += dx * 2.2;
        self.indTargetLeft = targetLeft;
        self.indTargetRight = targetRight;
        if (activeIndex >= 0) {
            self.activePopIndex = activeIndex;
            self.activePopStart = CACurrentMediaTime();
        }
        [self pulseGlassBody];
        [self startIndicatorTimer];
    }
    [self setNeedsDisplay:YES];
}

/* 选中项切换时整条玻璃底栏做一次极轻的横向拉伸 / 竖向压扁回弹，
   配合指示块滑动，模拟 iOS 26 液态玻璃被“拨动”后的形变波。 */
- (void)pulseGlassBody
{
    CALayer *layer = self.window.contentView.layer;
    if (!layer) return;
    CAKeyframeAnimation *sx = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
    sx.values = @[@1.0, @1.018, @0.995, @1.006, @1.0];
    sx.keyTimes = @[@0.0, @0.26, @0.58, @0.82, @1.0];
    sx.duration = 0.46;
    sx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [layer addAnimation:sx forKey:@"en10-lg-pulse-x"];

    CAKeyframeAnimation *sy = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
    sy.values = @[@1.0, @0.988, @1.006, @0.997, @1.0];
    sy.keyTimes = @[@0.0, @0.26, @0.58, @0.82, @1.0];
    sy.duration = 0.46;
    sy.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [layer addAnimation:sy forKey:@"en10-lg-pulse-y"];
}

- (BOOL)isItemActive:(EN10AnnoTBItem *)item
{
    NSInteger stopKind = self.controller.activeStopKind;
    if (stopKind == (NSInteger)EN10AnnoTBItemStopKeep ||
        stopKind == (NSInteger)EN10AnnoTBItemStopClear) {
        return item.kind == (EN10AnnoTBItemKind)stopKind;
    }
    if (item.kind == EN10AnnoTBItemPen) return !self.controller.eraserSelected;
    if (item.kind == EN10AnnoTBItemEraser) return self.controller.eraserSelected;
    return NO;
}

- (NSInteger)indexAtPoint:(NSPoint)point
{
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

- (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)point userData:(void *)userData
{
    if (!userData) return nil;
    EN10AnnoTBItem *item = (__bridge EN10AnnoTBItem *)userData;
    return item.tooltip;
}

- (void)mouseMoved:(NSEvent *)event
{
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    self.pointerInside = YES;
    self.pointerX = point.x;
    NSInteger idx = [self indexAtPoint:point];
    if (idx != self.hoveredIndex) {
        self.hoveredIndex = idx;
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }

- (void)mouseExited:(NSEvent *)event
{
    self.pointerInside = NO;
    if (self.hoveredIndex != -1) {
        self.hoveredIndex = -1;
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event
{
    /* 真实鼠标 / 触屏落在非激活面板上时，先确保 App 真正回到前台，
       后续覆盖层 makeKeyWindow 才会被系统接受（合成事件不走这条路径） */
    if (!NSApp.isActive) EN10AnnoActivateApplication();
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    self.pointerInside = YES;
    self.pointerX = point.x;
    NSInteger idx = [self indexAtPoint:point];
    if (idx < 0) {
        [self.controller closeTransientPanel];
        [self.window performWindowDragWithEvent:event];
        return;
    }
    EN10AnnoTBItem *item = self.items[(NSUInteger)idx];
    if (item.kind == EN10AnnoTBItemDivider) {
        [self.controller closeTransientPanel];
        [self.window performWindowDragWithEvent:event];
        return;
    }
    if (!item.enabled) return;
    if (!item.isTool) [self.controller closeTransientPanel];
    self.bounceActive = NO;
    self.bounceIndex = -1;
    self.pressedIndex = idx;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    if (self.pressedIndex < 0) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    self.pointerX = point.x;
    self.pointerInside = YES;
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
    /* 松手果冻回弹（与 iOS 26 按压松手一致） */
    self.bounceIndex = pressed;
    self.bounceStart = CACurrentMediaTime();
    self.bounceActive = YES;
    [self startIndicatorTimer];
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self indexAtPoint:point];
    if (idx != pressed || pressed >= (NSInteger)self.items.count) {
        [self setNeedsDisplay:YES];
        return;
    }
    EN10AnnoTBItem *item = self.items[(NSUInteger)pressed];
    [self setNeedsDisplay:YES];
    if (!item.enabled) return;

    EN10ScreenAnnotationController *controller = self.controller;
    switch (item.kind) {
        case EN10AnnoTBItemPen:       [controller toolbarSelectPen]; break;
        case EN10AnnoTBItemEraser:    [controller toolbarSelectEraser]; break;
        case EN10AnnoTBItemUndo:      [controller toolbarUndo]; break;
        case EN10AnnoTBItemClear:     [controller toolbarClear]; break;
        case EN10AnnoTBItemStopKeep:  [controller toolbarStopKeep]; break;
        case EN10AnnoTBItemStopClear: [controller toolbarStopClear]; break;
        case EN10AnnoTBItemReturn:    [controller toolbarReturnToBoard]; break;
        default: break;
    }
    /* 工具栏是悬浮非激活面板：点完工具后若仍在批注态，把 key window 还给全屏覆盖层 */
    [controller reassertOverlayKeyForCapturing];
}

- (NSRect)screenRectForKind:(EN10AnnoTBItemKind)kind
{
    for (EN10AnnoTBItem *item in self.items) {
        if (item.kind == kind) {
            NSRect winRect = [self convertRect:item.rect toView:nil];
            return [self.window convertRectToScreen:winRect];
        }
    }
    NSRect winRect = [self convertRect:self.bounds toView:nil];
    return [self.window convertRectToScreen:winRect];
}

- (void)drawItemButton:(EN10AnnoTBItem *)item index:(NSUInteger)index
{
    BOOL hovered = (self.hoveredIndex == (NSInteger)index);
    BOOL pressed = (self.pressedIndex == (NSInteger)index);
    BOOL active = [self isItemActive:item];
    CFTimeInterval now = CACurrentMediaTime();

    NSRect rect = item.rect;
    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;

    /* 按压果冻：按住时横向略张开、纵向压扁；松手走欠阻尼弹簧回弹，先冲过 1 再收回 */
    CGFloat scaleY = 1.0;
    CGFloat scaleX = 1.0;
    if (pressed && item.enabled) {
        scaleX = 1.055;
        scaleY = 0.925;
    } else if (self.bounceActive) {
        scaleY = [self releaseScaleYForIndex:(NSInteger)index now:now];
        if (fabs(scaleY - 1.0) > 0.002) scaleX = 1.0 + (1.0 - scaleY) * 0.75;
        else { scaleX = 1.0; scaleY = 1.0; }
    }
    BOOL transformed = (ctx && (fabs(scaleX - 1.0) > 0.001 || fabs(scaleY - 1.0) > 0.001));
    if (transformed) {
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx, NSMidX(rect), NSMidY(rect));
        CGContextScaleCTM(ctx, scaleX, scaleY);
        CGContextTranslateCTM(ctx, -NSMidX(rect), -NSMidY(rect));
    }

    if (!active && item.enabled && (pressed || hovered)) {
        NSRect pill = NSInsetRect(rect, 1.0, 0.0);
        NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:pill
                                                                 xRadius:kAnnoToolItemH / 2.0
                                                                 yRadius:kAnnoToolItemH / 2.0];
        if (ctx && pressed) {
            CGContextSaveGState(ctx);
            CGContextSetShadowWithColor(ctx, CGSizeMake(0.0, -1.5), 8.0, EN10AnnoWhite(0.28).CGColor);
            [EN10AnnoWhite(0.20) setFill];
            [pillPath fill];
            CGContextRestoreGState(ctx);
        } else {
            [EN10AnnoWhite(0.09) setFill];
            [pillPath fill];
        }
        if (hovered) {
            [EN10AnnoWhite(0.16) setStroke];
            pillPath.lineWidth = 1.0;
            [pillPath stroke];
        }
    }

    NSColor *color;
    if (active) color = [NSColor whiteColor];
    else if (!item.enabled) color = EN10AnnoWhite(0.30);
    else if (hovered) color = EN10AnnoWhite(0.96);
    else color = EN10AnnoWhite(0.70);

    NSRect iconRect = NSMakeRect(rect.origin.x, rect.origin.y + 19.0, rect.size.width, 22.0);
    NSRect labelRect = NSMakeRect(rect.origin.x, rect.origin.y + 6.0, rect.size.width, 13.0);

    /* 选中项图标弹跳：被液态指示块“吸住”时轻轻弹一下 */
    CGFloat pop = [self popScaleForIndex:(NSInteger)index now:now];
    if (ctx && fabs(pop - 1.0) > 0.001) {
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx, NSMidX(iconRect), NSMidY(iconRect));
        CGContextScaleCTM(ctx, pop, pop);
        CGContextTranslateCTM(ctx, -NSMidX(iconRect), -NSMidY(iconRect));
        EN10AnnoDrawIcon(item.icon, iconRect, color, 18.0);
        CGContextRestoreGState(ctx);
    } else {
        EN10AnnoDrawIcon(item.icon, iconRect, color, 18.0);
    }
    EN10AnnoDrawText(item.label, labelRect, [NSFont systemFontOfSize:9.5 weight:NSFontWeightRegular],
                     color, NSTextAlignmentCenter, 0.0);

    if (transformed) {
        CGContextRestoreGState(ctx);
    }
}

- (void)drawPointerGlow:(CGContextRef)cg
{
    if (!self.pointerInside) return;
    CGFloat radius = kAnnoToolbarCorner - 0.5;
    CGPathRef clip = CGPathCreateWithRoundedRect(CGRectInset(NSRectToCGRect(self.bounds), 0.5, 0.5),
                                                 radius, radius, NULL);
    CGContextSaveGState(cg);
    CGContextAddPath(cg, clip);
    CGContextClip(cg);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    NSArray *cols = @[
        (id)EN10AnnoWhite(0.16).CGColor,
        (id)EN10AnnoWhite(0.05).CGColor,
        (id)EN10AnnoWhite(0.0).CGColor
    ];
    CGFloat locs[3] = {0.0, 0.46, 1.0};
    CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)cols, locs);
    CGPoint center = CGPointMake(self.pointerX, NSMidY(self.bounds));
    CGContextDrawRadialGradient(cg, grad, center, 0.0, center, 132.0, 0);
    CGGradientRelease(grad);
    CGColorSpaceRelease(cs);
    CGContextRestoreGState(cg);
    CGPathRelease(clip);
}

- (void)drawRect:(NSRect)dirtyRect
{
    if (!self.controller) return;
    CGContextRef cg = [NSGraphicsContext currentContext].CGContext;
    if (!cg) return;

    /* 旧系统用自绘液态玻璃胶囊；macOS 26+ 由系统 NSGlassEffectView 提供真实折射 */
    if (!self.usesNativeGlass) {
        EN10AnnoDrawLiquidGlassCapsule(cg, self.bounds, kAnnoToolbarCorner);
    }

    /* 玻璃质感绿色指示块（在按钮下面）；iOS 26 液态形态：随移动拉长、压扁、回弹 */
    if (self.indicatorReady) {
        EN10AnnoDrawGlassIndicator(cg, [self indicatorRect]);
    }
    /* 指针柔光：光标划过玻璃时一点高光跟着指尖走（iOS 26 interactive glass） */
    [self drawPointerGlow:cg];

    for (NSUInteger i = 0; i < self.items.count; i++) {
        EN10AnnoTBItem *item = self.items[i];
        if (item.kind == EN10AnnoTBItemDivider) {
            NSRect r = NSMakeRect(NSMidX(item.rect) - 0.5, NSMidY(item.rect) - 12.0, 1.0, 24.0);
            NSBezierPath *dp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:0.5 yRadius:0.5];
            [EN10AnnoWhite(0.26) setFill];
            [dp fill];
            NSRect hl = NSMakeRect(NSMinX(r) - 1.0, NSMaxY(r) - 3.0, 2.0, 6.0);
            [EN10AnnoWhite(0.18) setFill];
            NSRectFill(hl);
            continue;
        }
        [self drawItemButton:item index:i];
    }
}

@end

/* ========== 二级面板：画笔（.tp 同款）/ 橡皮（#submenu 同款） ========== */

static const CGFloat kAnnoPenPanelW = 300.0;
static const CGFloat kAnnoPenPanelH = 111.0;
static const CGFloat kAnnoEraserPanelW = 300.0;
static const CGFloat kAnnoEraserPanelH = 207.0;

static NSSize EN10AnnoPanelSize(EN10AnnoPanelKind kind)
{
    if (kind == EN10AnnoPanelKindEraser) return NSMakeSize(kAnnoEraserPanelW, kAnnoEraserPanelH);
    return NSMakeSize(kAnnoPenPanelW, kAnnoPenPanelH);
}

typedef NS_ENUM(NSInteger, EN10AnnoPanelPress) {
    EN10AnnoPanelPressNone = 0,
    EN10AnnoPanelPressPin,
    EN10AnnoPanelPressClose,
    EN10AnnoPanelPressSwatch,
    EN10AnnoPanelPressClear,
    EN10AnnoPanelPressSlider,
    EN10AnnoPanelPressGestureToggle
};

typedef NS_ENUM(NSInteger, EN10AnnoSliderKind) {
    EN10AnnoSliderNone = 0,
    EN10AnnoSliderPenWidth,
    EN10AnnoSliderEraserSize,
    EN10AnnoSliderGestureSens
};

@interface EN10AnnoPanelView : NSView
@property (nonatomic, weak) EN10ScreenAnnotationController *controller;
@property (nonatomic, assign) EN10AnnoPanelKind kind;
@property (nonatomic, assign) BOOL pinned;
@property (nonatomic, assign) NSInteger hoverSwatch;
@property (nonatomic, assign) BOOL hoverPin;
@property (nonatomic, assign) BOOL hoverClose;
@property (nonatomic, assign) BOOL hoverClear;
@property (nonatomic, assign) BOOL hoverSlider;
@property (nonatomic, assign) BOOL hoverGestureToggle;
@property (nonatomic, assign) BOOL hoverGestureSlider;
@property (nonatomic, assign) EN10AnnoPanelPress pressKind;
@property (nonatomic, assign) EN10AnnoSliderKind sliderKind;
@property (nonatomic, assign) NSInteger pressIndex;
@property (nonatomic, strong) NSTrackingArea *trackingArea;
@end

@implementation EN10AnnoPanelView

- (instancetype)initWithFrame:(NSRect)frameRect
{
    self = [super initWithFrame:frameRect];
    if (self) {
        _hoverSwatch = -1;
        _pressKind = EN10AnnoPanelPressNone;
        self.wantsLayer = YES;
        self.layer.backgroundColor = [NSColor clearColor].CGColor;
    }
    return self;
}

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

#pragma mark - 几何

- (NSRect)penHeadRect
{
    CGFloat h = self.bounds.size.height;
    return NSMakeRect(11.0, h - 36.0, self.bounds.size.width - 22.0, 26.0);
}
- (NSRect)pinRect
{
    NSRect head = [self penHeadRect];
    return NSMakeRect(NSMaxX(head) - 28.0, head.origin.y, 28.0, 26.0);
}
- (NSRect)closeRect
{
    NSRect pin = [self pinRect];
    return NSMakeRect(pin.origin.x - 2.0 - 26.0, pin.origin.y, 26.0, 26.0);
}
- (NSRect)swatchRect:(NSInteger)index
{
    CGFloat y = self.bounds.size.height - 71.0;
    return NSMakeRect(11.0 + index * 32.0, y, 26.0, 26.0);
}
- (NSRect)penSliderRowRect
{
    return NSMakeRect(11.0, 11.0, self.bounds.size.width - 22.0, 20.0);
}
- (NSRect)penTrackRect
{
    NSRect row = [self penSliderRowRect];
    return NSMakeRect(43.0, NSMidY(row) - 2.0, 196.0, 4.0);
}
/* 橡皮面板（300×207）：全部擦除 / 橡皮大小 / 手势橡皮开关 / 触发灵敏度 */
- (NSRect)eraserClearRect
{
    return NSMakeRect(12.0, self.bounds.size.height - 12.0 - 38.0, self.bounds.size.width - 24.0, 38.0);
}
- (NSRect)eraserLabelRect
{
    NSRect clear = [self eraserClearRect];
    return NSMakeRect(12.0, clear.origin.y - 8.0 - 15.0, self.bounds.size.width - 24.0, 15.0);
}
- (NSRect)eraserSliderRowRect
{
    NSRect label = [self eraserLabelRect];
    return NSMakeRect(12.0, label.origin.y - 4.0 - 16.0, self.bounds.size.width - 24.0, 16.0);
}
- (NSRect)eraserTrackRect
{
    NSRect row = [self eraserSliderRowRect];
    return NSMakeRect(12.0, NSMidY(row) - 2.0, self.bounds.size.width - 24.0, 4.0);
}
- (NSRect)eraserDividerRect
{
    NSRect slider = [self eraserSliderRowRect];
    return NSMakeRect(12.0, slider.origin.y - 10.0, self.bounds.size.width - 24.0, 1.0);
}
- (NSRect)eraserGestureRowRect
{
    NSRect divider = [self eraserDividerRect];
    return NSMakeRect(12.0, divider.origin.y - 10.0 - 28.0, self.bounds.size.width - 24.0, 28.0);
}
- (NSRect)eraserGestureToggleRect
{
    NSRect row = [self eraserGestureRowRect];
    return NSMakeRect(NSMaxX(row) - 34.0, NSMidY(row) - 10.0, 34.0, 20.0);
}
- (NSRect)eraserGestureSubLabelRect
{
    NSRect row = [self eraserGestureRowRect];
    return NSMakeRect(12.0, row.origin.y - 2.0 - 13.0, self.bounds.size.width - 24.0, 13.0);
}
- (NSRect)eraserGestureLabelRect
{
    NSRect sub = [self eraserGestureSubLabelRect];
    return NSMakeRect(12.0, sub.origin.y - 8.0 - 15.0, self.bounds.size.width - 24.0, 15.0);
}
- (NSRect)eraserGestureSliderRowRect
{
    NSRect label = [self eraserGestureLabelRect];
    return NSMakeRect(12.0, label.origin.y - 4.0 - 16.0, self.bounds.size.width - 24.0, 16.0);
}
- (NSRect)eraserGestureTrackRect
{
    NSRect row = [self eraserGestureSliderRowRect];
    return NSMakeRect(12.0, NSMidY(row) - 2.0, self.bounds.size.width - 24.0, 4.0);
}

- (BOOL)eraserSizeSliderHitAtPoint:(NSPoint)point
{
    return NSPointInRect(point, NSInsetRect([self eraserSliderRowRect], -8.0, -6.0));
}

- (BOOL)eraserGestureSliderHitAtPoint:(NSPoint)point
{
    return NSPointInRect(point, NSInsetRect([self eraserGestureSliderRowRect], -8.0, -6.0));
}

- (BOOL)sliderHitAtPoint:(NSPoint)point
{
    NSRect row;
    if (self.kind == EN10AnnoPanelKindPen) {
        row = NSInsetRect([self penSliderRowRect], -8.0, -6.0);
    } else {
        return [self eraserSizeSliderHitAtPoint:point] || [self eraserGestureSliderHitAtPoint:point];
    }
    return NSPointInRect(point, row);
}

- (CGFloat)sliderValueForPoint:(NSPoint)point
{
    if (self.kind == EN10AnnoPanelKindPen || self.sliderKind == EN10AnnoSliderPenWidth) {
        NSRect track = [self penTrackRect];
        CGFloat t = (point.x - NSMinX(track)) / MAX(1.0, track.size.width);
        t = MAX(0.0, MIN(1.0, t));
        return round(1.0 + t * (24.0 - 1.0));
    }
    if (self.kind == EN10AnnoPanelKindEraser && self.sliderKind == EN10AnnoSliderGestureSens) {
        NSRect track = [self eraserGestureTrackRect];
        CGFloat t = (point.x - NSMinX(track)) / MAX(1.0, track.size.width);
        t = MAX(0.0, MIN(1.0, t));
        return round(t * 100.0);
    }
    NSRect track = [self eraserTrackRect];
    CGFloat t = (point.x - NSMinX(track)) / MAX(1.0, track.size.width);
    t = MAX(0.0, MIN(1.0, t));
    return round(12.0 + t * (180.0 - 12.0));
}

- (void)updateHoverForPoint:(NSPoint)point
{
    NSInteger swatch = -1;
    BOOL pin = NO, close = NO, clear = NO, slider = NO;
    BOOL gestureToggle = NO, gestureSlider = NO;
    if (self.kind == EN10AnnoPanelKindPen) {
        pin = NSPointInRect(point, [self pinRect]);
        if (self.pinned) close = NSPointInRect(point, [self closeRect]);
        if (!pin && !close) {
            for (NSInteger i = 0; i < 8; i++) {
                if (NSPointInRect(point, [self swatchRect:i])) { swatch = i; break; }
            }
        }
        slider = [self sliderHitAtPoint:point];
    } else {
        clear = NSPointInRect(point, [self eraserClearRect]);
        gestureToggle = NSPointInRect(point, [self eraserGestureRowRect]);
        gestureSlider = [self eraserGestureSliderHitAtPoint:point];
        slider = [self eraserSizeSliderHitAtPoint:point];
    }
    if (swatch != self.hoverSwatch || pin != self.hoverPin || close != self.hoverClose ||
        clear != self.hoverClear || slider != self.hoverSlider ||
        gestureToggle != self.hoverGestureToggle || gestureSlider != self.hoverGestureSlider) {
        self.hoverSwatch = swatch;
        self.hoverPin = pin;
        self.hoverClose = close;
        self.hoverClear = clear;
        self.hoverSlider = slider;
        self.hoverGestureToggle = gestureToggle;
        self.hoverGestureSlider = gestureSlider;
        [self setNeedsDisplay:YES];
    }
}

#pragma mark - 鼠标

- (void)mouseMoved:(NSEvent *)event
{
    [self updateHoverForPoint:[self convertPoint:event.locationInWindow fromView:nil]];
}
- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseExited:(NSEvent *)event
{
    self.hoverSwatch = -1;
    self.hoverPin = self.hoverClose = self.hoverClear = self.hoverSlider = NO;
    self.hoverGestureToggle = self.hoverGestureSlider = NO;
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event
{
    if (!NSApp.isActive) EN10AnnoActivateApplication();
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    self.pressKind = EN10AnnoPanelPressNone;
    self.sliderKind = EN10AnnoSliderNone;
    self.pressIndex = -1;

    if (self.kind == EN10AnnoPanelKindPen) {
        if (self.pinned && NSPointInRect(point, [self closeRect])) {
            self.pressKind = EN10AnnoPanelPressClose;
        } else if (NSPointInRect(point, [self pinRect])) {
            self.pressKind = EN10AnnoPanelPressPin;
        } else if (self.pinned && NSPointInRect(point, [self penHeadRect])) {
            [self.window performWindowDragWithEvent:event];
            return;
        } else {
            for (NSInteger i = 0; i < 8; i++) {
                if (NSPointInRect(point, [self swatchRect:i])) {
                    self.pressKind = EN10AnnoPanelPressSwatch;
                    self.pressIndex = i;
                    break;
                }
            }
            if (self.pressKind == EN10AnnoPanelPressNone && [self sliderHitAtPoint:point]) {
                self.pressKind = EN10AnnoPanelPressSlider;
                self.sliderKind = EN10AnnoSliderPenWidth;
                [self applySliderForPoint:point];
                return;
            }
        }
    } else {
        if (NSPointInRect(point, [self eraserClearRect])) {
            self.pressKind = EN10AnnoPanelPressClear;
        } else if (NSPointInRect(point, [self eraserGestureRowRect])) {
            self.pressKind = EN10AnnoPanelPressGestureToggle;
        } else if ([self eraserGestureSliderHitAtPoint:point]) {
            self.pressKind = EN10AnnoPanelPressSlider;
            self.sliderKind = EN10AnnoSliderGestureSens;
            [self applySliderForPoint:point];
            return;
        } else if ([self eraserSizeSliderHitAtPoint:point]) {
            self.pressKind = EN10AnnoPanelPressSlider;
            self.sliderKind = EN10AnnoSliderEraserSize;
            [self applySliderForPoint:point];
            return;
        }
    }
    [self setNeedsDisplay:YES];
}

- (void)applySliderForPoint:(NSPoint)point
{
    CGFloat value = [self sliderValueForPoint:point];
    if (self.kind == EN10AnnoPanelKindPen || self.sliderKind == EN10AnnoSliderPenWidth) {
        [self.controller setPenWidthValue:value];
    } else if (self.sliderKind == EN10AnnoSliderGestureSens) {
        [self.controller setGestureSensitivityValue:value];
    } else {
        [self.controller setEraserSizeValue:value];
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event
{
    if (self.pressKind != EN10AnnoPanelPressSlider) return;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    [self applySliderForPoint:point];
}

- (void)mouseUp:(NSEvent *)event
{
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    EN10AnnoPanelPress press = self.pressKind;
    NSInteger index = self.pressIndex;
    self.pressKind = EN10AnnoPanelPressNone;
    self.pressIndex = -1;
    if (press == EN10AnnoPanelPressPin) {
        [self.controller togglePanelPin];
    } else if (press == EN10AnnoPanelPressClose) {
        [self.controller closeSecondaryPanel];
    } else if (press == EN10AnnoPanelPressSwatch) {
        if (index >= 0 && NSPointInRect(point, [self swatchRect:index])) {
            [self.controller selectPenColorAtIndex:index];
        }
    } else if (press == EN10AnnoPanelPressClear) {
        if (NSPointInRect(point, [self eraserClearRect])) {
            [self.controller eraserPanelClearAll];
        }
    } else if (press == EN10AnnoPanelPressGestureToggle) {
        if (NSPointInRect(point, [self eraserGestureRowRect])) {
            [self.controller toggleGestureEraser];
        }
    }
    [self setNeedsDisplay:YES];
    [self.controller reassertOverlayKeyForCapturing];
}

#pragma mark - 绘制

- (void)drawPenSliderInRow:(NSRect)row track:(NSRect)track value:(CGFloat)value
{
    EN10AnnoDrawText(@"粗细", NSMakeRect(11.0, row.origin.y, 24.0, row.size.height),
                     [NSFont systemFontOfSize:11.0], EN10AnnoWhite(0.55), NSTextAlignmentLeft, 0.0);

    NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:track xRadius:2.0 yRadius:2.0];
    [EN10AnnoWhite(0.24) setFill];
    [trackPath fill];

    CGFloat t = (value - 1.0) / (24.0 - 1.0);
    t = MAX(0.0, MIN(1.0, t));
    CGFloat thumbX = NSMinX(track) + t * track.size.width;
    NSPoint center = NSMakePoint(thumbX, NSMidY(row));
    NSBezierPath *thumb = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - 7.0, center.y - 7.0, 14.0, 14.0)];
    [[NSColor whiteColor] setFill];
    [thumb fill];
    [EN10AnnoRGBA(45, 195, 96, 1.0) setStroke];
    thumb.lineWidth = 2.0;
    [thumb stroke];

    NSString *valueText = [NSString stringWithFormat:@"%ld", (long)lround(value)];
    EN10AnnoDrawText(valueText, NSMakeRect(247.0, row.origin.y, 16.0, row.size.height),
                     [NSFont systemFontOfSize:11.0 weight:NSFontWeightBold], [NSColor whiteColor],
                     NSTextAlignmentRight, 0.0);
    EN10AnnoDrawText(@"px", NSMakeRect(267.0, row.origin.y, 14.0, row.size.height),
                     [NSFont systemFontOfSize:11.0], EN10AnnoWhite(0.55), NSTextAlignmentLeft, 0.0);
}

- (void)drawEraserSliderInRow:(NSRect)row track:(NSRect)track value:(CGFloat)value
{
    NSString *label = [NSString stringWithFormat:@"橡皮大小: %ldpx", (long)lround(value)];
    NSRect labelRect = [self eraserLabelRect];
    EN10AnnoDrawText(label, labelRect,
                     [NSFont systemFontOfSize:11.0], EN10AnnoWhite(0.60), NSTextAlignmentLeft, 0.0);

    NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:track xRadius:2.0 yRadius:2.0];
    [EN10AnnoWhite(0.25) setFill];
    [trackPath fill];

    CGFloat t = (value - 12.0) / (180.0 - 12.0);
    t = MAX(0.0, MIN(1.0, t));
    CGFloat thumbX = NSMinX(track) + t * track.size.width;
    NSPoint center = NSMakePoint(thumbX, NSMidY(row));
    NSBezierPath *thumb = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - 8.0, center.y - 8.0, 16.0, 16.0)];
    [[NSColor whiteColor] setFill];
    [thumb fill];
    [EN10AnnoRGBA(45, 195, 96, 1.0) setStroke];
    thumb.lineWidth = 2.0;
    [thumb stroke];
}

static NSString *EN10AnnoGestureSensText(CGFloat v)
{
    NSInteger iv = (NSInteger)lround(v);
    if (v >= 80.0) return [NSString stringWithFormat:@"灵敏 %ld", (long)iv];
    if (v >= 45.0) return [NSString stringWithFormat:@"适中 %ld", (long)iv];
    if (v > 0.0) return [NSString stringWithFormat:@"迟钝 %ld", (long)iv];
    return @"关闭";
}

- (void)drawGestureSwitchInRect:(NSRect)track on:(BOOL)on hover:(BOOL)hover
{
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:track xRadius:track.size.height / 2.0
                                                       yRadius:track.size.height / 2.0];
    NSColor *offColor = EN10AnnoWhite(hover ? 0.28 : 0.20);
    [on ? EN10AnnoRGBA(45, 195, 96, hover ? 1.0 : 0.92) : offColor setFill];
    [bg fill];
    if (on) {
        [EN10AnnoWhite(0.30) setStroke];
        bg.lineWidth = 1.0;
        [bg stroke];
    }
    CGFloat knobD = track.size.height - 4.0;
    CGFloat knobX = on ? NSMaxX(track) - knobD - 2.0 : NSMinX(track) + 2.0;
    NSRect knobRect = NSMakeRect(knobX, NSMinY(track) + 2.0, knobD, knobD);
    NSBezierPath *knob = [NSBezierPath bezierPathWithOvalInRect:knobRect];
    [[NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.98] setFill];
    [knob fill];
}

- (void)drawGestureRowAndSensitivity
{
    EN10ScreenAnnotationController *ctl = self.controller;
    NSRect row = [self eraserGestureRowRect];
    if (self.hoverGestureToggle) {
        [EN10AnnoWhite(0.06) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(row, -4.0, 0.0) xRadius:8.0 yRadius:8.0] fill];
    }
    BOOL on = ctl.gestureEraser;
    EN10AnnoDrawIcon(EN10FAIconHand, NSMakeRect(NSMinX(row), row.origin.y, 20.0, row.size.height),
                     on ? EN10AnnoRGBA(45, 195, 96, 1.0) : EN10AnnoWhite(0.52), 12.0);
    NSRect toggle = [self eraserGestureToggleRect];
    EN10AnnoDrawText(@"手势橡皮（笔模式可用）",
                     NSMakeRect(NSMinX(row) + 22.0, row.origin.y, NSMinX(toggle) - NSMinX(row) - 28.0, row.size.height),
                     [NSFont systemFontOfSize:11.5 weight:(on ? NSFontWeightMedium : NSFontWeightRegular)],
                     EN10AnnoWhite(on ? 0.88 : 0.62), NSTextAlignmentLeft, 0.0);
    [self drawGestureSwitchInRect:toggle on:on hover:self.hoverGestureToggle];

    NSRect subRect = [self eraserGestureSubLabelRect];
    EN10AnnoDrawText(@"手掌 / 大接触面在笔模式下直接擦除，抬手恢复书写", subRect,
                     [NSFont systemFontOfSize:9.5], EN10AnnoWhite(0.42), NSTextAlignmentLeft, 0.0);

    NSRect divider = [self eraserDividerRect];
    [EN10AnnoWhite(0.10) setFill];
    NSRectFill(divider);

    NSRect labelRow = [self eraserGestureLabelRect];
    EN10AnnoDrawText(@"触发灵敏度", NSMakeRect(NSMinX(labelRow), labelRow.origin.y, 120.0, labelRow.size.height),
                     [NSFont systemFontOfSize:11.0], EN10AnnoWhite(on ? 0.62 : 0.42), NSTextAlignmentLeft, 0.0);
    EN10AnnoDrawText(EN10AnnoGestureSensText(ctl.gestureSens),
                     NSMakeRect(NSMidX(labelRow) - 20.0, labelRow.origin.y, labelRow.size.width / 2.0 + 20.0, labelRow.size.height),
                     [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold],
                     EN10AnnoWhite(ctl.gestureSens > 0 ? (on ? 0.86 : 0.50) : 0.45),
                     NSTextAlignmentRight, 0.0);

    NSRect sliderRow = [self eraserGestureSliderRowRect];
    NSRect track = [self eraserGestureTrackRect];
    NSBezierPath *trackPath = [NSBezierPath bezierPathWithRoundedRect:track xRadius:2.0 yRadius:2.0];
    [EN10AnnoWhite(0.22) setFill];
    [trackPath fill];
    CGFloat t = MAX(0.0, MIN(1.0, ctl.gestureSens / 100.0));
    CGFloat thumbX = NSMinX(track) + t * track.size.width;
    if (thumbX > NSMinX(track) + 0.5) {
        NSRect fillRect = NSMakeRect(NSMinX(track), NSMinY(track), thumbX - NSMinX(track), track.size.height);
        [[(on ? EN10AnnoRGBA(45, 195, 96, 0.95) : EN10AnnoWhite(0.42)) colorWithAlphaComponent:(on ? 0.95 : 0.42)] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:fillRect xRadius:2.0 yRadius:2.0] fill];
    }
    NSPoint center = NSMakePoint(thumbX, NSMidY(sliderRow));
    NSBezierPath *thumb = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(center.x - 7.0, center.y - 7.0, 14.0, 14.0)];
    [[NSColor whiteColor] setFill];
    [thumb fill];
    [(on ? EN10AnnoRGBA(45, 195, 96, 1.0) : EN10AnnoWhite(0.55)) setStroke];
    thumb.lineWidth = 2.0;
    [thumb stroke];
}

- (void)drawRect:(NSRect)dirtyRect
{
    if (!self.controller) return;
    CGFloat radius = (self.kind == EN10AnnoPanelKindPen) ? 16.0 : 18.0;
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5)
                                                       xRadius:radius yRadius:radius];
    if (self.kind == EN10AnnoPanelKindPen) {
        [EN10AnnoRGBA(30, 42, 55, 0.97) setFill];
    } else {
        [EN10AnnoRGBA(30, 42, 55, 0.95) setFill];
    }
    [bg fill];
    [EN10AnnoWhite(self.kind == EN10AnnoPanelKindPen ? 0.16 : 0.18) setStroke];
    bg.lineWidth = 1.0;
    [bg stroke];

    if (self.kind == EN10AnnoPanelKindPen) {
        NSRect head = [self penHeadRect];
        EN10AnnoDrawText(@"画笔", NSMakeRect(head.origin.x, head.origin.y, 120.0, head.size.height),
                         [NSFont systemFontOfSize:12.0 weight:NSFontWeightBold], EN10AnnoWhite(0.62),
                         NSTextAlignmentLeft, 0.6);

        /* 图钉 */
        NSRect pin = [self pinRect];
        NSColor *pinColor = self.pinned ? EN10AnnoRGBA(45, 195, 96, 1.0)
                                        : (self.hoverPin ? [NSColor whiteColor] : EN10AnnoWhite(0.58));
        if (self.pinned || self.hoverPin) {
            NSColor *bgColor = self.pinned
                ? (self.hoverPin ? EN10AnnoRGBA(45, 195, 96, 0.30) : EN10AnnoRGBA(45, 195, 96, 0.20))
                : EN10AnnoWhite(0.12);
            [bgColor setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pin xRadius:8.0 yRadius:8.0] fill];
        }
        EN10AnnoDrawIconRotated(EN10FAIconPin, NSMakePoint(NSMidX(pin), NSMidY(pin)),
                                pinColor, 13.0, self.pinned ? 0.0 : -18.0);

        if (self.pinned) {
            /* 拖动横条 */
            NSRect grip = NSMakeRect(NSMidX(head) - 22.0, NSMidY(head) - 1.5, 44.0, 3.0);
            [EN10AnnoWhite(0.32) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:grip xRadius:1.5 yRadius:1.5] fill];

            /* 关闭 */
            NSRect close = [self closeRect];
            if (self.hoverClose) {
                [EN10AnnoRGBA(255, 59, 48, 0.28) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:close xRadius:8.0 yRadius:8.0] fill];
            }
            EN10AnnoDrawIcon(EN10FAIconClose, close,
                             self.hoverClose ? EN10AnnoRGBA(255, 139, 133, 1.0) : EN10AnnoWhite(0.55), 11.0);
        }

        /* 颜色色块 */
        NSArray<NSString *> *hexes = EN10AnnoPaletteHexes();
        for (NSInteger i = 0; i < (NSInteger)hexes.count; i++) {
            NSRect sr = [self swatchRect:i];
            NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:sr xRadius:8.0 yRadius:8.0];
            [EN10AnnoColorFromHex(hexes[(NSUInteger)i], 1.0) setFill];
            [path fill];
            BOOL selected = (self.controller.penColorIndex == i);
            if (selected) {
                [EN10AnnoWhite(0.16) setStroke];
                NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, -1.0, -1.0)
                                                                     xRadius:9.0 yRadius:9.0];
                ring.lineWidth = 2.0;
                [ring stroke];
                [[NSColor whiteColor] setStroke];
                NSBezierPath *inner = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 1.5, 1.5)
                                                                     xRadius:6.5 yRadius:6.5];
                inner.lineWidth = 2.0;
                [inner stroke];
            } else if (self.hoverSwatch == i) {
                [EN10AnnoWhite(0.55) setStroke];
                NSBezierPath *hoverPath = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sr, 0.75, 0.75)
                                                                         xRadius:7.5 yRadius:7.5];
                hoverPath.lineWidth = 1.5;
                [hoverPath stroke];
            }
        }

        [self drawPenSliderInRow:[self penSliderRowRect] track:[self penTrackRect]
                           value:self.controller.penWidth];
    } else {
        /* 全部擦除 */
        NSRect clear = [self eraserClearRect];
        NSBezierPath *clearPath = [NSBezierPath bezierPathWithRoundedRect:clear xRadius:10.0 yRadius:10.0];
        [EN10AnnoWhite(self.hoverClear ? 0.16 : 0.08) setFill];
        [clearPath fill];
        [EN10AnnoRGBA(255, 107, 107, 0.30) setStroke];
        clearPath.lineWidth = 1.0;
        [clearPath stroke];
        EN10AnnoDrawIcon(EN10FAIconTrash, NSMakeRect(NSMinX(clear) + 12.0, clear.origin.y, 16.0, clear.size.height),
                         EN10AnnoRGBA(255, 107, 107, 1.0), 13.0);
        EN10AnnoDrawText(@"全部擦除",
                         NSMakeRect(NSMinX(clear) + 36.0, clear.origin.y, clear.size.width - 48.0, clear.size.height),
                         [NSFont systemFontOfSize:13.0], EN10AnnoRGBA(255, 107, 107, 1.0),
                         NSTextAlignmentLeft, 0.0);

        [self drawEraserSliderInRow:[self eraserSliderRowRect] track:[self eraserTrackRect]
                              value:self.controller.eraserSize];
        [self drawGestureRowAndSensitivity];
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
        _selectedTool = EN10AnnoToolPen;
        _penColorIndex = kAnnoDefaultColorIndex;
        _penWidth = 4.0;
        _eraserSize = 64.0;
        _capturing = NO;
        _panelOpen = NO;
        _panelPinned = NO;
        _panelKind = EN10AnnoPanelKindPen;
        _contactBase = 0.0;
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if ([defaults objectForKey:@"EN10AnnoGestureEraser"] != nil) {
            _gestureEraser = [defaults boolForKey:@"EN10AnnoGestureEraser"];
        } else {
            _gestureEraser = YES; /* 与黑板一致：默认开启 */
        }
        if ([defaults objectForKey:@"EN10AnnoGestureSens"] != nil) {
            _gestureSens = MAX(0.0, MIN(100.0, [defaults doubleForKey:@"EN10AnnoGestureSens"]));
        } else {
            _gestureSens = 50.0; /* 与黑板一致：默认适中 */
        }
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(mainWindowDidExitFullScreen:)
                   name:NSWindowDidExitFullScreenNotification object:window];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSColor *)currentPenColor
{
    NSArray<NSString *> *hexes = EN10AnnoPaletteHexes();
    NSInteger idx = MAX(0, MIN((NSInteger)hexes.count - 1, self.penColorIndex));
    return EN10AnnoColorFromHex(hexes[(NSUInteger)idx], 1.0);
}

- (BOOL)eraserSelected { return self.selectedTool == EN10AnnoToolEraser; }
- (BOOL)canUndoInk { return self.canvasView.canUndoInk; }
- (BOOL)hasInk { return self.canvasView.hasInk; }

#pragma mark - 窗口

- (void)ensureWindows
{
    if (self.hasBuiltWindows) return;
    self.hasBuiltWindows = YES;

    /* 1) 全屏透明覆盖层 */
    NSRect virtualFrame = EN10AnnoVirtualScreenFrame();
    EN10AnnoOverlayWindow *overlay = [[EN10AnnoOverlayWindow alloc] initWithContentRect:virtualFrame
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
    /* macOS 27.3+：3 指以上同时触控默认可能被系统手势先接管，批注层要自己拿到全部触点（手掌橡皮） */
    if (@available(macOS 27.3, *)) {
        overlay.disablesDirectTouchSystemGestures = YES;
    }
    self.overlayWindow = overlay;

    EN10AnnoCanvasView *canvas = [[EN10AnnoCanvasView alloc] initWithFrame:NSMakeRect(0, 0, virtualFrame.size.width, virtualFrame.size.height)];
    canvas.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    canvas.controller = self;
    overlay.contentView = canvas;
    self.canvasView = canvas;

    /* 直接触控（触控屏 / Sidecar）走手势识别器；鼠标与数位板仍走 mouse 事件 */
    EN10AnnoTouchGestureRecognizer *touchRecognizer = [[EN10AnnoTouchGestureRecognizer alloc] initWithCanvas:canvas];
    touchRecognizer.delegate = canvas;
    [canvas addGestureRecognizer:touchRecognizer];
    canvas.touchRecognizer = touchRecognizer;

    /* 2) 悬浮底栏：层级压在覆盖层之上，批注与间歇期都常驻屏幕 */
    NSSize toolbarSize = NSMakeSize(EN10AnnoToolbarWidth(), kAnnoToolbarHeight);
    EN10AnnoPanel *panel = [[EN10AnnoPanel alloc] initWithContentRect:NSMakeRect(0, 0, toolbarSize.width, toolbarSize.height)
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
    self.toolbarPanel = panel;

    NSRect toolbarBounds = NSMakeRect(0, 0, toolbarSize.width, toolbarSize.height);
    EN10AnnoToolbarView *toolbarView = [[EN10AnnoToolbarView alloc] initWithFrame:toolbarBounds];
    toolbarView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    toolbarView.controller = self;

    /* macOS 26+ 直接用系统的 Liquid Glass（和 iOS 26 同源）；旧系统退回
       NSVisualEffectView + 自绘清透玻璃胶囊（棱边色散 / 内阴影 / 高光）。 */
    NSView *glassBackdrop = nil;
    BOOL nativeGlass = NO;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:toolbarBounds];
        glass.style = NSGlassEffectViewStyleRegular;
        glass.cornerRadius = kAnnoToolbarCorner;
        /* 固定深色外观，白底也能看清白色图标；同时保留系统液态玻璃折射 */
        glass.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        if (@available(macOS 27.0, *)) {
            glass.effectIsInteractive = YES;
        }
        glass.contentView = toolbarView;
        glassBackdrop = glass;
        nativeGlass = YES;
    } else {
        NSVisualEffectView *effect = [[NSVisualEffectView alloc] initWithFrame:toolbarBounds];
        effect.material = NSVisualEffectMaterialHUDWindow;
        effect.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        effect.state = NSVisualEffectStateActive;
        effect.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        effect.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        effect.wantsLayer = YES;
        effect.layer.cornerRadius = kAnnoToolbarCorner;
        effect.layer.masksToBounds = YES;
        /* 只留极薄一层冷色底，让自绘玻璃与背后的屏幕内容透出来 */
        effect.layer.backgroundColor = EN10AnnoRGBA(12, 18, 24, 0.10).CGColor;
        [effect addSubview:toolbarView];
        glassBackdrop = effect;
    }
    toolbarView.usesNativeGlass = nativeGlass;
    panel.contentView = glassBackdrop;
    self.toolbarView = toolbarView;

    /* 3) 二级面板（画笔 / 橡皮），按需显示 */
    NSSize panelSize = EN10AnnoPanelSize(EN10AnnoPanelKindPen);
    EN10AnnoPanel *secondary = [[EN10AnnoPanel alloc] initWithContentRect:NSMakeRect(0, 0, panelSize.width, panelSize.height)
                                                                 styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                                   backing:NSBackingStoreBuffered
                                                                     defer:NO];
    secondary.opaque = NO;
    secondary.backgroundColor = [NSColor clearColor];
    secondary.hasShadow = YES;
    secondary.level = (NSWindowLevel)(NSScreenSaverWindowLevel + 2);
    secondary.hidesOnDeactivate = NO;
    secondary.releasedWhenClosed = NO;
    secondary.becomesKeyOnlyIfNeeded = YES;
    secondary.acceptsMouseMovedEvents = YES;
    secondary.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                   NSWindowCollectionBehaviorFullScreenAuxiliary |
                                   NSWindowCollectionBehaviorStationary;
    EN10AnnoPanelView *panelView = [[EN10AnnoPanelView alloc] initWithFrame:NSMakeRect(0, 0, panelSize.width, panelSize.height)];
    panelView.controller = self;
    secondary.contentView = panelView;
    self.secondaryPanel = secondary;
    self.panelView = panelView;

    [self.toolbarView reloadItems];
}

#pragma mark - 生命周期

- (void)start
{
    if (self.active) {
        if (self.onActiveChange) self.onActiveChange(YES);
        return;
    }
    if (self.pendingStartAfterFullscreenExit) return;

    /* 全屏黑板：先退出全屏，等动画结束（NSWindowDidExitFullScreenNotification）再进入批注；
       返回黑板时若原本是全屏，再恢复全屏。 */
    if (self.mainWindow.styleMask & NSWindowStyleMaskFullScreen) {
        self.pendingStartAfterFullscreenExit = YES;
        self.restoreFullscreenAfterAnnotation = YES;
        [self.mainWindow toggleFullScreen:nil];
        __weak EN10ScreenAnnotationController *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            EN10ScreenAnnotationController *strongSelf = weakSelf;
            if (!strongSelf) return;
            if (strongSelf.pendingStartAfterFullscreenExit && !strongSelf.isActive) {
                strongSelf.pendingStartAfterFullscreenExit = NO;
                [strongSelf startNow];
            }
        });
        return;
    }
    [self startNow];
}

- (void)mainWindowDidExitFullScreen:(NSNotification *)note
{
    if (note.object != self.mainWindow) return;
    if (!self.pendingStartAfterFullscreenExit || self.active) return;
    self.pendingStartAfterFullscreenExit = NO;
    [self startNow];
}

- (void)startNow
{
    if (self.active) return;
    [self ensureWindows];

    self.active = YES;
    self.capturing = NO; /* 首次进入停留在「停止并清屏」：不拦屏幕、无墨迹，点笔自动开始批注 */
    self.activeStopKind = (NSInteger)EN10AnnoTBItemStopClear;
    self.selectedTool = EN10AnnoToolPen;
    self.penColorIndex = kAnnoDefaultColorIndex; /* 批注模式笔默认红色 */
    self.penWidth = 4.0;
    self.eraserSize = 64.0;

    [self closeSecondaryPanel];
    self.contactBase = 0.0; /* 每次开始批注重新建立接触面积基线，与黑板一致 */
    [self.canvasView invalidateCursorCache];
    [self.canvasView resetInk];
    self.canvasView.capturing = NO;

    NSRect virtualFrame = EN10AnnoVirtualScreenFrame();
    [self.overlayWindow setFrame:virtualFrame display:YES];
    self.overlayWindow.ignoresMouseEvents = YES;
    /* 先让覆盖层成为 key/main window 再收起黑板：
       否则唯一的普通窗口一隐藏，系统会把 App 降回后台（甚至激活别的 App），
       真实鼠标 / 触屏就再也点不到画布，只有 HID 合成事件还能穿过去。 */
    [self.overlayWindow orderFrontRegardless];
    [self.overlayWindow makeKeyAndOrderFront:nil];
    [self.overlayWindow makeMainWindow];
    EN10AnnoActivateApplication();

    [self.toolbarView resetIndicator];
    [self positionAndShowToolbar];
    [self refreshToolbar];

    /* 收起黑板窗口，让屏幕内容露出来；悬浮底栏不受影响。 */
    [self.mainWindow orderOut:nil];
    EN10AnnoActivateApplication();
    [self.overlayWindow orderFrontRegardless];
    [self.overlayWindow makeKeyWindow];
    [self.toolbarPanel orderFrontRegardless];

    /* 全屏退出后的 Space 切换会把前台交还给别的 App，这里在过渡结束后再抢回一次 */
    [self reassertActivationSoon];

    if (self.onActiveChange) self.onActiveChange(YES);
}

- (void)reassertActivationSoon
{
    __weak EN10ScreenAnnotationController *weakSelf = self;
    void (^reassert)(void) = ^{
        EN10ScreenAnnotationController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.isActive) return;
        EN10AnnoActivateApplication();
        if (strongSelf.capturing) {
            strongSelf.overlayWindow.ignoresMouseEvents = NO;
            [strongSelf.overlayWindow orderFrontRegardless];
            [strongSelf.overlayWindow makeKeyAndOrderFront:nil];
        } else {
            [strongSelf.overlayWindow orderFrontRegardless];
            [strongSelf.overlayWindow makeKeyWindow];
        }
        [strongSelf.toolbarPanel orderFrontRegardless];
    };
    dispatch_async(dispatch_get_main_queue(), reassert);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), reassert);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), reassert);
}

- (void)animateToolbarIn
{
    NSPanel *panel = self.toolbarPanel;
    if (!panel) return;
    NSView *root = panel.contentView;
    self.toolbarAnimToken += 1;
    [panel setAlphaValue:0.0];
    [panel orderFrontRegardless];

    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.20;
        ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        panel.animator.alphaValue = 1.0;
    } completionHandler:nil];

    if (root) {
        root.wantsLayer = YES;
        CALayer *layer = root.layer;
        layer.transform = CATransform3DIdentity;
        /* 液态玻璃从底部凝聚成形：整体先略缩、略低，再由弹簧“弹”到位 */
        CASpringAnimation *scale = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
        scale.fromValue = @(0.86);
        scale.toValue = @(1.0);
        scale.mass = 1.0;
        scale.stiffness = 330.0;
        scale.damping = 21.0;
        scale.initialVelocity = 2.4;
        scale.duration = scale.settlingDuration;
        [layer addAnimation:scale forKey:@"en10-lg-appear-scale"];

        CABasicAnimation *rise = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        rise.fromValue = @(-9.0);
        rise.toValue = @(0.0);
        rise.duration = 0.44;
        rise.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.20 :1.22 :0.36 :1.0];
        [layer addAnimation:rise forKey:@"en10-lg-appear-rise"];
    }
}

- (void)animateToolbarOut
{
    NSPanel *panel = self.toolbarPanel;
    if (!panel || !panel.isVisible) return;
    self.toolbarAnimToken += 1;
    NSInteger token = self.toolbarAnimToken;
    __weak EN10ScreenAnnotationController *weakSelf = self;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.15;
        ctx.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        panel.animator.alphaValue = 0.0;
    } completionHandler:^{
        EN10ScreenAnnotationController *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.toolbarAnimToken == token) {
            if (!strongSelf.active) [strongSelf.toolbarPanel orderOut:nil];
            [strongSelf.toolbarPanel setAlphaValue:1.0];
        }
    }];
}

- (void)enterNativeFullscreenIfNeeded
{
    if (self.active) return;
    [self.mainWindow makeKeyAndOrderFront:nil];
    EN10AnnoActivateApplication();
    if (self.mainWindow.styleMask & NSWindowStyleMaskFullScreen) return;
    __weak EN10ScreenAnnotationController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        EN10ScreenAnnotationController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.active) return;
        [strongSelf.mainWindow makeKeyAndOrderFront:nil];
        EN10AnnoActivateApplication();
        if (!(strongSelf.mainWindow.styleMask & NSWindowStyleMaskFullScreen)) {
            [strongSelf.mainWindow toggleFullScreen:nil];
        }
    });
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
    BOOL shouldRestoreFullscreen = self.restoreFullscreenAfterAnnotation;
    self.restoreFullscreenAfterAnnotation = NO;
    self.pendingStartAfterFullscreenExit = NO;

    /* 先把黑板窗口拉回前台，再撤掉覆盖层，避免出现“一个可见窗口都没有”的瞬间 */
    [self.mainWindow makeKeyAndOrderFront:nil];
    EN10AnnoActivateApplication();

    self.active = NO;
    self.capturing = NO;
    self.activeStopKind = 0;

    [self saveToolbarPosition];
    [self closeSecondaryPanel];
    [self.canvasView resetInk];
    self.canvasView.capturing = NO;

    self.overlayWindow.ignoresMouseEvents = YES;
    [self.overlayWindow orderOut:nil];
    [self animateToolbarOut];
    [self.toolbarView stopIndicatorTimer];

    __weak EN10ScreenAnnotationController *weakSelf = self;
    if (shouldRestoreFullscreen) {
        /* 原本是全屏：等黑板窗口回到前台 / 退场动画结束后再进全屏（应用非激活时进全屏会被系统自动终止） */
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            EN10ScreenAnnotationController *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.active) return;
            [strongSelf.mainWindow makeKeyAndOrderFront:nil];
            EN10AnnoActivateApplication();
            if (!(strongSelf.mainWindow.styleMask & NSWindowStyleMaskFullScreen)) {
                [strongSelf.mainWindow toggleFullScreen:nil];
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                EN10ScreenAnnotationController *s = weakSelf;
                if (s && !s.active) EN10AnnoActivateApplication();
            });
        });
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        EN10ScreenAnnotationController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.active) return;
        [strongSelf.mainWindow makeKeyAndOrderFront:nil];
        EN10AnnoActivateApplication();
    });

    if (self.onActiveChange) self.onActiveChange(NO);
}

- (void)positionAndShowToolbar
{
    NSSize size = [self.toolbarView preferredSize];
    NSRect savedRect = NSZeroRect;
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"EN10ScreenToolbarFrame"];
    if (saved.length > 0) savedRect = NSRectFromString(saved);

    BOOL valid = NO;
    if (!NSIsEmptyRect(savedRect) && fabs(savedRect.size.width - size.width) < 2.0 &&
        fabs(savedRect.size.height - size.height) < 2.0) {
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
                                       NSMinY(visible) + 22.0);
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
    [self animateToolbarIn];
}

- (void)saveToolbarPosition
{
    if (!self.toolbarPanel) return;
    NSString *value = NSStringFromRect(self.toolbarPanel.frame);
    [[NSUserDefaults standardUserDefaults] setObject:value forKey:@"EN10ScreenToolbarFrame"];
}

- (void)refreshToolbar
{
    [self.toolbarView reloadItems];
    if (self.panelOpen) [self.panelView setNeedsDisplay:YES];
}

#pragma mark - 批注状态

- (void)reassertOverlayKeyForCapturing
{
    if (!self.active || !self.capturing) return;
    /* 先真正激活 App，再让覆盖层成为 key window：
       否则 App 还在后台时，真实鼠标拖拽与触控屏事件不会到达画布（合成事件却能到）。 */
    EN10AnnoActivateApplication();
    self.overlayWindow.ignoresMouseEvents = NO;
    [self.overlayWindow orderFrontRegardless];
    [self.overlayWindow makeKeyAndOrderFront:nil];
    [self.overlayWindow makeMainWindow];
    [self.overlayWindow makeFirstResponder:self.canvasView];
    [self.canvasView applyCursor];
}

- (void)beginCapturing
{
    if (!self.active) return;
    BOOL wasCapturing = self.capturing;
    self.capturing = YES;
    if (!wasCapturing) {
        self.activeStopKind = 0;
        self.canvasView.capturing = YES;
        self.overlayWindow.ignoresMouseEvents = NO;
    }
    [self reassertOverlayKeyForCapturing];
    [self refreshToolbar];

    /* 面板是非激活面板 / 菜单栏切换可能延后生效：下一轮 runloop 再确认一次焦点 */
    __weak EN10ScreenAnnotationController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        EN10ScreenAnnotationController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.active || !strongSelf.capturing) return;
        [strongSelf reassertOverlayKeyForCapturing];
    });
}

- (void)pauseCapturing
{
    if (self.capturing) {
        self.capturing = NO;
        /* setCapturing:NO 会把仍在进行的手指/鼠标笔迹正常收笔，与黑板 flushTouches 一致 */
        self.canvasView.capturing = NO;
        self.overlayWindow.ignoresMouseEvents = YES;
    }
    [self closeTransientPanel];
    [self refreshToolbar];
}

- (void)canvasInkDidChange
{
    [self refreshToolbar];
}

#pragma mark - 工具栏动作

- (void)toolbarSelectPen
{
    if (!self.active) return;
    [self.canvasView finishAllActiveStrokes];
    if (self.panelOpen && self.panelPinned) {
        if (!self.capturing) [self beginCapturing];
        if (self.panelKind != EN10AnnoPanelKindPen) {
            NSSize size = EN10AnnoPanelSize(EN10AnnoPanelKindPen);
            self.panelKind = EN10AnnoPanelKindPen;
            self.panelView.kind = EN10AnnoPanelKindPen;
            self.panelView.pinned = YES;
            [self.secondaryPanel setFrame:NSMakeRect(self.secondaryPanel.frame.origin.x,
                                                     self.secondaryPanel.frame.origin.y,
                                                     size.width, size.height)
                                  display:YES];
            self.panelView.frame = NSMakeRect(0, 0, size.width, size.height);
        }
        self.selectedTool = EN10AnnoToolPen;
        [self refreshToolbar];
        return;
    }

    if (self.selectedTool == EN10AnnoToolPen) {
        if (!self.capturing) [self beginCapturing];
        if (self.panelOpen && self.panelKind == EN10AnnoPanelKindPen) {
            [self closeSecondaryPanel];
        } else {
            [self closeSecondaryPanel];
            [self openPanelKind:EN10AnnoPanelKindPen];
        }
    } else {
        [self closeSecondaryPanel];
        self.selectedTool = EN10AnnoToolPen;
        [self beginCapturing];
        [self refreshToolbar];
    }
}

- (void)toolbarSelectEraser
{
    if (!self.active) return;
    [self.canvasView finishAllActiveStrokes];
    if (self.panelOpen && self.panelPinned) {
        /* 固定面板与黑板一致：切工具时不收起固定面板 */
        self.selectedTool = EN10AnnoToolEraser;
        [self beginCapturing];
        [self refreshToolbar];
        return;
    }
    if (self.selectedTool == EN10AnnoToolEraser) {
        if (!self.capturing) [self beginCapturing];
        if (self.panelOpen && self.panelKind == EN10AnnoPanelKindEraser) {
            [self closeSecondaryPanel];
        } else {
            [self closeSecondaryPanel];
            [self openPanelKind:EN10AnnoPanelKindEraser];
        }
    } else {
        [self closeSecondaryPanel];
        self.selectedTool = EN10AnnoToolEraser;
        [self beginCapturing];
        [self refreshToolbar];
    }
}

- (void)toolbarUndo
{
    if (!self.active) return;
    [self.canvasView finishAllActiveStrokes];
    [self closeTransientPanel];
    [self.canvasView undoStroke];
}

- (void)toolbarClear
{
    if (!self.active) return;
    [self.canvasView finishAllActiveStrokes];
    [self closeTransientPanel];
    [self.canvasView clearInkUndoable];
}

- (void)toolbarStopKeep
{
    if (!self.active) return;
    /* 停止后高亮跟着落到刚按下的停止按钮上，而不是继续停在画笔 */
    self.activeStopKind = (NSInteger)EN10AnnoTBItemStopKeep;
    [self pauseCapturing];
}

- (void)toolbarStopClear
{
    if (!self.active) return;
    self.activeStopKind = (NSInteger)EN10AnnoTBItemStopClear;
    [self closeSecondaryPanel];
    [self.canvasView clearInkAndHistory];
    [self pauseCapturing];
}

- (void)toolbarReturnToBoard
{
    [self stop];
}

- (void)eraserPanelClearAll
{
    if (!self.active) return;
    [self.canvasView finishAllActiveStrokes];
    [self closeSecondaryPanel];
    [self.canvasView clearInkAndHistory];
    [self refreshToolbar];
}

#pragma mark - 二级面板

- (void)openPanelKind:(EN10AnnoPanelKind)kind
{
    NSSize size = EN10AnnoPanelSize(kind);
    self.panelOpen = YES;
    self.panelPinned = NO;
    self.panelKind = kind;

    self.panelView.kind = kind;
    self.panelView.pinned = NO;
    [self.secondaryPanel setContentSize:size];
    self.panelView.frame = NSMakeRect(0, 0, size.width, size.height);
    [self positionDockedPanelForKind:kind];

    [self.secondaryPanel orderFrontRegardless];
    [self.panelView setNeedsDisplay:YES];
}

- (void)positionDockedPanelForKind:(EN10AnnoPanelKind)kind
{
    NSSize size = EN10AnnoPanelSize(kind);
    EN10AnnoTBItemKind anchorKind = (kind == EN10AnnoPanelKindEraser) ? EN10AnnoTBItemEraser : EN10AnnoTBItemPen;
    NSRect anchor = [self.toolbarView screenRectForKind:anchorKind];
    NSScreen *screen = self.toolbarPanel.screen ?: [NSScreen mainScreen];
    NSRect visible = screen.visibleFrame;

    CGFloat x = NSMidX(anchor) - size.width / 2.0;
    x = MAX(NSMinX(visible) + 12.0, MIN(NSMaxX(visible) - size.width - 12.0, x));
    CGFloat y = NSMaxY(anchor) + 10.0;
    if (y + size.height > NSMaxY(visible) - 8.0) {
        y = self.toolbarPanel.frame.origin.y - size.height - 10.0;
        if (y < NSMinY(visible) + 8.0) y = NSMaxY(visible) - size.height - 8.0;
    }
    [self.secondaryPanel setFrameOrigin:NSMakePoint(round(x), round(y))];
}

- (void)togglePanelPin
{
    if (!self.panelOpen) return;
    if (!self.panelPinned) {
        /* 与黑板一致：图钉按下后从当前位置“拔”出来固定，不跳位置 */
        self.panelPinned = YES;
        self.panelView.pinned = YES;
        [self.panelView setNeedsDisplay:YES];
    } else {
        self.panelPinned = NO;
        self.panelView.pinned = NO;
        [self positionDockedPanelForKind:self.panelKind];
        [self.panelView setNeedsDisplay:YES];
    }
}

- (void)closeSecondaryPanel
{
    if (!self.panelOpen && !self.panelPinned) return;
    self.panelOpen = NO;
    self.panelPinned = NO;
    self.panelView.pinned = NO;
    [self.secondaryPanel orderOut:nil];
}

- (void)closeTransientPanel
{
    if (self.panelOpen && !self.panelPinned) {
        [self closeSecondaryPanel];
    }
}

#pragma mark - 面板参数

- (void)selectPenColorAtIndex:(NSInteger)index
{
    NSInteger count = (NSInteger)EN10AnnoPaletteHexes().count;
    self.penColorIndex = MAX(0, MIN(count - 1, index));
    [self.panelView setNeedsDisplay:YES];
}

- (void)setPenWidthValue:(CGFloat)value
{
    self.penWidth = MAX(1.0, MIN(24.0, round(value)));
    [self.panelView setNeedsDisplay:YES];
}

- (void)setEraserSizeValue:(CGFloat)value
{
    CGFloat size = MAX(12.0, MIN(180.0, round(value)));
    if (fabs(size - self.eraserSize) < 0.01) return;
    self.eraserSize = size;
    [self.canvasView invalidateCursorCache];
    [self.canvasView applyCursor];
    [self.panelView setNeedsDisplay:YES];
}

/* ---- 手势橡皮：阈值 / 自适应基线 / 宽度与黑板 1:1 一致 ---- */

- (void)setGestureEraserEnabled:(BOOL)enabled
{
    BOOL value = enabled;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (value && self.gestureSens <= 0.0) {
        /* 灵敏度为 0 时重新打开开关：恢复默认适中，黑板设置页同款逻辑 */
        self.gestureSens = 50.0;
        [defaults setDouble:self.gestureSens forKey:@"EN10AnnoGestureSens"];
    }
    self.gestureEraser = value;
    [defaults setBool:value forKey:@"EN10AnnoGestureEraser"];
    [self.panelView setNeedsDisplay:YES];
}

- (void)toggleGestureEraser
{
    [self setGestureEraserEnabled:!self.gestureEraser];
}

- (void)setGestureSensitivityValue:(CGFloat)value
{
    CGFloat v = MAX(0.0, MIN(100.0, round(value)));
    self.gestureSens = v;
    self.gestureEraser = (v > 0.0); /* 与黑板设置一致：拖到 0 自动关闭，拖起来自动开启 */
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setDouble:v forKey:@"EN10AnnoGestureSens"];
    [defaults setBool:self.gestureEraser forKey:@"EN10AnnoGestureEraser"];
    [self.panelView setNeedsDisplay:YES];
}

- (CGFloat)gestureThreshold
{
    CGFloat base = self.contactBase > 0.0 ? self.contactBase : 24.0;
    return MAX(14.0, base * (2.55 - self.gestureSens / 100.0 * 1.35));
}

- (void)noteContactSize:(CGFloat)contactSize
{
    if (!(contactSize > 0.0)) return;
    if (self.contactBase > 0.0) {
        self.contactBase = self.contactBase * 0.82 + contactSize * 0.18;
    } else {
        self.contactBase = contactSize;
    }
}

- (BOOL)shouldGestureEraseWithContactSize:(CGFloat)contactSize kind:(EN10AnnoPointerKind)kind
{
    if (!self.gestureEraser || !(self.gestureSens > 0.0)) return NO;
    if (kind == EN10AnnoPointerMouse) return NO;
    if (!(contactSize > 0.0)) return NO;
    return contactSize >= [self gestureThreshold];
}

- (CGFloat)gestureEraseWidthWithContactSize:(CGFloat)contactSize
{
    return MAX(self.eraserSize, MIN(self.eraserSize * 1.5, contactSize * 1.6));
}

@end