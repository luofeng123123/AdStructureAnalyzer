#import <UIKit/UIKit.h>
#import "ASAConfig.h"

@class ASAOverlay;

@protocol ASAOverlayDelegate <NSObject>
@optional
/// Menu: "立即分析当前广告结构（完整报告）"
- (void)overlayDidRequestFullAnalysis:(ASAOverlay *)overlay;
/// Menu: "分析 SDK 与网络请求（不含界面树）"
- (void)overlayDidRequestSDKNetworkAnalysis:(ASAOverlay *)overlay;
/// Menu: "分享最近报告"
- (void)overlayDidRequestShareLatestReport:(ASAOverlay *)overlay;
/// Menu: "生成广告域名规则并分享（Loon / 圈X）"
- (void)overlayDidRequestGenerateAdRules:(ASAOverlay *)overlay;
/// Picker mode: user tapped a screen point. The picker window is already closed and the
/// previous key window restored when this is called.
- (void)overlay:(ASAOverlay *)overlay didPickAtScreenPoint:(CGPoint)screenPoint;
/// Picker mode cancelled by the user.
- (void)overlayDidCancelPick:(ASAOverlay *)overlay;
@end

/// Floating ball + action menu + toast + read-only element picker + log viewer.
/// Every window created here is tagged / named so ASASnapshot ignores it (ASAIsOwnOverlayWindow).
@interface ASAOverlay : NSObject

@property (nonatomic, weak, readonly) id<ASAOverlayDelegate> delegate;
@property (nonatomic, readonly) BOOL isPicking;
@property (nonatomic, readonly) BOOL isMenuVisible;

- (instancetype)initWithConfig:(ASAConfig *)config delegate:(id<ASAOverlayDelegate>)delegate;

/// Builds the floating-ball window (main thread). Idempotent.
- (void)install;

/// Keeps the floating ball above the highest visible app window (below absurd UIKit levels).
- (void)ensureOnTop;

- (void)showToast:(NSString *)text;
- (void)showToast:(NSString *)text duration:(NSTimeInterval)seconds;

/// Read-only element picker overlay (window tag 0x41534102).
- (void)beginPicker;
- (void)cancelPicker;

/// Presents a share sheet for the given file paths from the ball window.
- (void)presentShareWithFilePaths:(NSArray<NSString *> *)paths;

@end
