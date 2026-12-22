#import <Foundation/Foundation.h>

/// Read-only, opt-in (captureNetwork) recorder for in-process HTTP(S) requests made through
/// NSURLSession / NSURLConnection. Only scheme, host, path and HTTP method are kept; query
/// strings are stripped. WKWebView requests happen in another process and are NOT captured.
@interface ASANetwork : NSObject

/// Swizzles NSURLSession / NSURLConnection request creation methods (idempotent).
+ (void)installHooksIfNeeded;

+ (void)setRecordingEnabled:(BOOL)enabled;
+ (BOOL)isRecordingEnabled;

+ (void)recordRequest:(NSURLRequest *)request source:(NSString *)source;
+ (void)recordURL:(NSURL *)url source:(NSString *)source;

/// Snapshot of recently observed hosts and requests (safe to serialize to JSON).
+ (NSDictionary *)snapshot;

+ (void)clearRecords;

@end
