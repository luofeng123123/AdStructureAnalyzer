#import "ASASnapshot.h"
#import "ASAUtil.h"
#import "ASALogger.h"
#import "ASANetwork.h"
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <sys/utsname.h>
#import <string.h>
#import <ctype.h>
#import <math.h>

static NSArray<NSString *> *ASACTAPhrases(void) {
    static NSArray<NSString *> *phrases = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        phrases = @[
            @"立即下载", @"立即安装", @"立即体验", @"立即打开", @"立即查看", @"立即播放",
            @"立即领取", @"免费下载", @"下载安装", @"马上下载", @"马上安装", @"点击下载",
            @"点击查看", @"查看详情", @"了解更多", @"打开看看", @"去看看", @"去逛逛",
            @"install now", @"download now", @"learn more", @"get it now", @"play now",
            @"shop now", @"open now", @"view more", @"try now"
        ];
    });
    return phrases;
}

static NSNumber *ASARoundNumber(double value, double factor) {
    if (isnan(value) || isinf(value)) {
        return @0;
    }
    return @(round(value * factor) / factor);
}

static NSString *ASAClassName(id object) {
    if (!object) {
        return @"";
    }
    return NSStringFromClass([object class]) ?: @"";
}

static BOOL ASAPathIsSystemImage(const char *path) {
    if (!path || !path[0]) {
        return NO;
    }
    return strncmp(path, "/System/", 8) == 0
        || strncmp(path, "/usr/lib/", 9) == 0
        || strncmp(path, "/private/preboot/", 17) == 0;
}

static NSArray<NSString *> *ASALowercasedStrings(NSArray *array) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (id item in array) {
        if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
            [out addObject:[(NSString *)item lowercaseString]];
        }
    }
    return [out copy];
}

static NSArray<NSString *> *ASACachedMatches(NSString *className, NSArray *keywords, NSMutableDictionary *cache) {
    if (![className isKindOfClass:[NSString class]] || className.length == 0) {
        return @[];
    }
    NSArray *cached = cache[className];
    if (cached) {
        return cached;
    }
    NSArray *matched = ASAMatchedKeywordsForIdentifier(className, keywords);
    if (![matched isKindOfClass:[NSArray class]]) {
        matched = @[];
    }
    cache[className] = matched;
    return matched;
}

static NSArray<NSString *> *ASAGestureSummary(UIView *view) {
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    NSArray<UIGestureRecognizer *> *recognizers = view.gestureRecognizers;
    for (UIGestureRecognizer *recognizer in recognizers) {
        if (list.count >= 4) {
            break;
        }
        NSInteger targets = -1;
        @try {
            id rawTargets = [recognizer valueForKey:@"_targets"];
            if ([rawTargets isKindOfClass:[NSArray class]]) {
                targets = (NSInteger)[(NSArray *)rawTargets count];
            }
        } @catch (NSException *exception) {
            targets = -1;
        }
        NSString *name = NSStringFromClass([recognizer class]) ?: @"?";
        [list addObject:[NSString stringWithFormat:@"%@(en=%d,st=%ld,tg=%ld)",
                         name, recognizer.enabled ? 1 : 0, (long)recognizer.state, (long)targets]];
    }
    return [list copy];
}

static NSDictionary *ASAWindowBasicInfo(UIWindow *window, NSInteger index, BOOL isSystem) {
    UIViewController *rootVC = window.rootViewController;
    UIViewController *presented = rootVC.presentedViewController;
    return @{
        @"index": @(index),
        @"className": ASAClassName(window),
        @"windowLevel": @(window.windowLevel),
        @"frame": ASAWindowFrameArray(window),
        @"hidden": @(window.hidden),
        @"alpha": @(window.alpha),
        @"tag": @(window.tag),
        @"isSystem": @(isSystem),
        @"rootVC": ASAClassName(rootVC),
        @"presentedVC": ASAClassName(presented)
    };
}

static NSArray<UIWindow *> *ASAWindowInventory(void) {
    UIApplication *app = [UIApplication sharedApplication];
    UIWindow *keyWindow = app.keyWindow;
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIWindow *window in app.windows) {
        if (!window || window.hidden || window.alpha < 0.05) {
            continue;
        }
        if (window.bounds.size.width <= 0.0 || window.bounds.size.height <= 0.0) {
            continue;
        }
        if (ASAIsOwnOverlayWindow(window)) {
            continue;
        }
        [windows addObject:window];
    }
    [windows sortUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        BOOL aKey = (a == keyWindow);
        BOOL bKey = (b == keyWindow);
        if (aKey != bKey) {
            return aKey ? NSOrderedAscending : NSOrderedDescending;
        }
        if (a.windowLevel > b.windowLevel) {
            return NSOrderedAscending;
        }
        if (a.windowLevel < b.windowLevel) {
            return NSOrderedDescending;
        }
        return [ASAClassName(a) compare:ASAClassName(b)];
    }];
    return [windows copy];
}

static BOOL ASAContainsCaseInsensitiveASCII(const char *haystack, const char *needle) {
    if (!haystack || !needle || !needle[0]) {
        return NO;
    }
    size_t needleLength = strlen(needle);
    for (const char *cursor = haystack; *cursor; cursor++) {
        size_t i = 0;
        while (i < needleLength && cursor[i]
               && tolower((unsigned char)cursor[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == needleLength) {
            return YES;
        }
    }
    return NO;
}

static NSDictionary *ASASDKInfo(ASAConfig *config) {
    NSArray *keywords = [config arrayForKey:@"sdkKeywords"];
    NSMutableArray<NSDictionary *> *images = [NSMutableArray array];
    NSMutableSet<NSString *> *seenImages = [NSMutableSet set];
    uint32_t imageCount = _dyld_image_count();
    for (uint32_t i = 0; i < imageCount && images.count < 80; i++) {
        const char *imageName = _dyld_get_image_name(i);
        if (!imageName) {
            continue;
        }
        NSString *path = [NSString stringWithUTF8String:imageName];
        if (path.length == 0) {
            continue;
        }
        // System frameworks (CoreImage, ImageIO, AVFoundation...) are not ad SDKs.
        if ([path hasPrefix:@"/System/"] || [path hasPrefix:@"/usr/lib/"] || [path hasPrefix:@"/private/preboot/"]) {
            continue;
        }
        NSString *base = path.lastPathComponent;
        if (base.length == 0 || [seenImages containsObject:base]) {
            continue;
        }
        NSArray *matched = ASAMatchedKeywordsForIdentifier(base, keywords);
        if (matched.count == 0) {
            NSString *parent = [[path stringByDeletingLastPathComponent].lastPathComponent stringByDeletingPathExtension];
            if (parent.length > 0 && ![parent isEqualToString:@"Frameworks"] && ![parent isEqualToString:@"PrivateFrameworks"]) {
                matched = ASAMatchedKeywordsForIdentifier(parent, keywords);
            }
        }
        if (matched.count > 0) {
            [seenImages addObject:base];
            [images addObject:@{ @"image": base, @"keywords": matched }];
        }
    }

    static NSDictionary *cachedClasses = nil;
    static NSTimeInterval cachedAt = 0.0;
    static NSString *cachedKey = nil;
    NSString *key = [keywords componentsJoinedByString:@"|"];
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (!cachedClasses || (now - cachedAt) > 20.0 || ![cachedKey isEqualToString:key]) {
        NSMutableArray<NSDictionary *> *compacts = [NSMutableArray array];
        NSMutableSet<NSString *> *seenCompacts = [NSMutableSet set];
        for (id item in keywords) {
            if (![item isKindOfClass:[NSString class]]) {
                continue;
            }
            NSArray<NSString *> *tokens = ASATokensForIdentifier((NSString *)item);
            NSString *compact = [tokens componentsJoinedByString:@""];
            if (compact.length == 0 || [seenCompacts containsObject:compact]) {
                continue;
            }
            [seenCompacts addObject:compact];
            [compacts addObject:@{ @"kw": item, @"compact": compact }];
        }
        NSMutableArray<NSString *> *matchedNames = [NSMutableArray array];
        unsigned int classCount = 0;
        Class *classes = objc_copyClassList(&classCount);
        if (classes) {
            for (unsigned int i = 0; i < classCount; i++) {
                const char *cname = class_getName(classes[i]);
                if (!cname || !cname[0]) {
                    continue;
                }
                // Only app-embedded / third-party classes are interesting; skip UIKit / system classes
                // such as AVPlayerInterstitialEventController or AATrustedContacts*SplashScreenModel.
                const char *imagePath = class_getImageName(classes[i]);
                if (imagePath && ASAPathIsSystemImage(imagePath)) {
                    continue;
                }
                BOOL maybe = NO;
                for (NSDictionary *entry in compacts) {
                    const char *compact = [entry[@"compact"] UTF8String];
                    if (compact && ASAContainsCaseInsensitiveASCII(cname, compact)) {
                        maybe = YES;
                        break;
                    }
                }
                if (!maybe) {
                    continue;
                }
                NSString *name = [NSString stringWithUTF8String:cname];
                if (name.length == 0) {
                    continue;
                }
                if (ASAMatchedKeywordsForIdentifier(name, keywords).count > 0) {
                    [matchedNames addObject:name];
                }
            }
            free(classes);
        }
        [matchedNames sortUsingSelector:@selector(compare:)];
        NSUInteger totalMatched = matchedNames.count;
        if (matchedNames.count > 300) {
            [matchedNames removeObjectsInRange:NSMakeRange(300, matchedNames.count - 300)];
        }
        cachedClasses = @{
            @"classes": [matchedNames copy],
            @"classMatchTotal": @(totalMatched)
        };
        cachedAt = now;
        cachedKey = [key copy];
    }
    return @{
        @"keywords": keywords,
        @"images": [images copy],
        @"classes": cachedClasses[@"classes"] ?: @[],
        @"classMatchTotal": cachedClasses[@"classMatchTotal"] ?: @0
    };
}

static NSArray<NSDictionary *> *ASAComputeSkipHints(NSArray<NSDictionary *> *nodes,
                                                    NSArray<NSString *> *skipWordsLower,
                                                    BOOL adLike,
                                                    BOOL highLevel,
                                                    NSInteger maxHints) {
    NSMutableArray<NSDictionary *> *hints = [NSMutableArray array];
    if (nodes.count == 0) {
        return @[];
    }
    NSInteger idx = -1;
    for (NSDictionary *node in nodes) {
        idx++;
        if (![node isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *text = node[@"t"];
        if (![text isKindOfClass:[NSString class]]) {
            text = @"";
        }
        NSString *lower = text.lowercaseString;
        NSArray *rel = node[@"f"];
        NSArray *absFrame = node[@"a"];
        if (![rel isKindOfClass:[NSArray class]] || rel.count != 4) {
            continue;
        }
        CGFloat x = [rel[0] doubleValue];
        CGFloat y = [rel[1] doubleValue];
        CGFloat w = [rel[2] doubleValue];
        CGFloat h = [rel[3] doubleValue];
        CGFloat cx = x + w * 0.5;
        CGFloat cy = y + h * 0.5;
        CGFloat area = w * h;
        BOOL corner = (cx >= 0.70 && cy <= 0.30) || (cx >= 0.70 && cy >= 0.70) || (cx <= 0.30 && cy >= 0.70);
        BOOL small = (area > 0.0 && area <= 0.06);
        BOOL buttonSized = NO;
        if ([absFrame isKindOfClass:[NSArray class]] && absFrame.count == 4) {
            buttonSized = ([absFrame[2] doubleValue] >= 16.0 && [absFrame[3] doubleValue] >= 16.0);
        }
        BOOL inFocus = [node[@"inf"] boolValue];
        BOOL interactive = [node[@"ui"] boolValue] || [node[@"ctl"] boolValue];

        BOOL textHit = NO;
        BOOL exactHit = NO;
        if (lower.length > 0) {
            for (NSString *word in skipWordsLower) {
                if ([lower containsString:word]) {
                    textHit = YES;
                    if ([lower isEqualToString:word]) {
                        exactHit = YES;
                    }
                    break;
                }
            }
        }
        BOOL countdown = ASATextLooksLikeCountdown(text);
        BOOL structural = adLike && inFocus && interactive && text.length == 0 && buttonSized;
        if (!textHit && !countdown && !(structural && small && corner)) {
            continue;
        }

        CGFloat score = 0.0;
        NSMutableArray<NSString *> *reasons = [NSMutableArray array];
        if (textHit) {
            score += 3.0;
            [reasons addObject:@"文本"];
        }
        if (exactHit) {
            score += 1.0;
            [reasons addObject:@"精确"];
        }
        if (countdown) {
            score += 2.0;
            [reasons addObject:@"倒计时"];
        }
        if (highLevel) {
            score += 1.0;
            [reasons addObject:@"高层级窗口"];
        }
        if (adLike) {
            score += 3.0;
            [reasons addObject:@"广告层"];
        }
        if (structural) {
            if (small) {
                score += 1.0;
                [reasons addObject:@"小按钮"];
            }
            if (corner) {
                score += 1.0;
                [reasons addObject:@"角落"];
            }
        }
        if (area > 0.30) {
            score -= 8.0;
            [reasons addObject:@"整屏容器"];
        }
        if (score < 3.0) {
            continue;
        }
        NSMutableDictionary *hint = [NSMutableDictionary dictionary];
        hint[@"idx"] = @(idx);
        hint[@"cls"] = node[@"c"] ?: @"";
        hint[@"text"] = text;
        hint[@"frame"] = rel;
        hint[@"score"] = @(score);
        hint[@"reason"] = [reasons componentsJoinedByString:@"+"];
        if (node[@"ctl"]) {
            hint[@"ctl"] = node[@"ctl"];
        }
        if (node[@"g"]) {
            hint[@"gestures"] = node[@"g"];
        }
        [hints addObject:[hint copy]];
    }
    [hints sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double sa = [a[@"score"] doubleValue];
        double sb = [b[@"score"] doubleValue];
        if (sa > sb) {
            return NSOrderedAscending;
        }
        if (sa < sb) {
            return NSOrderedDescending;
        }
        return [a[@"cls"] compare:b[@"cls"]];
    }];
    if (maxHints > 0 && (NSInteger)hints.count > maxHints) {
        return [hints subarrayWithRange:NSMakeRange(0, (NSUInteger)maxHints)];
    }
    return [hints copy];
}

static NSDictionary *ASAanalyzeWindow(UIWindow *window,
                                      NSInteger index,
                                      ASAConfig *config,
                                      BOOL includeTree,
                                      NSArray *sdkKeywords,
                                      NSArray<NSString *> *skipWordsLower,
                                      NSMutableDictionary *matchCache,
                                      NSInteger *remainingBudget,
                                      NSMutableSet<NSString *> *globalMatchedClasses,
                                      NSMutableSet<NSString *> *globalMatchedKeywords) {
    NSDictionary *basic = ASAWindowBasicInfo(window, index, NO);
    UIViewController *rootVC = window.rootViewController;
    UIViewController *presented = rootVC.presentedViewController;

    // Focus view: for a main-window interstitial presented modally, only the presented view is
    // treated as the ad layer; otherwise the whole window is the focus.
    UIView *focusView = window;
    if (window.windowLevel <= 0.5 && presented) {
        UIView *presentedView = presented.view;
        if (presentedView && presentedView.window == window) {
            CGRect frameInWindow = CGRectZero;
            @try {
                frameInWindow = [presentedView convertRect:presentedView.bounds toView:window];
            } @catch (NSException *exception) {
            }
            CGFloat windowArea = window.bounds.size.width * window.bounds.size.height;
            CGFloat presentedArea = frameInWindow.size.width * frameInWindow.size.height;
            if (windowArea > 0.0 && presentedArea / windowArea >= 0.6) {
                focusView = presentedView;
            }
        }
    }

    __block BOOL hasSDKClass = NO;
    __block BOOL hasCTA = NO;
    __block BOOL hasAdMark = NO;
    __block BOOL hasSkipText = NO;
    __block BOOL hasCountdown = NO;
    __block NSInteger ctaCount = 0;
    NSMutableSet<NSString *> *matchedKeywordSet = [NSMutableSet set];
    NSMutableDictionary<NSString *, NSString *> *keywordExamples = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *matchedClasses = [NSMutableSet set];
    NSArray<NSString *> *ctaPhrases = ASACTAPhrases();

    void (^processClass)(NSString *) = ^(NSString *className) {
        NSArray<NSString *> *matched = ASACachedMatches(className, sdkKeywords, matchCache);
        if (matched.count == 0) {
            return;
        }
        hasSDKClass = YES;
        for (NSString *kw in matched) {
            [matchedKeywordSet addObject:kw];
            [globalMatchedKeywords addObject:kw];
            if (!keywordExamples[kw]) {
                keywordExamples[kw] = className;
            }
            if (matchedClasses.count < 40 && [matchedClasses count] < 40) {
                [matchedClasses addObject:className];
            }
            if (globalMatchedClasses.count < 200) {
                [globalMatchedClasses addObject:className];
            }
        }
    };
    void (^processText)(NSString *) = ^(NSString *text) {
        if (text.length == 0) {
            return;
        }
        NSString *lower = text.lowercaseString;
        BOOL ctaHit = NO;
        for (NSString *phrase in ctaPhrases) {
            if ([lower containsString:[phrase lowercaseString]]) {
                ctaHit = YES;
                break;
            }
        }
        if (ctaHit) {
            hasCTA = YES;
            ctaCount++;
        }
        if (!hasAdMark) {
            if ([text containsString:@"广告"] || [lower containsString:@"sponsored"]
                || [lower containsString:@"advertisement"] || [lower isEqualToString:@"ad"]) {
                hasAdMark = YES;
            }
        }
        if (!hasSkipText) {
            for (NSString *word in skipWordsLower) {
                if ([lower containsString:word]) {
                    hasSkipText = YES;
                    break;
                }
            }
        }
        if (!hasCountdown && ASATextLooksLikeCountdown(text)) {
            hasCountdown = YES;
        }
    };

    processClass(ASAClassName(window));
    processClass(ASAClassName(rootVC));
    processClass(ASAClassName(presented));

    NSMutableArray<NSDictionary *> *nodes = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
    NSMutableArray<NSNumber *> *depths = [NSMutableArray arrayWithObject:@0];
    NSMutableArray<NSNumber *> *parents = [NSMutableArray arrayWithObject:@(-1)];
    NSUInteger head = 0;
    NSInteger visited = 0;
    NSInteger maxDepthSeen = 0;
    NSInteger hiddenSkipped = 0;
    NSInteger budget = MAX(200, *remainingBudget);
    NSInteger limit = includeTree ? budget : MIN(budget, (NSInteger)800);
    NSInteger maxDepth = MAX(3, MIN((NSInteger)40, [config integerForKey:@"maxDepth"]));
    if (!includeTree) {
        maxDepth = MIN(maxDepth, (NSInteger)14);
    }

    while (head < queue.count && visited < limit) {
        UIView *view = queue[head];
        NSInteger depth = [depths[head] integerValue];
        NSInteger parentIndex = [parents[head] integerValue];
        head++;
        if (!view) {
            continue;
        }
        if (view != window && (view.hidden || view.alpha < 0.02)) {
            hiddenSkipped++;
            continue;
        }
        visited++;
        if (depth > maxDepthSeen) {
            maxDepthSeen = depth;
        }
        NSString *className = ASAClassName(view);
        processClass(className);
        NSString *text = ASAExtractText(view);
        if (text.length > 0) {
            processText(text);
        }

        NSInteger myIndex = (NSInteger)nodes.count;
        if (includeTree) {
            BOOL isControl = [view isKindOfClass:[UIControl class]];
            BOOL controlEnabled = isControl ? ((UIControl *)view).enabled : YES;
            CGRect absRect = CGRectZero;
            @try {
                absRect = [view convertRect:view.bounds toView:window];
            } @catch (NSException *exception) {
                absRect = view.frame;
            }
            NSMutableDictionary *node = [NSMutableDictionary dictionary];
            node[@"d"] = @(depth);
            node[@"p"] = @(parentIndex);
            node[@"c"] = className;
            node[@"f"] = ASARelativeFrameArray(view, window);
            node[@"a"] = @[
                ASARoundNumber(absRect.origin.x, 10.0),
                ASARoundNumber(absRect.origin.y, 10.0),
                ASARoundNumber(absRect.size.width, 10.0),
                ASARoundNumber(absRect.size.height, 10.0)
            ];
            if (text.length > 0) {
                node[@"t"] = text;
            }
            node[@"ui"] = @(view.userInteractionEnabled ? 1 : 0);
            node[@"ctl"] = @(isControl ? 1 : 0);
            node[@"en"] = @(controlEnabled ? 1 : 0);
            node[@"inf"] = @(((focusView == window || focusView == view || [view isDescendantOfView:focusView]) ? 1 : 0));
            if (view.accessibilityIdentifier.length > 0) {
                node[@"aid"] = ASATrimText(view.accessibilityIdentifier, 60);
            }
            if (view.gestureRecognizers.count > 0) {
                NSArray<NSString *> *gestures = ASAGestureSummary(view);
                if (gestures.count > 0) {
                    node[@"g"] = gestures;
                }
            }
            [nodes addObject:node];
        }

        if (depth < maxDepth) {
            NSArray<UIView *> *subviews = view.subviews;
            if (subviews.count > 0 && queue.count < (NSUInteger)(limit * 4 + 64)) {
                for (UIView *sub in subviews) {
                    if (!sub) {
                        continue;
                    }
                    [queue addObject:sub];
                    [depths addObject:@(depth + 1)];
                    [parents addObject:@(includeTree ? myIndex : -1)];
                }
            }
        }
    }
    *remainingBudget = MAX(0, *remainingBudget - visited);

    BOOL highLevelWindow = window.windowLevel > 0.5;
    BOOL adLike = hasSDKClass || hasAdMark
        || (hasCTA && (highLevelWindow || hasSkipText || hasCountdown))
        || (highLevelWindow && hasSkipText && (hasCountdown || hasCTA));

    NSArray<NSDictionary *> *hints = includeTree
        ? ASAComputeSkipHints(nodes, skipWordsLower, adLike, highLevelWindow, 15)
        : @[];

    NSMutableArray<NSString *> *keywordList = [NSMutableArray array];
    for (NSString *kw in matchedKeywordSet) {
        NSString *example = keywordExamples[kw] ?: @"";
        [keywordList addObject:[NSString stringWithFormat:@"%@@%@", kw, example]];
    }
    [keywordList sortUsingSelector:@selector(compare:)];
    NSArray<NSString *> *matchedClassList = [[matchedClasses allObjects] sortedArrayUsingSelector:@selector(compare:)];

    NSMutableDictionary *context = [NSMutableDictionary dictionary];
    context[@"isAdLike"] = @(adLike);
    context[@"hasAdClass"] = @(hasSDKClass);
    context[@"hasCTA"] = @(hasCTA);
    context[@"hasAdMark"] = @(hasAdMark);
    context[@"hasSkipText"] = @(hasSkipText);
    context[@"hasCountdown"] = @(hasCountdown);
    context[@"ctaCount"] = @(ctaCount);
    context[@"highLevelWindow"] = @(highLevelWindow);
    context[@"matchedKeywords"] = [keywordList copy];
    context[@"matchedClasses"] = matchedClassList;
    context[@"focusClass"] = ASAClassName(focusView);
    context[@"nodesVisited"] = @(visited);
    context[@"maxDepthSeen"] = @(maxDepthSeen);
    context[@"hiddenSubtreesSkipped"] = @(hiddenSkipped);

    NSMutableDictionary *windowDict = [NSMutableDictionary dictionaryWithDictionary:basic];
    windowDict[@"adContext"] = [context copy];
    if (includeTree) {
        windowDict[@"nodes"] = [nodes copy];
        windowDict[@"skipHints"] = hints;
    }
    return [windowDict copy];
}

static NSDictionary *ASASystemWindowInfo(UIWindow *window, NSInteger index) {
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithDictionary:ASAWindowBasicInfo(window, index, YES)];
    dict[@"adContext"] = @{
        @"isAdLike": @NO,
        @"skipped": @"system chrome (not analyzed)"
    };
    return [dict copy];
}

static NSDictionary *ASAAppInfo(void) {
    NSBundle *bundle = [NSBundle mainBundle];
    NSDictionary *info = bundle.infoDictionary ?: @{};
    NSString *name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"";
    return @{
        @"bundleId": bundle.bundleIdentifier ?: @"unknown",
        @"name": [name isKindOfClass:[NSString class]] ? name : @"",
        @"version": [info[@"CFBundleShortVersionString"] isKindOfClass:[NSString class]] ? info[@"CFBundleShortVersionString"] : @"",
        @"build": [info[@"CFBundleVersion"] isKindOfClass:[NSString class]] ? info[@"CFBundleVersion"] : @""
    };
}

static NSDictionary *ASADeviceInfo(void) {
    UIDevice *device = [UIDevice currentDevice];
    CGRect screen = [UIScreen mainScreen].bounds;
    NSString *machine = @"";
    struct utsname systemInfo;
    if (uname(&systemInfo) == 0) {
        machine = [NSString stringWithUTF8String:systemInfo.machine] ?: @"";
    }
    return @{
        @"model": device.model ?: @"",
        @"machine": machine,
        @"systemName": device.systemName ?: @"iOS",
        @"systemVersion": device.systemVersion ?: @"",
        @"screen": [NSString stringWithFormat:@"%.0fx%.0f@%.0f", screen.size.width, screen.size.height, [UIScreen mainScreen].scale]
    };
}

@implementation ASASnapshot

+ (void)prewarm {
    ASAConfig *config = [ASAConfig shared];
    [config loadIfNeeded];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            ASASDKInfo(config);
        }
    });
}

+ (NSDictionary *)captureWithConfig:(ASAConfig *)config options:(NSDictionary *)options {
    NSDictionary *opts = [options isKindOfClass:[NSDictionary class]] ? options : @{};
    BOOL includeTrees = [opts[@"includeTrees"] boolValue];
    BOOL includeSDK = [opts[@"includeSDK"] boolValue];
    BOOL includeNetwork = [opts[@"includeNetwork"] boolValue];
    NSString *trigger = [opts[@"trigger"] isKindOfClass:[NSString class]] ? opts[@"trigger"] : @"manual";

    NSArray *sdkKeywords = [config arrayForKey:@"sdkKeywords"];
    NSArray<NSString *> *skipWordsLower = ASALowercasedStrings([config arrayForKey:@"skipWords"]);
    NSMutableDictionary *matchCache = [NSMutableDictionary dictionary];
    NSArray<UIWindow *> *windows = ASAWindowInventory();
    NSMutableArray *results = [NSMutableArray arrayWithCapacity:windows.count];
    for (NSUInteger i = 0; i < windows.count; i++) {
        [results addObject:[NSNull null]];
    }

    // Analyze high-level app windows first so the node budget is spent on popups before a huge main window.
    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithCapacity:windows.count];
    for (NSUInteger i = 0; i < windows.count; i++) {
        UIWindow *w = windows[i];
        if (!ASAIsSystemChromeWindow(w) && w.windowLevel > 0.5) {
            [order addObject:@(i)];
        }
    }
    for (NSUInteger i = 0; i < windows.count; i++) {
        UIWindow *w = windows[i];
        if (!ASAIsSystemChromeWindow(w) && !(w.windowLevel > 0.5)) {
            [order addObject:@(i)];
        }
    }
    for (NSUInteger i = 0; i < windows.count; i++) {
        UIWindow *w = windows[i];
        if (ASAIsSystemChromeWindow(w)) {
            [order addObject:@(i)];
        }
    }

    NSInteger maxNodes = [config integerForKey:@"maxNodes"];
    if (maxNodes < 300) {
        maxNodes = 300;
    }
    if (maxNodes > 8000) {
        maxNodes = 8000;
    }
    NSInteger budget = maxNodes;
    NSMutableSet<NSString *> *globalClasses = [NSMutableSet set];
    NSMutableSet<NSString *> *globalKeywords = [NSMutableSet set];
    for (NSNumber *indexNumber in order) {
        NSUInteger index = indexNumber.unsignedIntegerValue;
        if (index >= windows.count) {
            continue;
        }
        UIWindow *window = windows[index];
        if (ASAIsSystemChromeWindow(window)) {
            results[index] = ASASystemWindowInfo(window, (NSInteger)index);
            continue;
        }
        NSDictionary *info = ASAanalyzeWindow(window, (NSInteger)index, config, includeTrees,
                                              sdkKeywords, skipWordsLower, matchCache, &budget,
                                              globalClasses, globalKeywords);
        results[index] = info ?: [NSNull null];
    }

    NSMutableDictionary *root = [NSMutableDictionary dictionary];
    root[@"schema"] = @1;
    root[@"tool"] = @"AdStructureAnalyzer";
    root[@"version"] = @"0.2.0";
    root[@"capturedAt"] = ASAISO8601String([NSDate date]);
    root[@"trigger"] = trigger;
    root[@"app"] = ASAAppInfo();
    root[@"device"] = ASADeviceInfo();
    root[@"nodeBudget"] = @(maxNodes);
    if (includeSDK) {
        root[@"sdk"] = ASASDKInfo(config);
    }
    if (includeNetwork) {
        root[@"network"] = [ASANetwork snapshot];
    }
    root[@"windows"] = [results copy];
    root[@"note"] = @"Read-only structure snapshot; the analyzer never clicks or hides views. WKWebView network requests are not captured.";
    return [root copy];
}

+ (NSString *)signatureForCapture:(NSDictionary *)capture {
    if (![capture isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    NSArray *windows = capture[@"windows"];
    if (![windows isKindOfClass:[NSArray class]]) {
        return @"";
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (id item in windows) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *window = (NSDictionary *)item;
        if ([window[@"isSystem"] boolValue]) {
            continue;
        }
        NSDictionary *ctx = window[@"adContext"];
        NSString *adFlag = ([ctx isKindOfClass:[NSDictionary class]] && [ctx[@"isAdLike"] boolValue]) ? @"ad" : @"no";
        [parts addObject:[NSString stringWithFormat:@"%@|%.0f|%@|%@|%@",
                          window[@"className"] ?: @"",
                          [window[@"windowLevel"] doubleValue],
                          window[@"rootVC"] ?: @"",
                          window[@"presentedVC"] ?: @"",
                          adFlag]];
    }
    return [parts componentsJoinedByString:@";"];
}

+ (BOOL)captureHasAdLikeWindow:(NSDictionary *)capture {
    if (![capture isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSArray *windows = capture[@"windows"];
    if (![windows isKindOfClass:[NSArray class]]) {
        return NO;
    }
    for (id item in windows) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *window = (NSDictionary *)item;
        if ([window[@"isSystem"] boolValue]) {
            continue;
        }
        NSDictionary *ctx = window[@"adContext"];
        if ([ctx isKindOfClass:[NSDictionary class]] && [ctx[@"isAdLike"] boolValue]) {
            return YES;
        }
    }
    return NO;
}

+ (NSString *)summaryForCapture:(NSDictionary *)capture {
    if (![capture isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    NSArray *windows = capture[@"windows"];
    if (![windows isKindOfClass:[NSArray class]]) {
        windows = @[];
    }
    NSInteger adLikeCount = 0;
    NSInteger systemCount = 0;
    NSInteger nodesTotal = 0;
    for (id item in windows) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *window = (NSDictionary *)item;
        if ([window[@"isSystem"] boolValue]) {
            systemCount++;
            continue;
        }
        NSDictionary *ctx = window[@"adContext"];
        if ([ctx isKindOfClass:[NSDictionary class]]) {
            if ([ctx[@"isAdLike"] boolValue]) {
                adLikeCount++;
            }
            nodesTotal += [ctx[@"nodesVisited"] integerValue];
        }
    }

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSMutableString *head = [NSMutableString stringWithFormat:
        @"[summary] trigger=%@ windows=%ld(app=%ld system=%ld) adLikes=%ld nodesVisited=%ld",
        capture[@"trigger"] ?: @"?", (long)windows.count,
        (long)(windows.count - systemCount), (long)systemCount, (long)adLikeCount, (long)nodesTotal];
    NSDictionary *sdk = capture[@"sdk"];
    if ([sdk isKindOfClass:[NSDictionary class]]) {
        NSArray *images = sdk[@"images"];
        NSMutableArray<NSString *> *imageNames = [NSMutableArray array];
        for (NSDictionary *entry in images) {
            if ([entry isKindOfClass:[NSDictionary class]] && entry[@"image"]) {
                [imageNames addObject:entry[@"image"]];
                if (imageNames.count >= 5) {
                    break;
                }
            }
        }
        [head appendFormat:@" sdkImages=%ld[%@] sdkClasses=%@",
         (long)images.count,
         [imageNames componentsJoinedByString:@","],
         sdk[@"classMatchTotal"] ?: @0];
    }
    NSDictionary *network = capture[@"network"];
    if ([network isKindOfClass:[NSDictionary class]]) {
        [head appendFormat:@" hosts=%ld requests=%ld",
         (long)[network[@"uniqueHosts"] integerValue], (long)[network[@"requestsCaptured"] integerValue]];
    }
    [lines addObject:head];

    NSInteger windowIndex = 0;
    for (id item in windows) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *window = (NSDictionary *)item;
        if ([window[@"isSystem"] boolValue]) {
            continue;
        }
        NSDictionary *ctx = window[@"adContext"];
        if (![ctx isKindOfClass:[NSDictionary class]]) {
            ctx = @{};
        }
        NSString *kw = @"-";
        NSArray *keywords = ctx[@"matchedKeywords"];
        if ([keywords isKindOfClass:[NSArray class]] && keywords.count > 0) {
            kw = [keywords componentsJoinedByString:@","];
        }
        NSMutableArray<NSString *> *hintParts = [NSMutableArray array];
        NSArray *hints = window[@"skipHints"];
        for (NSDictionary *hint in hints) {
            if (![hint isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            [hintParts addObject:[NSString stringWithFormat:@"%@ \"%@\" score=%@",
                                  hint[@"cls"] ?: @"", hint[@"text"] ?: @"", hint[@"score"] ?: @0]];
            if (hintParts.count >= 3) {
                break;
            }
        }
        NSString *line = [NSString stringWithFormat:
            @"window[%ld] %@ level=%.0f adLike=%d signals{adClass=%d[%@] cta=%ld mark=%d skip=%d countdown=%d} vc=%@->%@ focus=%@ nodes=%ld hints=[%@]",
            (long)windowIndex,
            window[@"className"] ?: @"",
            [window[@"windowLevel"] doubleValue],
            [ctx[@"isAdLike"] boolValue] ? 1 : 0,
            [ctx[@"hasAdClass"] boolValue] ? 1 : 0, kw,
            (long)[ctx[@"ctaCount"] integerValue],
            [ctx[@"hasAdMark"] boolValue] ? 1 : 0,
            [ctx[@"hasSkipText"] boolValue] ? 1 : 0,
            [ctx[@"hasCountdown"] boolValue] ? 1 : 0,
            window[@"rootVC"] ?: @"", window[@"presentedVC"] ?: @"",
            ctx[@"focusClass"] ?: @"",
            (long)[ctx[@"nodesVisited"] integerValue],
            [hintParts componentsJoinedByString:@" | "]];
        [lines addObject:line];
        windowIndex++;
    }
    return [lines componentsJoinedByString:@"\n"];
}

+ (NSString *)shortSummaryForCapture:(NSDictionary *)capture {
    NSString *summary = [self summaryForCapture:capture];
    if (summary.length > 1800) {
        return [[summary substringToIndex:1800] stringByAppendingString:@"…"];
    }
    return summary;
}

+ (NSString *)writeReport:(NSDictionary *)capture config:(ASAConfig *)config {
    if (![capture isKindOfClass:[NSDictionary class]] || !config) {
        return nil;
    }
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:capture
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:&error];
    if (!data) {
        ASALogE(@"write report failed: JSON error %@", error.localizedDescription ?: @"?");
        return nil;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:config.reportsDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *name = [NSString stringWithFormat:@"structure-%@.json", ASATimestampForFileName([NSDate date])];
    NSString *path = [config.reportsDir stringByAppendingPathComponent:name];
    if (![data writeToFile:path atomically:YES]) {
        ASALogE(@"write report failed: %@", path);
        return nil;
    }
    return path;
}

+ (NSDictionary *)pickInfoAtScreenPoint:(CGPoint)screenPoint {
    NSArray<UIWindow *> *allWindows = [UIApplication sharedApplication].windows;
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    NSUInteger order = 0;
    for (UIWindow *window in allWindows) {
        NSUInteger currentOrder = order++;
        if (!window || window.hidden || window.alpha < 0.05) {
            continue;
        }
        if (window.bounds.size.width <= 0.0 || window.bounds.size.height <= 0.0) {
            continue;
        }
        if (ASAIsOwnOverlayWindow(window) || ASAIsSystemChromeWindow(window)) {
            continue;
        }
        [entries addObject:@{
            @"w": window,
            @"i": @(currentOrder),
            @"l": @(window.windowLevel)
        }];
    }
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double la = [a[@"l"] doubleValue];
        double lb = [b[@"l"] doubleValue];
        if (la > lb) {
            return NSOrderedAscending;
        }
        if (la < lb) {
            return NSOrderedDescending;
        }
        NSUInteger ia = [a[@"i"] unsignedIntegerValue];
        NSUInteger ib = [b[@"i"] unsignedIntegerValue];
        if (ia > ib) {
            return NSOrderedAscending;
        }
        if (ia < ib) {
            return NSOrderedDescending;
        }
        return NSOrderedSame;
    }];

    NSArray<NSNumber *> *screenPointArray = @[
        ASARoundNumber(screenPoint.x, 10.0),
        ASARoundNumber(screenPoint.y, 10.0)
    ];
    for (NSDictionary *entry in entries) {
        UIWindow *window = entry[@"w"];
        CGPoint pointInWindow = CGPointZero;
        @try {
            pointInWindow = [window convertPoint:screenPoint fromWindow:nil];
        } @catch (NSException *exception) {
            continue;
        }
        if (!CGRectContainsPoint(window.bounds, pointInWindow)) {
            continue;
        }
        UIView *hit = nil;
        @try {
            hit = [window hitTest:pointInWindow withEvent:nil];
        } @catch (NSException *exception) {
            hit = nil;
        }
        if (!hit) {
            continue;
        }
        NSMutableArray<NSDictionary *> *chain = [NSMutableArray array];
        UIView *cursor = hit;
        NSUInteger guard = 0;
        while (cursor && guard < 48) {
            CGRect absRect = CGRectZero;
            @try {
                absRect = [cursor convertRect:cursor.bounds toView:window];
            } @catch (NSException *exception) {
                absRect = cursor.frame;
            }
            BOOL isControl = [cursor isKindOfClass:[UIControl class]];
            NSMutableDictionary *item = [NSMutableDictionary dictionary];
            item[@"cls"] = ASAClassName(cursor);
            item[@"frame"] = ASARelativeFrameArray(cursor, window);
            item[@"abs"] = @[
                ASARoundNumber(absRect.origin.x, 10.0),
                ASARoundNumber(absRect.origin.y, 10.0),
                ASARoundNumber(absRect.size.width, 10.0),
                ASARoundNumber(absRect.size.height, 10.0)
            ];
            NSString *text = ASAExtractText(cursor);
            if (text.length > 0) {
                item[@"text"] = text;
            }
            item[@"ui"] = @(cursor.userInteractionEnabled ? 1 : 0);
            item[@"ctl"] = @(isControl ? 1 : 0);
            item[@"en"] = @((isControl ? ((UIControl *)cursor).enabled : YES) ? 1 : 0);
            if (cursor.gestureRecognizers.count > 0) {
                NSArray<NSString *> *gestures = ASAGestureSummary(cursor);
                if (gestures.count > 0) {
                    item[@"gestures"] = gestures;
                }
            }
            [chain addObject:[item copy]];
            if (cursor == window) {
                break;
            }
            cursor = cursor.superview;
            guard++;
        }
        CGRect hitAbs = CGRectZero;
        @try {
            hitAbs = [hit convertRect:hit.bounds toView:window];
        } @catch (NSException *exception) {
        }
        return @{
            @"pickedAt": ASAISO8601String([NSDate date]),
            @"screenPoint": screenPointArray,
            @"windowClass": ASAClassName(window),
            @"windowLevel": @(window.windowLevel),
            @"hitClass": ASAClassName(hit),
            @"hitFrame": @[
                ASARoundNumber(hitAbs.origin.x, 10.0),
                ASARoundNumber(hitAbs.origin.y, 10.0),
                ASARoundNumber(hitAbs.size.width, 10.0),
                ASARoundNumber(hitAbs.size.height, 10.0)
            ],
            @"text": ASAExtractText(hit),
            @"vcClass": ASAVCClassForView(hit),
            @"chain": [chain copy],
            @"note": @"Read-only pick record in window points; no view was clicked or hidden."
        };
    }
    return @{
        @"pickedAt": ASAISO8601String([NSDate date]),
        @"screenPoint": screenPointArray,
        @"error": @"no tappable app view at point"
    };
}

+ (NSString *)writePick:(NSDictionary *)pick config:(ASAConfig *)config {
    if (![pick isKindOfClass:[NSDictionary class]] || !config) {
        return nil;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:pick
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    if (!data) {
        return nil;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:config.reportsDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *name = [NSString stringWithFormat:@"pick-%@.json", ASATimestampForFileName([NSDate date])];
    NSString *path = [config.reportsDir stringByAppendingPathComponent:name];
    if (![data writeToFile:path atomically:YES]) {
        return nil;
    }
    return path;
}

@end
