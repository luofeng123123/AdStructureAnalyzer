#import "ASAOverlay.h"
#import "ASAUtil.h"
#import "ASALogger.h"
#import <dispatch/dispatch.h>
#import <math.h>

// Window tags shared with ASAUtil (ASAIsOwnOverlayWindow).
static const NSInteger kASABallWindowTag = 0x41534101;
static const NSInteger kASAPickerWindowTag = 0x41534102;
// UIWindowLevelNormal = 0, StatusBar = 1000, Alert = 2000. Start above Alert because many
// splash / interstitial SDKs put their ad in a separate UIWindow at Alert + 1 ... + N.
static const CGFloat kASABaseBallLevel = 3000.0;
static const CGFloat kASATrackedMaxAppLevel = 1000000.0;
static const CGFloat kASABallSize = 46.0;

#pragma mark - Own windows

/// Pass-through window: only the floating button (or a presented menu / log viewer) receives
/// touches; everything else falls through to the host app.
@interface ASAOverlayWindow : UIWindow
@property (nonatomic, weak) UIView *interactiveView;
@end

@implementation ASAOverlayWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (self.rootViewController.presentedViewController != nil) {
        return hit;
    }
    if (hit && self.interactiveView && [hit isDescendantOfView:self.interactiveView]) {
        return hit;
    }
    return nil;
}

@end

/// Full-screen capture window for the read-only element picker.
@interface ASAPickerWindow : UIWindow
@end

@implementation ASAPickerWindow
@end

#pragma mark - Log viewer

@interface ASAOverlayLogViewController : UIViewController
@property (nonatomic, copy) void (^onClose)(void);
@end

@implementation ASAOverlayLogViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.modalPresentationStyle = UIModalPresentationFullScreen;
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    CGFloat width = self.view.bounds.size.width;
    CGFloat height = self.view.bounds.size.height;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 58, width - 100, 32)];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    title.text = @"AdStructureAnalyzer 日志（最近 400 行）";
    title.font = [UIFont boldSystemFontOfSize:15.0];
    title.adjustsFontSizeToFitWidth = YES;
    title.minimumScaleFactor = 0.8;
    [self.view addSubview:title];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(width - 80, 56, 64, 36);
    close.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:close];

    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectMake(12, 98, width - 24, height - 112)];
    textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    textView.editable = NO;
    textView.selectable = YES;
    textView.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightRegular];
    textView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    textView.layer.cornerRadius = 8.0;
    textView.text = ASALogRecentLines(400);
    [self.view addSubview:textView];
}

- (void)closeTapped {
    __weak typeof(self) weakSelf = self;
    [self dismissViewControllerAnimated:YES completion:^{
        if (weakSelf.onClose) {
            weakSelf.onClose();
        }
    }];
}

@end

#pragma mark - Overlay

@interface ASAOverlay () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) ASAConfig *config;
@property (nonatomic, weak) id<ASAOverlayDelegate> delegate;

@property (nonatomic, strong) ASAOverlayWindow *ballWindow;
@property (nonatomic, strong) UIButton *ballButton;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, assign) NSInteger toastGeneration;
@property (nonatomic, assign) CGPoint panStartCenter;
@property (nonatomic, assign) NSInteger sceneRetryCount;
@property (nonatomic, assign) BOOL ballDimmed;
@property (nonatomic, strong) UIWindow *menuRestoreKeyWindow;

@property (nonatomic, strong) ASAPickerWindow *pickWindow;
@property (nonatomic, weak) UIWindow *previousKeyWindow;
@end

@implementation ASAOverlay

- (instancetype)initWithConfig:(ASAConfig *)config delegate:(id<ASAOverlayDelegate>)delegate {
    self = [super init];
    if (self) {
        _config = config;
        _delegate = delegate;
    }
    return self;
}

- (BOOL)isPicking {
    return self.pickWindow != nil;
}

- (BOOL)isMenuVisible {
    UIViewController *root = self.ballWindow.rootViewController;
    if (!root || !root.presentedViewController) {
        return NO;
    }
    return [root.presentedViewController isKindOfClass:[UIAlertController class]];
}

#pragma mark Install

- (void)install {
    if (self.ballWindow) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self install];
        });
        return;
    }

    UIWindowScene *scene = [self currentWindowScene];
    if (!scene && self.sceneRetryCount < 30) {
        // The host app may still be connecting its scene; retry briefly.
        self.sceneRetryCount++;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf install];
        });
        return;
    }

    ASAOverlayWindow *window = nil;
    if (scene) {
        window = [[ASAOverlayWindow alloc] initWithWindowScene:scene];
    } else {
        window = [[ASAOverlayWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }
    window.tag = kASABallWindowTag;
    window.windowLevel = kASABaseBallLevel;
    window.backgroundColor = [UIColor clearColor];

    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor clearColor];
    window.rootViewController = root;
    window.hidden = NO;

    CGRect bounds = window.bounds;
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = [UIScreen mainScreen].bounds;
    }
    root.view.frame = bounds;
    self.ballWindow = window;

    // Floating ball. A distinct glyph from AdAutoClicker's "AD" ball so both can coexist.
    UIButton *ball = [UIButton buttonWithType:UIButtonTypeCustom];
    ball.frame = CGRectMake(0, 0, kASABallSize, kASABallSize);
    ball.layer.cornerRadius = kASABallSize / 2.0;
    ball.layer.masksToBounds = YES;
    ball.backgroundColor = [UIColor colorWithRed:0.12 green:0.47 blue:0.92 alpha:0.74];
    ball.layer.borderWidth = 1.0;
    ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.6].CGColor;
    [ball setTitle:@"析" forState:UIControlStateNormal];
    ball.titleLabel.font = [UIFont boldSystemFontOfSize:16.0];
    [ball setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [ball addTarget:self action:@selector(ballTapped) forControlEvents:UIControlEventTouchUpInside];

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    CGFloat savedX = [defaults objectForKey:@"ASA.ball.x"] ? [defaults doubleForKey:@"ASA.ball.x"] : bounds.size.width - 56.0;
    CGFloat savedY = [defaults objectForKey:@"ASA.ball.y"] ? [defaults doubleForKey:@"ASA.ball.y"] : 190.0;
    ball.center = [self clampedCenter:CGPointMake(savedX, savedY) inBounds:bounds];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(ballPanned:)];
    [ball addGestureRecognizer:pan];

    [root.view addSubview:ball];
    self.ballButton = ball;

    // Toast label.
    UILabel *toast = [[UILabel alloc] initWithFrame:CGRectZero];
    toast.userInteractionEnabled = NO;
    toast.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.84];
    toast.layer.cornerRadius = 10.0;
    toast.layer.masksToBounds = YES;
    toast.textColor = [UIColor whiteColor];
    toast.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    toast.textAlignment = NSTextAlignmentCenter;
    toast.numberOfLines = 2;
    toast.alpha = 0.0;
    toast.hidden = YES;
    [root.view addSubview:toast];
    self.toastLabel = toast;

    BOOL showBall = [self.config boolForKey:@"showFloatingBall"];
    ball.hidden = !showBall;
    window.interactiveView = showBall ? ball : nil;

    [self ensureOnTop];
    [self scheduleBallDim];
    ASALogI(@"overlay installed: ball=%@ level=%.0f", showBall ? @"shown" : @"hidden(showFloatingBall=false)", window.windowLevel);
}

- (void)scheduleBallDim {
    double seconds = [self.config doubleForKey:@"ballAutoHideSeconds"];
    if (seconds <= 0.0 || !self.ballButton) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ASAOverlay *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.ballButton || strongSelf.isMenuVisible || strongSelf.isPicking) {
            return;
        }
        // Dim instead of hiding: the ball stays tappable for quick access at any time.
        strongSelf.ballButton.alpha = 0.32;
        strongSelf.ballDimmed = YES;
    });
}

#pragma mark Geometry helpers

- (CGPoint)clampedCenter:(CGPoint)center inBounds:(CGRect)bounds {
    CGFloat half = kASABallSize / 2.0;
    CGFloat minX = half + 4.0;
    CGFloat maxX = bounds.size.width - half - 4.0;
    CGFloat minY = half + 24.0;
    CGFloat maxY = bounds.size.height - half - 24.0;
    if (maxX < minX) {
        maxX = minX;
    }
    if (maxY < minY) {
        maxY = minY;
    }
    return CGPointMake(MAX(minX, MIN(maxX, center.x)), MAX(minY, MIN(maxY, center.y)));
}

- (void)ballPanned:(UIPanGestureRecognizer *)recognizer {
    UIView *rootView = self.ballWindow.rootViewController.view;
    if (!rootView || !self.ballButton) {
        return;
    }
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        self.panStartCenter = self.ballButton.center;
    }
    CGPoint translation = [recognizer translationInView:rootView];
    CGPoint center = CGPointMake(self.panStartCenter.x + translation.x, self.panStartCenter.y + translation.y);
    self.ballButton.center = [self clampedCenter:center inBounds:rootView.bounds];
    if (recognizer.state == UIGestureRecognizerStateEnded || recognizer.state == UIGestureRecognizerStateCancelled) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setDouble:self.ballButton.center.x forKey:@"ASA.ball.x"];
        [defaults setDouble:self.ballButton.center.y forKey:@"ASA.ball.y"];
        [defaults synchronize];
    }
}

- (UIWindowScene *)currentWindowScene {
    UIWindowScene *fallback = nil;
    for (UIScene *candidate in [UIApplication sharedApplication].connectedScenes) {
        if (![candidate isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        if (candidate.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)candidate;
        }
        if (!fallback) {
            fallback = (UIWindowScene *)candidate;
        }
    }
    return fallback;
}

/// Highest visible non-system, non-own app window (ties resolved to the last one in the list).
- (UIWindow *)frontmostAppWindow {
    UIWindow *best = nil;
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        if (!window || window.hidden || window.alpha < 0.05) {
            continue;
        }
        if (window.bounds.size.width < 1.0 || window.bounds.size.height < 1.0) {
            continue;
        }
        if (ASAIsOwnOverlayWindow(window) || ASAIsSystemChromeWindow(window)) {
            continue;
        }
        if (window.windowLevel > kASATrackedMaxAppLevel) {
            continue;
        }
        if (!best || window.windowLevel >= best.windowLevel) {
            best = window;
        }
    }
    return best;
}

- (UIWindow *)currentAppKeyWindow {
    UIWindow *key = [UIApplication sharedApplication].keyWindow;
    if (key && !ASAIsOwnOverlayWindow(key) && !ASAIsSystemChromeWindow(key)) {
        return key;
    }
    return [self frontmostAppWindow];
}

- (void)ensureOnTop {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self ensureOnTop];
        });
        return;
    }
    if (!self.ballWindow) {
        return;
    }
    CGFloat maxAppLevel = UIWindowLevelAlert;
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        if (!window || window.hidden || window.alpha < 0.05) {
            continue;
        }
        if (ASAIsOwnOverlayWindow(window) || ASAIsSystemChromeWindow(window)) {
            continue;
        }
        if (window.windowLevel > kASATrackedMaxAppLevel) {
            continue;
        }
        if (window.windowLevel > maxAppLevel) {
            maxAppLevel = window.windowLevel;
        }
    }
    CGFloat ballLevel = MAX(kASABaseBallLevel, maxAppLevel + 100.0);
    if (fabs(self.ballWindow.windowLevel - ballLevel) > 0.5) {
        self.ballWindow.windowLevel = ballLevel;
        ASALogI(@"overlay level raised to %.0f (top app window %.0f)", ballLevel, maxAppLevel);
    }
    if (self.pickWindow) {
        CGFloat pickLevel = ballLevel + 200.0;
        if (fabs(self.pickWindow.windowLevel - pickLevel) > 0.5) {
            self.pickWindow.windowLevel = pickLevel;
        }
    }
}

#pragma mark Toast

- (void)showToast:(NSString *)text {
    [self showToast:text duration:2.2];
}

- (void)showToast:(NSString *)text duration:(NSTimeInterval)seconds {
    if ([text isKindOfClass:NSString.class] == NO || text.length == 0) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showToast:text duration:seconds];
        });
        return;
    }
    if (!self.ballWindow || !self.toastLabel) {
        return;
    }
    UIView *rootView = self.ballWindow.rootViewController.view;
    if (!rootView) {
        return;
    }
    self.toastGeneration++;
    NSInteger generation = self.toastGeneration;

    UILabel *toast = self.toastLabel;
    toast.text = text;
    CGRect bounds = rootView.bounds;
    CGSize fit = [toast sizeThatFits:CGSizeMake(MAX(120.0, bounds.size.width - 40.0), 80.0)];
    CGFloat width = MAX(140.0, MIN(bounds.size.width - 24.0, fit.width + 30.0));
    CGFloat height = MAX(32.0, MIN(76.0, fit.height + 12.0));
    toast.frame = CGRectMake((bounds.size.width - width) / 2.0, bounds.size.height - 128.0 - height, width, height);
    toast.hidden = NO;
    [rootView bringSubviewToFront:toast];
    [UIView animateWithDuration:0.16 animations:^{
        toast.alpha = 1.0;
    }];

    NSTimeInterval hold = MAX(0.8, seconds);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ASAOverlay *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.toastGeneration != generation) {
            return;
        }
        [UIView animateWithDuration:0.3 animations:^{
            strongSelf.toastLabel.alpha = 0.0;
        } completion:^(BOOL finished) {
            if (strongSelf.toastGeneration == generation) {
                strongSelf.toastLabel.hidden = YES;
            }
        }];
    });
}

#pragma mark Floating ball + menu

- (void)ballTapped {
    if (self.ballDimmed || self.ballButton.alpha < 0.99) {
        self.ballButton.alpha = 1.0;
        self.ballDimmed = NO;
        [self scheduleBallDim];
    }
    [self showMenu];
}

- (void)showMenu {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showMenu];
        });
        return;
    }
    if (!self.ballWindow) {
        return;
    }
    UIViewController *root = self.ballWindow.rootViewController;
    if (!root || root.presentedViewController) {
        return;
    }
    [self ensureOnTop];
    self.menuRestoreKeyWindow = [self currentAppKeyWindow];
    [self.ballWindow makeKeyAndVisible];

    BOOL autoCapture = [self.config boolForKey:@"autoCapture"];
    NSString *autoTitle = autoCapture ? @"自动捕获：开（点按关闭）" : @"自动捕获：关（点按开启）";

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"广告结构分析器 v0.2.0"
                                                                   message:@"只读分析：不点击、不隐藏任何界面"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;

    [sheet addAction:[UIAlertAction actionWithTitle:@"立即分析当前广告结构（完整报告）"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [weakSelf finishMenuWithLog:@"full analysis" block:^(ASAOverlay *strongSelf) {
            id<ASAOverlayDelegate> d = strongSelf.delegate;
            if ([d respondsToSelector:@selector(overlayDidRequestFullAnalysis:)]) {
                [d overlayDidRequestFullAnalysis:strongSelf];
            }
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"分析 SDK 与网络请求（不含界面树）"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [weakSelf finishMenuWithLog:@"sdk+network analysis" block:^(ASAOverlay *strongSelf) {
            id<ASAOverlayDelegate> d = strongSelf.delegate;
            if ([d respondsToSelector:@selector(overlayDidRequestSDKNetworkAnalysis:)]) {
                [d overlayDidRequestSDKNetworkAnalysis:strongSelf];
            }
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:autoTitle
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [weakSelf finishMenuWithLog:@"toggle autoCapture" block:nil];
        [weakSelf toggleAutoCapture];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"点选界面元素（只读）"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        ASALogI(@"menu action: pick element");
        // Let the sheet finish dismissing, then open the full-screen picker.
        __weak typeof(self) weakSelf2 = weakSelf;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf2 beginPicker];
        });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"查看日志"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        ASALogI(@"menu action: show logs");
        __weak typeof(self) weakSelf2 = weakSelf;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf2 showLogViewer];
        });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"分享最近报告"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [weakSelf finishMenuWithLog:@"share latest report" block:^(ASAOverlay *strongSelf) {
            id<ASAOverlayDelegate> d = strongSelf.delegate;
            if ([d respondsToSelector:@selector(overlayDidRequestShareLatestReport:)]) {
                [d overlayDidRequestShareLatestReport:strongSelf];
            }
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"生成广告域名规则并分享（Loon / 圈X）"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [weakSelf finishMenuWithLog:@"generate ad-domain rules" block:^(ASAOverlay *strongSelf) {
            id<ASAOverlayDelegate> d = strongSelf.delegate;
            if ([d respondsToSelector:@selector(overlayDidRequestGenerateAdRules:)]) {
                [d overlayDidRequestGenerateAdRules:strongSelf];
            }
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"清除本 App 分析日志"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        [weakSelf finishMenuWithLog:@"clear logs" block:^(ASAOverlay *strongSelf) {
            NSUInteger removed = ASALogClearAll();
            ASALogI(@"cleared %lu log file(s) in %@", (unsigned long)removed, strongSelf.config.logsDir);
            [strongSelf showToast:[NSString stringWithFormat:@"已清除 %lu 个日志文件", (unsigned long)removed]];
        }];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        [weakSelf finishMenuWithLog:@"cancel" block:nil];
    }]];

    if (sheet.popoverPresentationController) {
        UIView *source = self.ballButton ?: root.view;
        sheet.popoverPresentationController.sourceView = source;
        sheet.popoverPresentationController.sourceRect = source.bounds;
        sheet.popoverPresentationController.permittedArrowDirections = UIPopoverArrowDirectionAny;
    }
    [root presentViewController:sheet animated:YES completion:nil];
}

/// Restores the app's key window after the menu closed, then runs block on the main queue.
- (void)finishMenuWithLog:(NSString *)name block:(void (^)(ASAOverlay *overlay))block {
    if (name.length > 0) {
        ASALogI(@"menu action: %@", name);
    }
    UIWindow *restore = self.menuRestoreKeyWindow;
    self.menuRestoreKeyWindow = nil;
    if (restore && restore != self.ballWindow && !restore.hidden) {
        [restore makeKeyAndVisible];
    }
    [self ensureOnTop];
    if (!block) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ASAOverlay *strongSelf = weakSelf;
        if (strongSelf) {
            block(strongSelf);
        }
    });
}

- (void)toggleAutoCapture {
    BOOL newValue = ![self.config boolForKey:@"autoCapture"];
    [self.config setObject:@(newValue) forKey:@"autoCapture"];
    ASALogI(@"autoCapture set to %d (config saved at %@)", newValue, self.config.configPath);
    [self showToast:(newValue ? @"自动捕获已开启：出现疑似广告层时自动生成报告"
                              : @"自动捕获已关闭：仅保留手动分析")];
}

- (void)showLogViewer {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showLogViewer];
        });
        return;
    }
    if (!self.ballWindow) {
        return;
    }
    UIViewController *root = self.ballWindow.rootViewController;
    if (!root || root.presentedViewController) {
        return;
    }
    UIWindow *restore = [self currentAppKeyWindow];
    [self.ballWindow makeKeyAndVisible];
    [self ensureOnTop];
    ASAOverlayLogViewController *logVC = [[ASAOverlayLogViewController alloc] init];
    __weak typeof(self) weakSelf = self;
    logVC.onClose = ^{
        [weakSelf restoreKeyWindowAfterAlert:restore];
    };
    [root presentViewController:logVC animated:YES completion:nil];
}

- (void)restoreKeyWindowAfterAlert:(UIWindow *)window {
    if (window && window != self.ballWindow && !window.hidden) {
        [window makeKeyAndVisible];
    }
    [self ensureOnTop];
}

#pragma mark Share sheet

- (void)presentShareWithFilePaths:(NSArray<NSString *> *)paths {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self presentShareWithFilePaths:paths];
        });
        return;
    }
    if (!self.ballWindow) {
        return;
    }
    UIViewController *root = self.ballWindow.rootViewController;
    if (!root || root.presentedViewController) {
        return;
    }
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *path in paths) {
        if ([path isKindOfClass:NSString.class] && path.length > 0) {
            [items addObject:[NSURL fileURLWithPath:path]];
        }
    }
    if (items.count == 0) {
        return;
    }
    UIWindow *restore = [self currentAppKeyWindow];
    [self.ballWindow makeKeyAndVisible];
    [self ensureOnTop];

    UIActivityViewController *vc = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    if (vc.popoverPresentationController) {
        UIView *source = self.ballButton ?: root.view;
        vc.popoverPresentationController.sourceView = source;
        vc.popoverPresentationController.sourceRect = source.bounds;
        vc.popoverPresentationController.permittedArrowDirections = UIPopoverArrowDirectionAny;
    }
    __weak typeof(self) weakSelf = self;
    vc.completionWithItemsHandler = ^(UIActivityType activityType, BOOL completed, NSArray *returnedItems, NSError *activityError) {
        [weakSelf restoreKeyWindowAfterAlert:restore];
        ASALogI(@"share sheet closed: completed=%d error=%@", completed ? 1 : 0, activityError.localizedDescription ?: @"none");
    };
    [root presentViewController:vc animated:YES completion:nil];
}

#pragma mark Read-only element picker

- (void)beginPicker {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self beginPicker];
        });
        return;
    }
    if (self.pickWindow) {
        return;
    }
    [self ensureOnTop];

    UIWindowScene *scene = [self currentWindowScene];
    ASAPickerWindow *window = nil;
    if (scene) {
        window = [[ASAPickerWindow alloc] initWithWindowScene:scene];
    } else {
        window = [[ASAPickerWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }
    window.tag = kASAPickerWindowTag;
    window.windowLevel = self.ballWindow ? (self.ballWindow.windowLevel + 200.0) : (kASABaseBallLevel + 200.0);
    window.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.22];

    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor clearColor];
    window.rootViewController = root;
    window.hidden = NO;

    CGRect bounds = window.bounds;
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = [UIScreen mainScreen].bounds;
    }

    UIView *banner = [[UIView alloc] initWithFrame:CGRectMake(12, 52, bounds.size.width - 24, 76)];
    banner.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.88];
    banner.layer.cornerRadius = 12.0;
    banner.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [root.view addSubview:banner];

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(14, 8, banner.bounds.size.width - 96, 60)];
    hint.numberOfLines = 2;
    hint.textColor = [UIColor whiteColor];
    hint.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    hint.text = @"点选要分析的界面元素（只读，不会点击或隐藏）\n点一下任意位置，记录该处视图层级并保存";
    hint.adjustsFontSizeToFitWidth = YES;
    hint.minimumScaleFactor = 0.8;
    hint.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [banner addSubview:hint];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.frame = CGRectMake(banner.bounds.size.width - 72, 21, 60, 34);
    cancel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [cancel setTitle:@"取消" forState:UIControlStateNormal];
    [cancel setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    cancel.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    cancel.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.2];
    cancel.layer.cornerRadius = 8.0;
    [cancel addTarget:self action:@selector(pickerCancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [banner addSubview:cancel];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(pickerTapped:)];
    tap.delegate = self;
    [root.view addGestureRecognizer:tap];

    self.pickWindow = window;
    self.previousKeyWindow = [self currentAppKeyWindow];
    [window makeKeyAndVisible];
    [self ensureOnTop];
    ASALogI(@"picker shown: tap a point to record the view hierarchy there (read-only)");
}

- (void)cancelPicker {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self cancelPicker];
        });
        return;
    }
    if (!self.pickWindow) {
        return;
    }
    [self closePickerRestoringKeyWindow];
    ASALogI(@"picker cancelled");
    id<ASAOverlayDelegate> d = self.delegate;
    if ([d respondsToSelector:@selector(overlayDidCancelPick:)]) {
        [d overlayDidCancelPick:self];
    }
}

- (void)pickerCancelTapped {
    [self cancelPicker];
}

- (void)pickerTapped:(UITapGestureRecognizer *)recognizer {
    ASAPickerWindow *window = self.pickWindow;
    if (!window) {
        return;
    }
    CGPoint pointInWindow = [recognizer locationInView:window];
    CGPoint screenPoint = pointInWindow;
    @try {
        screenPoint = [window convertPoint:pointInWindow toWindow:nil];
    } @catch (NSException *exception) {
        screenPoint = pointInWindow;
    }
    [self closePickerRestoringKeyWindow];
    ASALogI(@"picker picked point=(%.1f, %.1f)", screenPoint.x, screenPoint.y);
    id<ASAOverlayDelegate> d = self.delegate;
    if ([d respondsToSelector:@selector(overlay:didPickAtScreenPoint:)]) {
        [d overlay:self didPickAtScreenPoint:screenPoint];
    }
}

- (void)closePickerRestoringKeyWindow {
    ASAPickerWindow *window = self.pickWindow;
    self.pickWindow = nil;
    window.hidden = YES;
    UIWindow *restore = self.previousKeyWindow ?: [self frontmostAppWindow];
    self.previousKeyWindow = nil;
    if (restore && restore != window && !restore.hidden) {
        [restore makeKeyAndVisible];
    }
    [self ensureOnTop];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    // Let the cancel button (a UIControl) handle its own touches.
    if ([touch.view isKindOfClass:[UIControl class]]) {
        return NO;
    }
    return YES;
}

@end
