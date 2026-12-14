#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93FontFamilyLiterata;
FOUNDATION_EXPORT NSString * const K93FontFamilyAtkinson;
FOUNDATION_EXPORT NSString * const K93FontFamilyFallbackSerif;
FOUNDATION_EXPORT NSString * const K93FontFamilyCyrillicFallback;

/*
 * Applies the 6 calibrated 132 PPI 1x CoreText rendering flags before CTFrameDraw.
 * Font smoothing is enabled on light themes and disabled on dark themes to avoid
 * synthetic stem thickening on 132 PPI non-Retina IPS LCD panels.
 */
FOUNDATION_EXPORT void K93Configure132PPICoreTextContext(CGContextRef _Nullable ctx, BOOL isLightTheme);

/*
 * Snaps vertical line height to integer 1x physical pixels: round(fontSize * multiplier).
 * Example: K93SnappedLineHeight(19.0, 1.45) == 28.0.
 */
FOUNDATION_EXPORT CGFloat K93SnappedLineHeight(CGFloat fontSize, CGFloat multiplier);

@interface K93FontManager : NSObject

/*
 * Registers all bundled static OFL TTF fonts from the app bundle's "fonts/"
 * subdirectory via CTFontManagerRegisterFontsForURL with kCTFontManagerScopeProcess
 * (clean read-only mmap). Safe to call multiple times; treats already-registered
 * fonts cleanly. Returns the count of bundled TTF files successfully registered.
 */
+ (NSUInteger)registerBundledFonts;

/* Returns YES after at least one bundled TTF font has been registered in-process. */
+ (BOOL)areBundledFontsRegistered;

/* Exact bundled static TTF filenames expected inside K93Reader.app/fonts/. */
+ (NSArray<NSString *> *)bundledFontFilenames;

/* Default reading serif family ("Literata" when bundled/available, else "Georgia"). */
+ (NSString *)defaultFontFamily;

/*
 * Runtime-verified ordered list of reading font families inspected via [UIFont familyNames]:
 * Literata (default serif), Atkinson Hyperlegible Next, Iowan Old Style, Georgia,
 * Palatino, Verdana, and optional Charter / Athelas / Seravek (only if present on iOS 8).
 */
+ (NSArray<NSString *> *)availableFontFamilies;

/* Normalizes legacy/alias names (e.g. "Atkinson Hyperlegible" -> "Atkinson Hyperlegible Next"). */
+ (NSString *)normalizedFontFamily:(nullable NSString *)family;

/* Concise UI label for compact font picker controls. */
+ (NSString *)displayNameForFontFamily:(NSString *)family;

/* Returns YES when the family needs the Verdana Cyrillic cascade fallback (Atkinson Hyperlegible). */
+ (BOOL)fontFamilyUsesCyrillicFallback:(nullable NSString *)family;

/*
 * Creates a retained CTFontRef for the requested family, size, and bold/italic traits.
 * Caller MUST CFRelease() the returned CTFontRef.
 * When Atkinson Hyperlegible Next is selected, attaches kCTFontCascadeListAttribute
 * falling back to the style-matched Verdana face so Russian/Cyrillic text never breaks
 * or shifts line height.
 */
+ (CTFontRef)createCTFontForFamily:(nullable NSString *)family
                              size:(CGFloat)size
                              bold:(BOOL)bold
                            italic:(BOOL)italic CF_RETURNS_RETAINED;

/*
 * Creates a UIFont for the requested family, size, and bold/italic traits,
 * attaching UIFontDescriptorCascadeListAttribute -> Verdana when Atkinson is selected.
 */
+ (UIFont *)uiFontForFamily:(nullable NSString *)family
                       size:(CGFloat)size
                       bold:(BOOL)bold
                     italic:(BOOL)italic;

/* Clears bounded in-memory CTFontRef / UIFont caches (safe to call on memory warnings). */
+ (void)clearFontCache;

@end

NS_ASSUME_NONNULL_END
