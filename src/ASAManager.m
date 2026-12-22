#import "ASAManager.h"
#import "ASAOverlay.h"
#import "ASAConfig.h"
#import "ASASnapshot.h"
#import "ASANetwork.h"
#import "ASARuleGenerator.h"
#import "ASALogger.h"
#import "ASAUtil.h"
#import <UIKit/UIKit.h>
#import <dispatch/dispatch.h>

static NSString *const kASAPendingSummaryFile = @"pending-summary.txt";

@interface ASAManager () <ASAOverlayDelegate>
@property (nonatomic, strong) ASAConfig *config;
@property (nonatomic, strong) ASAOverlay *overlay;
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL analyzing;
@property (nonatomic, assign) BOOL probeScheduled;
@property (nonatomic, copy) NSString *lastAutoSignature;
@property (nonatomic, copy, readwrite) NSString *lastReportPath;
@property (nonatomic, copy, readwrite) NSString *lastPickPath;
@property (nonatomic, copy) NSString *lastSummaryText;
@end

@implementation ASAManager

+ (instancetype)shared {
    static ASAManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[ASAManager alloc] init];
    });
    return instance;
}

- (NSString *)pendingSummaryPath {
    return [self.config.dataDir stringByAppendingPathComponent:kASAPendingSummaryFile];
}

#pragma mark - Start

- (void)start {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self start];
        });
        return;
    }
    if (self.started) {
        return;
    }
    self.started = YES;

    self.config = [ASAConfig shared];
    [self.config loadIfNeeded];

    NSDictionary *info = [[NSBundle mainBundle] infoDictionary] ?: @{};
    NSString *bundleId = info[@"CFBundleIdentifier"] ?: @"?";
    ASALogI(@"AdStructureAnalyzer v0.2.0 starting: bundle=%@ name=%@ version=%@ build=%@",
            bundleId, info[@"CFBundleName"] ?: @"?",
            info[@"CFBundleShortVersionString"] ?: @"?", info[@"CFBundleVersion"] ?: @"?");
    if (![self.config boolForKey:@"enabled"]) {
        ASALogI(@"disabled by config (enabled=false): no UI, no hooks, no captures");
        return;
    }
    ASALogI(@"[config] dataDir=%@ configPath=%@ autoCapture=%d captureNetwork=%d showFloatingBall=%d maxNodes=%ld maxDepth=%ld",
            self.config.dataDir, self.config.configPath,
            [self.config boolForKey:@"autoCapture"] ? 1 : 0,
            [self.config boolForKey:@"captureNetwork"] ? 1 : 0,
            [self.config boolForKey:@"showFloatingBall"] ? 1 : 0,
            (long)[self.config integerForKey:@"maxNodes"], (long)[self.config integerForKey:@"maxDepth"]);
    ASALogI(@"policy: read-only — never clicks, hides, or swizzles app views; only optional NSURLSession/NSURLConnection host/path recording");

    // Word-boundary self-test (the reason this separate plugin exists: "DMKPinHeadView"
    // must NOT match "adview" the way a raw substring check would).
    ASALogI(@"selftest keyword-boundary: DMKPinHeadView~adview=%d GDTAdView~adview=%d SplashAdView~splash=%d SplashAdView~appopen=%d",
            ASAIdentifierMatchesKeyword(@"DMKPinHeadView", @"adview") ? 1 : 0,
            ASAIdentifierMatchesKeyword(@"GDTAdView", @"adview") ? 1 : 0,
            ASAIdentifierMatchesKeyword(@"SplashAdView", @"splash") ? 1 : 0,
            ASAIdentifierMatchesKeyword(@"SplashAdView", @"appopen") ? 1 : 0);

    [self flushPendingSummaryToLog];

    if ([self.config boolForKey:@"captureNetwork"]) {
        [ASANetwork installHooksIfNeeded];
        [ASANetwork setRecordingEnabled:YES];
        ASALogI(@"network capture enabled (scheme/host/path only, query stripped; WKWebView requests are not visible in-process)");
    } else {
        [ASANetwork setRecordingEnabled:NO];
        ASALogI(@"network capture disabled in config (captureNetwork=false)");
    }

    [ASASnapshot prewarm];

    self.overlay = [[ASAOverlay alloc] initWithConfig:self.config delegate:self];
    [self.overlay install];

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appDidBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(windowDidBecomeVisible:) name:UIWindowDidBecomeVisibleNotification object:nil];
    [center addObserver:self selector:@selector(appDidEnterBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [center addObserver:self selector:@selector(appWillTerminate:) name:UIApplicationWillTerminateNotification object:nil];

    if ([UIApplication sharedApplication].applicationState == UIApplicationStateActive) {
        [self scheduleAutoProbeAfter:1.2 reason:@"start"];
    }
}

#pragma mark - Previous-session summary

- (void)flushPendingSummaryToLog {
    NSString *path = [self pendingSummaryPath];
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (content.length == 0) {
        return;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length > 0) {
            [parts addObject:trimmed];
        }
    }
    if (parts.count > 0) {
        ASALogI(@"[previous-session] %@", [parts componentsJoinedByString:@" | "]);
    }
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

- (void)writePendingSummary {
    if (self.lastSummaryText.length == 0 || !self.config) {
        return;
    }
    NSString *path = [self pendingSummaryPath];
    [[NSFileManager defaultManager] createDirectoryAtPath:self.config.dataDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    [self.lastSummaryText writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

- (void)appDidBecomeActive:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self appDidBecomeActive:notification];
        });
        return;
    }
    ASALogI(@"app did become active");
    [self scheduleAutoProbeAfter:1.2 reason:@"foreground"];
}

- (void)windowDidBecomeVisible:(NSNotification *)notification {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self windowDidBecomeVisible:notification];
        });
        return;
    }
    UIWindow *window = [notification.object isKindOfClass:[UIWindow class]] ? notification.object : nil;
    if (!window || ASAIsOwnOverlayWindow(window) || ASAIsSystemChromeWindow(window)) {
        return;
    }
    if (![self.config boolForKey:@"autoCapture"]) {
        return;
    }
    ASALogI(@"app window became visible: %@ level=%.0f", NSStringFromClass([window class]), window.windowLevel);
    [self scheduleAutoProbeAfter:0.5 reason:@"window-visible"];
}

- (void)appDidEnterBackground:(NSNotification *)notification {
    [self writePendingSummary];
}

- (void)appWillTerminate:(NSNotification *)notification {
    [self writePendingSummary];
}

#pragma mark - Auto capture

- (void)scheduleAutoProbeAfter:(NSTimeInterval)delay reason:(NSString *)reason {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self scheduleAutoProbeAfter:delay reason:reason];
        });
        return;
    }
    if (!self.started || ![self.config boolForKey:@"autoCapture"] || self.probeScheduled) {
        return;
    }
    self.probeScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.05, delay) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ASAManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf.probeScheduled = NO;
        [strongSelf runAutoProbeWithReason:reason];
    });
}

/// Lightweight probe (no trees / SDK / network): only when an ad-like window appears and its
/// signature differs from the last auto capture do we spend a full report on it.
- (void)runAutoProbeWithReason:(NSString *)reason {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self runAutoProbeWithReason:reason];
        });
        return;
    }
    if (!self.started || ![self.config boolForKey:@"autoCapture"]) {
        return;
    }
    if (self.analyzing) {
        [self scheduleAutoProbeAfter:0.8 reason:@"retry-busy"];
        return;
    }
    if (self.overlay.isPicking || self.overlay.isMenuVisible) {
        return;
    }
    NSDictionary *probe = [ASASnapshot captureWithConfig:self.config options:@{
        @"includeTrees": @NO,
        @"includeSDK": @NO,
        @"includeNetwork": @NO,
        @"trigger": @"auto-probe"
    }];
    if (![ASASnapshot captureHasAdLikeWindow:probe]) {
        return;
    }
    NSString *signature = [ASASnapshot signatureForCapture:probe];
    if (self.lastAutoSignature.length > 0 && [signature isEqualToString:self.lastAutoSignature]) {
        return;
    }
    self.lastAutoSignature = signature;
    ASALogI(@"[auto] ad-like window detected (reason=%@) — capturing full report; sig=%@",
            reason ?: @"?", signature);
    [self performAnalysisWithTrigger:@"auto" includeTrees:YES includeSDK:YES includeNetwork:YES toast:NO];
}

#pragma mark - Analysis

- (void)performAnalysisWithTrigger:(NSString *)trigger
                      includeTrees:(BOOL)trees
                        includeSDK:(BOOL)sdk
                    includeNetwork:(BOOL)network
                             toast:(BOOL)toast {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self performAnalysisWithTrigger:trigger includeTrees:trees includeSDK:sdk includeNetwork:network toast:toast];
        });
        return;
    }
    if (!self.started) {
        return;
    }
    if (self.analyzing) {
        if (toast) {
            [self.overlay showToast:@"上一次分析仍在进行，请稍候"];
        }
        return;
    }
    self.analyzing = YES;
    if (toast) {
        [self.overlay showToast:(trees ? @"正在分析当前界面结构…" : @"正在分析 SDK 与网络请求…") duration:3.0];
    }
    NSString *trig = trigger.length > 0 ? trigger : @"manual";
    NSDictionary *options = @{
        @"includeTrees": @(trees),
        @"includeSDK": @(sdk),
        @"includeNetwork": @(network),
        @"trigger": trig
    };
    NSDate *begin = [NSDate date];
    NSDictionary *capture = [ASASnapshot captureWithConfig:self.config options:options];
    NSTimeInterval elapsedMs = [[NSDate date] timeIntervalSinceDate:begin] * 1000.0;
    self.analyzing = NO;

    NSString *summary = [ASASnapshot summaryForCapture:capture];
    self.lastSummaryText = summary;
    for (NSString *line in [summary componentsSeparatedByString:@"\n"]) {
        if (line.length > 0) {
            ASALogI(@"%@", line);
        }
    }
    NSArray *windows = [capture[@"windows"] isKindOfClass:[NSArray class]] ? capture[@"windows"] : @[];
    ASALogI(@"[analysis] trigger=%@ trees=%d sdk=%d network=%d windows=%ld elapsedMs=%.1f",
            trig, trees ? 1 : 0, sdk ? 1 : 0, network ? 1 : 0, (long)windows.count, elapsedMs);

    ASAConfig *config = self.config;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *path = [ASASnapshot writeReport:capture config:config];
            unsigned long long bytes = 0;
            if (path.length > 0) {
                NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
                bytes = [attrs[NSFileSize] unsignedLongLongValue];
            }
            // Also derive Loon / Quantumult X ad-domain rules from every capture that has network data.
            NSDictionary *ruleResult = nil;
            if ([capture[@"network"] isKindOfClass:[NSDictionary class]]) {
                ruleResult = [ASARuleGenerator generateFilesForCapture:capture config:config];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                ASAManager *strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (path.length > 0) {
                    strongSelf.lastReportPath = path;
                    ASALogI(@"[report] saved path=%@ bytes=%llu", path, bytes);
                    if (toast) {
                        [strongSelf.overlay showToast:[NSString stringWithFormat:@"报告已保存\n%@", path.lastPathComponent] duration:2.6];
                    }
                } else {
                    ASALogE(@"[report] save failed (trigger=%@)", trig);
                    if (toast) {
                        [strongSelf.overlay showToast:@"报告保存失败，请查看日志"];
                    }
                }
                if (ruleResult) {
                    ASALogI(@"%@", [ASARuleGenerator summaryLineForResult:ruleResult]);
                    NSDictionary *classification = [ruleResult[@"classification"] isKindOfClass:[NSDictionary class]] ? ruleResult[@"classification"] : @{};
                    for (NSString *ruleLine in [ASARuleGenerator ruleLogLinesForClassification:classification]) {
                        ASALogI(@"%@", ruleLine);
                    }
                }
            });
        }
    });
}

#pragma mark - Reports lookup

- (NSString *)latestReportPath {
    NSString *dir = self.config.reportsDir;
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil];
    NSString *best = nil;
    for (NSString *name in names) {
        if (![name hasPrefix:@"structure-"] || ![name hasSuffix:@".json"]) {
            continue;
        }
        if (!best || [name compare:best] == NSOrderedDescending) {
            best = name;
        }
    }
    return best ? [dir stringByAppendingPathComponent:best] : nil;
}

#pragma mark - ASAOverlayDelegate

- (void)overlayDidRequestFullAnalysis:(ASAOverlay *)overlay {
    [self performAnalysisWithTrigger:@"manual" includeTrees:YES includeSDK:YES includeNetwork:YES toast:YES];
}

- (void)overlayDidRequestSDKNetworkAnalysis:(ASAOverlay *)overlay {
    [self performAnalysisWithTrigger:@"manual-sdk-network" includeTrees:NO includeSDK:YES includeNetwork:YES toast:YES];
}

- (void)overlayDidRequestShareLatestReport:(ASAOverlay *)overlay {
    NSString *path = self.lastReportPath;
    if (path.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        path = [self latestReportPath];
    }
    if (path.length == 0) {
        ASALogI(@"share: no report available yet");
        [overlay showToast:@"暂无报告，请先执行一次分析"];
        return;
    }
    ASALogI(@"share: presenting report %@", path);
    [overlay presentShareWithFilePaths:@[path]];
}

- (void)overlay:(ASAOverlay *)overlay didPickAtScreenPoint:(CGPoint)screenPoint {
    NSDictionary *pick = [ASASnapshot pickInfoAtScreenPoint:screenPoint];
    NSString *hitClass = pick[@"hitClass"] ?: @"(none)";
    NSString *error = pick[@"error"];
    NSString *vcClass = pick[@"vcClass"] ?: @"-";
    NSString *text = ASATrimText(pick[@"text"] ?: @"", 60);

    ASALogI(@"[pick] point=(%.1f,%.1f) window=%@ level=%@ hit=%@ vc=%@ text=\"%@\"%@",
            screenPoint.x, screenPoint.y,
            pick[@"windowClass"] ?: @"-",
            pick[@"windowLevel"] ? (NSString *)[NSString stringWithFormat:@"%@", pick[@"windowLevel"]] : @"-",
            hitClass, vcClass, text,
            error.length > 0 ? [NSString stringWithFormat:@" error=%@", error] : @"");

    NSArray *chain = [pick[@"chain"] isKindOfClass:[NSArray class]] ? pick[@"chain"] : @[];
    NSMutableArray<NSString *> *chainParts = [NSMutableArray array];
    NSUInteger limit = MIN(chain.count, (NSUInteger)8);
    for (NSUInteger i = 0; i < limit; i++) {
        NSDictionary *item = [chain[i] isKindOfClass:[NSDictionary class]] ? chain[i] : nil;
        if (!item) {
            continue;
        }
        NSString *cls = item[@"cls"] ?: @"?";
        NSString *itemText = item[@"text"];
        NSString *gestures = [item[@"gestures"] isKindOfClass:[NSArray class]] ? [item[@"gestures"] componentsJoinedByString:@","] : nil;
        NSMutableString *piece = [NSMutableString stringWithString:cls];
        if (itemText.length > 0) {
            [piece appendFormat:@"(\"%@\")", ASATrimText(itemText, 24)];
        }
        if (gestures.length > 0) {
            [piece appendFormat:@"{%@}", gestures];
        }
        [chainParts addObject:piece];
    }
    if (chainParts.count > 0) {
        ASALogI(@"[pick] chain(hit->window, %lu): %@", (unsigned long)chain.count,
                [chainParts componentsJoinedByString:@" <- "]);
    }

    ASAConfig *config = self.config;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *path = [ASASnapshot writePick:pick config:config];
            unsigned long long bytes = 0;
            if (path.length > 0) {
                NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
                bytes = [attrs[NSFileSize] unsignedLongLongValue];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                ASAManager *strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (path.length > 0) {
                    strongSelf.lastPickPath = path;
                    ASALogI(@"[pick] saved path=%@ bytes=%llu", path, bytes);
                    [strongSelf.overlay showToast:[NSString stringWithFormat:@"已记录 %@\n%@", hitClass, path.lastPathComponent] duration:2.4];
                } else {
                    ASALogE(@"[pick] save failed");
                    [strongSelf.overlay showToast:@"点选记录保存失败，请查看日志"];
                }
            });
        }
    });
}

- (void)overlayDidCancelPick:(ASAOverlay *)overlay {
    // Already logged by the overlay when the user tapped cancel.
}

- (void)overlayDidRequestGenerateAdRules:(ASAOverlay *)overlay {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self overlayDidRequestGenerateAdRules:overlay];
        });
        return;
    }
    if (!self.started) {
        return;
    }
    if (self.analyzing) {
        [overlay showToast:@"上一次分析仍在进行，请稍候"];
        return;
    }
    self.analyzing = YES;
    ASALogI(@"menu action: generate ad-domain rules (Loon / Quantumult X)");
    [overlay showToast:@"正在生成广告域名规则…" duration:3.0];
    NSDictionary *capture = [ASASnapshot captureWithConfig:self.config options:@{
        @"includeTrees": @NO,
        @"includeSDK": @YES,
        @"includeNetwork": @YES,
        @"trigger": @"rules"
    }];
    self.analyzing = NO;
    NSDictionary *sdk = [capture[@"sdk"] isKindOfClass:[NSDictionary class]] ? capture[@"sdk"] : nil;
    if (sdk) {
        ASALogI(@"rules capture: sdkImages=%ld sdkClasses=%@", (long)[sdk[@"images"] count], sdk[@"classMatchTotal"] ?: @0);
    }

    ASAConfig *config = self.config;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSDictionary *ruleResult = [ASARuleGenerator generateFilesForCapture:capture config:config];
            dispatch_async(dispatch_get_main_queue(), ^{
                ASAManager *strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                NSString *loonPath = ruleResult[@"loonPath"];
                NSString *quanxPath = ruleResult[@"quanxPath"];
                if (loonPath.length == 0 && quanxPath.length == 0) {
                    ASALogE(@"[rules] generation failed (no files written)");
                    [strongSelf.overlay showToast:@"规则生成失败：没有网络记录，请确认 captureNetwork 已开启并重启 App 后重试"];
                    return;
                }
                ASALogI(@"%@", [ASARuleGenerator summaryLineForResult:ruleResult]);
                NSDictionary *classification = [ruleResult[@"classification"] isKindOfClass:[NSDictionary class]]
                    ? ruleResult[@"classification"] : @{};
                for (NSString *line in [ASARuleGenerator ruleLogLinesForClassification:classification]) {
                    ASALogI(@"%@", line);
                }
                [strongSelf.overlay showToast:[NSString stringWithFormat:@"规则已生成：广告域 %ld + SDK上报域 %ld",
                                               (long)[ruleResult[@"adCount"] integerValue],
                                               (long)[ruleResult[@"adTrackCount"] integerValue]] duration:2.6];
                NSMutableArray<NSString *> *files = [NSMutableArray array];
                if (loonPath.length > 0) {
                    [files addObject:loonPath];
                }
                if (quanxPath.length > 0) {
                    [files addObject:quanxPath];
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    ASAManager *s = weakSelf;
                    if (s) {
                        [s.overlay presentShareWithFilePaths:files];
                    }
                });
            });
        }
    });
}

@end
