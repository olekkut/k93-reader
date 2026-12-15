#import <UIKit/UIKit.h>
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * K93NoteEditorViewController
 * Apple-Books-style multi-line sticky note editor:
 * flat 1px bordered modal card tinted to the active highlight color,
 * zero drop shadow, zero blur, keyboard-aware multi-line UITextView,
 * quoted passage header, color swatches, Save / Remove Note / Cancel,
 * and tap-outside-to-dismiss via K93ModalDismissHelper.
 */
@interface K93NoteEditorViewController : UIViewController

@property (nonatomic, copy, nullable) void (^onSave)(NSString *noteText, NSInteger colorSlot);
@property (nonatomic, copy, nullable) void (^onRemoveNote)(void);
@property (nonatomic, copy, nullable) void (^onDeleteHighlight)(void);
@property (nonatomic, copy, nullable) void (^onCancel)(void);

@property (nonatomic, assign) BOOL allowDeleteHighlight;

- (instancetype)initWithQuote:(nullable NSString *)quote
                  initialNote:(nullable NSString *)initialNote
                    colorSlot:(NSInteger)colorSlot
                        theme:(K93Theme *)theme;

- (void)presentOverViewController:(UIViewController *)presenter;

@end

NS_ASSUME_NONNULL_END
