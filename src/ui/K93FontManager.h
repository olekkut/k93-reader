#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>

@class K93CustomFontRecord;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const K93FontFamilyLiterata;
FOUNDATION_EXPORT NSString * const K93FontFamilyAtkinson;
FOUNDATION_EXPORT NSString * const K93FontFamilyFallbackSerif;
FOUNDATION_EXPORT NSString * const K93FontFamilyCyrillicFallback;

/* Posted on main queue when custom sideloaded fonts are added or removed. */
FOUNDATION_EXPORT NSString * const K93CustomFontsDidChangeNotification;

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
 * Runtime-verified ordered list of reading font families:
 * Bundled (Literata, Atkinson Hyperlegible Next) + installed Custom families +
 * System families (Iowan Old Style, Georgia, Palatino, Verdana, optional Charter/Athelas/Seravek).
 * Listing custom families does NOT register them into CoreText.
 */
+ (NSArray<NSString *> *)availableFontFamilies;

/* Categorized family listings for UI pickers and Control Center. */
+ (NSArray<NSString *> *)bundledFontFamilies;
+ (NSArray<NSString *> *)customFontFamilies;
+ (NSArray<NSString *> *)systemFontFamilies;
+ (BOOL)isCustomFontFamily:(nullable NSString *)family;

/* Normalizes legacy/alias names (e.g. "Atkinson Hyperlegible" -> "Atkinson Hyperlegible Next"). */
+ (NSString *)normalizedFontFamily:(nullable NSString *)family;

/* Concise UI label for compact font picker controls. */
+ (NSString *)displayNameForFontFamily:(NSString *)family;

/* Returns YES when the family needs the Verdana Cyrillic cascade fallback (Atkinson Hyperlegible). */
+ (BOOL)fontFamilyUsesCyrillicFallback:(nullable NSString *)family;

#pragma mark - Lazy Custom Font Sideloading Pipeline (v0.6.0)

/* Directory storing sideloaded static TTF/OTF fonts (default: /var/mobile/Documents/K93Reader/.fonts). */
+ (NSString *)customFontsDirectory;
+ (void)setCustomFontsDirectory:(nullable NSString *)directoryPath;

/*
 * Registers activeFamily at launch ONLY if it is an installed custom family.
 * Registers ZERO custom fonts otherwise.
 */
+ (void)registerActiveCustomFontIfNeeded:(nullable NSString *)activeFamily;

/*
 * Lazily activates a custom font family via CTFontManagerRegisterFontsForURL
 * (kCTFontManagerScopeProcess) and unregisters any previously registered custom family.
 * Passing a non-custom family or nil unregisters all currently registered custom families.
 */
+ (BOOL)activateCustomFontFamily:(nullable NSString *)family
                           error:(NSError * _Nullable * _Nullable)error;

/* Low-level single-URL registration / unregistration (always URL-based, NEVER RegisterGraphicsFont). */
+ (BOOL)registerCustomFontAtURL:(NSURL *)url
                          error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)unregisterCustomFontAtURL:(NSURL *)url
                            error:(NSError * _Nullable * _Nullable)error;

/* Unregisters any registered custom font URLs not belonging to activeCustomFontFamily (Tier 3 safe). */
+ (NSUInteger)unregisterNonActiveCustomFonts;
+ (NSUInteger)unregisterAllCustomFonts;

+ (nullable NSString *)activeCustomFontFamily;
+ (NSArray<NSURL *> *)registeredCustomFontURLs;

/*
 * Validates a staged font file with K93SFNTValidator, copies it into .fonts/,
 * and persists metadata in SQLite custom_fonts. Does NOT eagerly register the font.
 */
+ (nullable K93CustomFontRecord *)installCustomFontFromPath:(NSString *)stagedFilePath
                                           originalFilename:(nullable NSString *)originalFilename
                                                      error:(NSError * _Nullable * _Nullable)error;

/* Unregisters (if loaded), deletes from .fonts/, and removes SQLite custom_fonts row. */
+ (BOOL)deleteCustomFontWithId:(int64_t)fontId
                         error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)deleteCustomFontWithPostScriptName:(NSString *)postscriptName
                                     error:(NSError * _Nullable * _Nullable)error;

/* Returns all persisted custom font records from SQLite custom_fonts (for K93Center /api/fonts). */
+ (NSArray<K93CustomFontRecord *> *)installedCustomFontRecords;

/* Invalidates cached family lists after DB changes. */
+ (void)invalidateCustomFontCache;

#pragma mark - Font Creation & Caching

/*
 * Creates a retained CTFontRef for the requested family, size, and bold/italic traits.
 * Caller MUST CFRelease() the returned CTFontRef.
 * Lazily activates custom font families on demand and unregisters prior custom families on switch.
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
 * Does NOT eagerly register inactive custom fonts (safe for UI picker previews).
 */
+ (UIFont *)uiFontForFamily:(nullable NSString *)family
                       size:(CGFloat)size
                       bold:(BOOL)bold
                     italic:(BOOL)italic;

/* Clears bounded in-memory CTFontRef / UIFont caches (safe to call on memory warnings). */
+ (void)clearFontCache;

@end

NS_ASSUME_NONNULL_END
