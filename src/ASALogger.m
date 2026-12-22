#import "ASALogger.h"
#import "ASAUtil.h"
#import <os/log.h>
#import <dispatch/dispatch.h>

static dispatch_queue_t ASALogQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.asastructure.analyzer.logger", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSString *ASALogDirectory(void) {
    return [ASADataDirectory() stringByAppendingPathComponent:@"logs"];
}

static NSString *ASALogDateString(NSString *format) {
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    });
    @synchronized (formatter) {
        formatter.dateFormat = format;
        return [formatter stringFromDate:[NSDate date]];
    }
}

NSString *ASALogTodayPath(void) {
    NSString *dir = ASALogDirectory();
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.log", ASALogDateString(@"yyyy-MM-dd")]];
}

void ASALogMessage(NSString *level, NSString *fmt, ...) {
    @autoreleasepool {
        va_list args;
        va_start(args, fmt);
        NSString *message = [[NSString alloc] initWithFormat:fmt arguments:args];
        va_end(args);

        NSString *stamp = ASALogDateString(@"HH:mm:ss.SSS");
        NSString *line = [NSString stringWithFormat:@"[%@] [%@] %@", stamp, level, message];

        NSLog(@"[ASA] %@", line);
        os_log_info(OS_LOG_DEFAULT, "[ASA] %{public}@", line);

        NSString *path = ASALogTodayPath();
        NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
        dispatch_async(ASALogQueue(), ^{
            @autoreleasepool {
                NSFileManager *fm = [NSFileManager defaultManager];
                NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
                if (handle) {
                    @try {
                        [handle seekToEndOfFile];
                        [handle writeData:data];
                        [handle closeFile];
                    } @catch (NSException *exception) {
                        [handle closeFile];
                    }
                } else {
                    [data writeToFile:path atomically:YES];
                }
                NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
                if (attrs && [attrs[NSFileSize] unsignedLongLongValue] > 2ULL * 1024ULL * 1024ULL) {
                    NSString *oldPath = [path stringByAppendingString:@".old"];
                    [fm removeItemAtPath:oldPath error:nil];
                    [fm moveItemAtPath:path toPath:oldPath error:nil];
                }
            }
        });
    }
}

NSString *ASALogRecentLines(NSUInteger maxLines) {
    if (maxLines == 0) {
        return @"";
    }
    NSString *path = ASALogTodayPath();
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data.length == 0) {
        return @"";
    }
    NSString *contents = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (contents.length == 0) {
        return @"";
    }
    NSArray<NSString *> *lines = [contents componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    if (lines.count <= maxLines) {
        return contents;
    }
    NSArray<NSString *> *tail = [lines subarrayWithRange:NSMakeRange(lines.count - maxLines, maxLines)];
    return [tail componentsJoinedByString:@"\n"];
}

NSUInteger ASALogClearAll(void) {
    __block NSUInteger removed = 0;
    dispatch_sync(ASALogQueue(), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = ASALogDirectory();
        NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:dir error:nil];
        for (NSString *file in files) {
            if (![file hasSuffix:@".log"] && ![file hasSuffix:@".log.old"]) {
                continue;
            }
            NSString *full = [dir stringByAppendingPathComponent:file];
            if ([fm removeItemAtPath:full error:nil]) {
                removed++;
            }
        }
    });
    return removed;
}
