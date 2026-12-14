#import "K93OPDSClient.h"
#import "K93MultipartParser.h"

static NSString * const kK93OPDSCatalogsKey = @"K93OPDSSavedCatalogs";
static NSString * const kK93OPDSErrorDomain = @"org.olekkut.k93reader.opds";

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
            [m rangeOfString:@"cbz"].location != NSNotFound);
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
        [r rangeOfString:@"opds-spec.org/crawlable"].location != NSNotFound) {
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
    if ([m rangeOfString:@"markdown"].location != NSNotFound) return @"md";
    if ([m isEqualToString:@"text/plain"]) return @"txt";

    NSString *ext = self.href.pathExtension.lowercaseString;
    if (ext.length > 0 && ext.length <= 8) {
        return ext;
    }
    return @"epub";
}

@end

@implementation K93OPDSEntry

- (nullable K93OPDSLink *)primaryAcquisitionLink {
    /* Prefer EPUB, then PDF, then CBZ, then any acquisition link. */
    K93OPDSLink *fallback = nil;
    for (K93OPDSLink *link in self.links) {
        if (!link.isAcquisition) continue;
        NSString *ext = link.suggestedExtension;
        if ([ext isEqualToString:@"epub"]) return link;
        if (!fallback || [ext isEqualToString:@"pdf"] || [ext isEqualToString:@"cbz"]) {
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
        NSString *href = [self resolveHref:attributeDict[@"href"] ?: @""];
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

- (NSArray<K93OPDSCatalog *> *)savedCatalogs {
    NSArray *raw = [[NSUserDefaults standardUserDefaults] arrayForKey:kK93OPDSCatalogsKey];
    if (!raw) {
        /* Provide helpful sample presets users can edit or delete. */
        raw = @[
            @{@"name": @"Standard Ebooks (OPDS)", @"url": @"https://standardebooks.org/feeds/opds"},
            @{@"name": @"Project Gutenberg (OPDS)", @"url": @"https://m.gutenberg.org/ebooks.opds/"},
            @{@"name": @"Local Calibre-Web (LAN)", @"url": @"http://192.168.1.10:8083/opds"}
        ];
        [[NSUserDefaults standardUserDefaults] setObject:raw forKey:kK93OPDSCatalogsKey];
    }

    NSMutableArray<K93OPDSCatalog *> *result = [NSMutableArray arrayWithCapacity:raw.count];
    for (id item in raw) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = (NSDictionary *)item;
        K93OPDSCatalog *cat = [[K93OPDSCatalog alloc] init];
        cat.name = [dict[@"name"] isKindOfClass:[NSString class]] ? dict[@"name"] : @"Catalog";
        cat.urlString = [dict[@"url"] isKindOfClass:[NSString class]] ? dict[@"url"] : @"";
        if (cat.urlString.length > 0) {
            [result addObject:cat];
        }
    }
    return result;
}

- (void)saveCatalogs:(NSArray<K93OPDSCatalog *> *)catalogs {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:catalogs.count];
    for (K93OPDSCatalog *c in catalogs) {
        [arr addObject:@{@"name": c.name ?: @"Catalog", @"url": c.urlString ?: @""}];
    }
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:kK93OPDSCatalogsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)addCatalogWithName:(NSString *)name urlString:(NSString *)urlString {
    if (urlString.length == 0) return;
    NSMutableArray<K93OPDSCatalog *> *list = [[self savedCatalogs] mutableCopy];
    K93OPDSCatalog *cat = [[K93OPDSCatalog alloc] init];
    cat.name = name.length > 0 ? name : urlString;
    cat.urlString = urlString;
    [list addObject:cat];
    [self saveCatalogs:list];
}

- (void)removeCatalogAtIndex:(NSUInteger)index {
    NSMutableArray<K93OPDSCatalog *> *list = [[self savedCatalogs] mutableCopy];
    if (index < list.count) {
        [list removeObjectAtIndex:index];
        [self saveCatalogs:list];
    }
}

+ (nullable K93OPDSFeed *)parseFeedData:(NSData *)xmlData
                                baseURL:(NSString *)baseURL
                                  error:(NSError **)error {
    if (!xmlData || xmlData.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93OPDSErrorDomain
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
            *error = delegate.parseError ?: [NSError errorWithDomain:kK93OPDSErrorDomain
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
    NSDictionary *headers = @{@"Accept": @"application/atom+xml, application/xml, text/xml;q=0.9, */*;q=0.1"};
    [[K93HTTPClient sharedClient] requestWithMethod:@"GET"
                                          urlString:urlString
                                            headers:headers
                                               body:nil
                                         completion:^(K93HTTPResponse *response) {
        if (response.error) {
            if (completion) completion(nil, response.error);
            return;
        }
        if (response.statusCode < 200 || response.statusCode >= 300) {
            NSError *err = [NSError errorWithDomain:kK93OPDSErrorDomain
                                               code:response.statusCode
                                           userInfo:@{NSLocalizedDescriptionKey:
                                                          [NSString stringWithFormat:@"OPDS server returned HTTP %ld", (long)response.statusCode]}];
            if (completion) completion(nil, err);
            return;
        }
        NSError *parseErr = nil;
        K93OPDSFeed *feed = [K93OPDSClient parseFeedData:response.body baseURL:urlString error:&parseErr];
        if (completion) completion(feed, parseErr);
    }];
}

- (void)downloadEntry:(K93OPDSEntry *)entry
                 link:(K93OPDSLink *)link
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
