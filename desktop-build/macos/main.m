// 单文件 DMG 宿主：AppKit + WKWebView（无 Electron、无第三方依赖）
// 页面以多文件 web/ 放在 .app/Contents/Resources/www/ 里，启动后本地加载。
// 额外挂一套屏幕批注（参考 MacPen）：Web 底栏「批注屏幕」通过 messageHandler 通知宿主，
// 宿主收起黑板窗口、显示全屏透明覆盖层与常驻悬浮工具栏。
//
// 构建：desktop-build/macos/build.sh（在 macOS runner 上执行）

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

#import "ScreenAnnotation.h"

static void EN10ActivateApp(void)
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

@interface EN10AppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate>
@property (strong) NSWindow *window;
@property (strong) WKWebView *webView;
@property (strong) EN10ScreenAnnotationController *screenController;
@end

@implementation EN10AppDelegate

- (void)installMenu
{
    NSMenu *bar = [[NSMenu alloc] init];

    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [bar addItem:appItem];

    NSMenu *appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"关于 快捷白板10"
                       action:@selector(orderFrontStandardAboutPanel:)
                keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *hide = [[NSMenuItem alloc] initWithTitle:@"隐藏 快捷白板10"
                                                 action:@selector(hide:)
                                          keyEquivalent:@"h"];
    [appMenu addItem:hide];
    [appMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"退出 快捷白板10"
                                                 action:@selector(terminate:)
                                          keyEquivalent:@"q"];
    [appMenu addItem:quit];

    appItem.submenu = appMenu;
    NSApp.mainMenu = bar;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note
{
    /* 白板在屏幕批注 / 全屏切换时会临时收起主窗口，绝不能让系统的自动终止机制把进程收走 */
    [[NSProcessInfo processInfo] disableAutomaticTermination:@"ParkerEasiNote 屏幕批注期间保持运行"];
    [[NSProcessInfo processInfo] disableSuddenTermination];
    [self installMenu];

    NSRect frame = NSMakeRect(0, 0, 1280, 800);
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;

    self.window = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:style
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    [self.window setTitle:@"快捷白板10"];
    [self.window setMinSize:NSMakeSize(800, 600)];
    [self.window setReleasedWhenClosed:NO];
    [self.window setDelegate:self];
    [self.window center];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    WKUserContentController *ucc = [[WKUserContentController alloc] init];
    [ucc addScriptMessageHandler:self name:@"en10Screen"];
    /* 让页面可以同步感知自己跑在 Mac 壳里 */
    NSString *bridgeJS = @"window.__EN10MacNative = true;";
    [ucc addUserScript:[[WKUserScript alloc] initWithSource:bridgeJS
                                              injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                           forMainFrameOnly:NO]];
    cfg.userContentController = ucc;

    self.webView = [[WKWebView alloc] initWithFrame:frame configuration:cfg];
    [self.webView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [self.webView setNavigationDelegate:self];
    [self.window setContentView:self.webView];

    self.screenController = [[EN10ScreenAnnotationController alloc] initWithMainWindow:self.window];
    __weak EN10AppDelegate *weakSelf = self;
    self.screenController.onActiveChange = ^(BOOL active) {
        EN10AppDelegate *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf notifyWebScreenActive:active];
    };

    NSString *path = [[NSBundle mainBundle] pathForResource:@"index" ofType:@"html" inDirectory:@"www"];
    if (path == nil) {
        NSLog(@"[EN10] 找不到 index.html");
        [NSApp terminate:nil];
        return;
    }
    NSURL *url = [NSURL fileURLWithPath:path];
    [self.webView loadFileURL:url allowingReadAccessToURL:[url URLByDeletingLastPathComponent]];

    [self.window makeKeyAndOrderFront:nil];
    EN10ActivateApp();
}

- (void)applicationWillTerminate:(NSNotification *)note
{
    [self.screenController stop];
    [[self.webView configuration].userContentController removeScriptMessageHandlerForName:@"en10Screen"];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    /* 关闭主窗口（左上角红点 / Cmd+W / 网页退出）就完全退出程序；
       屏幕批注收起黑板用的是 orderOut: 而非 close，不会触发这里，进程仍会保持运行 */
    return YES;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag
{
    /* 批注间歇期从 Dock 点回来：重新显示黑板，同时把覆盖层切到穿透态，悬浮工具栏仍留在屏幕 */
    if (!self.window.isVisible) {
        [self.window makeKeyAndOrderFront:nil];
    }
    EN10ActivateApp();
    if (self.screenController.isActive) {
        [self.screenController enterPassthrough];
        [self notifyWebScreenActive:YES];
    }
    return YES;
}

#pragma mark - 与 Web 页面通信

- (void)notifyWebScreenActive:(BOOL)active
{
    NSString *event = active ? @"started" : @"stopped";
    NSString *js = [NSString stringWithFormat:
        @"(function(){"
         "var m={source:'en10-native',event:'%@',active:%@};"
         "try{if(window.EN10Screen&&window.EN10Screen.onNative)window.EN10Screen.onNative(m);}catch(e){}"
         "try{var f=document.querySelector('iframe');if(f&&f.contentWindow)f.contentWindow.postMessage(m,'*');}catch(e){}"
         "})()",
        event, active ? @"true" : @"false"];
    [self.webView evaluateJavaScript:js completionHandler:nil];
}

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message
{
    if (![message.name isEqualToString:@"en10Screen"]) return;
    NSDictionary *body = [message.body isKindOfClass:[NSDictionary class]] ? message.body : nil;
    NSString *action = body[@"action"];
    if ([action isEqualToString:@"start"] || [action isEqualToString:@"startScreenAnnotation"]) {
        [self.screenController start];
    } else if ([action isEqualToString:@"stop"] || [action isEqualToString:@"stopScreenAnnotation"]) {
        [self.screenController stop];
    } else if ([action isEqualToString:@"restoreFullscreen"]) {
        [self.screenController enterNativeFullscreenIfNeeded];
    } else if ([action isEqualToString:@"toggleFullscreen"]) {
        if (self.window.isVisible) [self.window toggleFullScreen:nil];
    } else if ([action isEqualToString:@"exit"] || [action isEqualToString:@"quit"] ||
               [action isEqualToString:@"closeApp"]) {
        /* 左下角菜单「关闭白板」：真正结束后台进程，而不只是关掉/清空窗口 */
        [NSApp terminate:nil];
    }
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation
{
    /* 页面刷新 / 重新加载后把当前批注状态补回去，底栏按钮不会和宿主脱节 */
    [self notifyWebScreenActive:self.screenController.isActive];
}

@end

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        EN10AppDelegate *delegate = [[EN10AppDelegate alloc] init];
        [NSApp setDelegate:delegate];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        [NSApp run];
    }
    return 0;
}