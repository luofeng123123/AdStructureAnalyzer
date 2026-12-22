#import <Foundation/Foundation.h>

@interface ASAConfig : NSObject

+ (instancetype)shared;

@property (nonatomic, copy, readonly) NSString *dataDir;
@property (nonatomic, copy, readonly) NSString *configPath;
@property (nonatomic, copy, readonly) NSString *reportsDir;
@property (nonatomic, copy, readonly) NSString *logsDir;
/// Auto-generated Loon / Quantumult X rule files (one sub directory under dataDir).
@property (nonatomic, copy, readonly) NSString *rulesDir;

- (void)loadIfNeeded;
- (void)saveConfig;

- (BOOL)boolForKey:(NSString *)key;
- (NSInteger)integerForKey:(NSString *)key;
- (double)doubleForKey:(NSString *)key;
- (NSString *)stringForKey:(NSString *)key;
- (NSArray *)arrayForKey:(NSString *)key;

/// Sets a value and writes config.json immediately.
- (void)setObject:(id)value forKey:(NSString *)key;

@end
