#import "K93WiFiServer.h"
#import "K93MultipartParser.h"
#import "K93BookModel.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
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
#define K93_MAX_RECENT_UPLOADS   50

NSString * const K93WiFiServerDidUploadFileNotification = @"K93WiFiServerDidUploadFileNotification";
NSString * const K93WiFiServerDidDeleteFileNotification = @"K93WiFiServerDidDeleteFileNotification";
NSString * const K93WiFiServerStateDidChangeNotification = @"K93WiFiServerStateDidChangeNotification";

NSString * const K93WiFiServerFilenameKey = @"filename";
NSString * const K93WiFiServerFilePathKey = @"filePath";
NSString * const K93WiFiServerBytesKey = @"bytes";
NSString * const K93WiFiServerUploadCountKey = @"uploadCount";

static NSString * const kK93WiFiErrorDomain = @"org.olekkut.k93reader.wifi";

static const char *kK93WebUploadHTML =
"<!DOCTYPE html>\n"
"<html lang=\"en\">\n"
"<head>\n"
"<meta charset=\"utf-8\">\n"
"<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n"
"<title>K93Reader Wi-Fi Transfer</title>\n"
"<style>\n"
":root{--bg:#f7f5f0;--card:#ffffff;--card2:#f2efe8;--fg:#1c1b18;--muted:#6e685f;--accent:#2b59c3;--accent-soft:rgba(43,89,195,.10);--ok:#1e8e5a;--danger:#c0392b;--border:#e2dcd1;--shadow:0 2px 10px rgba(28,27,24,.06);}\n"
"@media(prefers-color-scheme:dark){:root{--bg:#14161a;--card:#1c1f26;--card2:#252932;--fg:#eceae4;--muted:#9aa1ad;--accent:#5c8df6;--accent-soft:rgba(92,141,246,.14);--ok:#36b37e;--danger:#e56458;--border:#2d323d;--shadow:0 2px 12px rgba(0,0,0,.35);}}\n"
"*{box-sizing:border-box;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;}\n"
"body{margin:0;background:var(--bg);color:var(--fg);padding:20px 16px 40px;-webkit-font-smoothing:antialiased;}\n"
".wrap{max-width:860px;margin:0 auto;}\n"
".hdr{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px;margin-bottom:18px;}\n"
".brand{display:flex;align-items:center;gap:10px;}\n"
".logo{width:38px;height:38px;border-radius:10px;background:var(--accent);color:#fff;font-weight:700;font-size:1rem;display:flex;align-items:center;justify-content:center;letter-spacing:-.5px;}\n"
"h1{margin:0;font-size:1.35rem;line-height:1.2;}\n"
".sub{color:var(--muted);margin:3px 0 0;font-size:0.86rem;}\n"
".badge-live{display:inline-flex;align-items:center;gap:7px;padding:6px 12px;border-radius:999px;background:var(--card);border:1px solid var(--border);font-size:0.82rem;color:var(--muted);box-shadow:var(--shadow);}\n"
".dot{width:8px;height:8px;border-radius:50%;background:var(--ok);box-shadow:0 0 0 3px rgba(30,142,90,.2);}\n"
".card{background:var(--card);border:1px solid var(--border);border-radius:14px;padding:18px;margin-bottom:16px;box-shadow:var(--shadow);}\n"
".drop{border:2px dashed var(--border);border-radius:12px;padding:28px 18px;text-align:center;cursor:pointer;transition:border-color .15s,background .15s;}\n"
".drop.over{border-color:var(--accent);background:var(--accent-soft);}\n"
".drop-title{margin:0 0 6px;font-size:1.05rem;font-weight:600;}\n"
".drop-hint{margin:0 0 14px;font-size:0.83rem;color:var(--muted);line-height:1.45;}\n"
".btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;background:var(--accent);color:#fff;border:none;border-radius:9px;padding:10px 18px;font-size:0.92rem;font-weight:600;cursor:pointer;text-decoration:none;}\n"
".btn:hover{opacity:.92;}\n"
".btn-sm{padding:5px 10px;font-size:0.8rem;border-radius:7px;font-weight:600;cursor:pointer;text-decoration:none;display:inline-block;}\n"
".btn-dl{background:var(--card2);color:var(--fg);border:1px solid var(--border);margin-right:6px;}\n"
".btn-dl:hover{border-color:var(--accent);color:var(--accent);}\n"
".btn-del{background:transparent;color:var(--danger);border:1px solid var(--danger);}\n"
".btn-del:hover{background:var(--danger);color:#fff;}\n"
".qwrap{margin-top:16px;display:none;}\n"
".qhdr{display:flex;justify-content:space-between;align-items:center;font-size:0.85rem;margin-bottom:6px;}\n"
".qhdr strong{font-weight:600;}\n"
".bar-wrap{height:7px;background:var(--card2);border-radius:999px;overflow:hidden;}\n"
".bar{height:100%;width:0;background:var(--accent);transition:width .12s;border-radius:999px;}\n"
".bar.ok{background:var(--ok);}\n"
".bar.err{background:var(--danger);}\n"
".qlist{margin-top:10px;display:flex;flex-direction:column;gap:8px;max-height:240px;overflow-y:auto;}\n"
".qitem{background:var(--card2);border:1px solid var(--border);border-radius:9px;padding:9px 11px;}\n"
".qrow{display:flex;justify-content:space-between;align-items:center;gap:8px;font-size:0.84rem;margin-bottom:5px;}\n"
".qname{font-weight:500;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;}\n"
".qmeta{color:var(--muted);font-size:0.78rem;white-space:nowrap;}\n"
".toolbar{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:10px;margin-bottom:12px;}\n"
".toolbar h2{margin:0;font-size:1.08rem;}\n"
".stats{font-size:0.82rem;color:var(--muted);}\n"
".search{width:100%;max-width:300px;padding:8px 12px;border-radius:9px;border:1px solid var(--border);background:var(--card2);color:var(--fg);font-size:0.88rem;outline:none;}\n"
".search:focus{border-color:var(--accent);}\n"
".chips{display:flex;flex-wrap:wrap;gap:6px;margin-bottom:12px;}\n"
".chip{border:1px solid var(--border);background:var(--card2);color:var(--muted);border-radius:999px;padding:4px 11px;font-size:0.78rem;font-weight:600;cursor:pointer;}\n"
".chip.on{background:var(--accent);border-color:var(--accent);color:#fff;}\n"
".tbl-wrap{overflow-x:auto;}\n"
"table{width:100%;border-collapse:collapse;}\n"
"th,td{text-align:left;padding:10px 8px;border-bottom:1px solid var(--border);font-size:0.88rem;vertical-align:middle;}\n"
"th{font-size:0.76rem;text-transform:uppercase;letter-spacing:.04em;color:var(--muted);font-weight:600;}\n"
"tr:last-child td{border-bottom:none;}\n"
".fname{font-weight:500;word-break:break-word;}\n"
".pill{display:inline-block;padding:2px 8px;border-radius:5px;font-size:0.72rem;font-weight:700;color:#fff;letter-spacing:.03em;}\n"
".p-EPUB{background:#2e75c7;}.p-PDF{background:#c23833;}.p-DJVU{background:#17858f;}\n"
".p-FB2{background:#d1751f;}.p-MOBI{background:#424db3;}.p-RTF{background:#945733;}\n"
".p-HTML{background:#d65242;}.p-DOCX{background:#2457a3;}.p-CBZ{background:#8f47b8;}\n"
".p-MD{background:#2e8f66;}.p-TXT{background:#737880;}.p-DEF{background:#5c6370;}\n"
".acts{text-align:right;white-space:nowrap;}\n"
".empty{text-align:center;color:var(--muted);padding:26px 10px;}\n"
"@media(max-width:600px){.toolbar{flex-direction:column;align-items:stretch;}.search{max-width:none;}th:nth-child(3),td:nth-child(3){display:none;}}\n"
"</style>\n"
"</head>\n"
"<body>\n"
"<div class=\"wrap\">\n"
"<div class=\"hdr\">\n"
"<div class=\"brand\"><div class=\"logo\">K93</div><div><h1>K93Reader Wi-Fi Transfer</h1><p class=\"sub\">Direct local streaming to your iPad &mdash; zero cloud, zero size limits</p></div></div>\n"
"<div class=\"badge-live\"><span class=\"dot\"></span><span id=\"liveStat\">Connected</span></div>\n"
"</div>\n"
"<div class=\"card\">\n"
"<div id=\"drop\" class=\"drop\">\n"
"<p class=\"drop-title\">Drag &amp; drop books here</p>\n"
"<p class=\"drop-hint\">Supports EPUB, PDF, DjVu, FB2 (.fb2 / .fb2.zip), MOBI (.mobi / .prc / .azw), RTF, HTML, DOCX, CBZ, Markdown (.md), and TXT.</p>\n"
"<input id=\"file\" type=\"file\" multiple accept=\".epub,.pdf,.djvu,.djv,.fb2,.fb2.zip,.zip,.mobi,.prc,.azw,.rtf,.html,.htm,.docx,.cbz,.md,.markdown,.txt\" style=\"display:none\">\n"
"<button class=\"btn\" type=\"button\" id=\"pickBtn\">Choose Books</button>\n"
"</div>\n"
"<div class=\"qwrap\" id=\"qwrap\">\n"
"<div class=\"qhdr\"><strong id=\"qtitle\">Upload Queue</strong><span class=\"qmeta\" id=\"qoverall\">0%</span></div>\n"
"<div class=\"bar-wrap\"><div class=\"bar\" id=\"overallBar\"></div></div>\n"
"<div class=\"qlist\" id=\"qlist\"></div>\n"
"</div>\n"
"</div>\n"
"<div class=\"card\">\n"
"<div class=\"toolbar\">\n"
"<div><h2>Library on iPad</h2><div class=\"stats\" id=\"libStats\">Loading library...</div></div>\n"
"<input id=\"search\" class=\"search\" type=\"search\" placeholder=\"Search books or format...\">\n"
"</div>\n"
"<div class=\"chips\" id=\"chips\"></div>\n"
"<div class=\"tbl-wrap\"><table><thead><tr><th>File</th><th>Format</th><th>Size</th><th style=\"text-align:right\">Actions</th></tr></thead><tbody id=\"list\"></tbody></table></div>\n"
"</div>\n"
"</div>\n"
"<script>\n"
"var allBooks=[],activeFmt='ALL',query='',queue=[],uploading=false;\n"
"var badgeMap={EPUB:'p-EPUB',PDF:'p-PDF',DJVU:'p-DJVU',FB2:'p-FB2',MOBI:'p-MOBI',RTF:'p-RTF',HTML:'p-HTML',DOCX:'p-DOCX',CBZ:'p-CBZ',MD:'p-MD',TXT:'p-TXT'};\n"
"function fmtBytes(n){if(n<1024)return n+' B';if(n<1048576)return(n/1024).toFixed(1)+' KB';return(n/1048576).toFixed(2)+' MB';}\n"
"function esc(s){return String(s).replace(/[&<>\"']/g,function(c){return({'&':'&amp;','<':'&lt;','>':'&gt;','\"':'&quot;',\"'\":'&#39;'}[c]);});}\n"
"function pillCls(fmt){var k=String(fmt||'').toUpperCase();return badgeMap[k]||'p-DEF';}\n"
"function renderChips(){\n"
"  var counts={ALL:allBooks.length};\n"
"  for(var i=0;i<allBooks.length;i++){var f=String(allBooks[i].format||'OTHER').toUpperCase();counts[f]=(counts[f]||0)+1;}\n"
"  var order=['ALL','PDF','DJVU','EPUB','FB2','MOBI','RTF','CBZ','HTML','DOCX','MD','TXT'];\n"
"  var html='';\n"
"  for(var j=0;j<order.length;j++){\n"
"    var key=order[j];\n"
"    if(key!=='ALL'&&!counts[key])continue;\n"
"    var lbl=(key==='ALL'?'All':(key==='DJVU'?'DjVu':key))+' ('+(counts[key]||0)+')';\n"
"    html+='<button type=\"button\" class=\"chip'+(activeFmt===key?' on':'')+'\" data-fmt=\"'+key+'\">'+lbl+'</button>';\n"
"  }\n"
"  var box=document.getElementById('chips');box.innerHTML=html;\n"
"  var btns=box.getElementsByTagName('button');\n"
"  for(var k=0;k<btns.length;k++){btns[k].onclick=function(){activeFmt=this.getAttribute('data-fmt');renderChips();renderList();};}\n"
"}\n"
"function renderList(){\n"
"  var tb=document.getElementById('list'),q=query.toLowerCase(),shown=[];\n"
"  var totalSz=0;\n"
"  for(var i=0;i<allBooks.length;i++){\n"
"    var b=allBooks[i];totalSz+=(b.size||0);\n"
"    var bf=String(b.format||'').toUpperCase();\n"
"    if(activeFmt!=='ALL'&&bf!==activeFmt)continue;\n"
"    if(q&&b.name.toLowerCase().indexOf(q)===-1&&bf.toLowerCase().indexOf(q)===-1)continue;\n"
"    shown.push(b);\n"
"  }\n"
"  document.getElementById('libStats').textContent=allBooks.length+' book'+(allBooks.length===1?'':'s')+' \\u00b7 '+fmtBytes(totalSz)+(shown.length!==allBooks.length?' (showing '+shown.length+')':'');\n"
"  if(!shown.length){tb.innerHTML='<tr><td colspan=\"4\" class=\"empty\">'+(allBooks.length?'No matching books.':'No books on iPad yet. Drop files above to transfer.')+'</td></tr>';return;}\n"
"  var rows='';\n"
"  for(var m=0;m<shown.length;m++){\n"
"    var bk=shown[m],enc=encodeURIComponent(bk.name);\n"
"    rows+='<tr><td class=\"fname\">'+esc(bk.name)+'</td><td><span class=\"pill '+pillCls(bk.format)+'\">'+esc(bk.format)+'</span></td><td>'+fmtBytes(bk.size)+'</td><td class=\"acts\"><a class=\"btn-sm btn-dl\" href=\"/books/'+enc+'\" download=\"'+esc(bk.name)+'\">Download</a><button type=\"button\" class=\"btn-sm btn-del\" onclick=\"delBook(\\''+enc+'\\',this)\">Delete</button></td></tr>';\n"
"  }\n"
"  tb.innerHTML=rows;\n"
"}\n"
"function loadBooks(){\n"
"  var x=new XMLHttpRequest();x.open('GET','/books');\n"
"  x.onload=function(){if(x.status===200){try{allBooks=JSON.parse(x.responseText)||[];}catch(e){allBooks=[];}renderChips();renderList();document.getElementById('liveStat').textContent='Connected \\u00b7 '+allBooks.length+' books';}};\n"
"  x.onerror=function(){document.getElementById('liveStat').textContent='Connection lost';};\n"
"  x.send();\n"
"}\n"
"function delBook(encName,btn){\n"
"  var name=decodeURIComponent(encName);\n"
"  if(!confirm('Delete \"'+name+'\" from iPad?'))return;\n"
"  if(btn)btn.disabled=true;\n"
"  var x=new XMLHttpRequest();x.open('DELETE','/books/'+encName);\n"
"  x.onload=function(){loadBooks();};x.onerror=function(){if(btn)btn.disabled=false;};x.send();\n"
"}\n"
"function updateOverall(){\n"
"  var tot=0,doneBytes=0,doneCnt=0,errCnt=0;\n"
"  for(var i=0;i<queue.length;i++){tot+=Math.max(1,queue[i].file.size);doneBytes+=queue[i].loaded;if(queue[i].state==='done')doneCnt++;if(queue[i].state==='err')errCnt++;}\n"
"  var pct=tot?Math.min(100,Math.round(doneBytes*100/tot)):0;\n"
"  var ob=document.getElementById('overallBar');ob.style.width=pct+'%';\n"
"  ob.className='bar'+(doneCnt+errCnt===queue.length?(errCnt?' err':' ok'):'');\n"
"  document.getElementById('qoverall').textContent=doneCnt+'/'+queue.length+' done ('+pct+'%)';\n"
"  document.getElementById('qtitle').textContent=(doneCnt+errCnt===queue.length)?(errCnt?'Transfer finished with errors':'All uploads complete'):'Uploading to iPad...';\n"
"}\n"
"function enqueueFiles(files){\n"
"  if(!files||!files.length)return;\n"
"  var qw=document.getElementById('qwrap'),ql=document.getElementById('qlist');\n"
"  qw.style.display='block';\n"
"  for(var i=0;i<files.length;i++){\n"
"    var f=files[i],id='qi_'+Date.now()+'_'+i;\n"
"    var item={id:id,file:f,loaded:0,state:'queued'};\n"
"    queue.push(item);\n"
"    var div=document.createElement('div');div.className='qitem';div.id=id;\n"
"    div.innerHTML='<div class=\"qrow\"><span class=\"qname\">'+esc(f.name)+'</span><span class=\"qmeta\" id=\"'+id+'_st\">Queued \\u00b7 '+fmtBytes(f.size)+'</span></div><div class=\"bar-wrap\"><div class=\"bar\" id=\"'+id+'_b\"></div></div>';\n"
"    ql.appendChild(div);\n"
"  }\n"
"  updateOverall();\n"
"  if(!uploading)pumpQueue();\n"
"}\n"
"function pumpQueue(){\n"
"  var next=null;\n"
"  for(var i=0;i<queue.length;i++){if(queue[i].state==='queued'){next=queue[i];break;}}\n"
"  if(!next){uploading=false;updateOverall();loadBooks();return;}\n"
"  uploading=true;next.state='sending';\n"
"  var stEl=document.getElementById(next.id+'_st'),bEl=document.getElementById(next.id+'_b');\n"
"  stEl.textContent='0% \\u00b7 '+fmtBytes(next.file.size);\n"
"  var fd=new FormData();fd.append('file',next.file);\n"
"  var x=new XMLHttpRequest();x.open('POST','/upload');\n"
"  x.upload.onprogress=function(e){if(e.lengthComputable){next.loaded=Math.min(next.file.size,e.loaded);var p=Math.round(e.loaded*100/e.total);bEl.style.width=p+'%';stEl.textContent=p+'% \\u00b7 '+fmtBytes(e.loaded)+' / '+fmtBytes(e.total);updateOverall();}};\n"
"  x.onload=function(){\n"
"    if(x.status>=200&&x.status<300){next.state='done';next.loaded=next.file.size;bEl.style.width='100%';bEl.className='bar ok';stEl.textContent='Uploaded \\u00b7 '+fmtBytes(next.file.size);}\n"
"    else{next.state='err';bEl.className='bar err';stEl.textContent='Failed ('+x.status+')';}\n"
"    updateOverall();loadBooks();pumpQueue();\n"
"  };\n"
"  x.onerror=function(){next.state='err';bEl.className='bar err';stEl.textContent='Network error';updateOverall();pumpQueue();};\n"
"  x.send(fd);\n"
"}\n"
"var drop=document.getElementById('drop'),fi=document.getElementById('file');\n"
"document.getElementById('pickBtn').onclick=function(e){e.stopPropagation();fi.click();};\n"
"drop.onclick=function(){fi.click();};\n"
"fi.onchange=function(){enqueueFiles(fi.files);fi.value='';};\n"
"drop.ondragover=function(e){e.preventDefault();drop.classList.add('over');};\n"
"drop.ondragleave=function(){drop.classList.remove('over');};\n"
"drop.ondrop=function(e){e.preventDefault();drop.classList.remove('over');enqueueFiles(e.dataTransfer.files);};\n"
"document.getElementById('search').oninput=function(){query=this.value||'';renderList();};\n"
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

static NSString * _Nullable k93_validate_book_url_name(NSString *encodedName) {
    NSString *decoded = [encodedName stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0) return nil;

    /* Strict path traversal rejection BEFORE sanitization. */
    if ([decoded rangeOfString:@"/"].location != NSNotFound ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@".."].location != NSNotFound ||
        [decoded hasPrefix:@"."]) {
        return nil;
    }

    char sanitized[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(decoded.UTF8String, sanitized, sizeof(sanitized)) != K93_MP_OK) {
        return nil;
    }

    NSString *safeName = [NSString stringWithUTF8String:sanitized];
    if (![safeName isEqualToString:decoded] || !k93_is_supported_book_filename(safeName)) {
        return nil;
    }
    return safeName;
}

@interface K93WiFiServer () {
    int _listenFD;
    dispatch_queue_t _acceptQueue;
    dispatch_queue_t _clientQueue;
    dispatch_queue_t _statsQueue;
    NSUInteger _uploadedCount;
    uint64_t _uploadedBytes;
    NSMutableArray<NSString *> *_recentUploads;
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
        _statsQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.stats", DISPATCH_QUEUE_SERIAL);
        _recentUploads = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    [self stop];
}

- (NSUInteger)uploadedFileCount {
    __block NSUInteger val = 0;
    dispatch_sync(_statsQueue, ^{
        val = self->_uploadedCount;
    });
    return val;
}

- (uint64_t)totalUploadedBytes {
    __block uint64_t val = 0;
    dispatch_sync(_statsQueue, ^{
        val = self->_uploadedBytes;
    });
    return val;
}

- (NSArray<NSString *> *)recentUploadedFilenames {
    __block NSArray<NSString *> *copy = nil;
    dispatch_sync(_statsQueue, ^{
        copy = [self->_recentUploads copy];
    });
    return copy ?: @[];
}

- (void)resetUploadStats {
    dispatch_sync(_statsQueue, ^{
        self->_uploadedCount = 0;
        self->_uploadedBytes = 0;
        [self->_recentUploads removeAllObjects];
    });
}

- (void)notifyStateChangeOnMain {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        id<K93WiFiServerDelegate> del = strongSelf.delegate;
        if ([del respondsToSelector:@selector(wifiServerDidChangeState:)]) {
            [del wifiServerDidChangeState:strongSelf];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerStateDidChangeNotification
                                                            object:strongSelf];
    });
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

    [self resetUploadStats];

    _listenFD = fd;
    self.loopbackOnly = loopbackOnly;
    self.running = YES;

    __weak typeof(self) weakSelf = self;
    dispatch_async(_acceptQueue, ^{
        [weakSelf acceptLoopWithFD:fd];
    });

    [self notifyStateChangeOnMain];
    return YES;
}

- (void)stop {
    BOOL wasRunning = self.running;
    self.running = NO;
    int fd = _listenFD;
    _listenFD = -1;
    if (fd >= 0) {
        shutdown(fd, SHUT_RDWR);
        close(fd);
    }
    self.boundPort = 0;
    if (wasRunning) {
        [self notifyStateChangeOnMain];
    }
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
        NSString *json = [NSString stringWithFormat:@"{\"ok\":true,\"app\":\"K93Reader\",\"version\":\"0.3.0\",\"uploads\":%lu}",
                          (unsigned long)[self uploadedFileCount]];
        k93_send_json(fd, 200, "OK", json);
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/books"]) {
        [self handleGetBooksFD:fd];
    } else if ([method isEqualToString:@"GET"] && [path hasPrefix:@"/books/"]) {
        NSString *encodedName = [path substringFromIndex:7];
        [self handleDownloadBookFD:fd encodedName:encodedName];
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
        NSDate *modDate = attrs[NSFileModificationDate];
        long long mtime = modDate ? (long long)[modDate timeIntervalSince1970] : 0;
        NSString *fmt = K93BookFormatBadgeTitle(K93BookFormatFromPath(name));

        if (!first) [json appendString:@","];
        first = NO;
        [json appendFormat:@"{\"name\":\"%@\",\"size\":%llu,\"format\":\"%@\",\"mtime\":%lld}",
         k93_escape_json_string(name), sz, k93_escape_json_string(fmt), mtime];
    }
    [json appendString:@"]"];
    k93_send_json(fd, 200, "OK", json);
}

- (void)handleDownloadBookFD:(int)fd encodedName:(NSString *)encodedName {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_json(fd, 400, "Bad Request", @"{\"ok\":false,\"error\":\"invalid or unsafe filename\"}");
        return;
    }

    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    int fileFD = open(fullPath.UTF8String, O_RDONLY);
    if (fileFD < 0) {
        k93_send_json(fd, 404, "Not Found", @"{\"ok\":false,\"error\":\"book not found\"}");
        return;
    }

    struct stat st;
    if (fstat(fileFD, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fileFD);
        k93_send_json(fd, 404, "Not Found", @"{\"ok\":false,\"error\":\"book not found\"}");
        return;
    }

    NSString *dispName = [safeName stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
    char header[1024];
    int hlen = snprintf(header, sizeof(header),
                        "HTTP/1.1 200 OK\r\n"
                        "Content-Type: application/octet-stream\r\n"
                        "Content-Length: %llu\r\n"
                        "Content-Disposition: attachment; filename=\"%s\"\r\n"
                        "Connection: close\r\n"
                        "Cache-Control: no-store\r\n"
                        "\r\n",
                        (unsigned long long)st.st_size,
                        dispName.UTF8String);
    if (hlen <= 0 || !k93_send_all(fd, header, (size_t)hlen)) {
        close(fileFD);
        return;
    }

    uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
    if (ioBuf) {
        for (;;) {
            ssize_t n = read(fileFD, ioBuf, K93_HTTP_IO_CHUNK_SIZE);
            if (n < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (n == 0) break;
            if (!k93_send_all(fd, ioBuf, (size_t)n)) break;
        }
        free(ioBuf);
    }
    close(fileFD);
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

    __block NSUInteger newCount = 0;
    dispatch_sync(_statsQueue, ^{
        self->_uploadedCount += 1;
        self->_uploadedBytes += bytes;
        if (savedName.length > 0) {
            [self->_recentUploads insertObject:savedName atIndex:0];
            if (self->_recentUploads.count > K93_MAX_RECENT_UPLOADS) {
                [self->_recentUploads removeLastObject];
            }
        }
        newCount = self->_uploadedCount;
    });

    NSString *resp = [NSString stringWithFormat:@"{\"ok\":true,\"filename\":\"%@\",\"bytes\":%llu}",
                      k93_escape_json_string(savedName), (unsigned long long)bytes];
    k93_send_json(fd, 200, "OK", resp);

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        K93WiFiServerChangeBlock cb = strongSelf.onBooksChanged;
        if (cb) {
            cb(savedPath);
        }
        id<K93WiFiServerDelegate> del = strongSelf.delegate;
        if ([del respondsToSelector:@selector(wifiServer:didUploadFile:path:bytes:)]) {
            [del wifiServer:strongSelf didUploadFile:savedName path:savedPath bytes:bytes];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerDidUploadFileNotification
                                                            object:strongSelf
                                                          userInfo:@{
                                                              K93WiFiServerFilenameKey: savedName,
                                                              K93WiFiServerFilePathKey: savedPath,
                                                              K93WiFiServerBytesKey: @(bytes),
                                                              K93WiFiServerUploadCountKey: @(newCount)
                                                          }];
    });
}

- (void)handleDeleteBookFD:(int)fd encodedName:(NSString *)encodedName {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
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

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        K93WiFiServerChangeBlock cb = strongSelf.onBooksChanged;
        if (cb) {
            cb(nil);
        }
        id<K93WiFiServerDelegate> del = strongSelf.delegate;
        if ([del respondsToSelector:@selector(wifiServer:didDeleteFile:)]) {
            [del wifiServer:strongSelf didDeleteFile:safeName];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerDidDeleteFileNotification
                                                            object:strongSelf
                                                          userInfo:@{K93WiFiServerFilenameKey: safeName}];
    });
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
