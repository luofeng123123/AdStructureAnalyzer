#import <Foundation/Foundation.h>

void ASALogMessage(NSString *level, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);

#define ASALogI(fmt, ...) ASALogMessage(@"INFO", fmt, ##__VA_ARGS__)
#define ASALogD(fmt, ...) ASALogMessage(@"DEBUG", fmt, ##__VA_ARGS__)
#define ASALogE(fmt, ...) ASALogMessage(@"ERROR", fmt, ##__VA_ARGS__)

/// Absolute path of today's log file.
NSString *ASALogTodayPath(void);

/// Last N lines of today's log file.
NSString *ASALogRecentLines(NSUInteger maxLines);

/// Removes every .log / .log.old file in this app's analyzer log directory.
NSUInteger ASALogClearAll(void);
