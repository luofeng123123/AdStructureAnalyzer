#import "ASANetwork.h"
#import "ASALogger.h"
#import <objc/runtime.h>

static NSObject *ASANetworkLock(void) {
    static NSObject *lock = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [[NSObject alloc] init];
    });
    return lock;
}

static BOOL gASARecording = YES;
static BOOL gASAHooksInstalled = NO;
static NSMutableArray<NSDictionary *> *gASARecords = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gASAHostCounts = nil;
static NSUInteger gASATotalCount = 0;

static BOOL ASAHasOwnInstanceMethod(Class cls, SEL selector) {
    if (!cls) {
        return NO;
    }
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(methods[i]) == selector) {
            found = YES;
            break;
        }
    }
    if (methods) {
        free(methods);
    }
    return found;
}

static void ASASwizzleClassMethod(Class cls, SEL originalSelector, SEL replacementSelector) {
    if (!cls) {
        return;
    }
    Class metaClass = object_getClass(cls);
    if (!ASAHasOwnInstanceMethod(metaClass, originalSelector)) {
        return;
    }
    Method original = class_getClassMethod(cls, originalSelector);
    Method replacement = class_getClassMethod(cls, replacementSelector);
    if (!original || !replacement) {
        return;
    }
    method_exchangeImplementations(original, replacement);
}

#pragma mark - NSURLSession hooks

@interface NSURLSession (ASAHook)
- (NSURLSessionDataTask *)asa_dataTaskWithRequest:(NSURLRequest *)request;
- (NSURLSessionDataTask *)asa_dataTaskWithRequest:(NSURLRequest *)request
                                completionHandler:(void (^)(NSData *data, NSURLResponse *response, NSError *error))completionHandler;
- (NSURLSessionDataTask *)asa_dataTaskWithURL:(NSURL *)url;
- (NSURLSessionDataTask *)asa_dataTaskWithURL:(NSURL *)url
                            completionHandler:(void (^)(NSData *data, NSURLResponse *response, NSError *error))completionHandler;
- (NSURLSessionDownloadTask *)asa_downloadTaskWithRequest:(NSURLRequest *)request;
- (NSURLSessionDownloadTask *)asa_downloadTaskWithRequest:(NSURLRequest *)request
                                        completionHandler:(void (^)(NSURL *location, NSURLResponse *response, NSError *error))completionHandler;
@end

@implementation NSURLSession (ASAHook)
- (NSURLSessionDataTask *)asa_dataTaskWithRequest:(NSURLRequest *)request {
    [ASANetwork recordRequest:request source:@"NSURLSession"];
    return [self asa_dataTaskWithRequest:request];
}
- (NSURLSessionDataTask *)asa_dataTaskWithRequest:(NSURLRequest *)request
                                completionHandler:(void (^)(NSData *data, NSURLResponse *response, NSError *error))completionHandler {
    [ASANetwork recordRequest:request source:@"NSURLSession"];
    return [self asa_dataTaskWithRequest:request completionHandler:completionHandler];
}
- (NSURLSessionDataTask *)asa_dataTaskWithURL:(NSURL *)url {
    [ASANetwork recordURL:url source:@"NSURLSession"];
    return [self asa_dataTaskWithURL:url];
}
- (NSURLSessionDataTask *)asa_dataTaskWithURL:(NSURL *)url
                            completionHandler:(void (^)(NSData *data, NSURLResponse *response, NSError *error))completionHandler {
    [ASANetwork recordURL:url source:@"NSURLSession"];
    return [self asa_dataTaskWithURL:url completionHandler:completionHandler];
}
- (NSURLSessionDownloadTask *)asa_downloadTaskWithRequest:(NSURLRequest *)request {
    [ASANetwork recordRequest:request source:@"NSURLSessionDownload"];
    return [self asa_downloadTaskWithRequest:request];
}
- (NSURLSessionDownloadTask *)asa_downloadTaskWithRequest:(NSURLRequest *)request
                                        completionHandler:(void (^)(NSURL *location, NSURLResponse *response, NSError *error))completionHandler {
    [ASANetwork recordRequest:request source:@"NSURLSessionDownload"];
    return [self asa_downloadTaskWithRequest:request completionHandler:completionHandler];
}
@end

#pragma mark - NSURLConnection hooks

@interface NSURLConnection (ASAHook)
+ (NSData *)asa_sendSynchronousRequest:(NSURLRequest *)request
                     returningResponse:(NSURLResponse **)response
                                 error:(NSError **)error;
+ (void)asa_sendAsynchronousRequest:(NSURLRequest *)request
                              queue:(NSOperationQueue *)queue
                  completionHandler:(void (^)(NSURLResponse *response, NSData *data, NSError *error))completionHandler;
@end

@implementation NSURLConnection (ASAHook)
+ (NSData *)asa_sendSynchronousRequest:(NSURLRequest *)request
                     returningResponse:(NSURLResponse **)response
                                 error:(NSError **)error {
    [ASANetwork recordRequest:request source:@"NSURLConnection"];
    return [self asa_sendSynchronousRequest:request returningResponse:response error:error];
}
+ (void)asa_sendAsynchronousRequest:(NSURLRequest *)request
                              queue:(NSOperationQueue *)queue
                  completionHandler:(void (^)(NSURLResponse *response, NSData *data, NSError *error))completionHandler {
    [ASANetwork recordRequest:request source:@"NSURLConnection"];
    return [self asa_sendAsynchronousRequest:request queue:queue completionHandler:completionHandler];
}
@end

#pragma mark - Implementation

@interface ASANetwork ()
+ (void)asa_recordURL:(NSURL *)url method:(NSString *)method source:(NSString *)source;
@end

@implementation ASANetwork

+ (void)installHooksIfNeeded {
    @synchronized (ASANetworkLock()) {
        if (gASAHooksInstalled) {
            return;
        }
        gASAHooksInstalled = YES;
        if (!gASARecords) {
            gASARecords = [NSMutableArray array];
            gASAHostCounts = [NSMutableDictionary dictionary];
        }
    }

    NSMutableArray<Class> *sessionClasses = [NSMutableArray array];
    if (NSClassFromString(@"NSURLSession")) {
        [sessionClasses addObject:NSClassFromString(@"NSURLSession")];
    }
    Class localSession = NSClassFromString(@"__NSURLSessionLocal");
    if (localSession && ![sessionClasses containsObject:localSession]) {
        [sessionClasses addObject:localSession];
    }
    NSArray<NSString *> *sessionSelectors = @[
        @"dataTaskWithRequest:", @"dataTaskWithRequest:completionHandler:",
        @"dataTaskWithURL:", @"dataTaskWithURL:completionHandler:",
        @"downloadTaskWithRequest:", @"downloadTaskWithRequest:completionHandler:"
    ];
    NSDictionary<NSString *, NSString *> *sessionReplacements = @{
        @"dataTaskWithRequest:": @"asa_dataTaskWithRequest:",
        @"dataTaskWithRequest:completionHandler:": @"asa_dataTaskWithRequest:completionHandler:",
        @"dataTaskWithURL:": @"asa_dataTaskWithURL:",
        @"dataTaskWithURL:completionHandler:": @"asa_dataTaskWithURL:completionHandler:",
        @"downloadTaskWithRequest:": @"asa_downloadTaskWithRequest:",
        @"downloadTaskWithRequest:completionHandler:": @"asa_downloadTaskWithRequest:completionHandler:"
    };
    for (Class cls in sessionClasses) {
        for (NSString *selectorName in sessionSelectors) {
            SEL originalSelector = NSSelectorFromString(selectorName);
            // Only swizzle classes that define their own implementation; subclasses that inherit
            // the method are already covered by the superclass swizzle.
            if (!ASAHasOwnInstanceMethod(cls, originalSelector)) {
                continue;
            }
            NSString *replacementName = sessionReplacements[selectorName];
            if (replacementName.length == 0) {
                continue;
            }
            SEL replacementSelector = NSSelectorFromString(replacementName);
            // The asa_* implementations live in a category on NSURLSession, so a subclass like
            // __NSURLSessionLocal only inherits them. Exchanging with an inherited Method would
            // rewrite the superclass's IMP pair; give this class its own asa_* method first.
            if (!ASAHasOwnInstanceMethod(cls, replacementSelector)) {
                Method inherited = class_getInstanceMethod(cls, replacementSelector);
                if (!inherited) {
                    continue;
                }
                class_addMethod(cls, replacementSelector,
                                method_getImplementation(inherited),
                                method_getTypeEncoding(inherited));
            }
            Method original = class_getInstanceMethod(cls, originalSelector);
            Method replacement = class_getInstanceMethod(cls, replacementSelector);
            if (original && replacement) {
                method_exchangeImplementations(original, replacement);
            }
        }
    }

    Class connectionClass = NSClassFromString(@"NSURLConnection");
    if (connectionClass) {
        ASASwizzleClassMethod(connectionClass, @selector(sendSynchronousRequest:returningResponse:error:),
                              @selector(asa_sendSynchronousRequest:returningResponse:error:));
        ASASwizzleClassMethod(connectionClass, @selector(sendAsynchronousRequest:queue:completionHandler:),
                              @selector(asa_sendAsynchronousRequest:queue:completionHandler:));
    }
    ASALogI(@"network hooks installed (NSURLSession / NSURLConnection); WKWebView requests are not captured");
}

+ (void)setRecordingEnabled:(BOOL)enabled {
    @synchronized (ASANetworkLock()) {
        gASARecording = enabled;
    }
    ASALogI(@"network recording -> %@", enabled ? @"ON" : @"OFF");
}

+ (BOOL)isRecordingEnabled {
    @synchronized (ASANetworkLock()) {
        return gASARecording;
    }
}

+ (void)recordRequest:(NSURLRequest *)request source:(NSString *)source {
    if (![request isKindOfClass:[NSURLRequest class]]) {
        return;
    }
    [self asa_recordURL:request.URL method:request.HTTPMethod source:source];
}

+ (void)recordURL:(NSURL *)url source:(NSString *)source {
    [self asa_recordURL:url method:nil source:source];
}

+ (void)asa_recordURL:(NSURL *)url method:(NSString *)method source:(NSString *)source {
    if (![url isKindOfClass:[NSURL class]]) {
        return;
    }
    NSString *scheme = url.scheme.lowercaseString ?: @"";
    if (!([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
        return;
    }
    NSString *host = url.host.lowercaseString ?: @"";
    if (host.length == 0) {
        return;
    }
    NSString *path = url.path ?: @"/";
    if (path.length == 0) {
        path = @"/";
    }
    if (path.length > 160) {
        path = [[path substringToIndex:160] stringByAppendingString:@"…"];
    }
    NSString *httpMethod = method.length > 0 ? method.uppercaseString : @"GET";
    NSString *src = source.length > 0 ? source : @"unknown";
    NSDictionary *record = @{
        @"t": @([[NSDate date] timeIntervalSince1970]),
        @"m": httpMethod,
        @"scheme": scheme,
        @"host": host,
        @"path": path,
        @"src": src
    };

    BOOL newHost = NO;
    @synchronized (ASANetworkLock()) {
        if (!gASARecording || !gASARecords) {
            return;
        }
        if (!gASAHostCounts) {
            gASAHostCounts = [NSMutableDictionary dictionary];
        }
        gASATotalCount++;
        NSNumber *existing = gASAHostCounts[host];
        if (!existing) {
            newHost = YES;
        }
        gASAHostCounts[host] = @(existing.unsignedIntegerValue + 1);
        [gASARecords addObject:record];
        if (gASARecords.count > 300) {
            [gASARecords removeObjectAtIndex:0];
        }
    }
    if (newHost) {
        ASALogD(@"net: new host=%@ src=%@ path=%@", host, src, path);
    }
}

+ (NSDictionary *)snapshot {
    NSArray<NSDictionary *> *recordsCopy = nil;
    NSMutableArray<NSDictionary *> *hosts = [NSMutableArray array];
    NSUInteger total = 0;
    BOOL recording = NO;
    @synchronized (ASANetworkLock()) {
        recording = gASARecording;
        total = gASATotalCount;
        recordsCopy = gASARecords ? [gASARecords copy] : @[];
        for (NSString *host in gASAHostCounts) {
            [hosts addObject:@{ @"host": host, @"count": gASAHostCounts[host] }];
        }
    }
    [hosts sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSUInteger ca = [a[@"count"] unsignedIntegerValue];
        NSUInteger cb = [b[@"count"] unsignedIntegerValue];
        if (ca > cb) {
            return NSOrderedAscending;
        }
        if (ca < cb) {
            return NSOrderedDescending;
        }
        return [a[@"host"] compare:b[@"host"]];
    }];
    NSArray<NSDictionary *> *recent = recordsCopy;
    if (recent.count > 150) {
        recent = [recent subarrayWithRange:NSMakeRange(recent.count - 150, 150)];
    }
    return @{
        @"recording": @(recording),
        @"requestsCaptured": @(total),
        @"uniqueHosts": @(hosts.count),
        @"hosts": hosts,
        @"recentRequests": recent,
        @"note": @"In-process NSURLSession / NSURLConnection only; query strings omitted; WKWebView requests are not captured."
    };
}

+ (void)clearRecords {
    @synchronized (ASANetworkLock()) {
        [gASARecords removeAllObjects];
        [gASAHostCounts removeAllObjects];
        gASATotalCount = 0;
    }
}

@end
