#import "ASAUtil.h"
#import <objc/runtime.h>
#import <math.h>

NSString *ASADataDirectory(void) {
    NSArray<NSURL *> *urls = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask];
    NSString *base = urls.firstObject.path;
    if (base.length == 0) {
        base = NSTemporaryDirectory();
    }
    return [base stringByAppendingPathComponent:@"AdStructureAnalyzer"];
}

static BOOL ASAIsAsciiDigit(unichar c) {
    return c >= '0' && c <= '9';
}

static BOOL ASAIsAsciiUpper(unichar c) {
    return c >= 'A' && c <= 'Z';
}

static BOOL ASAIsAsciiLower(unichar c) {
    return c >= 'a' && c <= 'z';
}

static BOOL ASAIsAsciiAlpha(unichar c) {
    return ASAIsAsciiUpper(c) || ASAIsAsciiLower(c);
}

NSArray<NSString *> *ASATokensForIdentifier(NSString *identifier) {
    if (![identifier isKindOfClass:[NSString class]] || identifier.length == 0) {
        return @[];
    }
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    NSUInteger length = identifier.length;
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = [identifier characterAtIndex:i];
        BOOL alnum = ASAIsAsciiAlpha(c) || ASAIsAsciiDigit(c);
        if (!alnum) {
            if (current.length > 0) {
                [tokens addObject:[current lowercaseString]];
                [current setString:@""];
            }
            continue;
        }
        if (ASAIsAsciiUpper(c) && current.length > 0) {
            unichar prev = [identifier characterAtIndex:i - 1];
            unichar next = (i + 1 < length) ? [identifier characterAtIndex:i + 1] : 0;
            BOOL prevLowerOrDigit = ASAIsAsciiLower(prev) || ASAIsAsciiDigit(prev);
            BOOL acronymBoundary = ASAIsAsciiUpper(prev) && next != 0 && ASAIsAsciiLower(next);
            if (prevLowerOrDigit || acronymBoundary) {
                [tokens addObject:[current lowercaseString]];
                [current setString:@""];
            }
        }
        if (c <= 0x7F) {
            [current appendFormat:@"%C", (unichar)(ASAIsAsciiUpper(c) ? (c + 32) : c)];
        }
    }
    if (current.length > 0) {
        [tokens addObject:[current copy]];
    }
    return [tokens copy];
}

BOOL ASAIdentifierMatchesKeyword(NSString *identifier, NSString *keyword) {
    if (![identifier isKindOfClass:[NSString class]] || identifier.length == 0) {
        return NO;
    }
    if (![keyword isKindOfClass:[NSString class]] || keyword.length == 0) {
        return NO;
    }
    NSArray<NSString *> *keywordTokens = ASATokensForIdentifier(keyword);
    if (keywordTokens.count == 0) {
        return NO;
    }
    NSString *keywordCompact = [keywordTokens componentsJoinedByString:@""];
    NSArray<NSString *> *tokens = ASATokensForIdentifier(identifier);
    NSUInteger count = tokens.count;
    if (count == 0 || keywordCompact.length == 0) {
        return NO;
    }
    for (NSUInteger i = 0; i < count; i++) {
        NSMutableString *joined = [NSMutableString string];
        for (NSUInteger len = 1; len <= 4 && i + len <= count; len++) {
            [joined appendString:tokens[i + len - 1]];
            if ([joined isEqualToString:keywordCompact]) {
                return YES;
            }
            if (len == 1 && keywordCompact.length >= 3 && [tokens[i] hasPrefix:keywordCompact]) {
                return YES;
            }
        }
    }
    return NO;
}

NSArray<NSString *> *ASAMatchedKeywordsForIdentifier(NSString *identifier, NSArray *keywords) {
    if (![identifier isKindOfClass:[NSString class]] || identifier.length == 0
        || ![keywords isKindOfClass:[NSArray class]] || keywords.count == 0) {
        return @[];
    }
    NSMutableArray<NSString *> *matched = [NSMutableArray array];
    for (id item in keywords) {
        if (![item isKindOfClass:[NSString class]]) {
            continue;
        }
        if (ASAIdentifierMatchesKeyword(identifier, (NSString *)item)) {
            [matched addObject:(NSString *)item];
        }
    }
    return [matched copy];
}

BOOL ASAIsSystemChromeWindow(UIWindow *window) {
    if (!window) {
        return NO;
    }
    NSString *name = NSStringFromClass([window class]) ?: @"";
    static NSArray<NSString *> *prefixes = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        prefixes = @[ @"UITextEffects", @"UIRemoteKeyboard", @"UIEditingOverlay",
                      @"UIInputWindowController", @"UISystemGestureGate", @"UIAutoFill",
                      @"UIStatusBar", @"UISceneUIWindow", @"UISystemInput" ];
    });
    for (NSString *prefix in prefixes) {
        if ([name hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

BOOL ASAIsOwnOverlayWindow(UIWindow *window) {
    if (!window) {
        return NO;
    }
    if (window.tag == 0x41534101 || window.tag == 0x41534102) {
        return YES;
    }
    NSString *name = NSStringFromClass([window class]) ?: @"";
    return [name hasPrefix:@"ASA"];
}

BOOL ASAViewIsVisible(UIView *view) {
    if (!view) {
        return NO;
    }
    UIView *cursor = view;
    while (cursor) {
        if (cursor.hidden || cursor.alpha < 0.02) {
            return NO;
        }
        cursor = cursor.superview;
    }
    return view.window != nil;
}

NSString *ASATrimText(NSString *text, NSUInteger maxLength) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        return @"";
    }
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return @"";
    }
    trimmed = [trimmed stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    trimmed = [trimmed stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    trimmed = [trimmed stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    if (maxLength > 0 && trimmed.length > maxLength) {
        return [[trimmed substringToIndex:maxLength] stringByAppendingString:@"…"];
    }
    return trimmed;
}

NSString *ASAExtractText(UIView *view) {
    if (!view) {
        return @"";
    }
    NSString *text = nil;
    @try {
        if ([view isKindOfClass:[UILabel class]]) {
            text = ((UILabel *)view).text;
        } else if ([view isKindOfClass:[UIButton class]]) {
            UIButton *button = (UIButton *)view;
            if (button.currentTitle.length > 0) {
                text = button.currentTitle;
            } else if (button.titleLabel.text.length > 0) {
                text = button.titleLabel.text;
            } else if (@available(iOS 15.0, *)) {
                if (button.configuration.title.length > 0) {
                    text = button.configuration.title;
                }
            }
            if (text.length == 0) {
                text = button.accessibilityLabel;
            }
        } else if ([view isKindOfClass:[UITextView class]]) {
            text = ((UITextView *)view).text;
        } else if ([view isKindOfClass:[UITextField class]]) {
            UITextField *field = (UITextField *)view;
            text = field.text.length > 0 ? field.text : field.placeholder;
        } else {
            if ([view respondsToSelector:@selector(attributedText)]) {
                id attributed = [view valueForKey:@"attributedText"];
                if ([attributed isKindOfClass:[NSAttributedString class]]) {
                    text = [(NSAttributedString *)attributed string];
                }
            }
            if (text.length == 0 && [view respondsToSelector:@selector(text)]) {
                id raw = [view valueForKey:@"text"];
                if ([raw isKindOfClass:[NSString class]]) {
                    text = (NSString *)raw;
                }
            }
            if (text.length == 0) {
                text = view.accessibilityLabel;
            }
        }
    } @catch (NSException *exception) {
        text = nil;
    }
    return ASATrimText(text ?: @"", 100);
}

static NSNumber *ASARoundedNumber(double value, double factor) {
    if (isnan(value) || isinf(value)) {
        return @0;
    }
    return @(round(value * factor) / factor);
}

NSArray<NSNumber *> *ASARelativeFrameArray(UIView *view, UIWindow *window) {
    if (!view || !window) {
        return @[ @0, @0, @0, @0 ];
    }
    CGRect rect = CGRectZero;
    @try {
        rect = [view convertRect:view.bounds toView:window];
    } @catch (NSException *exception) {
        rect = view.frame;
    }
    CGFloat width = window.bounds.size.width;
    CGFloat height = window.bounds.size.height;
    if (width <= 0.0 || height <= 0.0) {
        return @[ @0, @0, @0, @0 ];
    }
    return @[
        ASARoundedNumber(rect.origin.x / width, 10000.0),
        ASARoundedNumber(rect.origin.y / height, 10000.0),
        ASARoundedNumber(rect.size.width / width, 10000.0),
        ASARoundedNumber(rect.size.height / height, 10000.0)
    ];
}

NSArray<NSNumber *> *ASAWindowFrameArray(UIWindow *window) {
    if (!window) {
        return @[ @0, @0, @0, @0 ];
    }
    CGRect rect = CGRectZero;
    @try {
        rect = [window convertRect:window.bounds toWindow:nil];
    } @catch (NSException *exception) {
        rect = window.frame;
    }
    return @[
        ASARoundedNumber(rect.origin.x, 10.0),
        ASARoundedNumber(rect.origin.y, 10.0),
        ASARoundedNumber(rect.size.width, 10.0),
        ASARoundedNumber(rect.size.height, 10.0)
    ];
}

NSString *ASAClassChain(UIView *view, NSString *separator) {
    if (!view) {
        return @"";
    }
    NSString *sep = separator ?: @"<-";
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    UIView *cursor = view;
    NSUInteger guard = 0;
    while (cursor && guard < 48) {
        NSString *name = NSStringFromClass([cursor class]) ?: @"?";
        [names addObject:name];
        if ([cursor isKindOfClass:[UIWindow class]]) {
            break;
        }
        cursor = cursor.superview;
        guard++;
    }
    return [names componentsJoinedByString:sep];
}

NSString *ASAVCClassForView(UIView *view) {
    if (!view) {
        return @"";
    }
    UIResponder *responder = view.nextResponder;
    NSUInteger guard = 0;
    while (responder && guard < 64) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            return NSStringFromClass([responder class]) ?: @"";
        }
        responder = responder.nextResponder;
        guard++;
    }
    return @"";
}

NSString *ASAISO8601String(NSDate *date) {
    NSDate *target = date ?: [NSDate date];
    @try {
        static NSISO8601DateFormatter *formatter = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            formatter = [[NSISO8601DateFormatter alloc] init];
            formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        });
        return [formatter stringFromDate:target];
    } @catch (NSException *exception) {
        return [target description];
    }
}

NSString *ASATimestampForFileName(NSDate *date) {
    NSDate *target = date ?: [NSDate date];
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyyMMdd-HHmmss-SSS";
    });
    @synchronized (formatter) {
        return [formatter stringFromDate:target];
    }
}

BOOL ASATextLooksLikeCountdown(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0 || text.length > 64) {
        return NO;
    }
    static NSArray<NSRegularExpression *> *patterns = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSString *> *raw = @[
            @"(?:跳过|关闭|skip|close)[^a-z0-9]{0,4}\\d",
            @"\\d{1,2}\\s*(?:s|秒)\\s*(?:后)?\\s*(?:跳过|关闭|skip|close)",
            @"(?:广告|广告中)\\s*\\d{1,2}\\s*(?:s|秒)",
            @"^\\d{1,2}\\s*(?:s|秒)$"
        ];
        NSMutableArray *list = [NSMutableArray array];
        for (NSString *pattern in raw) {
            NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                                   options:NSRegularExpressionCaseInsensitive
                                                                                     error:nil];
            if (regex) {
                [list addObject:regex];
            }
        }
        patterns = [list copy];
    });
    NSRange full = NSMakeRange(0, text.length);
    for (NSRegularExpression *regex in patterns) {
        if ([regex firstMatchInString:text options:0 range:full]) {
            return YES;
        }
    }
    return NO;
}

NSInteger ASACountdownValue(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        return -1;
    }
    static NSRegularExpression *numberRegex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        numberRegex = [NSRegularExpression regularExpressionWithPattern:@"\\d{1,2}" options:0 error:nil];
    });
    if (!numberRegex) {
        return -1;
    }
    NSTextCheckingResult *match = [numberRegex firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!match) {
        return -1;
    }
    return [[text substringWithRange:match.range] integerValue];
}
