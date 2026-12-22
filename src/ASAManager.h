#import <Foundation/Foundation.h>

/// Coordinates analyzer startup, auto-capture probes, manual analyses, picks and sharing.
/// Must be started on the main thread.
@interface ASAManager : NSObject

+ (instancetype)shared;

- (void)start;

@property (nonatomic, copy, readonly) NSString *lastReportPath;
@property (nonatomic, copy, readonly) NSString *lastPickPath;

@end
