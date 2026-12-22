#import "ASAConfig.h"
#import "ASAUtil.h"
#import "ASALogger.h"

@interface ASAConfig ()
@property (nonatomic, copy, readwrite) NSString *dataDir;
@property (nonatomic, copy, readwrite) NSString *configPath;
@property (nonatomic, copy, readwrite) NSString *reportsDir;
@property (nonatomic, copy, readwrite) NSString *logsDir;
@property (nonatomic, copy, readwrite) NSString *rulesDir;
@property (nonatomic, strong) NSMutableDictionary *defaults;
@property (nonatomic, strong) NSMutableDictionary *values;
@end

@implementation ASAConfig

+ (instancetype)shared {
    static ASAConfig *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[ASAConfig alloc] init];
        instance.dataDir = ASADataDirectory();
        instance.configPath = [instance.dataDir stringByAppendingPathComponent:@"config.json"];
        instance.reportsDir = [instance.dataDir stringByAppendingPathComponent:@"reports"];
        instance.logsDir = [instance.dataDir stringByAppendingPathComponent:@"logs"];
        instance.rulesDir = [instance.dataDir stringByAppendingPathComponent:@"rules"];
        instance.defaults = [[[self class] defaultValues] mutableCopy];
        instance.values = [instance.defaults mutableCopy];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:instance.dataDir withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:instance.reportsDir withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:instance.logsDir withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:instance.rulesDir withIntermediateDirectories:YES attributes:nil error:nil];
    });
    return instance;
}

+ (NSDictionary *)defaultValues {
    return @{
        @"configVersion": @1,
        @"enabled": @YES,
        @"showFloatingBall": @YES,
        /// Automatically capture a structure report when an ad-like window/overlay appears.
        @"autoCapture": @YES,
        /// Record in-process NSURLSession / NSURLConnection request hosts (query strings stripped).
        @"captureNetwork": @YES,
        /// Node budget for each structure report (all windows combined).
        @"maxNodes": @3000,
        @"maxDepth": @25,
        /// Floating ball auto-hide (0 = stay visible; analysis plugin is usually short-lived).
        @"ballAutoHideSeconds": @0,
        /// Word-boundary matched ad SDK keywords (see ASAUtil for the tokenizer).
        @"sdkKeywords": @[
            @"splash", @"interstitial", @"rewarded", @"appopen", @"appopenad",
            @"gdt", @"csj", @"buad", @"ksad", @"pangle", @"applovin", @"unityads",
            @"vungle", @"mintegral", @"sigmob", @"baidumob", @"mobads", @"admob",
            @"adview", @"advert", @"admanager", @"adcontroller", @"adpresenter",
            @"adwindow", @"adpopup", @"adalert", @"ima", @"adcolony", @"chartboost",
            @"inmobi", @"ironsource", @"tapjoy", @"fyber", @"startapp"
        ],
        /// Text cues used only to mark potential skip/close controls in the report.
        @"skipWords": @[
            @"跳过", @"关闭", @"Skip", @"Close", @"×", @"✕", @"✖", @"╳",
            @"跳过广告", @"关闭广告", @"我知道了", @"以后再说",
            @"Not now", @"No thanks", @"No, thanks"
        ]
    };
}

- (void)loadIfNeeded {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSData *data = [NSData dataWithContentsOfFile:self.configPath];
        if (data.length > 0) {
            id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([object isKindOfClass:[NSDictionary class]]) {
                [(NSDictionary *)object enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
                    if ([key isKindOfClass:[NSString class]] && value) {
                        self.values[(NSString *)key] = value;
                    }
                }];
            }
        }
        // Keep old configs in sync with newly added default keys.
        [self.defaults enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            if (!self.values[key]) {
                self.values[key] = value;
            }
        }];
        if (![[NSFileManager defaultManager] fileExistsAtPath:self.configPath]) {
            [self saveConfig];
        }
    });
}

- (void)saveConfig {
    NSDictionary *payload = [self.values copy];
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    if (data) {
        [data writeToFile:self.configPath atomically:YES];
    }
}

- (BOOL)boolForKey:(NSString *)key {
    id value = self.values[key];
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value boolValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *lower = [(NSString *)value lowercaseString];
        return [lower isEqualToString:@"yes"] || [lower isEqualToString:@"true"] || [lower isEqualToString:@"1"];
    }
    return NO;
}

- (NSInteger)integerForKey:(NSString *)key {
    id value = self.values[key];
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value integerValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        return [(NSString *)value integerValue];
    }
    return 0;
}

- (double)doubleForKey:(NSString *)key {
    id value = self.values[key];
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value doubleValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        return [(NSString *)value doubleValue];
    }
    return 0.0;
}

- (NSString *)stringForKey:(NSString *)key {
    id value = self.values[key];
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : @"";
}

- (NSArray *)arrayForKey:(NSString *)key {
    id value = self.values[key];
    return [value isKindOfClass:[NSArray class]] ? (NSArray *)value : @[];
}

- (void)setObject:(id)value forKey:(NSString *)key {
    if (![key isKindOfClass:[NSString class]] || key.length == 0 || !value) {
        return;
    }
    self.values[key] = value;
    [self saveConfig];
    ASALogD(@"config %@ = %@", key, value);
}

@end
