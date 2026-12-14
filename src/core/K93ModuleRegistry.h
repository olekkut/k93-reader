#import <Foundation/Foundation.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const K93ModuleRegistryDidChangeNotification;
FOUNDATION_EXPORT NSString *const K93ModuleRegistryChangedModuleIdKey;

/* Format module identifiers */
FOUNDATION_EXPORT NSString *const K93ModuleIdPDF;
FOUNDATION_EXPORT NSString *const K93ModuleIdDjVu;
FOUNDATION_EXPORT NSString *const K93ModuleIdEPUB;
FOUNDATION_EXPORT NSString *const K93ModuleIdFB2;
FOUNDATION_EXPORT NSString *const K93ModuleIdMOBI;
FOUNDATION_EXPORT NSString *const K93ModuleIdRTF;
FOUNDATION_EXPORT NSString *const K93ModuleIdHTML;
FOUNDATION_EXPORT NSString *const K93ModuleIdDOCX;
FOUNDATION_EXPORT NSString *const K93ModuleIdCBZ;
FOUNDATION_EXPORT NSString *const K93ModuleIdMarkdownTxt;
FOUNDATION_EXPORT NSString *const K93ModuleIdAudiobook;

/* Feature module identifiers */
FOUNDATION_EXPORT NSString *const K93ModuleIdDictionary;
FOUNDATION_EXPORT NSString *const K93ModuleIdOPDS;
FOUNDATION_EXPORT NSString *const K93ModuleIdKoSync;
FOUNDATION_EXPORT NSString *const K93ModuleIdControlCenter;

typedef NS_ENUM(NSInteger, K93ModuleCategory) {
    K93ModuleCategoryFormat  = 0,
    K93ModuleCategoryFeature = 1
};

@protocol K93ModuleDescriptorProtocol <NSObject>
@property (nonatomic, copy, readonly) NSString *moduleId;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSString *summary;
@property (nonatomic, assign, readonly) K93ModuleCategory category;
@property (nonatomic, copy, readonly) NSArray<NSString *> *fileExtensions;
@property (nonatomic, assign, readonly) BOOL defaultEnabled;
@property (nonatomic, assign, readonly) BOOL enabled;
- (NSDictionary<NSString *, id> *)toDictionary;
@end

@interface K93ModuleDescriptor : NSObject <K93ModuleDescriptorProtocol, NSCopying>
@property (nonatomic, copy, readonly) NSString *moduleId;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSString *summary;
@property (nonatomic, assign, readonly) K93ModuleCategory category;
@property (nonatomic, copy, readonly) NSArray<NSString *> *fileExtensions;
@property (nonatomic, assign, readonly) BOOL defaultEnabled;
@property (nonatomic, assign) BOOL enabled;

- (instancetype)initWithModuleId:(NSString *)moduleId
                     displayName:(NSString *)displayName
                         summary:(NSString *)summary
                        category:(K93ModuleCategory)category
                  fileExtensions:(NSArray<NSString *> *)fileExtensions
                  defaultEnabled:(BOOL)defaultEnabled;

- (NSDictionary<NSString *, id> *)toDictionary;
@end

@interface K93ModuleRegistry : NSObject

+ (instancetype)sharedRegistry;
- (instancetype)initWithUserDefaults:(NSUserDefaults *)defaults;

- (BOOL)isModuleEnabled:(NSString *)moduleId;
- (BOOL)setModule:(NSString *)moduleId enabled:(BOOL)enabled;
- (void)resetAllModulesToDefaults;

- (BOOL)isFileExtensionEnabled:(NSString *)ext;
- (BOOL)isFilePathEnabled:(NSString *)filePath;
- (BOOL)isBookFormatEnabled:(K93BookFormat)format;

- (nullable NSString *)moduleIdForBookFormat:(K93BookFormat)format;
- (nullable NSString *)moduleIdForFileExtension:(NSString *)ext;

- (NSSet<NSString *> *)enabledExtensions;
- (NSArray<K93ModuleDescriptor *> *)formatModules;
- (NSArray<K93ModuleDescriptor *> *)featureModules;
- (NSArray<K93ModuleDescriptor *> *)allModules;
- (nullable K93ModuleDescriptor *)moduleWithId:(NSString *)moduleId;

/* JSON-safe serialization for Control Center API and backups */
- (NSArray<NSDictionary<NSString *, id> *> *)serializedModules;
- (NSDictionary<NSString *, id> *)serializedState;
- (BOOL)applyModuleStatesFromDictionary:(NSDictionary<NSString *, id> *)states;

@end

NS_ASSUME_NONNULL_END
