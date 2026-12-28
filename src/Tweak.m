//
//  HOST38 — rewrite dylib
//
//  Переделано из набора HOST38 (EtcHostsURLProtocol + hookURL + lanjie):
//  раньше домены ГЛУШИЛИСЬ (возврат "" или подмена на 127.0.0.1),
//  теперь они ПЕРЕПИСЫВАЮТСЯ на свой сервер (kH38TargetHost).
//
//  Сборка: см. build.sh / .github/workflows/build.yml
//  Инъекция: dylib кладётся в IPA (ESign / insert_dylib и т.п.) — substrate не нужен.
//

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <dispatch/dispatch.h>

#pragma mark - Настройки

/// Куда перенаправляем все перехваченные запросы
static NSString *const kH38TargetScheme = @"https";
static NSString *const kH38TargetHost   = @"fragrant-truth-7826.deraate6.workers.dev";

/// YES = сохранять путь/query/fragment оригинала  -> https://target/iedsafe/Client/ios/2131/config2.xml
/// NO  = всё бросать на корень воркера            -> https://target/
static const BOOL kH38KeepPath = YES;

/// YES = переписывать ВСЕ http/https URL, а не только домены из списка.
/// Осторожно: ломает вообще всю сеть приложения (включая лиц. серверы игры).
static const BOOL kH38RewriteAllHosts = NO;

/// Старое поведение hookURL: удалять ~/Documents/ano_tmp (делается одним таймером, а не каждым вызовом)
static const BOOL kH38CleanAnoTmp = YES;

/// Старое поведение hookURL: подмена ссылки проверки лица jiazhang.qq.com на parent.html
static const BOOL kH38KeepJiazhangBypass = YES;

/// Логировать переписывание в консоль (для отладки)
static const BOOL kH38VerboseLog = NO;

#define H38Log(fmt, ...) do { if (kH38VerboseLog) NSLog((@"[HOST38] " fmt), ##__VA_ARGS__); } while (0)

#pragma mark - Список доменов

static NSArray<NSString *> *H38HostList(void) {
    static NSArray<NSString *> *list;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        list = @[
            // античит (ACE)
            @"down.anticheatexpert.com",
            @"nj.cschannel.anticheatexpert.com",

            // Tencent / PUBG Mobile
            @"down.pandora.qq.com",
            @"ios.crashsight.qq.com",
            @"ios.bugly.qq.com",
            @"cs.mbgame.gamesafe.qq.com",
            @"img.ssl.msdk.qq.com",
            @"jsonatm.broker.tplay.qq.com",
            @"nggproxy.3g.qq.com",
            @"idcconfig.gcloud.qq.com",
            @"cloudctrl.gcloud.qq.com",
            @"gpcloud.tgpa.qq.com",
            @"anubisware.net",

            // TPNS / push
            @"stat.tpns.sh.tencent.com",
            @"guid.guid.tpns.sh.tencent.com",
            @"stat.guid.tpns.sh.tencent.com",
        ];
    });
    return list;
}

static NSDictionary<NSString *, NSString *> *H38ExactRules(void) {
    static NSDictionary<NSString *, NSString *> *rules;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (kH38KeepJiazhangBypass) {
            rules = @{
                @"https://jiazhang.qq.com/healthy/dist/faceRecognition/guide.html":
                    @"https://jiazhang.qq.com/wap/family/dist/msdk/parent.html",
            };
        } else {
            rules = @{};
        }
    });
    return rules;
}

static BOOL H38IsListedHost(NSString *host) {
    if (host.length == 0) return NO;
    NSString *h = host.lowercaseString;
    for (NSString *d in H38HostList()) {
        if ([h isEqualToString:d]) return YES;
        if ([h hasSuffix:[@"." stringByAppendingString:d]]) return YES;
    }
    return NO;
}

static BOOL H38IsDigits(NSString *s) {
    if (s.length == 0) return NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar ch = [s characterAtIndex:i];
        if (ch < '0' || ch > '9') return NO;
    }
    return YES;
}

/// Достаёт host из "user:pass@host:port", "[::1]:443" и т.п.
static NSString *H38HostFromAuthority(NSString *authority) {
    NSString *a = authority;
    NSRange at = [a rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location != NSNotFound) {
        a = [a substringFromIndex:NSMaxRange(at)];
    }
    if ([a hasPrefix:@"["]) {
        NSRange close = [a rangeOfString:@"]"];
        if (close.location != NSNotFound) {
            return [a substringToIndex:NSMaxRange(close)];
        }
        return a;
    }
    NSRange colon = [a rangeOfString:@":" options:NSBackwardsSearch];
    if (colon.location != NSNotFound) {
        NSString *port = [a substringFromIndex:NSMaxRange(colon)];
        if (H38IsDigits(port)) {
            return [a substringToIndex:colon.location];
        }
    }
    return a;
}

#pragma mark - Переписывание URL

/// Возвращает НОВУЮ строку URL или original, если трогать не нужно.
static NSString *H38RewriteString(NSString *original) {
    if (original.length < 8) return original; // даже "http://a/b" длиннее

    NSDictionary<NSString *, NSString *> *exactRules = H38ExactRules();
    NSString *exact = exactRules[original];
    if (exact.length > 0) {
        H38Log(@"exact  %@ -> %@", original, exact);
        return exact;
    }

    NSRange sep = [original rangeOfString:@"://"];
    if (sep.location == NSNotFound) return original;

    NSString *scheme = [[original substringToIndex:sep.location] lowercaseString];
    if (!([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) return original;

    NSUInteger hostStart = NSMaxRange(sep);
    NSCharacterSet *delims = [NSCharacterSet characterSetWithCharactersInString:@"/?#"];
    NSRange r = [original rangeOfCharacterFromSet:delims
                                          options:0
                                            range:NSMakeRange(hostStart, original.length - hostStart)];
    NSUInteger tailStart = (r.location == NSNotFound) ? original.length : r.location;

    NSString *authority = [original substringWithRange:NSMakeRange(hostStart, tailStart - hostStart)];
    NSString *host = H38HostFromAuthority(authority);
    if (host.length == 0) return original;

    if ([[host lowercaseString] isEqualToString:kH38TargetHost]) return original; // уже наш адрес
    if (!kH38RewriteAllHosts && !H38IsListedHost(host)) return original;

    NSMutableString *out = [NSMutableString stringWithFormat:@"%@://%@", kH38TargetScheme, kH38TargetHost];
    if (kH38KeepPath) {
        if (tailStart < original.length) {
            [out appendString:[original substringFromIndex:tailStart]];
        } else {
            [out appendString:@"/"];
        }
    } else {
        [out appendString:@"/"];
    }

    if ([out isEqualToString:original]) return original;
    H38Log(@"rewrite %@ -> %@", original, out);
    return out;
}

static NSURL *H38RewrittenURL(NSURL *url) {
    if (url == nil) return nil;
    NSString *orig = url.absoluteString;
    if (orig.length == 0) return url;
    NSString *dst = H38RewriteString(orig);
    if (dst == nil || [dst isEqualToString:orig]) return url;
    NSURL *newURL = [NSURL URLWithString:dst];
    return newURL ?: url;
}

static NSURLRequest *H38RewrittenRequest(NSURLRequest *request) {
    if (request == nil) return nil;
    NSURL *u = request.URL;
    if (u == nil) return request;

    NSString *orig = u.absoluteString;
    NSString *dst = H38RewriteString(orig);
    if (dst == nil || [dst isEqualToString:orig]) return request;

    NSURL *newURL = [NSURL URLWithString:dst];
    if (newURL == nil) return request;

    NSMutableURLRequest *m = [request mutableCopy];
    m.URL = newURL;

    // Если приложение само проставляло Host под старый домен — поправляем
    NSString *hdrHost = [request valueForHTTPHeaderField:@"Host"];
    if (hdrHost.length > 0 && [[hdrHost lowercaseString] isEqualToString:[[u host] lowercaseString]]) {
        [m setValue:kH38TargetHost forHTTPHeaderField:@"Host"];
    }
    return m;
}

#pragma mark - Обёртка над swizzling

static void H38SwizzleClassMethod(Class cls, SEL original, SEL replacement) {
    Method m1 = class_getClassMethod(cls, original);
    Method m2 = class_getClassMethod(cls, replacement);
    if (m1 == NULL || m2 == NULL) {
        H38Log(@"class method not found: %@", NSStringFromSelector(original));
        return;
    }
    method_exchangeImplementations(m1, m2);
}

static void H38SwizzleInstanceMethod(Class cls, SEL original, SEL replacement) {
    Method m1 = class_getInstanceMethod(cls, original);
    Method m2 = class_getInstanceMethod(cls, replacement);
    if (m1 == NULL || m2 == NULL) {
        H38Log(@"instance method not found: %@", NSStringFromSelector(original));
        return;
    }
    method_exchangeImplementations(m1, m2);
}

#pragma mark - Хук NSURL

@interface NSURL (H38Hook)
@end

@implementation NSURL (H38Hook)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        H38SwizzleClassMethod([NSURL class], @selector(URLWithString:), @selector(h38_URLWithString:));
        H38SwizzleClassMethod([NSURL class], @selector(URLWithString:relativeToURL:), @selector(h38_URLWithString:relativeToURL:));
        H38SwizzleInstanceMethod([NSURL class], @selector(initWithString:), @selector(initH38WithString:));
    });
}

+ (instancetype)h38_URLWithString:(NSString *)URLString {
    NSString *rewritten = H38RewriteString(URLString);
    return [self h38_URLWithString:rewritten];
}

+ (instancetype)h38_URLWithString:(NSString *)URLString relativeToURL:(NSURL *)baseURL {
    if (baseURL == nil) {
        return [self h38_URLWithString:H38RewriteString(URLString) relativeToURL:nil];
    }
    NSURL *resolved = [self h38_URLWithString:URLString relativeToURL:baseURL];
    if (resolved == nil) return nil;
    NSURL *rewritten = H38RewrittenURL(resolved);
    if (rewritten == resolved) return resolved;
    return [self h38_URLWithString:rewritten.absoluteString];
}

- (instancetype)initH38WithString:(NSString *)URLString {
    return [self initH38WithString:H38RewriteString(URLString)];
}

@end

#pragma mark - Хук NSURLComponents

@interface NSURLComponents (H38Hook)
@end

@implementation NSURLComponents (H38Hook)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        H38SwizzleClassMethod([NSURLComponents class], @selector(componentsWithString:), @selector(h38_componentsWithString:));
        H38SwizzleInstanceMethod([NSURLComponents class], @selector(initWithString:), @selector(initH38WithString:));
    });
}

+ (instancetype)h38_componentsWithString:(NSString *)URLString {
    return [self h38_componentsWithString:H38RewriteString(URLString)];
}

- (instancetype)initH38WithString:(NSString *)URLString {
    return [self initH38WithString:H38RewriteString(URLString)];
}

@end

#pragma mark - Хук NSURLSession

@interface NSURLSession (H38Hook)
@end

@implementation NSURLSession (H38Hook)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class c = [NSURLSession class];
        H38SwizzleInstanceMethod(c, @selector(dataTaskWithRequest:), @selector(h38_dataTaskWithRequest:));
        H38SwizzleInstanceMethod(c, @selector(dataTaskWithRequest:completionHandler:), @selector(h38_dataTaskWithRequest:completionHandler:));
        H38SwizzleInstanceMethod(c, @selector(dataTaskWithURL:), @selector(h38_dataTaskWithURL:));
        H38SwizzleInstanceMethod(c, @selector(dataTaskWithURL:completionHandler:), @selector(h38_dataTaskWithURL:completionHandler:));
        H38SwizzleInstanceMethod(c, @selector(uploadTaskWithRequest:completionHandler:), @selector(h38_uploadTaskWithRequest:completionHandler:));
        H38SwizzleInstanceMethod(c, @selector(uploadTaskWithRequest:fromData:completionHandler:), @selector(h38_uploadTaskWithRequest:fromData:completionHandler:));
        H38SwizzleInstanceMethod(c, @selector(downloadTaskWithRequest:completionHandler:), @selector(h38_downloadTaskWithRequest:completionHandler:));
        H38SwizzleInstanceMethod(c, @selector(downloadTaskWithURL:completionHandler:), @selector(h38_downloadTaskWithURL:completionHandler:));
    });
}

- (NSURLSessionDataTask *)h38_dataTaskWithRequest:(NSURLRequest *)request {
    return [self h38_dataTaskWithRequest:H38RewrittenRequest(request)];
}

- (NSURLSessionDataTask *)h38_dataTaskWithRequest:(NSURLRequest *)request completionHandler:(id)completionHandler {
    return [self h38_dataTaskWithRequest:H38RewrittenRequest(request) completionHandler:completionHandler];
}

- (NSURLSessionDataTask *)h38_dataTaskWithURL:(NSURL *)url {
    return [self h38_dataTaskWithURL:H38RewrittenURL(url)];
}

- (NSURLSessionDataTask *)h38_dataTaskWithURL:(NSURL *)url completionHandler:(id)completionHandler {
    return [self h38_dataTaskWithURL:H38RewrittenURL(url) completionHandler:completionHandler];
}

- (NSURLSessionUploadTask *)h38_uploadTaskWithRequest:(NSURLRequest *)request completionHandler:(id)completionHandler {
    return [self h38_uploadTaskWithRequest:H38RewrittenRequest(request) completionHandler:completionHandler];
}

- (NSURLSessionUploadTask *)h38_uploadTaskWithRequest:(NSURLRequest *)request fromData:(NSData *)bodyData completionHandler:(id)completionHandler {
    return [self h38_uploadTaskWithRequest:H38RewrittenRequest(request) fromData:bodyData completionHandler:completionHandler];
}

- (NSURLSessionDownloadTask *)h38_downloadTaskWithRequest:(NSURLRequest *)request completionHandler:(id)completionHandler {
    return [self h38_downloadTaskWithRequest:H38RewrittenRequest(request) completionHandler:completionHandler];
}

- (NSURLSessionDownloadTask *)h38_downloadTaskWithURL:(NSURL *)url completionHandler:(id)completionHandler {
    return [self h38_downloadTaskWithURL:H38RewrittenURL(url) completionHandler:completionHandler];
}

@end

#pragma mark - Хук NSURLConnection

@interface NSURLConnection (H38Hook)
@end

@implementation NSURLConnection (H38Hook)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class c = [NSURLConnection class];
        H38SwizzleClassMethod(c, @selector(sendSynchronousRequest:returningResponse:error:), @selector(h38_sendSynchronousRequest:returningResponse:error:));
        H38SwizzleInstanceMethod(c, @selector(initWithRequest:delegate:), @selector(initH38WithRequest:delegate:));
        H38SwizzleInstanceMethod(c, @selector(initWithRequest:delegate:startImmediately:), @selector(initH38WithRequest:delegate:startImmediately:));
    });
}

+ (NSData *)h38_sendSynchronousRequest:(NSURLRequest *)request
                     returningResponse:(NSURLResponse **)response
                                 error:(NSError **)error {
    return [self h38_sendSynchronousRequest:H38RewrittenRequest(request)
                          returningResponse:response
                                      error:error];
}

- (instancetype)initH38WithRequest:(NSURLRequest *)request delegate:(id)delegate {
    return [self initH38WithRequest:H38RewrittenRequest(request) delegate:delegate];
}

- (instancetype)initH38WithRequest:(NSURLRequest *)request delegate:(id)delegate startImmediately:(BOOL)startImmediately {
    return [self initH38WithRequest:H38RewrittenRequest(request) delegate:delegate startImmediately:startImmediately];
}

@end

#pragma mark - Чистильщик ano_tmp (старое поведение hookURL)

static dispatch_source_t gH38CleanTimer = NULL;

static void H38StartTmpCleaner(void) {
    dispatch_queue_t q = dispatch_queue_create("com.host38.anotmp", DISPATCH_QUEUE_SERIAL);
    gH38CleanTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    if (gH38CleanTimer == NULL) return;

    dispatch_source_set_timer(gH38CleanTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                              (uint64_t)(0.2 * NSEC_PER_SEC),
                              (uint64_t)(50 * NSEC_PER_MSEC));

    dispatch_source_set_event_handler(gH38CleanTimer, ^{
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ano_tmp"];
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    });

    dispatch_resume(gH38CleanTimer);
}

#pragma mark - Точка входа dylib

__attribute__((constructor))
static void H38Init(void) {
    if (kH38CleanAnoTmp) {
        H38StartTmpCleaner();
    }
    H38Log(@"loaded, target = %@://%@", kH38TargetScheme, kH38TargetHost);
}
