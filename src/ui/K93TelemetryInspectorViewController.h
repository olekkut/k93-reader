/*
 * K93TelemetryInspectorViewController.h
 * Interface bridge to K93ApplianceKit v2.0.0's K93TelemetryInspectorViewController.o
 * (in libK93KitBase.a), binding against K93Reader's ABI-aligned K93Theme.h.
 */

#import <UIKit/UIKit.h>
#import "K93Theme.h"
#import "runtime/K93TelemetryRecorder.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93TelemetryFilterMode) {
    K93TelemetryFilterModeAll        = 0,
    K93TelemetryFilterModeWarningsUp = 1,
    K93TelemetryFilterModeErrorsOnly = 2,
    K93TelemetryFilterModePerf       = 3,
    K93TelemetryFilterModeNetwork    = 4
};

@interface K93TelemetryInspectorViewController : UIViewController

@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, strong) K93TelemetryRecorder *recorder;
@property (nonatomic, assign) CGFloat topContentInset;

@property (nonatomic, assign) K93TelemetryFilterMode filterMode;
@property (nonatomic, assign) BOOL errorsOnly;
@property (nonatomic, assign) BOOL liveAutoRefresh;
@property (nonatomic, copy, nullable) NSString *searchText;
@property (nonatomic, copy, nullable) NSString *lanEndpointHint;
@property (nonatomic, copy, nullable) void (^onExportedBundle)(NSString * _Nullable bundlePath, NSError * _Nullable error);

@property (nonatomic, strong, readonly) UITableView *tableView;

- (instancetype)initWithRecorder:(nullable K93TelemetryRecorder *)recorder
                           theme:(nullable K93Theme *)theme;
- (instancetype)initWithTheme:(nullable K93Theme *)theme;

- (void)refreshTelemetry;
- (void)applyTheme:(K93Theme *)theme;

- (nullable NSString *)triggerExportBundle;

@end

NS_ASSUME_NONNULL_END
