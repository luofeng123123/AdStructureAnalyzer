#import "ASARuleGenerator.h"
#import "ASAUtil.h"
#import "ASALogger.h"
#import <dispatch/dispatch.h>

#pragma mark - Curated tables

/// Dedicated ad-network domains: safe to reject the whole suffix (DOMAIN-SUFFIX).
static NSArray<NSString *> *ASAKnownAdSuffixes(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[
            // 穿山甲 / Pangle / GroMore
            @"pangolin-sdk-toutiao.com", @"pangolin-sdk-toutiao1.com", @"pangolin-sdk-toutiao-b.com",
            @"pglstatp-toutiao.com", @"pangle.io",
            // 优量汇 GDT
            @"gdt.qq.com", @"gdtimg.com", @"ugdtimg.com",
            // 快手联盟（其它域名见精确表；不整域拦 kuaishou / gifshow）
            // Sigmob
            @"sigmob.com", @"sigmob.cn",
            // Mintegral
            @"mintegral.com", @"mintegral.net",
            // AppLovin
            @"applovin.com", @"applovin.io",
            // Unity Ads
            @"unityads.unity3d.com",
            // Vungle
            @"vungle.com",
            // InMobi
            @"inmobi.com",
            // Chartboost / Tapjoy / Fyber / StartApp / AdColony
            @"chartboost.com", @"tapjoy.com", @"fyber.com", @"startapp.com", @"adcolony.com",
            // 百度联盟
            @"mobads.baidu.com", @"cpro.baidu.com", @"pos.baidu.com",
            // Google AdMob
            @"googleads.g.doubleclick.net", @"pagead2.googlesyndication.com", @"googleadservices.com"
        ];
    });
    return list;
}

/// Exact hosts on shared platforms: never widen these to a suffix (would hit unrelated services).
static NSSet<NSString *> *ASAKnownExactAdHosts(void) {
    static NSSet<NSString *> *set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSSet setWithArray:@[
            @"open.e.kuaishou.com",   // 快手联盟 SDK 配置 / 拉取
            @"gdfp.gifshow.com"       // 快手联盟广告服务
        ]];
    });
    return set;
}

static NSSet<NSString *> *ASAKnownExactAdTrackingHosts(void) {
    static NSSet<NSString *> *set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSSet setWithArray:@[
            @"sdk.e.qq.com",          // 优量汇事件上报
            @"dp3.qq.com"             // 广点通上报
        ]];
    });
    return set;
}

/// Host-label tokens that strongly indicate an ad endpoint.
static NSArray<NSString *> *ASAAdHostTokens(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[
            @"ad", @"ads", @"adx", @"adserver", @"adservice", @"adapi", @"advert", @"adverts",
            @"advertising", @"advertisement", @"admanager", @"adclick", @"adtrack", @"adnetwork",
            @"adrequest", @"openads", @"gdt", @"gdtimg", @"ugdtimg", @"pglstatp", @"pangolin",
            @"pangle", @"gromore", @"csj", @"sigmob", @"mintegral", @"applovin", @"unityads",
            @"vungle", @"inmobi", @"chartboost", @"tapjoy", @"fyber", @"startapp", @"adcolony",
            @"mobads", @"cpro", @"admob", @"googleads", @"doubleclick"
        ];
    });
    return list;
}

/// Host-label tokens that indicate tracking / logging rather than ad delivery.
static NSArray<NSString *> *ASATrackingHostTokens(void) {
    static NSArray<NSString *> *list = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[
            @"log", @"logs", @"logapi", @"toblog", @"track", @"tracer", @"tracker", @"tracking",
            @"analytics", @"report", @"reports", @"event", @"events", @"monitor", @"monitoring",
            @"apm", @"apmplus", @"mssdk", @"beacon", @"collect", @"collector", @"stat", @"stats",
            @"statistics", @"metrics", @"telemetry", @"mta"
        ];
    });
    return list;
}

#pragma mark - Path rules

static NSArray<NSDictionary *> *ASABuildPathRules(NSArray<NSString *> *names, NSArray<NSString *> *patterns) {
    NSMutableArray<NSDictionary *> *rules = [NSMutableArray array];
    for (NSUInteger i = 0; i < MIN(names.count, patterns.count); i++) {
        NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:patterns[i]
                                                                                options:NSRegularExpressionCaseInsensitive
                                                                                  error:nil];
        if (regex) {
            [rules addObject:@{ @"name": names[i], @"re": regex }];
        }
    }
    return [rules copy];
}

static NSArray<NSDictionary *> *ASAAdPathRules(void) {
    static NSArray<NSDictionary *> *rules = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        rules = ASABuildPathRules(@[
            @"api/ad", @"ad/union", @"get_ads", @"mediation/exchange", @"mediation", @"material/check",
            @"ad-pattern", @"ads_svp_", @"gdt_mview", @"ad-segment", @"adx", @"advert", @"ad-request",
            @"load-ad", @"openads", @"ad-server", @"ad-service", @"ad-slot", @"splash", @"interstitial",
            @"rewarded", @"creative", @"bid"
        ], @[
            @"(?:^|/)api/ad(?:/|$)", @"(?:^|/)ad/union(?:/|$)", @"get_ads", @"mediation/exchange",
            @"(?:^|/)mediation(?:/|$)", @"material/check", @"ad-pattern", @"ads_svp_", @"gdt_mview",
            @"(?:^|/)ads?(?:/|$)", @"(?:^|/)adx(?:/|$)", @"(?:^|/)advert", @"(?:^|/)ad_?request",
            @"(?:^|/)load_?ad", @"(?:^|/)openads", @"(?:^|/)adserver", @"(?:^|/)adservice",
            @"(?:^|/)ad_?slot", @"(?:^|/)splash", @"(?:^|/)interstitial", @"(?:^|/)rewarded",
            @"(?:^|/)creative", @"(?:^|/)bid(?:/|$)"
        ]);
    });
    return rules;
}

static NSArray<NSDictionary *> *ASATrackingPathRules(void) {
    static NSArray<NSDictionary *> *rules = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        rules = ASABuildPathRules(@[
            @"app_log", @"log_settings", @"stdlog", @"/log", @"/event", @"/report", @"/stat",
            @"/monitor", @"/collect", @"track", @"tracer"
        ], @[
            @"app_log", @"log_settings", @"stdlog", @"(?:^|/)logs?(?:/|$)", @"(?:^|/)events?(?:/|$)",
            @"(?:^|/)reports?(?:/|$)", @"(?:^|/)stats?(?:/|$)", @"(?:^|/)monitor(?:/|$)",
            @"(?:^|/)collect(?:/|$)", @"track", @"tracer"
        ]);
    });
    return rules;
}

static NSString *ASAMatchPathRule(NSString *path, NSArray<NSDictionary *> *rules) {
    if (path.length == 0) {
        return nil;
    }
    NSRange full = NSMakeRange(0, path.length);
    for (NSDictionary *rule in rules) {
        NSRegularExpression *regex = rule[@"re"];
        if ([regex firstMatchInString:path options:0 range:full]) {
            return rule[@"name"];
        }
    }
    return nil;
}

static NSSet<NSString *> *ASAHostLabelTokens(NSString *host) {
    NSMutableSet<NSString *> *tokens = [NSMutableSet set];
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@".-_"];
    for (NSString *part in [host componentsSeparatedByCharactersInSet:separators]) {
        NSString *lower = part.lowercaseString;
        if (lower.length > 0) {
            [tokens addObject:lower];
        }
    }
    return tokens;
}

#pragma mark - Classification

static NSDictionary *ASAClassifyHost(NSString *host, NSArray<NSString *> *samples) {
    // 1. Known ad-network suffix.
    for (NSString *suffix in ASAKnownAdSuffixes()) {
        if ([host isEqualToString:suffix] || [host hasSuffix:[@"." stringByAppendingString:suffix]]) {
            return @{
                @"group": @"ad",
                @"ruleType": @"DOMAIN-SUFFIX",
                @"domain": suffix,
                @"reasons": @[[@"known-ad-domain:" stringByAppendingString:suffix]]
            };
        }
    }
    // 2. Known exact hosts on shared platforms.
    if ([ASAKnownExactAdHosts() containsObject:host]) {
        return @{ @"group": @"ad", @"ruleType": @"DOMAIN", @"domain": host, @"reasons": @[@"known-ad-host"] };
    }
    if ([ASAKnownExactAdTrackingHosts() containsObject:host]) {
        return @{ @"group": @"adTrack", @"ruleType": @"DOMAIN", @"domain": host, @"reasons": @[@"known-ad-tracking-host"] };
    }

    NSMutableArray<NSString *> *adReasons = [NSMutableArray array];

    // 3. Ad endpoint patterns in request paths.
    for (NSString *path in samples) {
        NSString *hit = ASAMatchPathRule(path, ASAAdPathRules());
        if (hit) {
            [adReasons addObject:[NSString stringWithFormat:@"ad-path:%@ (%@)", path, hit]];
            break;
        }
    }

    // 4. Ad token in a host label.
    NSSet<NSString *> *tokens = ASAHostLabelTokens(host);
    for (NSString *token in ASAAdHostTokens()) {
        if ([tokens containsObject:token]) {
            [adReasons addObject:[@"ad-host-token:" stringByAppendingString:token]];
            break;
        }
    }

    if (adReasons.count > 0) {
        return @{ @"group": @"ad", @"ruleType": @"DOMAIN", @"domain": host, @"reasons": [adReasons copy] };
    }

    // 5. Tracking / logging signals (reported, not blocked by default).
    NSMutableArray<NSString *> *trackReasons = [NSMutableArray array];
    for (NSString *path in samples) {
        NSString *hit = ASAMatchPathRule(path, ASATrackingPathRules());
        if (hit) {
            [trackReasons addObject:[NSString stringWithFormat:@"tracking-path:%@ (%@)", path, hit]];
            break;
        }
    }
    for (NSString *token in ASATrackingHostTokens()) {
        if ([tokens containsObject:token]) {
            [trackReasons addObject:[@"tracking-host-token:" stringByAppendingString:token]];
            break;
        }
    }
    if (trackReasons.count > 0) {
        return @{ @"group": @"tracking", @"ruleType": @"DOMAIN", @"domain": host, @"reasons": [trackReasons copy] };
    }

    return @{ @"group": @"other", @"ruleType": @"DOMAIN", @"domain": host, @"reasons": @[@"no-ad-signal"] };
}

#pragma mark - Implementation

@interface ASARuleGenerator ()
+ (NSString *)headerCommentForClassification:(NSDictionary *)classification toolName:(NSString *)toolName usage:(NSString *)usage;
+ (void)appendCommentedHosts:(NSArray<NSDictionary *> *)hosts title:(NSString *)title toLines:(NSMutableArray<NSString *> *)lines limit:(NSUInteger)limit;
+ (NSString *)sanitizedComponent:(NSString *)text;
@end

@implementation ASARuleGenerator

+ (NSDictionary *)classifyCapture:(NSDictionary *)capture {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    NSDictionary *app = [capture isKindOfClass:[NSDictionary class]] && [capture[@"app"] isKindOfClass:[NSDictionary class]]
        ? capture[@"app"] : @{};
    result[@"app"] = app;
    result[@"generatedAt"] = ASAISO8601String([NSDate date]);
    result[@"tool"] = @"AdStructureAnalyzer";
    result[@"version"] = @"0.2.0";

    NSMutableArray<NSDictionary *> *adRules = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *adTrackRules = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *trackingHosts = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *otherHosts = [NSMutableArray array];

    NSDictionary *network = [capture isKindOfClass:[NSDictionary class]] && [capture[@"network"] isKindOfClass:[NSDictionary class]]
        ? capture[@"network"] : nil;
    if (!network) {
        result[@"ad"] = @[];
        result[@"adTrack"] = @[];
        result[@"tracking"] = @[];
        result[@"other"] = @[];
        result[@"note"] = @"capture has no network section (includeNetwork=false or captureNetwork=false)";
        return [result copy];
    }

    // host -> {host, count, samples[]}
    NSMutableDictionary<NSString *, NSMutableDictionary *> *hostMap = [NSMutableDictionary dictionary];
    NSArray *hostList = [network[@"hosts"] isKindOfClass:[NSArray class]] ? network[@"hosts"] : @[];
    for (id item in hostList) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *dict = (NSDictionary *)item;
        NSString *host = [dict[@"host"] isKindOfClass:[NSString class]] ? [(NSString *)dict[@"host"] lowercaseString] : @"";
        if (host.length == 0) {
            continue;
        }
        NSMutableDictionary *entry = hostMap[host];
        if (!entry) {
            entry = [@{ @"host": host, @"count": @0, @"samples": [NSMutableArray array] } mutableCopy];
            hostMap[host] = entry;
        }
        entry[@"count"] = @([entry[@"count"] integerValue] + MAX(0, [dict[@"count"] integerValue]));
    }
    NSArray *requests = [network[@"recentRequests"] isKindOfClass:[NSArray class]] ? network[@"recentRequests"] : @[];
    for (id item in requests) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *dict = (NSDictionary *)item;
        NSString *host = [dict[@"host"] isKindOfClass:[NSString class]] ? [(NSString *)dict[@"host"] lowercaseString] : @"";
        if (host.length == 0) {
            continue;
        }
        NSMutableDictionary *entry = hostMap[host];
        if (!entry) {
            entry = [@{ @"host": host, @"count": @0, @"samples": [NSMutableArray array] } mutableCopy];
            hostMap[host] = entry;
        }
        NSString *path = [dict[@"path"] isKindOfClass:[NSString class]] && ((NSString *)dict[@"path"]).length > 0
            ? (NSString *)dict[@"path"] : @"/";
        NSMutableArray<NSString *> *samples = entry[@"samples"];
        if (![samples containsObject:path] && samples.count < 4) {
            [samples addObject:path];
        }
    }

    NSArray<NSString *> *sortedHosts = [hostMap.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSInteger ca = [hostMap[a][@"count"] integerValue];
        NSInteger cb = [hostMap[b][@"count"] integerValue];
        if (ca != cb) {
            return ca > cb ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a compare:b];
    }];

    for (NSString *host in sortedHosts) {
        NSDictionary *entry = hostMap[host];
        NSArray<NSString *> *samples = [entry[@"samples"] isKindOfClass:[NSArray class]] ? entry[@"samples"] : @[];
        NSDictionary *verdict = ASAClassifyHost(host, samples);
        NSString *group = verdict[@"group"];
        NSDictionary *rule = @{
            @"host": host,
            @"ruleType": verdict[@"ruleType"] ?: @"DOMAIN",
            @"domain": verdict[@"domain"] ?: host,
            @"count": @([entry[@"count"] integerValue]),
            @"reasons": verdict[@"reasons"] ?: @[],
            @"samples": samples
        };
        if ([group isEqualToString:@"ad"] || [group isEqualToString:@"adTrack"]) {
            NSMutableArray<NSDictionary *> *target = [group isEqualToString:@"ad"] ? adRules : adTrackRules;
            NSMutableDictionary *existing = nil;
            for (NSDictionary *candidateObj in target) {
                NSMutableDictionary *candidate = (NSMutableDictionary *)candidateObj;
                if ([candidate[@"ruleType"] isEqualToString:rule[@"ruleType"]]
                    && [candidate[@"domain"] isEqualToString:rule[@"domain"]]) {
                    existing = candidate;
                    break;
                }
            }
            if (!existing) {
                NSMutableDictionary *fresh = [rule mutableCopy];
                fresh[@"reasons"] = [NSMutableArray arrayWithArray:rule[@"reasons"]];
                fresh[@"samples"] = [NSMutableArray arrayWithArray:rule[@"samples"]];
                [target addObject:fresh];
            } else {
                existing[@"count"] = @([existing[@"count"] integerValue] + [rule[@"count"] integerValue]);
                for (NSString *reason in rule[@"reasons"]) {
                    NSMutableArray *reasons = existing[@"reasons"];
                    if (reasons.count < 4 && ![reasons containsObject:reason]) {
                        [reasons addObject:reason];
                    }
                }
                for (NSString *sample in rule[@"samples"]) {
                    NSMutableArray *targetSamples = existing[@"samples"];
                    if (targetSamples.count < 4 && ![targetSamples containsObject:sample]) {
                        [targetSamples addObject:sample];
                    }
                }
            }
        } else if ([group isEqualToString:@"tracking"]) {
            [trackingHosts addObject:rule];
        } else {
            [otherHosts addObject:rule];
        }
    }

    result[@"ad"] = [adRules copy];
    result[@"adTrack"] = [adTrackRules copy];
    result[@"tracking"] = [trackingHosts copy];
    result[@"other"] = [otherHosts copy];
    return [result copy];
}

#pragma mark - Rendering

+ (NSString *)headerCommentForClassification:(NSDictionary *)classification toolName:(NSString *)toolName usage:(NSString *)usage {
    NSDictionary *app = classification[@"app"] ?: @{};
    NSArray *ad = classification[@"ad"] ?: @[];
    NSArray *adTrack = classification[@"adTrack"] ?: @[];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"# AdStructureAnalyzer v0.2.0 — 自动生成的广告域名拦截规则（%@）", toolName]];
    [lines addObject:[NSString stringWithFormat:@"# App: %@ (%@) %@ (%@)",
                      app[@"name"] ?: @"?", app[@"bundleId"] ?: @"?",
                      app[@"version"] ?: @"?", app[@"build"] ?: @"?"]];
    [lines addObject:[NSString stringWithFormat:@"# 生成时间: %@  广告域: %lu  广告SDK上报/配置域: %lu",
                      classification[@"generatedAt"] ?: @"?", (unsigned long)ad.count, (unsigned long)adTrack.count]];
    [lines addObject:[NSString stringWithFormat:@"# 用法: %@", usage ?: @""]];
    [lines addObject:@"# 说明: 规则来自抓到的真实请求路径/域名/SDK 线索；SUFFIX 表示广告平台自有域名整域拦截，精确域名用于共享平台子域，避免误伤其他服务"];
    return [lines componentsJoinedByString:@"\n"];
}

+ (void)appendCommentedHosts:(NSArray<NSDictionary *> *)hosts title:(NSString *)title toLines:(NSMutableArray<NSString *> *)lines limit:(NSUInteger)limit {
    if (hosts.count == 0) {
        return;
    }
    [lines addObject:[NSString stringWithFormat:@"# %@（未生成拦截规则，仅供核对，共 %lu 个）", title, (unsigned long)hosts.count]];
    NSUInteger count = MIN(hosts.count, limit);
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *item = hosts[i];
        NSArray<NSString *> *samples = item[@"samples"] ?: @[];
        NSString *sample = samples.firstObject ?: @"/";
        [lines addObject:[NSString stringWithFormat:@"#  %@  x%@  %@", item[@"host"] ?: @"?", item[@"count"] ?: @0, sample]];
    }
    if (hosts.count > count) {
        [lines addObject:[NSString stringWithFormat:@"#  … 另有 %lu 个", (unsigned long)(hosts.count - count)]];
    }
}

+ (NSString *)loonRulesFromClassification:(NSDictionary *)classification {
    if (![classification isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    NSArray *ad = classification[@"ad"] ?: @[];
    NSArray *adTrack = classification[@"adTrack"] ?: @[];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[self headerCommentForClassification:classification
                                                 toolName:@"Loon"
                                                    usage:@"Loon → 配置 → 当前配置 → 编辑 → 粘贴到 [Rule] 段（FINAL 之前）→ 保存 → 重启 VPN 与目标 App（若配置来自订阅，先复制为本地配置）"]];
    for (NSDictionary *rule in ad) {
        [lines addObject:[NSString stringWithFormat:@"%@,%@,REJECT", rule[@"ruleType"] ?: @"DOMAIN", rule[@"domain"] ?: @""]];
    }
    if (adTrack.count > 0) {
        [lines addObject:@""];
        [lines addObject:@"# 以下为广告 SDK 的上报/配置域（可选；如遇 App 异常或启动变慢，可先整段注释）"];
        for (NSDictionary *rule in adTrack) {
            [lines addObject:[NSString stringWithFormat:@"%@,%@,REJECT", rule[@"ruleType"] ?: @"DOMAIN", rule[@"domain"] ?: @""]];
        }
    }
    [lines addObject:@""];
    [self appendCommentedHosts:(classification[@"tracking"] ?: @[]) title:@"普通统计/日志域" toLines:lines limit:12];
    [self appendCommentedHosts:(classification[@"other"] ?: @[]) title:@"其他域名（App 自身接口等）" toLines:lines limit:12];
    return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

+ (NSString *)quantumultXRulesFromClassification:(NSDictionary *)classification {
    if (![classification isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    NSArray *ad = classification[@"ad"] ?: @[];
    NSArray *adTrack = classification[@"adTrack"] ?: @[];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[self headerCommentForClassification:classification
                                                 toolName:@"Quantumult X"
                                                    usage:@"Quantumult X → 设置 → 配置文件 → 编辑 → 粘贴到 [filter_local] 段靠前位置 → 保存 → 重启 VPN 与目标 App（不需要 MITM/证书）"]];
    for (NSDictionary *rule in ad) {
        NSString *type = [rule[@"ruleType"] isEqualToString:@"DOMAIN-SUFFIX"] ? @"host-suffix" : @"host";
        [lines addObject:[NSString stringWithFormat:@"%@, %@, reject", type, rule[@"domain"] ?: @""]];
    }
    if (adTrack.count > 0) {
        [lines addObject:@""];
        [lines addObject:@"# 以下为广告 SDK 的上报/配置域（可选；如遇 App 异常或启动变慢，可先整段注释）"];
        for (NSDictionary *rule in adTrack) {
            [lines addObject:[NSString stringWithFormat:@"host, %@, reject", rule[@"domain"] ?: @""]];
        }
    }
    [lines addObject:@""];
    [self appendCommentedHosts:(classification[@"tracking"] ?: @[]) title:@"普通统计/日志域" toLines:lines limit:12];
    [self appendCommentedHosts:(classification[@"other"] ?: @[]) title:@"其他域名（App 自身接口等）" toLines:lines limit:12];
    return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

#pragma mark - Files

+ (NSString *)sanitizedComponent:(NSString *)text {
    NSMutableString *out = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        [out appendFormat:@"%C", [allowed characterIsMember:c] ? c : (unichar)'_'];
    }
    return out.length > 0 ? [out copy] : @"app";
}

+ (NSDictionary *)generateFilesForCapture:(NSDictionary *)capture config:(ASAConfig *)config {
    if (![capture isKindOfClass:[NSDictionary class]] || !config) {
        return @{};
    }
    NSDictionary *classification = [self classifyCapture:capture];
    NSArray *ad = classification[@"ad"] ?: @[];
    NSArray *adTrack = classification[@"adTrack"] ?: @[];
    NSArray *tracking = classification[@"tracking"] ?: @[];
    NSArray *other = classification[@"other"] ?: @[];

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = config.rulesDir;
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *appInfo = [classification[@"app"] isKindOfClass:[NSDictionary class]] ? classification[@"app"] : @{};
    NSString *bundleId = [self sanitizedComponent:(appInfo[@"bundleId"] ?: @"app")];
    NSString *stamp = ASATimestampForFileName([NSDate date]);

    NSString *loonText = [self loonRulesFromClassification:classification];
    NSString *quanxText = [self quantumultXRulesFromClassification:classification];
    NSString *loonPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"loon-%@-%@.conf", bundleId, stamp]];
    NSString *quanxPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"quanx-%@-%@.conf", bundleId, stamp]];
    NSString *jsonPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"domains-%@-%@.json", bundleId, stamp]];

    BOOL loonOK = [[loonText dataUsingEncoding:NSUTF8StringEncoding] writeToFile:loonPath atomically:YES];
    BOOL quanxOK = [[quanxText dataUsingEncoding:NSUTF8StringEncoding] writeToFile:quanxPath atomically:YES];
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:classification options:NSJSONWritingPrettyPrinted error:nil];
    BOOL jsonOK = jsonData ? [jsonData writeToFile:jsonPath atomically:YES] : NO;

    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    result[@"adCount"] = @(ad.count);
    result[@"adTrackCount"] = @(adTrack.count);
    result[@"trackingCount"] = @(tracking.count);
    result[@"otherCount"] = @(other.count);
    result[@"loonPath"] = loonOK ? loonPath : @"";
    result[@"quanxPath"] = quanxOK ? quanxPath : @"";
    result[@"jsonPath"] = jsonOK ? jsonPath : @"";
    result[@"classification"] = classification;
    return [result copy];
}

+ (NSString *)summaryLineForResult:(NSDictionary *)result {
    if (![result isKindOfClass:[NSDictionary class]] || result.count == 0) {
        return @"[rules] nothing generated (no network data)";
    }
    return [NSString stringWithFormat:@"[rules] ad=%ld adTrack=%ld tracking=%ld other=%ld loon=%@ quanx=%@",
            (long)[result[@"adCount"] integerValue], (long)[result[@"adTrackCount"] integerValue],
            (long)[result[@"trackingCount"] integerValue], (long)[result[@"otherCount"] integerValue],
            result[@"loonPath"] ?: @"", result[@"quanxPath"] ?: @""];
}

+ (NSArray<NSString *> *)ruleLogLinesForClassification:(NSDictionary *)classification {
    if (![classification isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSArray *ad = classification[@"ad"] ?: @[];
    NSArray *adTrack = classification[@"adTrack"] ?: @[];
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    [all addObjectsFromArray:ad];
    [all addObjectsFromArray:adTrack];
    NSUInteger limit = MIN(all.count, (NSUInteger)30);
    for (NSUInteger i = 0; i < limit; i++) {
        NSDictionary *rule = all[i];
        NSArray *reasons = rule[@"reasons"] ?: @[];
        [lines addObject:[NSString stringWithFormat:@"[rules] %@,%@ x%@ reasons=%@",
                          rule[@"ruleType"] ?: @"DOMAIN", rule[@"domain"] ?: @"?",
                          rule[@"count"] ?: @0, [reasons componentsJoinedByString:@" | "]]];
    }
    if (all.count > limit) {
        [lines addObject:[NSString stringWithFormat:@"[rules] … %lu more rule(s)", (unsigned long)(all.count - limit)]];
    }
    return lines;
}

@end
