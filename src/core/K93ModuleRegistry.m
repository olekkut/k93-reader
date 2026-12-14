#import "K93ModuleRegistry.h"

NSString *const K93ModuleRegistryDidChangeNotification = @"K93ModuleRegistryDidChangeNotification";
NSString *const K93ModuleRegistryChangedModuleIdKey    = @"moduleId";

NSString *const K93ModuleIdPDF           = @"pdf";
NSString *const K93ModuleIdDjVu          = @"djvu";
NSString *const K93ModuleIdEPUB          = @"epub";
NSString *const K93ModuleIdFB2           = @"fb2";
NSString *const K93ModuleIdMOBI          = @"mobi";
NSString *const K93ModuleIdRTF           = @"rtf";
NSString *const K93ModuleIdHTML          = @"html";
NSString *const K93ModuleIdDOCX          = @"docx";
NSString *const K93ModuleIdCBZ           = @"cbz";
NSString *const K93ModuleIdMarkdownTxt   = @"markdown_txt";
NSString *const K93ModuleIdAudiobook     = @"audiobook";

NSString *const K93ModuleIdDictionary    = @"dictionary";
NSString *const K93ModuleIdOPDS          = @"opds";
NSString *const K93ModuleIdKoSync        = @"kosync";
NSString *const K93ModuleIdControlCenter = @"control_center";

static NSString *const K93ModuleDefaultsPrefix = @"K93ModuleEnabled_";

@implementation K93ModuleDescriptor

- (instancetype)initWithModuleId:(NSString *)moduleId
                     displayName:(NSString *)displayName
                         summary:(NSString *)summary
                        category:(K93ModuleCategory)category
                  fileExtensions:(NSArray<NSString *> *)fileExtensions
                  defaultEnabled:(BOOL)defaultEnabled {
    self = [super init];
    if (!self) return nil;
    _moduleId = [moduleId copy];
    _displayName = [displayName copy];
    _summary = [summary copy];
    _category = category;
    _fileExtensions = [fileExtensions copy] ?: @[];
    _defaultEnabled = defaultEnabled;
    _enabled = defaultEnabled;
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93ModuleDescriptor *copy = [[[self class] allocWithZone:zone]
                                 initWithModuleId:self.moduleId
                                      displayName:self.displayName
                                          summary:self.summary
                                         category:self.category
                                   fileExtensions:self.fileExtensions
                                   defaultEnabled:self.defaultEnabled];
    copy.enabled = self.enabled;
    return copy;
}

- (NSDictionary<NSString *, id> *)toDictionary {
    return @{
        @"id": self.moduleId ?: @"",
        @"name": self.displayName ?: @"",
        @"summary": self.summary ?: @"",
        @"category": (self.category == K93ModuleCategoryFormat) ? @"format" : @"feature",
        @"extensions": self.fileExtensions ?: @[],
        @"defaultEnabled": @(self.defaultEnabled),
        @"enabled": @(self.enabled)
    };
}

@end

@interface K93ModuleRegistry ()
@property (nonatomic, strong) NSUserDefaults *defaults;
@property (nonatomic, strong) NSArray<K93ModuleDescriptor *> *orderedDescriptors;
@property (nonatomic, strong) NSDictionary<NSString *, K93ModuleDescriptor *> *descriptorsById;
@property (nonatomic, strong) NSDictionary<NSString *, NSString *> *extensionToModuleId;
@end

@implementation K93ModuleRegistry

+ (instancetype)sharedRegistry {
    static K93ModuleRegistry *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93ModuleRegistry alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
    });
    return shared;
}

- (instancetype)init {
    return [self initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
}

- (instancetype)initWithUserDefaults:(NSUserDefaults *)defaults {
    self = [super init];
    if (!self) return nil;

    _defaults = defaults ?: [NSUserDefaults standardUserDefaults];

    NSArray<K93ModuleDescriptor *> *list = @[
        /* Format modules */
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdEPUB
                                          displayName:@"EPUB"
                                              summary:@"Reflowable EPUB 2/3 books with covers and TOC"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"epub"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdPDF
                                          displayName:@"PDF"
                                              summary:@"Tiled CoreGraphics PDF reader with auto-crop"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"pdf"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdDjVu
                                          displayName:@"DjVu"
                                              summary:@"DjVuLibre scanned document renderer"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"djvu", @"djv"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdFB2
                                          displayName:@"FB2 / FB2.ZIP"
                                              summary:@"FictionBook 2 XML and zipped archives"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"fb2", @"fb2.zip"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdMOBI
                                          displayName:@"MOBI / AZW"
                                              summary:@"Mobipocket, PRC, and DRM-free AZW ebooks"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"mobi", @"prc", @"azw"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdRTF
                                          displayName:@"RTF"
                                              summary:@"Rich Text Format documents"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"rtf"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdHTML
                                          displayName:@"HTML"
                                              summary:@"HTML and HTM web documents"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"html", @"htm"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdDOCX
                                          displayName:@"DOCX"
                                              summary:@"OpenXML Word documents"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"docx"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdCBZ
                                          displayName:@"CBZ"
                                              summary:@"Comic book ZIP image archives"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"cbz"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdMarkdownTxt
                                          displayName:@"Markdown / Plain Text"
                                              summary:@"Markdown (.md) and plain text (.txt) files"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"md", @"markdown", @"txt", @"text"]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdAudiobook
                                          displayName:@"Audiobooks (M4B / MP3)"
                                              summary:@"Native chaptered M4B and MP3 audio player"
                                             category:K93ModuleCategoryFormat
                                       fileExtensions:@[@"m4b", @"mp3"]
                                       defaultEnabled:YES],

        /* Feature modules */
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdDictionary
                                          displayName:@"Dictionary Lookup"
                                              summary:@"Online definitions with offline SQLite cache"
                                             category:K93ModuleCategoryFeature
                                       fileExtensions:@[]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdOPDS
                                          displayName:@"OPDS Catalogs"
                                              summary:@"Browse and download from OPDS 1.2 feeds"
                                             category:K93ModuleCategoryFeature
                                       fileExtensions:@[]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdKoSync
                                          displayName:@"KOReader Sync"
                                              summary:@"Synchronize reading progress via kosync"
                                             category:K93ModuleCategoryFeature
                                       fileExtensions:@[]
                                       defaultEnabled:YES],
        [[K93ModuleDescriptor alloc] initWithModuleId:K93ModuleIdControlCenter
                                          displayName:@"Control Center (Wi-Fi)"
                                              summary:@"Browser management, upload, and backup server"
                                             category:K93ModuleCategoryFeature
                                       fileExtensions:@[]
                                       defaultEnabled:YES]
    ];

    NSMutableDictionary<NSString *, K93ModuleDescriptor *> *byId = [NSMutableDictionary dictionaryWithCapacity:list.count];
    NSMutableDictionary<NSString *, NSString *> *extMap = [NSMutableDictionary dictionary];

    for (K93ModuleDescriptor *desc in list) {
        NSString *key = [self defaultsKeyForModuleId:desc.moduleId];
        id stored = [_defaults objectForKey:key];
        if (stored != nil) {
            desc.enabled = [stored boolValue];
        } else {
            desc.enabled = desc.defaultEnabled;
        }
        byId[desc.moduleId] = desc;
        for (NSString *ext in desc.fileExtensions) {
            extMap[ext.lowercaseString] = desc.moduleId;
        }
    }

    _orderedDescriptors = list;
    _descriptorsById = [byId copy];
    _extensionToModuleId = [extMap copy];

    return self;
}

- (NSString *)defaultsKeyForModuleId:(NSString *)moduleId {
    return [K93ModuleDefaultsPrefix stringByAppendingString:moduleId ?: @""];
}

+ (NSString *)normalizedExtension:(NSString *)ext {
    if (ext.length == 0) return @"";
    NSString *lower = [ext stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    while ([lower hasPrefix:@"."]) {
        lower = [lower substringFromIndex:1];
    }
    return lower;
}

- (BOOL)isModuleEnabled:(NSString *)moduleId {
    if (moduleId.length == 0) return NO;
    @synchronized(self) {
        K93ModuleDescriptor *desc = self.descriptorsById[moduleId];
        return desc ? desc.enabled : NO;
    }
}

- (BOOL)setModule:(NSString *)moduleId enabled:(BOOL)enabled {
    if (moduleId.length == 0) return NO;
    BOOL changed = NO;
    @synchronized(self) {
        K93ModuleDescriptor *desc = self.descriptorsById[moduleId];
        if (!desc) return NO;
        if (desc.enabled != enabled) {
            desc.enabled = enabled;
            changed = YES;
        }
        [self.defaults setBool:enabled forKey:[self defaultsKeyForModuleId:moduleId]];
        [self.defaults synchronize];
    }
    if (changed) {
        NSDictionary *info = @{ K93ModuleRegistryChangedModuleIdKey: moduleId };
        if ([NSThread isMainThread]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:K93ModuleRegistryDidChangeNotification
                                                                object:self
                                                              userInfo:info];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:K93ModuleRegistryDidChangeNotification
                                                                    object:self
                                                                  userInfo:info];
            });
        }
    }
    return YES;
}

- (void)resetAllModulesToDefaults {
    BOOL anyChanged = NO;
    @synchronized(self) {
        for (K93ModuleDescriptor *desc in self.orderedDescriptors) {
            if (desc.enabled != desc.defaultEnabled) {
                desc.enabled = desc.defaultEnabled;
                anyChanged = YES;
            }
            [self.defaults setBool:desc.defaultEnabled forKey:[self defaultsKeyForModuleId:desc.moduleId]];
        }
        [self.defaults synchronize];
    }
    if (anyChanged) {
        if ([NSThread isMainThread]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:K93ModuleRegistryDidChangeNotification
                                                                object:self];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:K93ModuleRegistryDidChangeNotification
                                                                    object:self];
            });
        }
    }
}

- (nullable NSString *)moduleIdForFileExtension:(NSString *)ext {
    NSString *norm = [[self class] normalizedExtension:ext];
    if (norm.length == 0) return nil;
    return self.extensionToModuleId[norm];
}

- (BOOL)isFileExtensionEnabled:(NSString *)ext {
    NSString *moduleId = [self moduleIdForFileExtension:ext];
    if (!moduleId) return NO;
    return [self isModuleEnabled:moduleId];
}

- (BOOL)isFilePathEnabled:(NSString *)filePath {
    if (filePath.length == 0) return NO;
    NSString *lower = filePath.lowercaseString;
    if ([lower hasSuffix:@".fb2.zip"]) {
        return [self isModuleEnabled:K93ModuleIdFB2];
    }
    return [self isFileExtensionEnabled:filePath.pathExtension];
}

- (nullable NSString *)moduleIdForBookFormat:(K93BookFormat)format {
    switch (format) {
        case K93BookFormatEPUB: return K93ModuleIdEPUB;
        case K93BookFormatPDF:  return K93ModuleIdPDF;
        case K93BookFormatCBZ:  return K93ModuleIdCBZ;
        case K93BookFormatMD:
        case K93BookFormatTXT:  return K93ModuleIdMarkdownTxt;
        case K93BookFormatDjVu: return K93ModuleIdDjVu;
        case K93BookFormatFB2:  return K93ModuleIdFB2;
        case K93BookFormatMOBI: return K93ModuleIdMOBI;
        case K93BookFormatRTF:  return K93ModuleIdRTF;
        case K93BookFormatHTML: return K93ModuleIdHTML;
        case K93BookFormatDOCX: return K93ModuleIdDOCX;
        case K93BookFormatM4B:
        case K93BookFormatMP3:  return K93ModuleIdAudiobook;
        default:                return nil;
    }
}

- (BOOL)isBookFormatEnabled:(K93BookFormat)format {
    NSString *moduleId = [self moduleIdForBookFormat:format];
    if (!moduleId) return NO;
    return [self isModuleEnabled:moduleId];
}

- (NSSet<NSString *> *)enabledExtensions {
    NSMutableSet<NSString *> *exts = [NSMutableSet set];
    @synchronized(self) {
        for (K93ModuleDescriptor *desc in self.orderedDescriptors) {
            if (desc.category == K93ModuleCategoryFormat && desc.enabled) {
                [exts addObjectsFromArray:desc.fileExtensions];
            }
        }
    }
    return [exts copy];
}

- (NSArray<K93ModuleDescriptor *> *)formatModules {
    NSMutableArray<K93ModuleDescriptor *> *out = [NSMutableArray array];
    @synchronized(self) {
        for (K93ModuleDescriptor *desc in self.orderedDescriptors) {
            if (desc.category == K93ModuleCategoryFormat) {
                [out addObject:[desc copy]];
            }
        }
    }
    return out;
}

- (NSArray<K93ModuleDescriptor *> *)featureModules {
    NSMutableArray<K93ModuleDescriptor *> *out = [NSMutableArray array];
    @synchronized(self) {
        for (K93ModuleDescriptor *desc in self.orderedDescriptors) {
            if (desc.category == K93ModuleCategoryFeature) {
                [out addObject:[desc copy]];
            }
        }
    }
    return out;
}

- (NSArray<K93ModuleDescriptor *> *)allModules {
    NSMutableArray<K93ModuleDescriptor *> *out = [NSMutableArray arrayWithCapacity:self.orderedDescriptors.count];
    @synchronized(self) {
        for (K93ModuleDescriptor *desc in self.orderedDescriptors) {
            [out addObject:[desc copy]];
        }
    }
    return out;
}

- (nullable K93ModuleDescriptor *)moduleWithId:(NSString *)moduleId {
    if (moduleId.length == 0) return nil;
    @synchronized(self) {
        K93ModuleDescriptor *desc = self.descriptorsById[moduleId];
        return desc ? [desc copy] : nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)serializedModules {
    NSMutableArray<NSDictionary<NSString *, id> *> *arr = [NSMutableArray arrayWithCapacity:self.orderedDescriptors.count];
    @synchronized(self) {
        for (K93ModuleDescriptor *desc in self.orderedDescriptors) {
            [arr addObject:[desc toDictionary]];
        }
    }
    return arr;
}

- (NSDictionary<NSString *, id> *)serializedState {
    NSArray<NSDictionary<NSString *, id> *> *mods = [self serializedModules];
    NSArray<NSString *> *exts = [[self enabledExtensions].allObjects sortedArrayUsingSelector:@selector(compare:)];
    return @{
        @"modules": mods,
        @"enabledExtensions": exts
    };
}

- (BOOL)applyModuleStatesFromDictionary:(NSDictionary<NSString *, id> *)states {
    if (![states isKindOfClass:[NSDictionary class]]) return NO;
    BOOL updatedAny = NO;
    BOOL anyValid = NO;
    @synchronized(self) {
        for (NSString *moduleId in states) {
            K93ModuleDescriptor *desc = self.descriptorsById[moduleId];
            if (!desc) continue;
            id val = states[moduleId];
            if (![val respondsToSelector:@selector(boolValue)]) continue;
            anyValid = YES;
            BOOL en = [val boolValue];
            if (desc.enabled != en) {
                desc.enabled = en;
                updatedAny = YES;
            }
            [self.defaults setBool:en forKey:[self defaultsKeyForModuleId:moduleId]];
        }
        if (anyValid) {
            [self.defaults synchronize];
        }
    }
    if (updatedAny) {
        if ([NSThread isMainThread]) {
            [[NSNotificationCenter defaultCenter] postNotificationName:K93ModuleRegistryDidChangeNotification
                                                                object:self];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:K93ModuleRegistryDidChangeNotification
                                                                    object:self];
            });
        }
    }
    return anyValid;
}

@end
