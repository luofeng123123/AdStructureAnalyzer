#import <UIKit/UIKit.h>
#import "ASAConfig.h"

/// Read-only UI structure snapshot engine. All UIView access happens on the main thread.
@interface ASASnapshot : NSObject

/// Captures the current UI structure on the main thread and returns a JSON-serializable dictionary.
/// options keys: includeTrees (BOOL), includeSDK (BOOL), includeNetwork (BOOL), trigger (NSString).
+ (NSDictionary *)captureWithConfig:(ASAConfig *)config options:(NSDictionary *)options;

/// Stable signature of window classes / VCs / ad-like flags, used to dedupe auto captures.
+ (NSString *)signatureForCapture:(NSDictionary *)capture;

/// YES when at least one non-system window is considered ad-like.
+ (BOOL)captureHasAdLikeWindow:(NSDictionary *)capture;

/// Human-readable multi-line summary for logs; shortSummary is capped for dialogs.
+ (NSString *)summaryForCapture:(NSDictionary *)capture;
+ (NSString *)shortSummaryForCapture:(NSDictionary *)capture;

/// Writes the capture dictionary as pretty JSON to reports/structure-<timestamp>.json.
/// Blocking — call from a background queue. Returns the file path (or nil on failure).
+ (NSString *)writeReport:(NSDictionary *)capture config:(ASAConfig *)config;

/// Hit-tests the screen point against visible app windows (topmost first) and returns a pick record.
+ (NSDictionary *)pickInfoAtScreenPoint:(CGPoint)screenPoint;

/// Writes a pick record as reports/pick-<timestamp>.json (blocking; background queue).
+ (NSString *)writePick:(NSDictionary *)pick config:(ASAConfig *)config;

/// Pre-computes the loaded SDK class list off the main thread (optional warm-up).
+ (void)prewarm;

@end
