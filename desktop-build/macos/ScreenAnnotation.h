#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/// 屏幕批注控制器：全屏透明覆盖层 + 悬浮工具栏（参考 MacPen 的 AppKit 覆盖层方案）。
/// 由 AppDelegate 持有；Web 页面通过 WKScriptMessageHandler 控制开始 / 停止。
@interface EN10ScreenAnnotationController : NSObject

@property (nonatomic, weak, readonly, nullable) NSWindow *mainWindow;
@property (nonatomic, readonly, getter=isActive) BOOL active;

/// 会话开始 / 结束时回调（参数为是否正在批注屏幕）。
@property (nonatomic, copy, nullable) void (^onActiveChange)(BOOL active);

- (instancetype)initWithMainWindow:(NSWindow *)window NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// 进入屏幕批注：收起黑板窗口，显示全屏透明批注层与常驻工具栏。
/// 刚进入时处于「待批注」穿透态，页面照常可操作；点工具栏里的任意一支笔才自动开始批注。
- (void)start;

/// 进入穿透态：覆盖层不再拦鼠标（用于批注间歇期回到黑板或操作其它应用），
/// 墨迹与悬浮工具栏继续留在屏幕上；点任意画笔即可继续批注。
- (void)enterPassthrough;

/// 停止批注：移除覆盖层与工具栏，回到黑板窗口。
- (void)stop;

@end

NS_ASSUME_NONNULL_END