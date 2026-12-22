#import <Foundation/Foundation.h>
#import "ASAConfig.h"

/// Turns a captured report's `network` section (hosts + recentRequests paths) into
/// copy-pasteable ad-domain REJECT rules for Loon and Quantumult X.
///
/// Classification is evidence based (no app-specific hardcoding beyond a curated table of
/// well-known ad-network domains):
///   1. host belongs to a known ad-network domain (pangolin / gdt / sigmob / ...),
///   2. host is a known exact ad-serving host on a shared platform (e.g. open.e.kuaishou.com),
///   3. request path matches an ad endpoint pattern (get_ads, mediation/exchange, ads_svp_, ...),
///   4. host label carries an ad token (ads / adx / pangle / gdt / ...),
///   5. host/path shows tracking/logging signals -> reported separately, NOT emitted as rules.
@interface ASARuleGenerator : NSObject

/// Returns @{app, generatedAt, ad:[...], adTrack:[...], tracking:[...], other:[...]}.
+ (NSDictionary *)classifyCapture:(NSDictionary *)capture;

/// Loon [Rule] snippet (DOMAIN-SUFFIX / DOMAIN ... REJECT) with header + audit comments.
+ (NSString *)loonRulesFromClassification:(NSDictionary *)classification;

/// Quantumult X [filter_local] snippet (host-suffix / host ... reject).
+ (NSString *)quantumultXRulesFromClassification:(NSDictionary *)classification;

/// Writes rules/loon-*.conf, rules/quanx-*.conf and rules/domains-*.json under config.rulesDir.
/// Returns @{adCount, adTrackCount, trackingCount, otherCount, loonPath, quanxPath, jsonPath, classification}.
+ (NSDictionary *)generateFilesForCapture:(NSDictionary *)capture config:(ASAConfig *)config;

/// Single-line summary for logs.
+ (NSString *)summaryLineForResult:(NSDictionary *)result;

/// Per-rule log lines (ad + adTrack rules, capped).
+ (NSArray<NSString *> *)ruleLogLinesForClassification:(NSDictionary *)classification;

@end
