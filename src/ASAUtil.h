#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Directory used for reports / logs inside the HOST app's sandbox.
NSString *ASADataDirectory(void);

/// Splits an Objective-C identifier into lowercase words on camelCase, acronym and
/// non-alphanumeric boundaries. Examples:
///   "DMKPinHeadView"  -> ["dmk", "pin", "head", "view"]
///   "SplashAdView"    -> ["splash", "ad", "view"]
///   "GDTAdView"       -> ["gdt", "ad", "view"]
NSArray<NSString *> *ASATokensForIdentifier(NSString *identifier);

/// Word-boundary aware keyword match. Avoids substring false positives such as
/// "DMKPinHeadView" matching "adview" or "ThreadManager" matching "admanager".
BOOL ASAIdentifierMatchesKeyword(NSString *identifier, NSString *keyword);

/// All configured keywords that match an identifier (empty array when none).
NSArray<NSString *> *ASAMatchedKeywordsForIdentifier(NSString *identifier, NSArray *keywords);

/// System chrome windows (keyboard, text effects, status bar...) that should never be
/// treated as an ad window.
BOOL ASAIsSystemChromeWindow(UIWindow *window);

/// YES for windows created by this analyzer (floating ball / picker overlay).
BOOL ASAIsOwnOverlayWindow(UIWindow *window);

/// Visibility check walking up the superview chain.
BOOL ASAViewIsVisible(UIView *view);

/// Text shown by this view (UILabel / UIButton titles / text / attributedText /
/// accessibilityLabel), trimmed to a short single line.
NSString *ASAExtractText(UIView *view);

/// Trims whitespace/newlines and truncates to maxLength characters.
NSString *ASATrimText(NSString *text, NSUInteger maxLength);

/// [x, y, w, h] relative to the window bounds (all values 0..1), rounded to 4 decimals.
NSArray<NSNumber *> *ASARelativeFrameArray(UIView *view, UIWindow *window);

/// [x, y, w, h] in screen points, rounded to 1 decimal.
NSArray<NSNumber *> *ASAWindowFrameArray(UIWindow *window);

/// Class names from view up to the window, joined by separator.
NSString *ASAClassChain(UIView *view, NSString *separator);

/// Nearest UIViewController class name owning this view (or empty string).
NSString *ASAVCClassForView(UIView *view);

/// ISO-8601 timestamp with fractional seconds.
NSString *ASAISO8601String(NSDate *date);

/// yyyyMMdd-HHmmss-SSS suitable for file names.
NSString *ASATimestampForFileName(NSDate *date);

/// YES when text looks like a countdown skip label ("跳过 3", "3s 后跳过", "广告5s").
BOOL ASATextLooksLikeCountdown(NSString *text);

/// First countdown number in text, or -1 when absent.
NSInteger ASACountdownValue(NSString *text);

#ifdef __cplusplus
}
#endif
