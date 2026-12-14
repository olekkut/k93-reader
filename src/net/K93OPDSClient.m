#import "K93OPDSClient.h"
#import "K93MultipartParser.h"
#import "../core/K93ModuleRegistry.h"

NSString * const K93OPDSErrorDomain = @"org.olekkut.k93reader.opds";

static NSString * const kK93OPDSCatalogsKey = @"K93OPDSSavedCatalogs";
static NSString * const kK93OPDSCatalogsVersionKey = @"K93OPDSCatalogsVersion";
static const NSInteger kK93OPDSCatalogsCurrentVersion = 2;

@implementation K93OPDSLink

- (BOOL)isAcquisition {
    NSString *r = self.rel.lowercaseString ?: @"";
    NSString *m = self.mimeType.lowercaseString ?: @"";
    if ([r rangeOfString:@"acquisition"].location != NSNotFound) {
        return YES;
    }
    return ([m rangeOfString:@"epub"].location != NSNotFound ||
            [m isEqualToString:@"application/pdf"] ||
            [m rangeOfString:@"comicbook+zip"].location != NSNotFound ||
            [m rangeOfString:@"cbz"].location != NSNotFound ||
            [m rangeOfString:@"fictionbook"].location != NSNotFound ||
            [m rangeOfString:@"x-mobipocket"].location != NSNotFound ||
            [m rangeOfString:@"djvu"].location != NSNotFound);
}

- (BOOL)isNavigation {
    if (self.isAcquisition) return NO;
    NSString *m = self.mimeType.lowercaseString ?: @"";
    NSString *r = self.rel.lowercaseString ?: @"";
    if ([r isEqualToString:@"self"] || [r isEqualToString:@"start"] ||
        [r isEqualToString:@"search"] || [r isEqualToString:@"next"] ||
        [r isEqualToString:@"previous"]) {
        return NO;
    }
    if ([m rangeOfString:@"application/atom+xml"].location != NSNotFound ||
        [r isEqualToString:@"subsection"] ||
        [r rangeOfString:@"opds-spec.org/sort"].location != NSNotFound ||
        [r rangeOfString:@"opds-spec.org/crawlable"].location != NSNotFound ||
        [r rangeOfString:@"opds-spec.org/featured"].location != NSNotFound) {
        return YES;
    }
    return NO;
}

- (NSString *)suggestedExtension {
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

    NSString *ext = self.href.pathExtension.lowercaseString;
    if (ext.length > 0 && ext.length <= 8) {
        return ext;
    }
    return @"epub";
}

@end

@implementation K93OPDSEntry

- (nullable K93OPDSLink *)primaryAcquisitionLink {
    /* Prefer EPUB, then PDF, then FB2/MOBI/CBZ, then any acquisition link. */
    K93OPDSLink *fallback = nil;
    for (K93OPDSLink *link in self.links) {
        if (!link.isAcquisition) continue;
        NSString *ext = link.suggestedExtension;
        if ([ext isEqualToString:@"epub"]) return link;
        if (!fallback ||
            [ext isEqualToString:@"pdf"] ||
            [ext isEqualToString:@"fb2"] ||
            [ext isEqualToString:@"mobi"] ||
            [ext isEqualToString:@"cbz"]) {
            fallback = link;
        }
    }
    return fallback;
}

- (nullable K93OPDSLink *)primaryNavigationLink {
    for (K93OPDSLink *link in self.links) {
        if (link.isNavigation) return link;
    }
    return nil;
}

@end

@implementation K93OPDSFeed
@end

@implementation K93OPDSCatalog

- (id)copyWithZone:(NSZone *)zone {
    K93OPDSCatalog *c = [[K93OPDSCatalog allocWithZone:zone] init];
    c.name = self.name;
    c.urlString = self.urlString;
    c.username = self.username;
    c.password = self.password;
    c.requiresAuth = self.requiresAuth;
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

#pragma mark - Atom XML Parser Delegate

@interface K93OPDSXMLDelegate : NSObject <NSXMLParserDelegate>
@property (nonatomic, strong) NSURL *baseURL;
@property (nonatomic, strong) K93OPDSFeed *feed;
@property (nonatomic, strong) NSMutableArray<K93OPDSEntry *> *entries;
@property (nonatomic, strong, nullable) K93OPDSEntry *currentEntry;
@property (nonatomic, strong, nullable) NSMutableArray<K93OPDSLink *> *currentLinks;
@property (nonatomic, assign) BOOL inEntry;
@property (nonatomic, assign) BOOL inAuthor;
@property (nonatomic, strong) NSMutableString *textBuf;
@property (nonatomic, strong, nullable) NSError *parseError;
@end

@implementation K93OPDSXMLDelegate

- (instancetype)initWithBaseURL:(NSString *)baseURLString {
    self = [super init];
    if (self) {
        _baseURL = [NSURL URLWithString:baseURLString ?: @""];
        _feed = [[K93OPDSFeed alloc] init];
        _feed.baseURL = baseURLString ?: @"";
        _feed.title = @"OPDS Catalog";
        _entries = [NSMutableArray array];
        _textBuf = [NSMutableString string];
    }
    return self;
}

- (NSString *)resolveHref:(NSString *)href {
    if (href.length == 0) return @"";
    if (!self.baseURL) return href;
    NSURL *resolved = [NSURL URLWithString:href relativeToURL:self.baseURL];
    return resolved.absoluteString ?: href;
}

- (void)parser:(NSXMLParser *)parser
didStartElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName
    attributes:(NSDictionary<NSString *, NSString *> *)attributeDict {
    (void)parser;
    (void)namespaceURI;
    (void)qName;

    NSString *local = elementName.lowercaseString;
    NSRange colon = [local rangeOfString:@":"];
    if (colon.location != NSNotFound) {
        local = [local substringFromIndex:colon.location + 1];
    }

    [self.textBuf setString:@""];

    if ([local isEqualToString:@"entry"]) {
        self.inEntry = YES;
        self.currentEntry = [[K93OPDSEntry alloc] init];
        self.currentEntry.title = @"Untitled";
        self.currentEntry.author = @"";
        self.currentEntry.summary = @"";
        self.currentLinks = [NSMutableArray array];
    } else if ([local isEqualToString:@"author"]) {
        self.inAuthor = YES;
    } else if ([local isEqualToString:@"link"]) {
        NSString *rawHref = attributeDict[@"href"] ?: @"";
        if ([rawHref hasPrefix:@"data:"]) {
            return;
        }
        NSString *href = [self resolveHref:rawHref];
        NSString *rel = attributeDict[@"rel"] ?: @"";
        NSString *type = attributeDict[@"type"] ?: @"";
        NSString *title = attributeDict[@"title"] ?: @"";

        if (self.inEntry && self.currentEntry) {
            if (href.length > 0) {
                K93OPDSLink *link = [[K93OPDSLink alloc] init];
                link.href = href;
                link.rel = rel;
                link.mimeType = type;
                link.title = title;
                [self.currentLinks addObject:link];
            }
        } else {
            if ([rel.lowercaseString isEqualToString:@"next"] && href.length > 0) {
                self.feed.nextPageURL = href;
            }
        }
    }
}

- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)string {
    (void)parser;
    if (string) {
        [self.textBuf appendString:string];
    }
}

- (void)parser:(NSXMLParser *)parser
 didEndElement:(NSString *)elementName
  namespaceURI:(NSString *)namespaceURI
 qualifiedName:(NSString *)qName {
    (void)parser;
    (void)namespaceURI;
    (void)qName;

    NSString *local = elementName.lowercaseString;
    NSRange colon = [local rangeOfString:@":"];
    if (colon.location != NSNotFound) {
        local = [local substringFromIndex:colon.location + 1];
    }

    NSString *trimmed = [self.textBuf stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    if (self.inEntry && self.currentEntry) {
        if ([local isEqualToString:@"entry"]) {
            self.currentEntry.links = [self.currentLinks copy];
            [self.entries addObject:self.currentEntry];
            self.currentEntry = nil;
            self.currentLinks = nil;
            self.inEntry = NO;
            self.inAuthor = NO;
        } else if ([local isEqualToString:@"author"]) {
            self.inAuthor = NO;
        } else if ([local isEqualToString:@"title"] && trimmed.length > 0) {
            self.currentEntry.title = trimmed;
        } else if ([local isEqualToString:@"name"] && self.inAuthor && trimmed.length > 0) {
            if (self.currentEntry.author.length == 0) {
                self.currentEntry.author = trimmed;
            } else {
                self.currentEntry.author = [NSString stringWithFormat:@"%@, %@", self.currentEntry.author, trimmed];
            }
        } else if (([local isEqualToString:@"summary"] || [local isEqualToString:@"content"]) &&
                   trimmed.length > 0 && self.currentEntry.summary.length == 0) {
            self.currentEntry.summary = trimmed;
        }
    } else {
        if ([local isEqualToString:@"title"] && trimmed.length > 0) {
            self.feed.title = trimmed;
        }
    }
}

- (void)parser:(NSXMLParser *)parser parseErrorOccurred:(NSError *)parseError {
    (void)parser;
    self.parseError = parseError;
}

@end

#pragma mark - K93OPDSClient

@implementation K93OPDSClient

+ (instancetype)sharedClient {
    static K93OPDSClient *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93OPDSClient alloc] init];
    });
    return shared;
}

+ (K93OPDSCatalog *)catalogWithName:(NSString *)name
                          urlString:(NSString *)urlString
                       requiresAuth:(BOOL)requiresAuth {
    K93OPDSCatalog *c = [[K93OPDSCatalog alloc] init];
    c.name = name;
    c.urlString = urlString;
    c.requiresAuth = requiresAuth;
    return c;
}

+ (NSArray<K93OPDSCatalog *> *)defaultFreeCatalogs {
    /* Every built-in default catalog is live-verified HTTP 200 + valid OPDS 1.2 Atom XML. */
    return @[
        [self catalogWithName:@"Project Gutenberg"
                    urlString:@"https://www.gutenberg.org/ebooks.opds/"
                 requiresAuth:NO],
        [self catalogWithName:@"ManyBooks"
                    urlString:@"https://manybooks.net/opds"
                 requiresAuth:NO],
        [self catalogWithName:@"Wolne Lektury"
                    urlString:@"https://wolnelektury.pl/opds/"
                 requiresAuth:NO],
        [self catalogWithName:@"Unglue.it"
                    urlString:@"https://unglue.it/api/opds/"
                 requiresAuth:NO]
    ];
}

+ (NSArray<K93OPDSCatalog *> *)optionalPresetCatalogs {
    return @[
        [self catalogWithName:@"Standard Ebooks (Patrons Login)"
                    urlString:@"https://standardebooks.org/feeds/opds"
                 requiresAuth:YES],
        [self catalogWithName:@"Local Calibre-Web (LAN)"
                    urlString:@"http://192.168.1.10:8083/opds"
                 requiresAuth:NO]
    ];
}

- (NSArray<K93OPDSCatalog *> *)decodeCatalogArray:(NSArray *)raw {
    NSMutableArray<K93OPDSCatalog *> *result = [NSMutableArray arrayWithCapacity:raw.count];
    for (id item in raw) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = (NSDictionary *)item;
        K93OPDSCatalog *cat = [[K93OPDSCatalog alloc] init];
        cat.name = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : @"Catalog";
        cat.urlString = [dict[@"url"] isKindOfClass:[NSString class]] ? dict[@"url"] : @"";
        NSString *user = [dict[@"username"] isKindOfClass:[NSString class]] ? dict[@"username"] : nil;
        NSString *pass = [dict[@"password"] isKindOfClass:[NSString class]] ? dict[@"password"] : nil;
        cat.username = user.length > 0 ? user : nil;
        cat.password = pass.length > 0 ? pass : nil;
        if ([dict[@"requiresAuth"] respondsToSelector:@selector(boolValue)]) {
            cat.requiresAuth = [dict[@"requiresAuth"] boolValue];
        } else if ([cat.urlString.lowercaseString rangeOfString:@"standardebooks.org"].location != NSNotFound) {
            cat.requiresAuth = YES;
        }
        if (cat.urlString.length > 0) {
            [result addObject:cat];
        }
    }
    return result;
}

- (void)saveCatalogs:(NSArray<K93OPDSCatalog *> *)catalogs {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:catalogs.count];
    for (K93OPDSCatalog *c in catalogs) {
        [arr addObject:[c toDictionaryIncludePassword:YES]];
    }
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:arr forKey:kK93OPDSCatalogsKey];
    [ud setInteger:kK93OPDSCatalogsCurrentVersion forKey:kK93OPDSCatalogsVersionKey];
    [ud synchronize];
}

- (NSArray<K93OPDSCatalog *> *)savedCatalogs {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSArray *raw = [ud arrayForKey:kK93OPDSCatalogsKey];
    NSInteger savedVer = [ud integerForKey:kK93OPDSCatalogsVersionKey];

    if (!raw) {
        NSArray<K93OPDSCatalog *> *defaults = [K93OPDSClient defaultFreeCatalogs];
        [self saveCatalogs:defaults];
        return defaults;
    }

    NSArray<K93OPDSCatalog *> *decoded = [self decodeCatalogArray:raw];
    if (savedVer < kK93OPDSCatalogsCurrentVersion) {
        /* Migrate v0.3.0 unauthenticated broken defaults while preserving any custom user catalogs. */
        NSMutableArray<K93OPDSCatalog *> *migrated = [[K93OPDSClient defaultFreeCatalogs] mutableCopy];
        NSMutableSet<NSString *> *seenURLs = [NSMutableSet set];
        for (K93OPDSCatalog *d in migrated) {
            [seenURLs addObject:d.urlString.lowercaseString];
        }
        for (K93OPDSCatalog *old in decoded) {
            NSString *u = old.urlString.lowercaseString;
            BOOL isLegacyStandardUnauth = ([u isEqualToString:@"https://standardebooks.org/feeds/opds"] && !old.hasCredentials);
            BOOL isLegacyGutenberg = [u isEqualToString:@"https://m.gutenberg.org/ebooks.opds/"];
            BOOL isLegacyLanPlaceholder = [u isEqualToString:@"http://192.168.1.10:8083/opds"];
            if (isLegacyStandardUnauth || isLegacyGutenberg || isLegacyLanPlaceholder) {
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
    cat.username = username.length > 0 ? username : nil;
    cat.password = password.length > 0 ? password : nil;
    cat.requiresAuth = (cat.hasCredentials ||
                        [trimmedURL.lowercaseString rangeOfString:@"standardebooks.org"].location != NSNotFound);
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
    cat.name = name.length > 0 ? name : trimmedURL;
    cat.urlString = trimmedURL;
    cat.username = username.length > 0 ? username : nil;
    cat.password = password.length > 0 ? password : nil;
    cat.requiresAuth = (cat.hasCredentials ||
                        [trimmedURL.lowercaseString rangeOfString:@"standardebooks.org"].location != NSNotFound);
    [self saveCatalogs:list];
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
    if (matchIdx < 0) return NO;
    return [self updateCredentialsForCatalogAtIndex:(NSUInteger)matchIdx
                                           username:username
                                           password:password];
}

- (nullable K93OPDSCatalog *)catalogMatchingURL:(NSString *)urlString {
    if (urlString.length == 0) return nil;
    NSURL *targetURL = [NSURL URLWithString:urlString];
    NSString *targetHost = targetURL.host.lowercaseString ?: @"";
    K93OPDSCatalog *hostMatch = nil;
    for (K93OPDSCatalog *c in [self savedCatalogs]) {
        if ([c.urlString.lowercaseString isEqualToString:urlString.lowercaseString]) {
            return c;
        }
        NSURL *cURL = [NSURL URLWithString:c.urlString];
        if (targetHost.length > 0 && [cURL.host.lowercaseString isEqualToString:targetHost]) {
            if (c.hasCredentials || !hostMatch) {
                hostMatch = c;
            }
        }
    }
    return hostMatch;
}

- (void)removeCatalogAtIndex:(NSUInteger)index {
    NSMutableArray<K93OPDSCatalog *> *list = [[self savedCatalogs] mutableCopy];
    if (index < list.count) {
        [list removeObjectAtIndex:index];
        [self saveCatalogs:list];
    }
}

- (void)resetDefaultCatalogs {
    [self saveCatalogs:[K93OPDSClient defaultFreeCatalogs]];
}

+ (nullable K93OPDSFeed *)parseFeedData:(NSData *)xmlData
                                baseURL:(NSString *)baseURL
                                  error:(NSError **)error {
    if (!xmlData || xmlData.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:K93OPDSErrorDomain
                                         code:-1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Empty OPDS feed"}];
        }
        return nil;
    }

    K93OPDSXMLDelegate *delegate = [[K93OPDSXMLDelegate alloc] initWithBaseURL:baseURL];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:xmlData];
    parser.delegate = delegate;
    BOOL ok = [parser parse];
    if (!ok && delegate.entries.count == 0) {
        if (error) {
            *error = delegate.parseError ?: [NSError errorWithDomain:K93OPDSErrorDomain
                                                                code:-2
                                                            userInfo:@{NSLocalizedDescriptionKey: @"Invalid OPDS Atom XML"}];
        }
        return nil;
    }
    delegate.feed.entries = [delegate.entries copy];
    return delegate.feed;
}

- (void)fetchFeedAtURL:(NSString *)urlString
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion {
    K93OPDSCatalog *matched = [self catalogMatchingURL:urlString];
    [self fetchFeedAtURL:urlString
                username:matched.username
                password:matched.password
              completion:completion];
}

- (void)fetchFeedAtURL:(NSString *)urlString
              username:(nullable NSString *)username
              password:(nullable NSString *)password
            completion:(void (^)(K93OPDSFeed * _Nullable feed, NSError * _Nullable error))completion {
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdOPDS]) {
        NSError *disabledErr = [NSError errorWithDomain:K93OPDSErrorDomain
                                                   code:-100
                                               userInfo:@{NSLocalizedDescriptionKey: @"OPDS module is disabled in Modules & Extensions."}];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(nil, disabledErr);
        });
        return;
    }

    NSDictionary *headers = @{@"Accept": @"application/atom+xml, application/xml, text/xml;q=0.9, */*;q=0.1"};
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:urlString
                                            headers:headers
                                               body:nil
                                           username:username
                                           password:password
                                         completion:^(K93HTTPResponse *response) {
        if (response.error) {
            if (completion) completion(nil, response.error);
            return;
        }
        if (response.statusCode == 401) {
            NSError *authErr = [NSError errorWithDomain:K93OPDSErrorDomain
                                                   code:401
                                               userInfo:@{NSLocalizedDescriptionKey: @"Authentication required (HTTP 401). Sign in with username and password."}];
            if (completion) completion(nil, authErr);
            return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
            NSError *err = [NSError errorWithDomain:K93OPDSErrorDomain
                                               code:response.statusCode
                                           userInfo:@{NSLocalizedDescriptionKey:
                                                          [NSString stringWithFormat:@"OPDS server returned HTTP %ld", (long)response.statusCode]}];
            if (completion) completion(nil, err);
            return;
        }
        NSString *effectiveBase = response.finalURLString.length > 0 ? response.finalURLString : urlString;
        NSError *parseErr = nil;
        K93OPDSFeed *feed = [K93OPDSClient parseFeedData:response.body baseURL:effectiveBase error:&parseErr];
        if (completion) completion(feed, parseErr);
    }];
}

- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
        intoDirectory:(NSString *)directory
             progress:(nullable K93HTTPProgressBlock)progress
           completion:(void (^)(NSString * _Nullable savedPath, NSError * _Nullable error))completion {
    K93OPDSCatalog *matched = [self catalogMatchingURL:link.href];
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
    NSString *ext = link.suggestedExtension ?: @"epub";
    NSString *rawName = [NSString stringWithFormat:@"%@.%@", entry.title.length > 0 ? entry.title : @"book", ext];
    char sanitized[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(rawName.UTF8String, sanitized, sizeof(sanitized)) != K93_MP_OK) {
        snprintf(sanitized, sizeof(sanitized), "opds-book.%s", ext.UTF8String);
    }
    NSString *fileName = [NSString stringWithUTF8String:sanitized];
    NSString *destPath = [directory stringByAppendingPathComponent:fileName];

    [[K93HTTPClient sharedClient] downloadURLString:link.href
                                         toFilePath:destPath
                                            headers:nil
                                           username:username
                                           password:password
                                           progress:progress
                                         completion:^(BOOL success, NSInteger statusCode, NSError * _Nullable error) {
        (void)statusCode;
        if (success) {
            if (completion) completion(destPath, nil);
        } else {
            if (completion) completion(nil, error);
        }
    }];
}

@end
