#import "K93WiFiServer.h"
#import "K93MultipartParser.h"
#import "K93BookModel.h"

#include <arpa/inet.h>
#include <errno.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#define K93_HTTP_MAX_HEADER_SIZE 16384
#define K93_HTTP_IO_CHUNK_SIZE   65536

static NSString * const kK93WiFiErrorDomain = @"org.olekkut.k93reader.wifi";

static const char *kK93WebUploadHTML =
"<!DOCTYPE html>\n"
"<html lang=\"en\">\n"
"<head>\n"
"<meta charset=\"utf-8\">\n"
"<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n"
"<title>K93Reader Wi-Fi Transfer</title>\n"
"<style>\n"
":root{--bg:#f7f5f0;--card:#ffffff;--fg:#1e1c1a;--muted:#6d665c;--accent:#2b59c3;--danger:#c0392b;--border:#ddd6cb;}\n"
"@media(prefers-color-scheme:dark){:root{--bg:#121316;--card:#1b1d22;--fg:#e9e6df;--muted:#9aa0a6;--accent:#5c8df6;--danger:#e05a4f;--border:#2e3138;}}\n"
"*{box-sizing:border-box;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;}\n"
"body{margin:0;background:var(--bg);color:var(--fg);padding:20px;}\n"
".wrap{max-width:760px;margin:0 auto;}\n"
"h1{margin:0 0 4px;font-size:1.5rem;}\n"
".sub{color:var(--muted);margin:0 0 18px;font-size:0.92rem;}\n"
".card{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:18px;margin-bottom:16px;}\n"
".drop{border:2px dashed var(--border);border-radius:10px;padding:28px 16px;text-align:center;cursor:pointer;transition:border-color .15s;}\n"
".drop.over{border-color:var(--accent);}\n"
".btn{display:inline-block;background:var(--accent);color:#fff;border:none;border-radius:8px;padding:10px 16px;font-size:0.95rem;cursor:pointer;}\n"
".btn-del{background:transparent;color:var(--danger);border:1px solid var(--danger);border-radius:6px;padding:4px 10px;cursor:pointer;font-size:0.82rem;}\n"
".bar-wrap{height:8px;background:var(--border);border-radius:4px;overflow:hidden;margin-top:12px;display:none;}\n"
".bar{height:100%;width:0;background:var(--accent);transition:width .1s;}\n"
"#status{margin-top:10px;font-size:0.9rem;color:var(--muted);}\n"
"table{width:100%;border-collapse:collapse;}\n"
"th,td{text-align:left;padding:10px 6px;border-bottom:1px solid var(--border);font-size:0.92rem;}\n"
".pill{display:inline-block;padding:2px 7px;border-radius:4px;font-size:0.74rem;font-weight:600;background:var(--border);}\n"
"</style>\n"
"</head>\n"
"<body>\n"
"<div class=\"wrap\">\n"
"<h1>K93Reader Wi-Fi Transfer</h1>\n"
"<p class=\"sub\">Drop EPUB, PDF, DjVu, FB2 (.fb2 / .fb2.zip), MOBI (.mobi / .prc / .azw), RTF, HTML, DOCX, CBZ, Markdown (.md), or TXT files to stream directly to your iPad.</p>\n"
"<div class=\"card\">\n"
"<div id=\"drop\" class=\"drop\">\n"
"<p style=\"margin:0 0 10px\">Drag &amp; drop books here, or choose files</p>\n"
"<input id=\"file\" type=\"file\" multiple accept=\".epub,.pdf,.djvu,.djv,.fb2,.fb2.zip,.zip,.mobi,.prc,.azw,.rtf,.html,.htm,.docx,.cbz,.md,.markdown,.txt\" style=\"display:none\">\n"
"<button class=\"btn\" onclick=\"document.getElementById('file').click()\">Choose Books</button>\n"
"<div class=\"bar-wrap\" id=\"barWrap\"><div class=\"bar\" id=\"bar\"></div></div>\n"
"<div id=\"status\"></div>\n"
"</div>\n"
"</div>\n"
"<div class=\"card\">\n"
"<h2 style=\"margin:0 0 10px;font-size:1.1rem\">Library on iPad</h2>\n"
"<table><thead><tr><th>Title</th><th>Format</th><th>Size</th><th></th></tr></thead><tbody id=\"list\"></tbody></table>\n"
"</div>\n"
"</div>\n"
"<script>\n"
"function fmtBytes(n){if(n<1024)return n+' B';if(n<1048576)return(n/1024).toFixed(1)+' KB';return(n/1048576).toFixed(2)+' MB';}\n"
"function esc(s){return s.replace(/[&<>\"']/g,function(c){return({'&':'&amp;','<':'&lt;','>':'&gt;','\"':'&quot;',\"'\":'&#39;'}[c]);});}\n"
"function loadBooks(){\n"
"  var x=new XMLHttpRequest();x.open('GET','/books');\n"
"  x.onload=function(){if(x.status===200){var arr=JSON.parse(x.responseText),tb=document.getElementById('list');\n"
"    if(!arr.length){tb.innerHTML='<tr><td colspan=\"4\" style=\"color:var(--muted)\">No books yet.</td></tr>';return;}\n"
"    tb.innerHTML=arr.map(function(b){return '<tr><td>'+esc(b.name)+'</td><td><span class=\"pill\">'+esc(b.format)+'</span></td><td>'+fmtBytes(b.size)+'</td><td style=\"text-align:right\"><button class=\"btn-del\" onclick=\"delBook(\\''+encodeURIComponent(b.name)+'\\')\">Delete</button></td></tr>';}).join('');}};\n"
"  x.send();\n"
"}\n"
"function delBook(encName){\n"
"  var x=new XMLHttpRequest();x.open('DELETE','/books/'+encName);\n"
"  x.onload=function(){loadBooks();};x.send();\n"
"}\n"
"function uploadFiles(files){\n"
"  if(!files||!files.length)return;\n"
"  var idx=0,st=document.getElementById('status'),bw=document.getElementById('barWrap'),bar=document.getElementById('bar');\n"
"  bw.style.display='block';\n"
"  function next(){\n"
"    if(idx>=files.length){st.textContent='Upload complete.';bar.style.width='100%';loadBooks();return;}\n"
"    var f=files[idx++],fd=new FormData();fd.append('file',f);\n"
"    st.textContent='Uploading '+f.name+' ('+idx+'/'+files.length+')...';\n"
"    var x=new XMLHttpRequest();x.open('POST','/upload');\n"
"    x.upload.onprogress=function(e){if(e.lengthComputable){bar.style.width=Math.round(e.loaded*100/e.total)+'%';}};\n"
"    x.onload=function(){if(x.status>=200&&x.status<300){next();}else{st.textContent='Failed: '+x.responseText;}};\n"
"    x.onerror=function(){st.textContent='Network error during upload.';};\n"
"    x.send(fd);\n"
"  }\n"
"  next();\n"
"}\n"
"var drop=document.getElementById('drop'),fi=document.getElementById('file');\n"
"fi.onchange=function(){uploadFiles(fi.files);fi.value='';};\n"
"drop.ondragover=function(e){e.preventDefault();drop.classList.add('over');};\n"
"drop.ondragleave=function(){drop.classList.remove('over');};\n"
"drop.ondrop=function(e){e.preventDefault();drop.classList.remove('over');uploadFiles(e.dataTransfer.files);};\n"
"loadBooks();\n"
"</script>\n"
"</body>\n"
"</html>\n";

static BOOL k93_send_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, p + sent, len - sent, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) return NO;
        sent += (size_t)n;
    }
    return YES;
}

static void k93_send_response(int fd, int statusCode, const char *statusText,
                              const char *contentType, const void *body, size_t bodyLen) {
    char header[512];
    int hlen = snprintf(header, sizeof(header),
                        "HTTP/1.1 %d %s\r\n"
                        "Content-Type: %s\r\n"
                        "Content-Length: %zu\r\n"
                        "Connection: close\r\n"
                        "Cache-Control: no-store\r\n"
                        "\r\n",
                        statusCode, statusText, contentType, bodyLen);
    if (hlen > 0) {
        k93_send_all(fd, header, (size_t)hlen);
    }
    if (body && bodyLen > 0) {
        k93_send_all(fd, body, bodyLen);
    }
}

static void k93_send_json(int fd, int statusCode, const char *statusText, NSString *json) {
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    k93_send_response(fd, statusCode, statusText, "application/json; charset=utf-8",
                      data.bytes, data.length);
}

static NSString *k93_escape_json_string(NSString *s) {
    NSMutableString *out = [NSMutableString stringWithCapacity:s.length + 8];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        switch (c) {
            case '"':  [out appendString:@"\\\""]; break;
            case '\\': [out appendString:@"\\\\"]; break;
            case '\b': [out appendString:@"\\b"]; break;
            case '\f': [out appendString:@"\\f"]; break;
            case '\n': [out appendString:@"\\n"]; break;
            case '\r': [out appendString:@"\\r"]; break;
            case '\t': [out appendString:@"\\t"]; break;
            default:
                if (c < 0x20) {
                    [out appendFormat:@"\\u%04x", (unsigned int)c];
                } else {
                    [out appendFormat:@"%C", c];
                }
                break;
        }
    }
    return out;
}

static BOOL k93_is_supported_book_filename(NSString *name) {
    if (name.length == 0 || [name hasPrefix:@"."]) return NO;
    return (K93BookFormatFromPath(name) != K93BookFormatUnknown);
}

@interface K93WiFiServer () {
    int _listenFD;
    dispatch_queue_t _acceptQueue;
    dispatch_queue_t _clientQueue;
}
@property (nonatomic, assign, readwrite) uint16_t boundPort;
@property (nonatomic, assign, readwrite, getter=isRunning) BOOL running;
@property (nonatomic, assign) BOOL loopbackOnly;
@end

@implementation K93WiFiServer

- (instancetype)initWithRootDirectory:(NSString *)rootDirectory {
    self = [super init];
    if (self) {
        _rootDirectory = [rootDirectory copy];
        _listenFD = -1;
        _acceptQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.accept", DISPATCH_QUEUE_SERIAL);
        _clientQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.client", DISPATCH_QUEUE_CONCURRENT);
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (BOOL)startOnPort:(uint16_t)port error:(NSError **)error {
    return [self startOnPort:port loopbackOnly:NO error:error];
}

- (BOOL)startOnPort:(uint16_t)port
       loopbackOnly:(BOOL)loopbackOnly
              error:(NSError **)error {
    if (self.running) {
        return YES;
    }

    /* Ensure root directory exists. */
    NSError *dirErr = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:self.rootDirectory
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirErr]) {
        if (error) *error = dirErr;
        return NO;
    }

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:errno
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to create server socket"}];
        }
        return NO;
    }

    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = loopbackOnly ? htonl(INADDR_LOOPBACK) : htonl(INADDR_ANY);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        int saved = errno;
        close(fd);
        if (error) {
            NSString *msg = [NSString stringWithFormat:@"bind() failed on port %u: %s",
                             (unsigned)port, strerror(saved)];
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:saved
                                     userInfo:@{NSLocalizedDescriptionKey: msg}];
        }
        return NO;
    }

    if (listen(fd, 16) < 0) {
        int saved = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:saved
                                     userInfo:@{NSLocalizedDescriptionKey: @"listen() failed"}];
        }
        return NO;
    }

    struct sockaddr_in actual;
    socklen_t actualLen = sizeof(actual);
    if (getsockname(fd, (struct sockaddr *)&actual, &actualLen) == 0) {
        self.boundPort = ntohs(actual.sin_port);
    } else {
        self.boundPort = port;
    }

    _listenFD = fd;
    self.loopbackOnly = loopbackOnly;
    self.running = YES;

    __weak typeof(self) weakSelf = self;
    dispatch_async(_acceptQueue, ^{
        [weakSelf acceptLoopWithFD:fd];
    });

    return YES;
}

- (void)stop {
    self.running = NO;
    int fd = _listenFD;
    _listenFD = -1;
    if (fd >= 0) {
        shutdown(fd, SHUT_RDWR);
        close(fd);
    }
    self.boundPort = 0;
}

- (void)acceptLoopWithFD:(int)listenFD {
    while (self.running) {
        struct sockaddr_in clientAddr;
        socklen_t clientLen = sizeof(clientAddr);
        int clientFD = accept(listenFD, (struct sockaddr *)&clientAddr, &clientLen);
        if (clientFD < 0) {
            if (errno == EINTR && self.running) continue;
            break;
        }

        int one = 1;
#ifdef SO_NOSIGPIPE
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
        struct timeval tv;
        tv.tv_sec = 30;
        tv.tv_usec = 0;
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        __weak typeof(self) weakSelf = self;
        dispatch_async(_clientQueue, ^{
            @autoreleasepool {
                [weakSelf handleClientFD:clientFD];
            }
        });
    }
}

- (void)handleClientFD:(int)fd {
    uint8_t headerBuf[K93_HTTP_MAX_HEADER_SIZE + 1];
    size_t received = 0;
    size_t headerEnd = 0;
    BOOL foundHeaders = NO;

    while (received < K93_HTTP_MAX_HEADER_SIZE) {
        ssize_t n = recv(fd, headerBuf + received, K93_HTTP_MAX_HEADER_SIZE - received, 0);
        if (n <= 0) {
            close(fd);
            return;
        }
        received += (size_t)n;
        headerBuf[received] = '\0';

        /* Search for "\r\n\r\n" */
        for (size_t i = 0; i + 3 < received; i++) {
            if (headerBuf[i] == '\r' && headerBuf[i + 1] == '\n' &&
                headerBuf[i + 2] == '\r' && headerBuf[i + 3] == '\n') {
                headerEnd = i + 4;
                foundHeaders = YES;
                break;
            }
        }
        if (foundHeaders) break;
    }

    if (!foundHeaders) {
        k93_send_json(fd, 431, "Request Header Fields Too Large",
                      @"{\"ok\":false,\"error\":\"headers too large\"}");
        close(fd);
        return;
    }

    NSString *headerStr = [[NSString alloc] initWithBytes:headerBuf
                                                   length:headerEnd
                                                 encoding:NSUTF8StringEncoding];
    if (!headerStr) {
        headerStr = [[NSString alloc] initWithBytes:headerBuf
                                             length:headerEnd
                                           encoding:NSISOLatin1StringEncoding];
    }
    NSArray<NSString *> *lines = [headerStr componentsSeparatedByString:@"\r\n"];
    if (lines.count == 0) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"empty request\"}");
        close(fd);
        return;
    }

    NSArray<NSString *> *reqParts = [lines[0] componentsSeparatedByString:@" "];
    if (reqParts.count < 2) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"malformed request line\"}");
        close(fd);
        return;
    }

    NSString *method = reqParts[0].uppercaseString;
    NSString *rawPath = reqParts[1];
    NSRange qRange = [rawPath rangeOfString:@"?"];
    NSString *path = (qRange.location != NSNotFound) ? [rawPath substringToIndex:qRange.location] : rawPath;

    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location != NSNotFound) {
            NSString *k = [[line substringToIndex:colon.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
            NSString *v = [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (k.length > 0) {
                headers[k] = v;
            }
        }
    }

    /* Route dispatch */
    if ([method isEqualToString:@"GET"] && ([path isEqualToString:@"/"] || [path isEqualToString:@"/index.html"])) {
        k93_send_response(fd, 200, "OK", "text/html; charset=utf-8",
                          kK93WebUploadHTML, strlen(kK93WebUploadHTML));
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/health"]) {
        k93_send_json(fd, 200, "OK", @"{\"ok\":true,\"app\":\"K93Reader\"}");
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/books"]) {
        [self handleGetBooksFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/upload"]) {
        const uint8_t *initialBody = headerBuf + headerEnd;
        size_t initialBodyLen = received - headerEnd;
        [self handleUploadFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/books/"]) {
        NSString *encodedName = [path substringFromIndex:7];
        [self handleDeleteBookFD:fd encodedName:encodedName];
    } else {
        k93_send_json(fd, 404, "Not Found", @"{\"ok\":false,\"error\":\"not found\"}");
    }

    close(fd);
}

- (void)handleGetBooksFD:(int)fd {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:self.rootDirectory error:nil] ?: @[];
    NSArray<NSString *> *sorted = [items sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];

    NSMutableString *json = [NSMutableString stringWithString:@"["];
    BOOL first = YES;
    for (NSString *name in sorted) {
        if (!k93_is_supported_book_filename(name)) continue;
        NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
        if (!attrs || ![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;
        unsigned long long sz = [attrs[NSFileSize] unsignedLongLongValue];
        NSString *fmt = K93BookFormatBadgeTitle(K93BookFormatFromPath(name));

        if (!first) [json appendString:@","];
        first = NO;
        [json appendFormat:@"{\"name\":\"%@\",\"size\":%llu,\"format\":\"%@\"}",
         k93_escape_json_string(name), sz, k93_escape_json_string(fmt)];
    }
    [json appendString:@"]"];
    k93_send_json(fd, 200, "OK", json);
}

- (void)handleUploadFD:(int)fd
               headers:(NSDictionary<NSString *, NSString *> *)headers
           initialBody:(const uint8_t *)initialBody
        initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *contentType = headers[@"content-type"];
    if (!contentType) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"missing Content-Type\"}");
        return;
    }

    char boundary[K93_MULTIPART_MAX_BOUNDARY];
    if (k93_multipart_extract_boundary(contentType.UTF8String, boundary, sizeof(boundary)) != K93_MP_OK) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"missing multipart boundary\"}");
        return;
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_json(fd, 411, "Length Required", @"{\"ok\":false,\"error\":\"Content-Length required\"}");
        return;
    }
    long long contentLength = [clStr longLongValue];
    if (contentLength <= 0) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"invalid Content-Length\"}");
        return;
    }

    k93_multipart_parser_t *parser = k93_multipart_create(boundary, self.rootDirectory.UTF8String, NULL);
    if (!parser) {
        k93_send_json(fd, 500, "Internal Server Error", @"{\"ok\":false,\"error\":\"parser init failed\"}");
        return;
    }

    k93_mp_status_t status = K93_MP_OK;
    long long remaining = contentLength;

    if (initialBodyLen > 0) {
        size_t take = initialBodyLen;
        if ((long long)take > remaining) {
            take = (size_t)remaining;
        }
        status = k93_multipart_feed(parser, initialBody, take);
        remaining -= (long long)take;
    }

    uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
    if (!ioBuf) {
        k93_multipart_destroy(parser);
        k93_send_json(fd, 500, "Internal Server Error", @"{\"ok\":false,\"error\":\"out of memory\"}");
        return;
    }

    while (remaining > 0 && status == K93_MP_OK) {
        size_t want = K93_HTTP_IO_CHUNK_SIZE;
        if ((long long)want > remaining) {
            want = (size_t)remaining;
        }
        ssize_t n = recv(fd, ioBuf, want, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            status = K93_MP_ERR_IO;
            break;
        }
        if (n == 0) {
            break;
        }
        remaining -= n;
        status = k93_multipart_feed(parser, ioBuf, (size_t)n);
    }

    free(ioBuf);

    if (status == K93_MP_OK) {
        status = k93_multipart_finish(parser);
    }

    if (status != K93_MP_DONE || k93_multipart_files_completed(parser) == 0) {
        k93_multipart_destroy(parser);
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"multipart upload failed\"}");
        return;
    }

    NSString *savedName = [NSString stringWithUTF8String:k93_multipart_last_filename(parser)] ?: @"";
    NSString *savedPath = [NSString stringWithUTF8String:k93_multipart_last_saved_path(parser)] ?: @"";
    uint64_t bytes = k93_multipart_last_file_bytes(parser);
    k93_multipart_destroy(parser);

    NSString *resp = [NSString stringWithFormat:@"{\"ok\":true,\"filename\":\"%@\",\"bytes\":%llu}",
                      k93_escape_json_string(savedName), (unsigned long long)bytes];
    k93_send_json(fd, 200, "OK", resp);

    K93WiFiServerChangeBlock cb = self.onBooksChanged;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(savedPath);
        });
    }
}

- (void)handleDeleteBookFD:(int)fd encodedName:(NSString *)encodedName {
    NSString *decoded = [encodedName stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"invalid filename\"}");
        return;
    }

    /* Strict path traversal rejection BEFORE sanitization. */
    if ([decoded rangeOfString:@"/"].location != NSNotFound ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@".."].location != NSNotFound ||
        [decoded hasPrefix:@"."]) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"path traversal rejected\"}");
        return;
    }

    char sanitized[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(decoded.UTF8String, sanitized, sizeof(sanitized)) != K93_MP_OK) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"bad filename\"}");
        return;
    }

    NSString *safeName = [NSString stringWithUTF8String:sanitized];
    if (![safeName isEqualToString:decoded] || !k93_is_supported_book_filename(safeName)) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"unsupported or unsafe filename\"}");
        return;
    }

    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:fullPath]) {
        k93_send_json(fd, 404, "Not Found", @"{\"ok\":false,\"error\":\"book not found\"}");
        return;
    }

    NSError *rmErr = nil;
    if (![fm removeItemAtPath:fullPath error:&rmErr]) {
        k93_send_json(fd, 500, "Internal Server Error", @"{\"ok\":false,\"error\":\"delete failed\"}");
        return;
    }

    NSString *resp = [NSString stringWithFormat:@"{\"ok\":true,\"deleted\":\"%@\"}",
                      k93_escape_json_string(safeName)];
    k93_send_json(fd, 200, "OK", resp);

    K93WiFiServerChangeBlock cb = self.onBooksChanged;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(nil);
        });
    }
}

- (NSString *)serverURLString {
    NSString *host = self.loopbackOnly ? @"127.0.0.1" : ([K93WiFiServer deviceWiFiIPAddress] ?: @"127.0.0.1");
    return [NSString stringWithFormat:@"http://%@:%u", host, (unsigned)self.boundPort];
}

+ (nullable NSString *)deviceWiFiIPAddress {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0 || !interfaces) {
        return nil;
    }

    NSString *en0Addr = nil;
    NSString *fallbackAddr = nil;

    for (struct ifaddrs *cur = interfaces; cur != NULL; cur = cur->ifa_next) {
        if (!cur->ifa_addr || cur->ifa_addr->sa_family != AF_INET) continue;
        if (!(cur->ifa_flags & IFF_UP) || (cur->ifa_flags & IFF_LOOPBACK)) continue;

        char ipBuf[INET_ADDRSTRLEN];
        const struct sockaddr_in *sin = (const struct sockaddr_in *)cur->ifa_addr;
        if (!inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf))) continue;

        NSString *ifName = [NSString stringWithUTF8String:cur->ifa_name ?: ""];
        NSString *ipStr = [NSString stringWithUTF8String:ipBuf];
        if ([ifName isEqualToString:@"en0"]) {
            en0Addr = ipStr;
            break;
        } else if (!fallbackAddr && [ifName hasPrefix:@"en"]) {
            fallbackAddr = ipStr;
        }
    }

    freeifaddrs(interfaces);
    return en0Addr ?: fallbackAddr;
}

@end
