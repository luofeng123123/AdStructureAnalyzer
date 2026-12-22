#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dispatch/dispatch.h>
#import "ASAManager.h"

// Bare dylib entry point for TrollFools in-place injection. Nothing else is swizzled here:
// the analyzer only starts its own UI and optional NSURLSession/NSURLConnection recorders.
__attribute__((constructor))
static void ASAEntryPoint(void) {
    @autoreleasepool {
        dispatch_async(dispatch_get_main_queue(), ^{
            @autoreleasepool {
                [[ASAManager shared] start];
            }
        });
    }
}
