#import "K93OPDSClient.h"
#import "K93MultipartParser.h"
#import "K93SecretKeyHelper.h"
#import "../core/K93ModuleRegistry.h"
#import "../core/K93ReaderTelemetry.h"
#import <QuartzCore/QuartzCore.h>

NSString * const K93OPDSErrorDomain = @"org.olekkut.k93reader.opds";
NSString * const K93OPDSUserAgentString = @"K93Reader/1.1 (iPad2; OPDS/1.2)";

static NSString * const kK93OPDSCatalogsKey = @"K93OPDSSavedCatalogs";
static NSString * const kK93OPDSCatalogsVersionKey = @"K93OPDSCatalogsVersion";
static const NSInteger kK93OPDSCatalogsCurrentVersion = 3;
static NSString * const kK93OPDSSecretService = @K93_SECRET_SVC_OPDS;

static NSString *k93_nsstr_or_empty(const char *s) {
    if (!s || s[0] == '\0') return @"";
    return [NSString stringWithUTF8String:s] ?: @"";
}

static NSString * _Nullable k93_nsstr_or_nil(const char *s) {
    if (!s || s[0] == '\0') return nil;
    return [NSString stringWithUTF8String:s];
}

#pragma mark - K93OPDSLink

@interface K93OPDSLink ()
@property (nonatomic, assign) BOOL explicitAcquisition;
@property (nonatomic, assign) BOOL explicitNavigation;
@end

@implementation K93OPDSLink

- (BOOL)isAcquisition {
    if (self.explicitAcquisition) return YES;
    NSString *r = self.rel.lowercaseString ?: @"";
    NSString *m = self.mimeType.lowercaseString ?: @"";
    if ([r rangeOfString:@"acquisition"].location != NSNotFound) {
        return YES;
    }
    if ([r isEqualToString:@"enclosure"]) {
        if ([m rangeOfString:@"epub"].location != NSNotFound ||
            [m rangeOfString:@"pdf"].location != NSNotFound ||
            [m rangeOfString:@"audio/"].location != NSNotFound ||
            [m rangeOfString:@"zip"].location != NSNotFound) {
            return YES;
        }
    }
    return ([m rangeOfString:@"epub"].location != NSNotFound ||
            [m isEqualToString:@"application/pdf"] ||
            [m rangeOfString:@"comicbook+zip"].location != NSNotFound ||
            [m rangeOfString:@"cbz"].location != NSNotFound ||
            [m rangeOfString:@"fictionbook"].location != NSNotFound ||
            [m rangeOfString:@"x-mobipocket"].location != NSNotFound ||
            [m rangeOfString:@"djvu"].location != NSNotFound ||
            [m rangeOfString:@"audio/mpeg"].location != NSNotFound ||
            [m rangeOfString:@"audio/mp4"].location != NSNotFound ||
            [m rangeOfString:@"audio/x-m4b"].location != NSNotFound);
}

- (BOOL)isNavigation {
    if (self.explicitNavigation) return YES;
    if (self.isAcquisition) return NO;
    NSString *m = self.mimeType.lowercaseString ?: @"";
    NSString *r = self.rel.lowercaseString ?: @"";
    if ([r isEqualToString:@"self"] || [r isEqualToString:@"start"] ||
        [r isEqualToString:@"search"] || [r isEqualToString:@"next"] ||
        [r isEqualToString:@"previous"]) {
        return NO;
    }
    if ([m rangeOfString:@"application/atom+xml"].location != NSNotFound ||
        [m rangeOfString:@"application/opds+json"].location != NSNotFound ||
        [r isEqualToString:@"subsection"] ||
        [r rangeOfString:@"opds-spec.org/sort"].location != NSNotFound ||
        [r rangeOfString:@"opds-spec.org/crawlable"].location != NSNotFound ||
        [r rangeOfString:@"opds-spec.org/featured"].location != NSNotFound) {
        return YES;
    }
    return NO;
}

static NSString *k93_opds_safe_extension(NSString * _Nullable rawExt) {
    static NSSet<NSString *> *kAllowedExts = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        kAllowedExts = [NSSet setWithArray:@[
            @"epub", @"pdf", @"djvu", @"fb2", @"mobi", @"prc", @"azw", @"azw3",
            @"cbz", @"docx", @"rtf", @"txt", @"md", @"html", @"htm",
            @"mp3", @"m4b", @"m4a", @"zip"
        ]];
    });
    NSString *clean = [[rawExt stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if ([clean hasPrefix:@"."]) clean = [clean substringFromIndex:1];
    if (clean.length > 0 && [kAllowedExts containsObject:clean]) {
        return clean;
    }
    return @"epub";
}

static BOOL k93_opds_same_origin(NSURL * _Nullable a, NSURL * _Nullable b) {
    if (!a || !b) return NO;
    NSString *sa = a.scheme.lowercaseString;
    NSString *sb = b.scheme.lowercaseString;
    NSString *ha = a.host.lowercaseString;
    NSString *hb = b.host.lowercaseString;
    if (sa.length == 0 || ha.length == 0) return NO;
    if (![sa isEqualToString:sb] || ![ha isEqualToString:hb]) return NO;
    NSInteger pa = a.port ? [a.port integerValue] : ([sa isEqualToString:@"https"] ? 443 : 80);
    NSInteger pb = b.port ? [b.port integerValue] : ([sb isEqualToString:@"https"] ? 443 : 80);
    return (pa == pb);
}

- (NSString *)suggestedExtension {
    NSString *badge = self.formatBadge.lowercaseString;
    if (badge.length > 0 && badge.length <= 6 && ![badge isEqualToString:@"book"]) {
        NSString *safeBadge = k93_opds_safe_extension(badge);
        if ([safeBadge isEqualToString:badge]) {
            return safeBadge;
        }
    }
    NSString *m = self.mimeType.lowercaseString ?: @"";
    if ([m rangeOfString:@"epub"].location != NSNotFound) return @"epub";
    if ([m rangeOfString:@"pdf"].location != NSNotFound) return @"pdf";
    if ([m rangeOfString:@"comicbook+zip"].location != NSNotFound ||
        [m rangeOfString:@"cbz"].location != NSNotFound) return @"cbz";
    if ([m rangeOfString:@"fictionbook"].location != NSNotFound) return @"fb2";
    if ([m rangeOfString:@"x-mobipocket"].location != NSNotFound) return @"mobi";
    if ([m rangeOfString:@"djvu"].location != NSNotFound) return @"djvu";
    if ([m rangeOfString:@"rtf"].location != NSNotFound) return @"rtf";
    if ([m rangeOfString:@"wordprocessingml"].location != NSNotFound) return @"docx";
    if ([m rangeOfString:@"markdown"].location != NSNotFound) return @"md";
    if ([m isEqualToString:@"text/plain"]) return @"txt";
    if ([m isEqualToString:@"text/html"]) return @"html";
    if ([m isEqualToString:@"audio/mpeg"]) return @"mp3";
    if ([m isEqualToString:@"audio/mp4"] || [m isEqualToString:@"audio/x-m4b"]) return @"m4b";
    if ([m isEqualToString:@"application/zip"]) return @"zip";

    NSURL *u = [NSURL URLWithString:self.href ?: @""];
    NSString *ext = u.pathExtension.lowercaseString;
    if (ext.length > 0 && ext.length <= 8) {
        return k93_opds_safe_extension(ext);
    }
    return @"epub";
}

@end

#pragma mark - K93OPDSEntry

@implementation K93OPDSEntry

- (instancetype)init {
    self = [super init];
    if (self) {
        _title = @"";
        _author = @"";
        _summary = @"";
        _formatBadge = @"";
        _links = @[];
    }
    return self;
}

- (NSArray<K93OPDSLink *> *)acquisitionLinks {
    NSMutableArray<K93OPDSLink *> *res = [NSMutableArray array];
    for (K93OPDSLink *lk in self.links) {
        if (lk.isAcquisition && lk.href.length > 0) {
            [res addObject:lk];
        }
    }
    if (res.count == 0 && !self.isNavigation && self.downloadURL.length > 0) {
        K93OPDSLink *synth = [[K93OPDSLink alloc] init];
        synth.href = self.downloadURL;
        synth.rel = @"http://opds-spec.org/acquisition";
        synth.formatBadge = self.formatBadge.length > 0 ? self.formatBadge : @"EPUB";
        synth.explicitAcquisition = YES;
        [res addObject:synth];
    }
    return res;
}

- (NSArray<NSString *> *)allFormatBadges {
    NSMutableArray<NSString *> *badges = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (K93OPDSLink *lk in [self acquisitionLinks]) {
        NSString *b = (lk.formatBadge.length > 0 ? lk.formatBadge : lk.suggestedExtension).uppercaseString;
        if (b.length > 0 && ![seen containsObject:b]) {
            [seen addObject:b];
            [badges addObject:b];
        }
    }
    if (badges.count == 0 && self.formatBadge.length > 0) {
        [badges addObject:self.formatBadge.uppercaseString];
    }
    return badges;
}

- (nullable K93OPDSLink *)primaryAcquisitionLink {
    if (self.downloadURL.length > 0) {
        for (K93OPDSLink *lk in self.links) {
            if (lk.isAcquisition && [lk.href isEqualToString:self.downloadURL]) {
                return lk;
            }
        }
    }
    K93OPDSLink *fallback = nil;
    for (K93OPDSLink *link in self.links) {
        if (!link.isAcquisition) continue;
        NSString *ext = link.suggestedExtension;
        if ([ext isEqualToString:@"epub"]) return link;
        if (!fallback ||
            [ext isEqualToString:@"pdf"] ||
            [ext isEqualToString:@"djvu"] ||
            [ext isEqualToString:@"fb2"] ||
            [ext isEqualToString:@"mobi"] ||
            [ext isEqualToString:@"cbz"] ||
            [ext isEqualToString:@"m4b"] ||
            [ext isEqualToString:@"mp3"]) {
            fallback = link;
        }
    }
    if (!fallback && !self.isNavigation && self.downloadURL.length > 0) {
        K93OPDSLink *synth = [[K93OPDSLink alloc] init];
        synth.href = self.downloadURL;
        synth.rel = @"http://opds-spec.org/acquisition";
        synth.formatBadge = self.formatBadge.length > 0 ? self.formatBadge : @"EPUB";
        synth.explicitAcquisition = YES;
        return synth;
    }
    return fallback;
}

- (nullable K93OPDSLink *)primaryNavigationLink {
    for (K93OPDSLink *link in self.links) {
        if (link.isNavigation) return link;
    }
    if (self.isNavigation && self.navigationURL.length > 0) {
        K93OPDSLink *synth = [[K93OPDSLink alloc] init];
        synth.href = self.navigationURL;
        synth.rel = @"subsection";
        synth.explicitNavigation = YES;
        return synth;
    }
    return nil;
}

@end

#pragma mark - K93OPDSFeed

@implementation K93OPDSFeed

- (instancetype)init {
    self = [super init];
    if (self) {
        _title = @"";
        _baseURL = @"";
        _entries = @[];
        _totalResults = -1;
    }
    return self;
}

@end

#pragma mark - K93OPDSCatalog

@interface K93OPDSCatalog ()
@property (nonatomic, assign) BOOL hasUnresolvedStoredSecret;
@property (nonatomic, copy, nullable) NSString *unresolvedSecretAccount;
@end

@implementation K93OPDSCatalog

- (instancetype)init {
    self = [super init];
    if (self) {
        _name = @"";
        _subtitle = @"";
        _urlString = @"";
        _badgeText = @"OPDS";
        _accentColorRGB = 0x2962A8;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93OPDSCatalog *c = [[K93OPDSCatalog allocWithZone:zone] init];
    c.name = self.name;
    c.subtitle = self.subtitle;
    c.urlString = self.urlString;
    c.searchTemplateURL = self.searchTemplateURL;
    c.badgeText = self.badgeText;
    c.category = self.category;
    c.alsoInPublicDomain = self.alsoInPublicDomain;
    c.formatHint = self.formatHint;
    c.accentColorRGB = self.accentColorRGB;
    c.languageCode = self.languageCode;
    c.isCustom = self.isCustom;
    c.customFeedId = self.customFeedId;
    c.username = self.username;
    c.password = self.password;
    c.requiresAuth = self.requiresAuth;
    c.hasUnresolvedStoredSecret = self.hasUnresolvedStoredSecret;
    c.unresolvedSecretAccount = self.unresolvedSecretAccount;
    return c;
}

- (BOOL)hasCredentials {
    return (self.username.length > 0 || self.password.length > 0);
}

- (NSDictionary<NSString *, id> *)toDictionaryIncludePassword:(BOOL)includePassword {
    NSMutableDictionary<NSString *, id> *d = [NSMutableDictionary dictionary];
    d[@"name"] = self.name ?: @"Catalog";
    d[@"url"] = self.urlString ?: @"";
    d[@"username"] = self.username ?: @"";
    if (includePassword) {
        d[@"password"] = self.password ?: @"";
    } else {
        d[@"hasPassword"] = @(self.password.length > 0);
    }
    d[@"requiresAuth"] = @(self.requiresAuth);
    return d;
}

@end

#pragma mark - K93OPDSClient

@interface K93OPDSClient ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *openSearchCache;
@property (nonatomic, strong) K93SecretStore *secretStore;
@property (nonatomic, strong) NSUserDefaults *userDefaults;
@end

@implementation K93OPDSClient

+ (instancetype)sharedClient {
    static K93OPDSClient *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93OPDSClient alloc] initWithSecretStore:[K93SecretStore sharedStore]
                                               userDefaults:[NSUserDefaults standardUserDefaults]];
    });
    return shared;
}

- (instancetype)init {
    return [self initWithSecretStore:[K93SecretStore sharedStore]
                        userDefaults:[NSUserDefaults standardUserDefaults]];
}

- (instancetype)initWithSecretStore:(nullable K93SecretStore *)secretStore
                       userDefaults:(nullable NSUserDefaults *)userDefaults {
    self = [super init];
    if (self) {
        _openSearchCache = [NSMutableDictionary dictionary];
        _secretStore = secretStore ?: [K93SecretStore sharedStore];
        _userDefaults = userDefaults ?: [NSUserDefaults standardUserDefaults];
    }
    return self;
}

+ (NSString *)secretAccountForCatalogURL:(NSString *)urlString {
    if (urlString.length == 0) return @"";
    char buf[512];
    if (k93_secret_opds_account_key(urlString.UTF8String, buf, sizeof(buf)) == 0) {
        return [NSString stringWithUTF8String:buf] ?: @"";
    }
    NSString *trimmed = [[urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    return [NSString stringWithFormat:@"opds:%@", trimmed ?: @""];
}

+ (K93OPDSCatalog *)catalogWithName:(NSString *)name
                           subtitle:(NSString *)subtitle
                          urlString:(NSString *)urlString
                        searchTmpl:(nullable NSString *)searchTmpl
                           category:(K93DiscoverCategory)category
                 alsoInPublicDomain:(BOOL)alsoPD
                         formatHint:(K93DiscoverSourceFormat)formatHint
                          badgeText:(NSString *)badgeText
                     accentColorRGB:(uint32_t)rgb
                       requiresAuth:(BOOL)requiresAuth {
    K93OPDSCatalog *c = [[K93OPDSCatalog alloc] init];
    c.name = name;
    c.subtitle = subtitle;
    c.urlString = urlString;
    c.searchTemplateURL = searchTmpl;
    c.category = category;
    c.alsoInPublicDomain = alsoPD;
    c.formatHint = formatHint;
    c.badgeText = badgeText;
    c.accentColorRGB = rgb;
    c.requiresAuth = requiresAuth;
    return c;
}

+ (NSString *)displayTitleForCategory:(K93DiscoverCategory)category {
    switch (category) {
        case K93DiscoverCategoryAll:          return @"All";
        case K93DiscoverCategoryPublicDomain: return @"Public Domain";
        case K93DiscoverCategoryAcademic:     return @"Academic";
        case K93DiscoverCategoryMultilingual: return @"Multilingual";
        case K93DiscoverCategoryAudiobooks:   return @"Audiobooks";
        case K93DiscoverCategoryCustom:       return @"Custom";
    }
    return @"All";
}

+ (NSArray<NSString *> *)supportedWikisourceLanguages {
    return @[ @"en", @"pl", @"de", @"fr", @"es", @"ru" ];
}

+ (K93OPDSCatalog *)wikisourceCatalogForLanguage:(NSString *)langCode {
    NSString *lang = (langCode.length >= 2) ? langCode.lowercaseString : @"en";
    NSString *seedQuery = @"Shakespeare";
    NSString *langLabel = @"English";
    if ([lang isEqualToString:@"pl"])      { seedQuery = @"Mickiewicz"; langLabel = @"Polish"; }
    else if ([lang isEqualToString:@"de"]) { seedQuery = @"Goethe";     langLabel = @"German"; }
    else if ([lang isEqualToString:@"fr"]) { seedQuery = @"Hugo";       langLabel = @"French"; }
    else if ([lang isEqualToString:@"es"]) { seedQuery = @"Cervantes";  langLabel = @"Spanish"; }
    else if ([lang isEqualToString:@"ru"]) { seedQuery = @"%D0%9F%D1%83%D1%88%D0%BA%D0%B8%D0%BD"; langLabel = @"Russian"; }
    else                                   { lang = @"en"; seedQuery = @"Shakespeare"; langLabel = @"English"; }

    NSString *url = [NSString stringWithFormat:
                     @"https://%@.wikisource.org/w/api.php?action=opensearch&search=%@&limit=25&format=json",
                     lang, seedQuery];
    NSString *tmpl = [NSString stringWithFormat:
                      @"https://%@.wikisource.org/w/api.php?action=opensearch&search={searchTerms}&limit=25&format=json",
                      lang];
    K93OPDSCatalog *cat = [self catalogWithName:[NSString stringWithFormat:@"Wikisource (%@)", lang.uppercaseString]
                                       subtitle:[NSString stringWithFormat:@"%@ editions with ws-export EPUB", langLabel]
                                      urlString:url
                                     searchTmpl:tmpl
                                       category:K93DiscoverCategoryMultilingual
                             alsoInPublicDomain:NO
                                     formatHint:K93_DISCOVER_FMT_WIKISOURCE_JSON
                                      badgeText:@"EPUB"
                                 accentColorRGB:0x2B5B84
                                   requiresAuth:NO];
    cat.languageCode = lang;
    return cat;
}

+ (NSArray<K93OPDSCatalog *> *)curatedDiscoverCatalogs {
    K93OPDSCatalog *wikisource = [self wikisourceCatalogForLanguage:@"en"];
    wikisource.name = @"Wikisource";
    wikisource.subtitle = @"EN, PL, DE, FR, ES, RU via ws-export EPUB";

    return @[
        /* Public Domain */
        [self catalogWithName:@"Standard Ebooks"
                     subtitle:@"New releases, high-res covers & EPUB"
                    urlString:@"https://standardebooks.org/feeds/atom/new-releases"
                   searchTmpl:@"https://standardebooks.org/opensearch"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"EPUB"
               accentColorRGB:0x244B6E
                 requiresAuth:NO],
        [self catalogWithName:@"Standard Ebooks All"
                     subtitle:@"Complete public domain Atom catalog"
                    urlString:@"https://standardebooks.org/feeds/atom/all"
                   searchTmpl:@"https://standardebooks.org/opensearch"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"ATOM"
               accentColorRGB:0x325E80
                 requiresAuth:NO],
        [self catalogWithName:@"Project Gutenberg"
                     subtitle:@"70,000+ books via Gutendex JSON & search"
                    urlString:@"https://gutendex.com/books/"
                   searchTmpl:@"https://gutendex.com/books/?search={searchTerms}"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_GUTENDEX_JSON
                    badgeText:@"EPUB"
               accentColorRGB:0x7B3226
                 requiresAuth:NO],
        [self catalogWithName:@"Gutenberg OPDS"
                     subtitle:@"Classic OPDS 1.2 & OpenSearch catalog"
                    urlString:@"https://m.gutenberg.org/ebooks.opds/"
                   searchTmpl:@"https://www.gutenberg.org/catalog/osd-books.xml"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"OPDS 1.2"
               accentColorRGB:0x8C4327
                 requiresAuth:NO],
        [self catalogWithName:@"ManyBooks"
                     subtitle:@"50,000+ free ebooks by genre & author"
                    urlString:@"https://manybooks.net/opds/index.php"
                   searchTmpl:@"https://manybooks.net/opds/search?q={searchTerms}"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"OPDS 1.2"
               accentColorRGB:0x2D6A4F
                 requiresAuth:NO],
        [self catalogWithName:@"Internet Archive"
                     subtitle:@"Open EPUB, PDF & DjVu digital texts"
                    urlString:@"https://archive.org/advancedsearch.php?q=mediatype:texts+AND+(format:EPUB+OR+format:PDF)+AND+NOT+access-restricted-item:true&fl[]=identifier&fl[]=title&fl[]=creator&fl[]=description&fl[]=language&fl[]=format&sort[]=downloads+desc&rows=25&output=json"
                   searchTmpl:@"https://archive.org/advancedsearch.php?q=({searchTerms})+AND+mediatype:texts+AND+(format:EPUB+OR+format:PDF)+AND+NOT+access-restricted-item:true&fl[]=identifier&fl[]=title&fl[]=creator&fl[]=description&fl[]=language&fl[]=format&rows=25&output=json"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_ARCHIVE_JSON
                    badgeText:@"TEXTS"
               accentColorRGB:0x3A4754
                 requiresAuth:NO],
        [self catalogWithName:@"Open Library"
                     subtitle:@"OPDS 2.0 catalog by Internet Archive"
                    urlString:@"https://openlibrary.org/opds"
                   searchTmpl:@"https://openlibrary.org/opds/search{?query,language,mode,media_type,limit}"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_OPDS2_JSON
                    badgeText:@"OPDS 2.0"
               accentColorRGB:0x1E6091
                 requiresAuth:NO],
        /* Audiobooks (also listed in Public Domain) */
        [self catalogWithName:@"LibriVox Audiobooks"
                     subtitle:@"Free public domain spoken recordings"
                    urlString:@"https://librivox.org/api/feed/audiobooks/?format=json&limit=25"
                   searchTmpl:@"https://librivox.org/api/feed/audiobooks/?title=^{searchTerms}&format=json&limit=25"
                     category:K93DiscoverCategoryAudiobooks
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_LIBRIVOX_JSON
                    badgeText:@"AUDIO"
               accentColorRGB:0x9C4A1A
                 requiresAuth:NO],
        /* Academic & Open Access */
        [self catalogWithName:@"OpenStax Textbooks"
                     subtitle:@"Peer-reviewed free college PDF textbooks"
                    urlString:@"https://openstax.org/apps/cms/api/v2/pages/?type=books.Book&fields=title,slug,cover_url,high_resolution_pdf_url,pdf_url,description&limit=30"
                   searchTmpl:@"https://openstax.org/apps/cms/api/v2/pages/?type=books.Book&fields=title,slug,cover_url,high_resolution_pdf_url,pdf_url,description&search={searchTerms}&limit=30"
                     category:K93DiscoverCategoryAcademic
           alsoInPublicDomain:NO
                   formatHint:K93_DISCOVER_FMT_OPENSTAX_JSON
                    badgeText:@"PDF"
               accentColorRGB:0x155E75
                 requiresAuth:NO],
        [self catalogWithName:@"Kiwix Open Library"
                     subtitle:@"Offline academic & reference OPDS feed"
                    urlString:@"https://library.kiwix.org/catalog/v2/entries?count=30"
                   searchTmpl:@"https://library.kiwix.org/catalog/v2/entries?q={searchTerms}&count=30"
                     category:K93DiscoverCategoryAcademic
           alsoInPublicDomain:NO
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"OPDS 1.2"
               accentColorRGB:0x475569
                 requiresAuth:NO],
        /* Multilingual & International */
        [self catalogWithName:@"Wolne Lektury"
                     subtitle:@"Polish & world public domain classics"
                    urlString:@"https://wolnelektury.pl/opds/"
                   searchTmpl:@"https://wolnelektury.pl/opds/search/?q={searchTerms}"
                     category:K93DiscoverCategoryMultilingual
           alsoInPublicDomain:NO
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"PL / OPDS"
               accentColorRGB:0x6D2849
                 requiresAuth:NO],
        wikisource
    ];
}

+ (NSArray<K93OPDSCatalog *> *)curatedCatalogsForCategory:(K93DiscoverCategory)category {
    if (category == K93DiscoverCategoryAll) {
        return [self curatedDiscoverCatalogs];
    }
    if (category == K93DiscoverCategoryCustom) {
        return @[];
    }
    NSMutableArray<K93OPDSCatalog *> *filtered = [NSMutableArray array];
    for (K93OPDSCatalog *cat in [self curatedDiscoverCatalogs]) {
        if (cat.category == category ||
            (category == K93DiscoverCategoryPublicDomain && cat.alsoInPublicDomain)) {
            [filtered addObject:cat];
        }
    }
    return filtered;
}

+ (NSArray<K93OPDSCatalog *> *)defaultFreeCatalogs {
    /* Fast, live-verified HTTP 200 public domain catalogs (no auth required). */
    return @[
        [self catalogWithName:@"Standard Ebooks"
                     subtitle:@"New releases with high-res covers & EPUB"
                    urlString:@"https://standardebooks.org/feeds/atom/new-releases"
                   searchTmpl:@"https://standardebooks.org/opensearch"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"EPUB"
               accentColorRGB:0x244B6E
                 requiresAuth:NO],
        [self catalogWithName:@"Project Gutenberg (Gutendex)"
                     subtitle:@"70,000+ classics with covers & search"
                    urlString:@"https://gutendex.com/books/"
                   searchTmpl:@"https://gutendex.com/books/?search={searchTerms}"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_GUTENDEX_JSON
                    badgeText:@"EPUB"
               accentColorRGB:0x7B3226
                 requiresAuth:NO],
        [self catalogWithName:@"Project Gutenberg OPDS"
                     subtitle:@"Classic OPDS 1.2 & OpenSearch"
                    urlString:@"https://m.gutenberg.org/ebooks.opds/"
                   searchTmpl:@"https://www.gutenberg.org/catalog/osd-books.xml"
                     category:K93DiscoverCategoryPublicDomain
           alsoInPublicDomain:YES
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"OPDS 1.2"
               accentColorRGB:0x8C4327
                 requiresAuth:NO],
        [self catalogWithName:@"Wolne Lektury"
                     subtitle:@"Polish & world classics"
                    urlString:@"https://wolnelektury.pl/opds/"
                   searchTmpl:@"https://wolnelektury.pl/opds/search/?q={searchTerms}"
                     category:K93DiscoverCategoryMultilingual
           alsoInPublicDomain:NO
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"PL / OPDS"
               accentColorRGB:0x6D2849
                 requiresAuth:NO]
    ];
}

+ (NSArray<K93OPDSCatalog *> *)optionalPresetCatalogs {
    return @[
        [self catalogWithName:@"Standard Ebooks (Patrons OPDS)"
                     subtitle:@"Patron feed with HTTP Basic Auth"
                    urlString:@"https://standardebooks.org/feeds/opds"
                   searchTmpl:@"https://standardebooks.org/opensearch"
                     category:K93DiscoverCategoryCustom
           alsoInPublicDomain:NO
                   formatHint:K93_DISCOVER_FMT_OPDS1_XML
                    badgeText:@"AUTH"
               accentColorRGB:0x244B6E
                 requiresAuth:YES],
        [self catalogWithName:@"Local Calibre-Web / COPS (LAN)"
                     subtitle:@"Self-hosted OPDS 1.2/2.0 server"
                    urlString:@"http://192.168.1.10:8083/opds"
                   searchTmpl:nil
                     category:K93DiscoverCategoryCustom
           alsoInPublicDomain:NO
                   formatHint:K93_DISCOVER_FMT_AUTO
                    badgeText:@"LAN"
               accentColorRGB:0x4B5563
                 requiresAuth:NO]
    ];
}

#pragma mark - Saved User Catalogs & Credentials Persistence (K93SecretStore)

- (NSArray<K93OPDSCatalog *> *)decodeCatalogArray:(NSArray *)raw
                                    migratedCount:(nullable NSUInteger *)outMigrated {
    NSUInteger migratedCount = 0;
    NSMutableArray<K93OPDSCatalog *> *result = [NSMutableArray arrayWithCapacity:raw.count];
    for (id item in raw) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = (NSDictionary *)item;
        K93OPDSCatalog *cat = [[K93OPDSCatalog alloc] init];
        cat.name = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : @"Catalog";
        cat.urlString = [dict[@"url"] isKindOfClass:[NSString class]] ? dict[@"url"] : @"";
        cat.subtitle = cat.urlString;
        cat.category = K93DiscoverCategoryCustom;
        cat.isCustom = YES;
        cat.badgeText = @"CUSTOM";
        cat.accentColorRGB = 0x475569;
        NSString *user = [dict[@"username"] isKindOfClass:[NSString class]] ? dict[@"username"] : nil;
        NSString *legacyPass = [dict[@"password"] isKindOfClass:[NSString class]] ? dict[@"password"] : nil;
        NSString *savedAcct = [dict[@"secretAccount"] isKindOfClass:[NSString class]] ? dict[@"secretAccount"] : nil;
        NSString *acct = (savedAcct.length > 0) ? savedAcct : [K93OPDSClient secretAccountForCatalogURL:cat.urlString];
        cat.username = user.length > 0 ? user : nil;

        NSString *resolvedPass = nil;
        if (acct.length > 0) {
            if (legacyPass.length > 0) {
                BOOL didMigrate = NO;
                NSError *migErr = nil;
                resolvedPass = [self.secretStore resolveOrMigratePlaintextSecret:legacyPass
                                                                      forAccount:acct
                                                                         service:kK93OPDSSecretService
                                                                      didMigrate:&didMigrate
                                                                           error:&migErr];
                if (didMigrate && !migErr) {
                    migratedCount++;
                }
                if (resolvedPass.length == 0) {
                    resolvedPass = legacyPass;
                }
            } else {
                BOOL hintedHasPass = ([dict[@"hasPassword"] respondsToSelector:@selector(boolValue)] &&
                                      [dict[@"hasPassword"] boolValue]);
                if (hintedHasPass || [self.secretStore hasSecretForAccount:acct service:kK93OPDSSecretService]) {
                    NSError *readErr = nil;
                    resolvedPass = [self.secretStore stringForAccount:acct
                                                              service:kK93OPDSSecretService
                                                                error:&readErr];
                    if (resolvedPass.length == 0 && hintedHasPass && readErr != nil) {
                        /* Transient Keychain/vault read failure: preserve stored secret across next save. */
                        cat.hasUnresolvedStoredSecret = YES;
                        cat.unresolvedSecretAccount = acct;
                    }
                }
            }
        } else if (legacyPass.length > 0) {
            resolvedPass = legacyPass;
        }

        cat.password = resolvedPass.length > 0 ? resolvedPass : nil;
        if (cat.password.length > 0) {
            [K93ReaderTelemetry registerSensitiveValue:cat.password];
        }
        if ([dict[@"requiresAuth"] respondsToSelector:@selector(boolValue)]) {
            cat.requiresAuth = [dict[@"requiresAuth"] boolValue];
        } else if ([cat.urlString.lowercaseString rangeOfString:@"standardebooks.org/feeds/opds"].location != NSNotFound) {
            cat.requiresAuth = YES;
        }
        if (cat.urlString.length > 0) {
            [result addObject:cat];
        }
    }
    if (outMigrated) {
        *outMigrated = migratedCount;
    }
    return result;
}

- (void)saveCatalogs:(NSArray<K93OPDSCatalog *> *)catalogs {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:catalogs.count];
    NSMutableSet<NSString *> *activeAccountsWithSecrets = [NSMutableSet set];

    for (K93OPDSCatalog *c in catalogs) {
        NSString *acct = [K93OPDSClient secretAccountForCatalogURL:c.urlString];
        BOOL storedInSecretStore = NO;
        BOOL preserveUnresolved = NO;
        NSString *preservedAcct = nil;
        if (c.password.length > 0 && acct.length > 0) {
            [K93ReaderTelemetry registerSensitiveValue:c.password];
            NSError *secErr = nil;
            storedInSecretStore = [self.secretStore setString:c.password
                                                   forAccount:acct
                                                      service:kK93OPDSSecretService
                                                        error:&secErr];
            if (storedInSecretStore) {
                c.hasUnresolvedStoredSecret = NO;
                c.unresolvedSecretAccount = nil;
                [activeAccountsWithSecrets addObject:acct];
            }
        } else if (c.hasUnresolvedStoredSecret && (c.unresolvedSecretAccount.length > 0 || acct.length > 0)) {
            preserveUnresolved = YES;
            preservedAcct = (c.unresolvedSecretAccount.length > 0) ? c.unresolvedSecretAccount : acct;
            [activeAccountsWithSecrets addObject:preservedAcct];
        } else if (acct.length > 0 && ![activeAccountsWithSecrets containsObject:acct]) {
            [self.secretStore deleteSecretForAccount:acct service:kK93OPDSSecretService error:nil];
        }

        /* Never persist plaintext password into NSUserDefaults once safely stored in K93SecretStore. */
        NSMutableDictionary<NSString *, id> *d = [[c toDictionaryIncludePassword:(!storedInSecretStore && c.password.length > 0)] mutableCopy];
        if (storedInSecretStore) {
            [d removeObjectForKey:@"password"];
            d[@"hasPassword"] = @YES;
            d[@"secretAccount"] = acct;
        } else if (preserveUnresolved) {
            [d removeObjectForKey:@"password"];
            d[@"hasPassword"] = @YES;
            d[@"secretAccount"] = preservedAcct;
        } else if (c.password.length == 0) {
            [d removeObjectForKey:@"password"];
            d[@"hasPassword"] = @NO;
        }
        [arr addObject:d];
    }

    NSUserDefaults *ud = self.userDefaults;
    [ud setObject:arr forKey:kK93OPDSCatalogsKey];
    [ud setInteger:kK93OPDSCatalogsCurrentVersion forKey:kK93OPDSCatalogsVersionKey];
    [ud synchronize];
}

- (NSUInteger)migrateLegacyCredentialsIfNeeded {
    NSUserDefaults *ud = self.userDefaults;
    NSArray *raw = [ud arrayForKey:kK93OPDSCatalogsKey];
    if (!raw || raw.count == 0) {
        return 0;
    }
    NSUInteger migratedCount = 0;
    NSArray<K93OPDSCatalog *> *decoded = [self decodeCatalogArray:raw migratedCount:&migratedCount];
    if (migratedCount > 0) {
        [self saveCatalogs:decoded];
        [[K93ReaderTelemetry recorder] logLevel:K93_TELEMETRY_LEVEL_INFO
                                       category:K93_TELEMETRY_CAT_AUTH
                                      subsystem:@"opds"
                                          event:@"secret_migration"
                                        message:[NSString stringWithFormat:@"Migrated %lu OPDS credential(s) to K93SecretStore",
                                                 (unsigned long)migratedCount]
                                         fields:@{@"migrated_count": @(migratedCount)}];
    }
    return migratedCount;
}

- (NSArray<K93OPDSCatalog *> *)savedCatalogs {
    NSUserDefaults *ud = self.userDefaults;
    NSArray *raw = [ud arrayForKey:kK93OPDSCatalogsKey];
    NSInteger savedVer = [ud integerForKey:kK93OPDSCatalogsVersionKey];

    if (!raw) {
        NSArray<K93OPDSCatalog *> *defaults = [K93OPDSClient defaultFreeCatalogs];
        [self saveCatalogs:defaults];
        return defaults;
    }

    NSUInteger migratedCount = 0;
    NSArray<K93OPDSCatalog *> *decoded = [self decodeCatalogArray:raw migratedCount:&migratedCount];
    if (savedVer < kK93OPDSCatalogsCurrentVersion) {
        NSMutableArray<K93OPDSCatalog *> *migrated = [[K93OPDSClient defaultFreeCatalogs] mutableCopy];
        NSMutableSet<NSString *> *seenURLs = [NSMutableSet set];
        for (K93OPDSCatalog *d in migrated) {
            [seenURLs addObject:d.urlString.lowercaseString];
        }
        for (K93OPDSCatalog *old in decoded) {
            NSString *u = old.urlString.lowercaseString;
            BOOL isLegacyStandardUnauth = ([u isEqualToString:@"https://standardebooks.org/feeds/opds"] && !old.hasCredentials);
            BOOL isLegacyManyBooks = [u isEqualToString:@"https://manybooks.net/opds"];
            BOOL isLegacyGutenberg = [u isEqualToString:@"https://www.gutenberg.org/ebooks.opds/"];
            BOOL isLegacyLanPlaceholder = [u isEqualToString:@"http://192.168.1.10:8083/opds"];
            if (isLegacyStandardUnauth || isLegacyManyBooks || isLegacyGutenberg || isLegacyLanPlaceholder) {
                continue;
            }
            if (![seenURLs containsObject:u]) {
                [migrated addObject:old];
                [seenURLs addObject:u];
            }
        }
        [self saveCatalogs:migrated];
        return migrated;
    }

    if (migratedCount > 0) {
        /* Scrub migrated plaintext passwords from NSUserDefaults non-destructively. */
        [self saveCatalogs:decoded];
        [[K93ReaderTelemetry recorder] logLevel:K93_TELEMETRY_LEVEL_INFO
                                       category:K93_TELEMETRY_CAT_AUTH
                                      subsystem:@"opds"
                                          event:@"secret_migration"
                                        message:[NSString stringWithFormat:@"Migrated %lu OPDS credential(s) to K93SecretStore",
                                                 (unsigned long)migratedCount]
                                         fields:@{@"migrated_count": @(migratedCount)}];
    }

    return decoded;
}

- (void)addCatalogWithName:(NSString *)name urlString:(NSString *)urlString {
    [self addCatalogWithName:name urlString:urlString username:nil password:nil];
}

- (void)addCatalogWithName:(NSString *)name
                 urlString:(NSString *)urlString
                  username:(nullable NSString *)username
                  password:(nullable NSString *)password {
    NSString *trimmedURL = [urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmedURL.length == 0) return;
    NSMutableArray<K93OPDSCatalog *> *list = [[self savedCatalogs] mutableCopy];
    K93OPDSCatalog *cat = [[K93OPDSCatalog alloc] init];
    cat.name = name.length > 0 ? name : trimmedURL;
    cat.urlString = trimmedURL;
    cat.subtitle = trimmedURL;
    cat.category = K93DiscoverCategoryCustom;
    cat.isCustom = YES;
    cat.username = username.length > 0 ? username : nil;
    cat.password = password.length > 0 ? password : nil;
    cat.requiresAuth = (cat.hasCredentials ||
                        [trimmedURL.lowercaseString rangeOfString:@"standardebooks.org/feeds/opds"].location != NSNotFound);
    [list addObject:cat];
    [self saveCatalogs:list];
}

- (BOOL)updateCatalogAtIndex:(NSUInteger)index
                        name:(NSString *)name
                   urlString:(NSString *)urlString
                    username:(nullable NSString *)username
                    password:(nullable NSString *)password {
    NSMutableArray<K93OPDSCatalog *> *list = [[self savedCatalogs] mutableCopy];
    if (index >= list.count) return NO;
    NSString *trimmedURL = [urlString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmedURL.length == 0) return NO;

    K93OPDSCatalog *cat = list[index];
    NSString *oldAcct = [K93OPDSClient secretAccountForCatalogURL:cat.urlString];
    cat.name = name.length > 0 ? name : trimmedURL;
    cat.urlString = trimmedURL;
    cat.subtitle = trimmedURL;
    cat.username = username.length > 0 ? username : nil;
    cat.password = password.length > 0 ? password : nil;
    if (cat.password.length > 0) {
        cat.hasUnresolvedStoredSecret = NO;
        cat.unresolvedSecretAccount = nil;
    }
    cat.requiresAuth = (cat.hasCredentials ||
                        cat.hasUnresolvedStoredSecret ||
                        [trimmedURL.lowercaseString rangeOfString:@"standardebooks.org/feeds/opds"].location != NSNotFound);
    [self saveCatalogs:list];

    NSString *newAcct = [K93OPDSClient secretAccountForCatalogURL:trimmedURL];
    if (oldAcct.length > 0 && ![oldAcct isEqualToString:newAcct]) {
        BOOL stillReferenced = NO;
        for (K93OPDSCatalog *other in list) {
            if ([[K93OPDSClient secretAccountForCatalogURL:other.urlString] isEqualToString:oldAcct]) {
                stillReferenced = YES;
                break;
            }
        }
        if (!stillReferenced) {
            [self.secretStore deleteSecretForAccount:oldAcct service:kK93OPDSSecretService error:nil];
        }
    }
    return YES;
}

- (BOOL)updateCredentialsForCatalogAtIndex:(NSUInteger)index
                                  username:(nullable NSString *)username
                                  password:(nullable NSString *)password {
    NSMutableArray<K93OPDSCatalog *> *list = [[self savedCatalogs] mutableCopy];
    if (index >= list.count) return NO;
    K93OPDSCatalog *cat = list[index];
    cat.username = username.length > 0 ? username : nil;
    cat.password = password.length > 0 ? password : nil;
    cat.hasUnresolvedStoredSecret = NO;
    cat.unresolvedSecretAccount = nil;
    if (cat.hasCredentials) {
        cat.requiresAuth = YES;
    }
    [self saveCatalogs:list];
    return YES;
}

- (BOOL)updateCredentialsForURL:(NSString *)urlString
                       username:(nullable NSString *)username
                       password:(nullable NSString *)password {
    if (urlString.length == 0) return NO;
    NSURL *targetURL = [NSURL URLWithString:urlString];
    NSString *targetHost = targetURL.host.lowercaseString ?: @"";

    NSMutableArray<K93OPDSCatalog *> *list = [[self savedCatalogs] mutableCopy];
    NSInteger matchIdx = -1;
    for (NSUInteger i = 0; i < list.count; i++) {
        K93OPDSCatalog *c = list[i];
        if ([c.urlString.lowercaseString isEqualToString:urlString.lowercaseString]) {
            matchIdx = (NSInteger)i;
            break;
        }
        NSURL *cURL = [NSURL URLWithString:c.urlString];
        if (targetHost.length > 0 && [cURL.host.lowercaseString isEqualToString:targetHost]) {
            matchIdx = (NSInteger)i;
        }
    }
    if (matchIdx < 0) {
        if (username.length > 0 || password.length > 0) {
            [self addCatalogWithName:(targetHost.length > 0 ? targetHost : @"Catalog")
                           urlString:urlString
                            username:username
                            password:password];
            return YES;
        }
        return NO;
    }
    return [self updateCredentialsForCatalogAtIndex:(NSUInteger)matchIdx
                                           username:username
                                           password:password];
}

- (nullable K93OPDSCatalog *)catalogMatchingURL:(NSString *)urlString {
    if (urlString.length == 0) return nil;
    NSURL *targetURL = [NSURL URLWithString:urlString];
    K93OPDSCatalog *originMatch = nil;
    for (K93OPDSCatalog *c in [self savedCatalogs]) {
        if ([c.urlString.lowercaseString isEqualToString:urlString.lowercaseString]) {
            return c;
        }
        NSURL *cURL = [NSURL URLWithString:c.urlString];
        if (k93_opds_same_origin(targetURL, cURL)) {
            if (c.hasCredentials || !originMatch) {
                originMatch = c;
            }
        }
    }
    return originMatch;
}

- (void)removeCatalogAtIndex:(NSUInteger)index {
    NSMutableArray<K93OPDSCatalog *> *list = [[self savedCatalogs] mutableCopy];
    if (index < list.count) {
        K93OPDSCatalog *removed = list[index];
        NSString *removedAcct = [K93OPDSClient secretAccountForCatalogURL:removed.urlString];
        [list removeObjectAtIndex:index];
        BOOL stillReferenced = NO;
        for (K93OPDSCatalog *other in list) {
            if ([[K93OPDSClient secretAccountForCatalogURL:other.urlString] isEqualToString:removedAcct]) {
                stillReferenced = YES;
                break;
            }
        }
        if (!stillReferenced && removedAcct.length > 0) {
            [self.secretStore deleteSecretForAccount:removedAcct service:kK93OPDSSecretService error:nil];
        }
        [self saveCatalogs:list];
    }
}

- (void)resetDefaultCatalogs {
    NSArray<K93OPDSCatalog *> *previous = [self savedCatalogs];
    NSArray<K93OPDSCatalog *> *defaults = [K93OPDSClient defaultFreeCatalogs];
    NSMutableSet<NSString *> *defaultAccounts = [NSMutableSet set];
    for (K93OPDSCatalog *c in defaults) {
        NSString *acct = [K93OPDSClient secretAccountForCatalogURL:c.urlString];
        if (acct.length > 0) {
            [defaultAccounts addObject:acct];
        }
    }
    [self saveCatalogs:defaults];
    for (K93OPDSCatalog *oldCat in previous) {
        NSString *oldAcct = [K93OPDSClient secretAccountForCatalogURL:oldCat.urlString];
        if (oldAcct.length > 0 && ![defaultAccounts containsObject:oldAcct]) {
            [self.secretStore deleteSecretForAccount:oldAcct service:kK93OPDSSecretService error:nil];
        }
    }
}

#pragma mark - Unified Pure-C99 Multi-Format Feed Parser Bridge

+ (nullable K93OPDSFeed *)parseFeedData:(NSData *)data
                                baseURL:(NSString *)baseURL
                                  error:(NSError **)error {
    return [self parseFeedData:data baseURL:baseURL formatHint:K93_DISCOVER_FMT_AUTO error:error];
}

+ (nullable K93OPDSFeed *)parseFeedData:(NSData *)data
                                baseURL:(NSString *)baseURL
                             formatHint:(K93DiscoverSourceFormat)formatHint
                                  error:(NSError **)error {
    if (!data || data.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:K93OPDSErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Empty catalog response"}];
        }
        return nil;
    }

    K93DiscoverFeed cfeed;
    k93_discover_feed_init(&cfeed);
    int rc = k93_discover_parse_feed((const char *)data.bytes,
                                     data.length,
                                     baseURL.UTF8String,
                                     formatHint,
                                     &cfeed);
    if (rc != 0) {
        k93_discover_feed_free(&cfeed);
        if (error) {
            *error = [NSError errorWithDomain:K93OPDSErrorDomain
                                         code:-2
                                     userInfo:@{NSLocalizedDescriptionKey: @"Unsupported or malformed catalog feed"}];
        }
        return nil;
    }

    K93OPDSFeed *feed = [[K93OPDSFeed alloc] init];
    feed.title = k93_nsstr_or_empty(cfeed.title);
    feed.baseURL = k93_nsstr_or_empty(cfeed.base_url);
    feed.nextPageURL = k93_nsstr_or_nil(cfeed.next_page_url);
    feed.searchTemplateURL = k93_nsstr_or_nil(cfeed.search_template_url);
    feed.detectedFormat = cfeed.detected_format;
    feed.totalResults = (NSInteger)cfeed.total_results;

    NSMutableArray<K93OPDSEntry *> *entries = [NSMutableArray arrayWithCapacity:cfeed.entry_count];
    for (size_t i = 0; i < cfeed.entry_count; i++) {
        const K93DiscoverEntry *ce = &cfeed.entries[i];
        K93OPDSEntry *e = [[K93OPDSEntry alloc] init];
        e.title = k93_nsstr_or_empty(ce->title);
        if (e.title.length == 0) e.title = @"Untitled";
        e.author = k93_nsstr_or_empty(ce->author);
        e.summary = k93_nsstr_or_empty(ce->summary);
        e.coverURL = k93_nsstr_or_nil(ce->cover_url);
        e.downloadURL = k93_nsstr_or_nil(ce->download_url);
        e.formatBadge = k93_nsstr_or_empty(ce->format);
        e.language = k93_nsstr_or_nil(ce->language);
        e.duration = k93_nsstr_or_nil(ce->duration);
        e.identifier = k93_nsstr_or_nil(ce->identifier);
        e.navigationURL = k93_nsstr_or_nil(ce->navigation_url);
        e.isNavigation = (ce->is_navigation != 0);

        NSMutableArray<K93OPDSLink *> *links = [NSMutableArray arrayWithCapacity:ce->link_count];
        for (size_t k = 0; k < ce->link_count; k++) {
            const K93DiscoverLink *clk = &ce->links[k];
            NSString *href = k93_nsstr_or_nil(clk->href);
            if (href.length == 0) continue;
            K93OPDSLink *lk = [[K93OPDSLink alloc] init];
            lk.href = href;
            lk.rel = k93_nsstr_or_empty(clk->rel);
            lk.mimeType = k93_nsstr_or_empty(clk->mime_type);
            lk.title = k93_nsstr_or_empty(clk->title);
            lk.formatBadge = k93_nsstr_or_empty(clk->format);
            lk.explicitAcquisition = (clk->is_acquisition != 0);
            lk.explicitNavigation = (clk->is_navigation != 0);
            [links addObject:lk];
        }
        e.links = [links copy];
        [entries addObject:e];
    }
    feed.entries = [entries copy];
    k93_discover_feed_free(&cfeed);
    return feed;
}

#pragma mark - Network Fetch & Live Search

- (NSDictionary<NSString *, NSString *> *)defaultCatalogHeaders {
    return @{
        @"User-Agent": K93OPDSUserAgentString,
        @"Accept": @"application/opds+json, application/json, application/atom+xml, application/xml, text/xml;q=0.9, */*;q=0.1"
    };
}

- (void)fetchFeedAtURL:(NSString *)urlString
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion {
    K93OPDSCatalog *matched = [self catalogMatchingURL:urlString];
    [self fetchFeedAtURL:urlString
              formatHint:K93_DISCOVER_FMT_AUTO
                username:matched.username
                password:matched.password
              completion:completion];
}

- (void)fetchFeedAtURL:(NSString *)urlString
              username:(nullable NSString *)username
              password:(nullable NSString *)password
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion {
    [self fetchFeedAtURL:urlString
              formatHint:K93_DISCOVER_FMT_AUTO
                username:username
                password:password
              completion:completion];
}

- (void)fetchFeedAtURL:(NSString *)urlString
            formatHint:(K93DiscoverSourceFormat)formatHint
              username:(nullable NSString *)username
              password:(nullable NSString *)password
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion {
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdOPDS]) {
        NSError *disabledErr = [NSError errorWithDomain:K93OPDSErrorDomain
                                                   code:-100
                                               userInfo:@{NSLocalizedDescriptionKey: @"Discover / OPDS module is disabled in Modules & Extensions."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, disabledErr);
        });
        return;
    }

    if (password.length > 0) {
        [K93ReaderTelemetry registerSensitiveValue:password];
    }
    double t0 = CACurrentMediaTime();
    NSDictionary<NSString *, NSString *> *headers = [self defaultCatalogHeaders];
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:urlString
                                            headers:headers
                                               body:nil
                                           username:username
                                           password:password
                                         completion:^(K93HTTPResponse *response) {
        double elapsedMs = (CACurrentMediaTime() - t0) * 1000.0;
        if (response.error) {
            [K93ReaderTelemetry recordOPDSOperation:@"fetch_feed"
                                          urlString:urlString
                                         statusCode:response.statusCode
                                         durationMs:elapsedMs
                                      bytesReceived:(int64_t)response.body.length
                                         entryCount:0
                                         reusedConn:response.reusedConnection
                                         tlsResumed:response.tlsSessionResumed
                                              error:response.error];
            if (completion) completion(nil, response.error);
            return;
        }
        if (response.statusCode == 401) {
            NSError *authErr = [NSError errorWithDomain:K93OPDSErrorDomain
                                                   code:401
                                               userInfo:@{NSLocalizedDescriptionKey: @"Authentication required (HTTP 401). Sign in with username and password."}];
            [K93ReaderTelemetry recordOPDSOperation:@"fetch_feed"
                                          urlString:urlString
                                         statusCode:401
                                         durationMs:elapsedMs
                                      bytesReceived:(int64_t)response.body.length
                                         entryCount:0
                                         reusedConn:response.reusedConnection
                                         tlsResumed:response.tlsSessionResumed
                                              error:authErr];
            if (completion) completion(nil, authErr);
            return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
            NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                               code:response.statusCode
                                           userInfo:@{NSLocalizedDescriptionKey:
                                                          [NSString stringWithFormat:@"Catalog server returned HTTP %ld", (long)response.statusCode]}];
            [K93ReaderTelemetry recordOPDSOperation:@"fetch_feed"
                                          urlString:urlString
                                         statusCode:response.statusCode
                                         durationMs:elapsedMs
                                      bytesReceived:(int64_t)response.body.length
                                         entryCount:0
                                         reusedConn:response.reusedConnection
                                         tlsResumed:response.tlsSessionResumed
                                              error:err];
            if (completion) completion(nil, err);
            return;
        }
        NSString *effectiveBase = response.finalURLString.length > 0 ? response.finalURLString : urlString;
        NSError *parseErr = nil;
        K93OPDSFeed *feed = [K93OPDSClient parseFeedData:response.body
                                                 baseURL:effectiveBase
                                              formatHint:formatHint
                                                   error:&parseErr];
        [K93ReaderTelemetry recordOPDSOperation:@"fetch_feed"
                                      urlString:effectiveBase
                                     statusCode:response.statusCode
                                     durationMs:elapsedMs
                                  bytesReceived:(int64_t)response.body.length
                                     entryCount:(NSInteger)feed.entries.count
                                     reusedConn:response.reusedConnection
                                     tlsResumed:response.tlsSessionResumed
                                          error:parseErr];
        if (completion) completion(feed, parseErr);
    }];
}

- (void)searchWithTemplateURL:(NSString *)templateURL
                        query:(NSString *)query
                   formatHint:(K93DiscoverSourceFormat)formatHint
                     username:(nullable NSString *)username
                     password:(nullable NSString *)password
                   completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion {
    NSString *trimmedQuery = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (templateURL.length == 0 || trimmedQuery.length == 0) {
        NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                           code:-3
                                       userInfo:@{NSLocalizedDescriptionKey: @"Enter a search query."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, err);
        });
        return;
    }

    NSString *cachedTemplate = self.openSearchCache[templateURL];
    NSString *effectiveTmpl = cachedTemplate ?: templateURL;

    BOOL hasPlaceholder = ([effectiveTmpl rangeOfString:@"{"].location != NSNotFound);
    BOOL looksLikeOSD = (!hasPlaceholder &&
                         ([effectiveTmpl.lowercaseString rangeOfString:@"opensearch"].location != NSNotFound ||
                          [effectiveTmpl.lowercaseString rangeOfString:@"osd"].location != NSNotFound ||
                          [effectiveTmpl.lowercaseString hasSuffix:@".xml"]));

    if (looksLikeOSD) {
        __weak typeof(self) weakSelf = self;
        [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                              urlString:effectiveTmpl
                                                headers:[self defaultCatalogHeaders]
                                                   body:nil
                                               username:username
                                               password:password
                                             completion:^(K93HTTPResponse *resp) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            NSString *resolvedTmpl = nil;
            if (!resp.error && resp.statusCode >= 200 && resp.statusCode < 300 && resp.body.length > 0) {
                char outBuf[2048];
                if (k93_discover_parse_opensearch_xml((const char *)resp.body.bytes,
                                                      resp.body.length,
                                                      effectiveTmpl.UTF8String,
                                                      outBuf, sizeof(outBuf)) == 0) {
                    resolvedTmpl = [NSString stringWithUTF8String:outBuf];
                    if (resolvedTmpl.length > 0) {
                        if (s.openSearchCache.count >= 32) {
                            [s.openSearchCache removeAllObjects];
                        }
                        s.openSearchCache[templateURL] = resolvedTmpl;
                    }
                }
            }
            if (resolvedTmpl.length == 0) {
                NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                                   code:-4
                                               userInfo:@{NSLocalizedDescriptionKey: @"Catalog search description could not be resolved."}];
                if (completion) completion(nil, err);
                return;
            }
            char expanded[2048];
            if (k93_discover_expand_search_url(resolvedTmpl.UTF8String, trimmedQuery.UTF8String, expanded, sizeof(expanded)) != 0) {
                NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                                   code:-5
                                               userInfo:@{NSLocalizedDescriptionKey: @"Invalid search URL template."}];
                if (completion) completion(nil, err);
                return;
            }
            NSString *searchURL = [NSString stringWithUTF8String:expanded];
            BOOL sameOrigin = k93_opds_same_origin([NSURL URLWithString:effectiveTmpl], [NSURL URLWithString:searchURL]);
            [s fetchFeedAtURL:searchURL
                   formatHint:formatHint
                     username:(sameOrigin ? username : nil)
                     password:(sameOrigin ? password : nil)
                   completion:completion];
        }];
        return;
    }

    char expanded[2048];
    if (k93_discover_expand_search_url(effectiveTmpl.UTF8String, trimmedQuery.UTF8String, expanded, sizeof(expanded)) != 0) {
        NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                           code:-5
                                       userInfo:@{NSLocalizedDescriptionKey: @"Invalid search URL template."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, err);
        });
        return;
    }
    NSString *searchURL = [NSString stringWithUTF8String:expanded];
    [self fetchFeedAtURL:searchURL formatHint:formatHint username:username password:password completion:completion];
}

#pragma mark - Download with Smart Link Resolution & Magic-Byte Validation

- (void)performValidatedDownloadFromURL:(NSString *)downloadURL
                                  title:(NSString *)title
                                    ext:(NSString *)ext
                               username:(nullable NSString *)username
                               password:(nullable NSString *)password
                          intoDirectory:(NSString *)directory
                               progress:(nullable K93HTTPProgressBlock)progress
                             completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion {
    NSString *cleanExt = k93_opds_safe_extension(ext);
    NSString *rawName = [NSString stringWithFormat:@"%@.%@", title.length > 0 ? title : @"book", cleanExt];
    char sanitized[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(rawName.UTF8String, sanitized, sizeof(sanitized)) != K93_MP_OK) {
        snprintf(sanitized, sizeof(sanitized), "discover-book.%s", cleanExt.UTF8String);
    }
    NSString *fileName = [NSString stringWithUTF8String:sanitized];
    /* Guarantee sanitized filename keeps the allowlisted extension */
    if (![[fileName pathExtension].lowercaseString isEqualToString:cleanExt]) {
        NSString *stem = [fileName stringByDeletingPathExtension];
        if (stem.length == 0) stem = @"discover-book";
        fileName = [NSString stringWithFormat:@"%@.%@", stem, cleanExt];
    }

    NSString *stdDir = [[directory stringByStandardizingPath] stringByResolvingSymlinksInPath];
    NSString *dirPrefix = [stdDir hasSuffix:@"/"] ? stdDir : [stdDir stringByAppendingString:@"/"];
    NSString *destPath = [stdDir stringByAppendingPathComponent:fileName];
    NSString *resolvedDest = [[destPath stringByStandardizingPath] stringByResolvingSymlinksInPath];
    if (![resolvedDest hasPrefix:dirPrefix]) {
        NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                           code:-9
                                       userInfo:@{NSLocalizedDescriptionKey: @"Invalid destination path for downloaded book."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, err);
        });
        return;
    }

    NSString *tempName = [NSString stringWithFormat:@".k93dl_%@.%@", [[NSUUID UUID] UUIDString], cleanExt];
    NSString *tempPath = [stdDir stringByAppendingPathComponent:tempName];

    if (password.length > 0) {
        [K93ReaderTelemetry registerSensitiveValue:password];
    }
    double dlStart = CACurrentMediaTime();
    NSDictionary<NSString *, NSString *> *headers = @{ @"User-Agent": K93OPDSUserAgentString };
    [[K93HTTPClient sharedClient] downloadURLString:downloadURL
                                         toFilePath:tempPath
                                            headers:headers
                                           username:username
                                           password:password
                                           progress:progress
                                         completion:^(BOOL success, NSInteger statusCode, NSError * _Nullable error) {
        double dlMs = (CACurrentMediaTime() - dlStart) * 1000.0;
        NSFileManager *fm = [NSFileManager defaultManager];
        if (!success || error) {
            [fm removeItemAtPath:tempPath error:nil];
            NSError *retErr = error ?: [NSError errorWithDomain:K93OPDSErrorDomain
                                                           code:statusCode
                                                       userInfo:@{NSLocalizedDescriptionKey:
                                                                      [NSString stringWithFormat:@"Download failed (HTTP %ld)", (long)statusCode]}];
            [K93ReaderTelemetry recordOPDSOperation:@"download_book"
                                          urlString:downloadURL
                                         statusCode:statusCode
                                         durationMs:dlMs
                                      bytesReceived:0
                                         entryCount:0
                                         reusedConn:NO
                                         tlsResumed:NO
                                              error:retErr];
            if (completion) completion(nil, retErr);
            return;
        }

        /* Validate downloaded file header via pure C99 magic-byte validator BEFORE saving! */
        uint8_t headerBuf[512];
        size_t headerLen = 0;
        FILE *fp = fopen(tempPath.fileSystemRepresentation, "rb");
        if (fp) {
            headerLen = fread(headerBuf, 1, sizeof(headerBuf), fp);
            fclose(fp);
        }

        char reason[256];
        reason[0] = '\0';
        K93DiscoverDownloadStatus vStatus = k93_discover_validate_download_bytes(headerBuf,
                                                                                 headerLen,
                                                                                 cleanExt.UTF8String,
                                                                                 reason,
                                                                                 sizeof(reason));
        if (vStatus != K93_DL_VALID) {
            [fm removeItemAtPath:tempPath error:nil];
            NSString *msg = (reason[0] != '\0')
                ? [NSString stringWithUTF8String:reason]
                : @"Downloaded file failed format validation and was discarded.";
            NSError *valErr = [NSError errorWithDomain:K93OPDSErrorDomain
                                                  code:(NSInteger)vStatus
                                              userInfo:@{NSLocalizedDescriptionKey: msg}];
            if (completion) completion(nil, valErr);
            return;
        }

        /* Never overwrite existing books or library files; deduplicate filename on collision */
        NSString *finalDest = destPath;
        if ([fm fileExistsAtPath:finalDest]) {
            NSString *baseStem = [fileName stringByDeletingPathExtension];
            for (NSUInteger idx = 2; idx < 1000; idx++) {
                NSString *candName = [NSString stringWithFormat:@"%@ (%lu).%@", baseStem, (unsigned long)idx, cleanExt];
                NSString *candPath = [stdDir stringByAppendingPathComponent:candName];
                if (![fm fileExistsAtPath:candPath]) {
                    finalDest = candPath;
                    break;
                }
            }
            if ([fm fileExistsAtPath:finalDest]) {
                NSString *uniqName = [NSString stringWithFormat:@"%@-%@.%@", baseStem, [[[NSUUID UUID] UUIDString] substringToIndex:8], cleanExt];
                finalDest = [stdDir stringByAppendingPathComponent:uniqName];
            }
        }
        NSError *moveErr = nil;
        if (![fm moveItemAtPath:tempPath toPath:finalDest error:&moveErr]) {
            [fm removeItemAtPath:tempPath error:nil];
            [K93ReaderTelemetry recordOPDSOperation:@"download_book"
                                          urlString:downloadURL
                                         statusCode:statusCode
                                         durationMs:dlMs
                                      bytesReceived:0
                                         entryCount:0
                                         reusedConn:NO
                                         tlsResumed:NO
                                              error:moveErr];
            if (completion) completion(nil, moveErr);
            return;
        }
        NSDictionary *dlAttrs = [fm attributesOfItemAtPath:finalDest error:nil];
        int64_t dlBytes = (int64_t)[dlAttrs fileSize];
        [K93ReaderTelemetry recordOPDSOperation:@"download_book"
                                      urlString:downloadURL
                                     statusCode:statusCode
                                     durationMs:dlMs
                                  bytesReceived:dlBytes
                                     entryCount:1
                                     reusedConn:NO
                                     tlsResumed:NO
                                          error:nil];
        if (completion) completion(finalDest, nil);
    }];
}

- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
        intoDirectory:(NSString *)directory
             progress:(nullable K93HTTPProgressBlock)progress
           completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion {
    NSString *urlStr = link.href ?: entry.downloadURL ?: @"";
    K93OPDSCatalog *matched = [self catalogMatchingURL:urlStr];
    [self downloadEntry:entry
                   link:link
               username:matched.username
               password:matched.password
          intoDirectory:directory
               progress:progress
             completion:completion];
}

- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
             username:(nullable NSString *)username
             password:(nullable NSString *)password
        intoDirectory:(NSString *)directory
             progress:(nullable K93HTTPProgressBlock)progress
           completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion {
    NSString *href = link.href ?: entry.downloadURL ?: @"";
    if (href.length == 0) {
        NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                           code:-6
                                       userInfo:@{NSLocalizedDescriptionKey: @"No downloadable file link available for this title."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, err);
        });
        return;
    }

    /* 1. Internet Archive smart filename resolution via /metadata/{id}/files */
    if ([href.lowercaseString rangeOfString:@"archive.org/download/"].location != NSNotFound &&
        entry.identifier.length > 0) {
        NSString *metaURL = nil;
        for (K93OPDSLink *lk in entry.links) {
            if ([lk.href.lowercaseString rangeOfString:@"archive.org/metadata/"].location != NSNotFound) {
                metaURL = lk.href;
                break;
            }
        }
        if (metaURL.length > 0) {
            __weak typeof(self) weakSelf = self;
            [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                                  urlString:metaURL
                                                    headers:[self defaultCatalogHeaders]
                                                       body:nil
                                                   username:username
                                                   password:password
                                                 completion:^(K93HTTPResponse *resp) {
                __strong typeof(weakSelf) s = weakSelf;
                if (!s) return;
                NSString *finalURL = href;
                NSString *finalExt = link.suggestedExtension ?: @"epub";
                if (!resp.error && resp.statusCode >= 200 && resp.statusCode < 300 && resp.body.length > 0) {
                    char rUrl[1400];
                    char rFmt[32];
                    if (k93_discover_parse_archive_files_json((const char *)resp.body.bytes,
                                                              resp.body.length,
                                                              entry.identifier.UTF8String,
                                                              rUrl, sizeof(rUrl),
                                                              rFmt, sizeof(rFmt)) == 0) {
                        NSString *parsed = [NSString stringWithUTF8String:rUrl];
                        if (parsed.length > 0) finalURL = parsed;
                        NSString *fmt = [NSString stringWithUTF8String:rFmt];
                        if (fmt.length > 0) finalExt = fmt.lowercaseString;
                    }
                }
                BOOL sameOrigin = k93_opds_same_origin([NSURL URLWithString:href], [NSURL URLWithString:finalURL]);
                [s performValidatedDownloadFromURL:finalURL
                                             title:entry.title
                                               ext:finalExt
                                          username:(sameOrigin ? username : nil)
                                          password:(sameOrigin ? password : nil)
                                     intoDirectory:directory
                                          progress:progress
                                        completion:completion];
            }];
            return;
        }
    }

    /* 2. OpenStax detail API resolution when only minimal fields were fetched */
    if ([href.lowercaseString rangeOfString:@"openstax.org/apps/cms/api/v2/pages/"].location != NSNotFound) {
        __weak typeof(self) weakSelf = self;
        [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                              urlString:href
                                                headers:[self defaultCatalogHeaders]
                                                   body:nil
                                               username:username
                                               password:password
                                             completion:^(K93HTTPResponse *resp) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            NSString *pdfURL = nil;
            if (!resp.error && resp.statusCode >= 200 && resp.statusCode < 300 && resp.body.length > 0) {
                K93OPDSFeed *detailFeed = [K93OPDSClient parseFeedData:resp.body
                                                               baseURL:href
                                                            formatHint:K93_DISCOVER_FMT_OPENSTAX_JSON
                                                                 error:nil];
                K93OPDSEntry *first = detailFeed.entries.firstObject;
                if (first.downloadURL.length > 0 &&
                    [first.downloadURL.lowercaseString rangeOfString:@".pdf"].location != NSNotFound) {
                    pdfURL = first.downloadURL;
                }
            }
            if (pdfURL.length == 0) {
                NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                                   code:-7
                                               userInfo:@{NSLocalizedDescriptionKey: @"No direct PDF URL was published for this OpenStax textbook."}];
                if (completion) completion(nil, err);
                return;
            }
            BOOL sameOrigin = k93_opds_same_origin([NSURL URLWithString:href], [NSURL URLWithString:pdfURL]);
            [s performValidatedDownloadFromURL:pdfURL
                                         title:entry.title
                                           ext:@"pdf"
                                      username:(sameOrigin ? username : nil)
                                      password:(sameOrigin ? password : nil)
                                 intoDirectory:directory
                                      progress:progress
                                    completion:completion];
        }];
        return;
    }

    /* 3. LibriVox RSS audio feed -> extract first playable MP3 chapter */
    if ([link.mimeType.lowercaseString rangeOfString:@"rss+xml"].location != NSNotFound ||
        [href.lowercaseString rangeOfString:@"librivox.org/rss/"].location != NSNotFound) {
        __weak typeof(self) weakSelf = self;
        [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                              urlString:href
                                                headers:[self defaultCatalogHeaders]
                                                   body:nil
                                               username:username
                                               password:password
                                             completion:^(K93HTTPResponse *resp) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            NSString *mp3URL = nil;
            if (!resp.error && resp.statusCode >= 200 && resp.statusCode < 300 && resp.body.length > 0) {
                char outBuf[1400];
                if (k93_discover_parse_rss_first_audio((const char *)resp.body.bytes,
                                                       resp.body.length,
                                                       outBuf, sizeof(outBuf)) == 0) {
                    mp3URL = [NSString stringWithUTF8String:outBuf];
                }
            }
            if (mp3URL.length == 0) {
                NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                                   code:-8
                                               userInfo:@{NSLocalizedDescriptionKey: @"Could not locate playable MP3 stream in LibriVox RSS feed."}];
                if (completion) completion(nil, err);
                return;
            }
            BOOL sameOrigin = k93_opds_same_origin([NSURL URLWithString:href], [NSURL URLWithString:mp3URL]);
            [s performValidatedDownloadFromURL:mp3URL
                                         title:entry.title
                                           ext:@"mp3"
                                      username:(sameOrigin ? username : nil)
                                      password:(sameOrigin ? password : nil)
                                 intoDirectory:directory
                                      progress:progress
                                    completion:completion];
        }];
        return;
    }

    /* Standard direct download (with magic-byte validation) */
    NSString *ext = link.suggestedExtension ?: @"epub";
    if ([href.lowercaseString hasSuffix:@".zip"] ||
        [link.mimeType.lowercaseString isEqualToString:@"application/zip"]) {
        ext = @"zip";
    }
    [self performValidatedDownloadFromURL:href
                                    title:entry.title
                                      ext:ext
                                 username:username
                                 password:password
                            intoDirectory:directory
                                 progress:progress
                               completion:completion];
}

@end
