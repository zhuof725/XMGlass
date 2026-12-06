//
//  XMScan.m
//

#import "XMScan.h"
#import "XMSandbox.h"

#include <ctype.h>
#include <string.h>

#pragma mark - 模型

@implementation XMHit
@end

@implementation XMFileReport
- (instancetype)init {
    if ((self = [super init])) {
        _hits = [NSMutableArray array];
    }
    return self;
}
@end

@implementation XMScanResult
- (instancetype)init {
    if ((self = [super init])) {
        _files = [NSMutableArray array];
        _skipped = [NSMutableArray array];
        _log = @"";
    }
    return self;
}
@end

#pragma mark - 关键词分级

static NSArray<NSString *> *XMHighTokens(void) {
    static NSArray *tokens;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = @[@"glass", @"liquid", @"redesign", @"ios26", @"ios27", @"duo", @"foldable", @"fold"];
    });
    return tokens;
}

static NSArray<NSString *> *XMMediumTokens(void) {
    static NSArray *tokens;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = @[@"expt", @"abtest", @"ab_test", @"experiment", @"blur", @"translucen",
                   @"vibran", @"tabbar", @"tab_bar", @"navbar", @"nav_bar", @"appearance",
                   @"theme", @"skin", @"featureflag", @"feature_flag"];
    });
    return tokens;
}

static NSArray<NSString *> *XMWeakTokens(void) {
    static NSArray *tokens;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tokens = @[@"config", @"switch", @"enable", @"ui_", @"layout", @"setting"];
    });
    return tokens;
}

static XMHitLevel XMLevelFor(NSString *text) {
    if (!text.length) return XMHitLevelNone;
    NSString *lower = text.lowercaseString;
    for (NSString *t in XMHighTokens()) {
        if ([lower containsString:t]) return XMHitLevelHigh;
    }
    for (NSString *t in XMMediumTokens()) {
        if ([lower containsString:t]) return XMHitLevelMedium;
    }
    for (NSString *t in XMWeakTokens()) {
        if ([lower containsString:t]) return XMHitLevelWeak;
    }
    return XMHitLevelNone;
}

static NSString *XMLevelName(XMHitLevel level) {
    switch (level) {
        case XMHitLevelHigh: return @"高";
        case XMHitLevelMedium: return @"中";
        case XMHitLevelWeak: return @"低";
        default: return @"—";
    }
}

#pragma mark - 文件筛选

static NSSet<NSString *> *XMCandidateExtensions(void) {
    static NSSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[@"plist", @"json", @"xml", @"conf", @"cfg", @"ini", @"txt",
                                    @"dat", @"cache", @"bin", @"mmkv", @"db", @"sqlite",
                                    @"sqlite3", @"archive", @"properties", @"yaml", @"yml"]];
    });
    return set;
}

static NSSet<NSString *> *XMNoiseExtensions(void) {
    static NSSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[@"png", @"jpg", @"jpeg", @"gif", @"webp", @"heic", @"bmp",
                                    @"mp3", @"m4a", @"aac", @"wav", @"flac", @"amr", @"ogg",
                                    @"mp4", @"mov", @"m4v", @"avi", @"ts",
                                    @"ttf", @"otf", @"woff", @"woff2", @"dylib", @"a", @"o",
                                    @"nib", @"storyboardc", @"metallib", @"car",
                                    @"zip", @"gz", @"tar", @"ipa", @"p12", @"mobileprovision"]];
    });
    return set;
}

static NSSet<NSString *> *XMSkipDirectories(void) {
    static NSSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // 只跳过确定没有配置的目录：音视频缓存、WebKit、快照、临时目录。
        set = [NSSet setWithArray:@[@"tmp", @"Snapshots", @"WebKit", @".Trash",
                                    @"Caches", @"com.apple.Safari", @"com.apple.WebKit",
                                    @"fsCachedData", @"AudioCache", @"imagecache",
                                    @"ImageCache", @"download", @"Downloads"]];
    });
    return set;
}

/// 注意：Caches 整体跳过（它的子目录名统一叫 Caches），但 Preferences / Documents /
/// Application Support 不跳，这些才是默认值落盘的地方。
static BOOL XMShouldSkipDirectory(NSString *name, NSString *full, int depth) {
    if ([XMSkipDirectories() containsObject:name]) {
        // Library/Caches 本身保留一层，只跳过它下面的噪音目录。
        if ([name isEqualToString:@"Caches"] && depth <= 1) return NO;
        return YES;
    }
    if ([full containsString:@"/Caches/com.apple."]) return YES;
    if ([full containsString:@"/Caches/WebKit"]) return YES;
    return NO;
}

static BOOL XMIsNoisePath(NSString *full) {
    NSString *ext = full.pathExtension.lowercaseString;
    if ([XMNoiseExtensions() containsObject:ext]) return YES;
    if ([full.lastPathComponent hasPrefix:@".com.apple.mobile_container_manager"]) return YES;
    if ([full containsString:@"/Bundle/"] || [full containsString:@"Snapshots/"]) return YES;
    return NO;
}

static NSString *XMHumanSize(unsigned long long bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu B", bytes];
    if (bytes < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB", bytes / 1024.0];
    return [NSString stringWithFormat:@"%.1f MB", bytes / (1024.0 * 1024.0)];
}

#pragma mark - plist / json 扁平化

static NSString *XMValueText(id value) {
    if ([value isKindOfClass:NSString.class]) {
        NSString *s = value;
        if (s.length > 120) s = [[s substringToIndex:120] stringByAppendingString:@"…"];
        return s;
    }
    if ([value isKindOfClass:NSNumber.class]) {
        if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
            return [value boolValue] ? @"true" : @"false";
        }
        return [value description];
    }
    return nil;
}

static NSString *XMValueKind(id value) {
    if ([value isKindOfClass:NSNumber.class]) {
        return CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ? @"bool" : @"number";
    }
    if ([value isKindOfClass:NSString.class]) return @"string";
    if ([value isKindOfClass:NSArray.class]) return @"array";
    if ([value isKindOfClass:NSDictionary.class]) return @"dict";
    if ([value isKindOfClass:NSData.class]) return @"data";
    if ([value isKindOfClass:NSDate.class]) return @"date";
    return @"other";
}

static void XMFlatten(id node,
                      NSString *prefix,
                      int depth,
                      XMFileReport *report,
                      NSMutableArray<XMHit *> *hits,
                      BOOL collectAll) {
    if (depth > 8 || hits.count >= 2000) return;
    if ([node isKindOfClass:NSDictionary.class]) {
        NSDictionary *dict = node;
        NSArray *keys = [dict.allKeys sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
            return [[a description] compare:[b description]];
        }];
        for (id key in keys) {
            NSString *component = [key description];
            NSString *path = prefix.length ? [prefix stringByAppendingFormat:@".%@", component] : component;
            XMFlatten(dict[key], path, depth + 1, report, hits, collectAll);
            if (hits.count >= 2000) return;
        }
        return;
    }
    if ([node isKindOfClass:NSArray.class]) {
        NSArray *array = node;
        NSUInteger limit = MIN(array.count, 200u);
        for (NSUInteger i = 0; i < limit; i++) {
            NSString *path = [prefix stringByAppendingFormat:@"[%lu]", (unsigned long)i];
            XMFlatten(array[i], path, depth + 1, report, hits, collectAll);
            if (hits.count >= 2000) return;
        }
        return;
    }

    report.totalKeys++;
    XMHitLevel level = XMLevelFor(prefix);
    if (!collectAll && level == XMHitLevelNone) return;

    XMHit *hit = [XMHit new];
    hit.filePath = report.path;
    hit.fileName = report.name;
    hit.keyPath = prefix;
    hit.valueText = XMValueText(node);
    hit.valueKind = XMValueKind(node);
    hit.level = level;
    hit.offset = 0;
    hit.editable = ([node isKindOfClass:NSNumber.class] || [node isKindOfClass:NSString.class]);
    [hits addObject:hit];
}

static BOOL XMParsePlist(NSData *data, XMFileReport *report, NSMutableArray<XMHit *> *hits, BOOL collectAll, NSString **error) {
    NSError *err = nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                       options:NSPropertyListImmutable
                                                        format:NULL
                                                         error:&err];
    if (!plist || ![plist isKindOfClass:NSDictionary.class] && ![plist isKindOfClass:NSArray.class]) {
        if (error) *error = err.localizedDescription;
        return NO;
    }
    XMFlatten(plist, @"", 0, report, hits, collectAll);
    return YES;
}

static BOOL XMParseJSON(NSData *data, XMFileReport *report, NSMutableArray<XMHit *> *hits, BOOL collectAll, NSString **error) {
    NSError *err = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:&err];
    if (!json) {
        if (error) *error = err.localizedDescription;
        return NO;
    }
    XMFlatten(json, @"", 0, report, hits, collectAll);
    return YES;
}

#pragma mark - 二进制字符串

static NSString *XMContextAt(NSData *data, NSUInteger offset, NSUInteger radius) {
    NSUInteger start = offset > radius ? offset - radius : 0;
    NSUInteger end = MIN(data.length, offset + radius);
    NSData *slice = [data subdataWithRange:NSMakeRange(start, end - start)];
    const uint8_t *bytes = slice.bytes;
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < slice.length; i++) {
        uint8_t c = bytes[i];
        [out appendFormat:@"%c", (c >= 0x20 && c < 0x7f) ? c : '.'];
    }
    return out;
}

/// 抽可打印 ASCII 串。返回 @[ @(offset), string ] 的数组（用 NSArray 包装，省得定义结构体）。
static NSArray<NSArray *> *XMExtractRuns(NSData *data, NSUInteger minimumLength, NSUInteger limit) {
    NSMutableArray<NSArray *> *runs = [NSMutableArray array];
    const uint8_t *bytes = data.bytes;
    NSUInteger length = data.length;
    NSUInteger i = 0;
    while (i < length && runs.count < limit) {
        if (bytes[i] >= 0x20 && bytes[i] < 0x7f) {
            NSUInteger start = i;
            while (i < length && bytes[i] >= 0x20 && bytes[i] < 0x7f) i++;
            NSUInteger runLength = i - start;
            if (runLength >= minimumLength) {
                NSString *string = [[NSString alloc] initWithBytes:bytes + start
                                                            length:runLength
                                                          encoding:NSASCIIStringEncoding];
                if (string.length) [runs addObject:@[@(start), string]];
            }
        } else {
            i++;
        }
    }
    return runs;
}

static void XMScanBinary(NSData *data, XMFileReport *report, NSMutableArray<XMHit *> *hits) {
    NSArray<NSArray *> *runs = XMExtractRuns(data, 6, 40000);
    NSUInteger found = 0;
    for (NSArray *run in runs) {
        if (found >= 80) break;
        NSUInteger offset = [run[0] unsignedIntegerValue];
        NSString *string = run[1];
        XMHitLevel level = XMLevelFor(string);
        if (level == XMHitLevelNone) continue;
        XMHit *hit = [XMHit new];
        hit.filePath = report.path;
        hit.fileName = report.name;
        hit.keyPath = string.length > 200 ? [[string substringToIndex:200] stringByAppendingString:@"…"] : string;
        hit.valueKind = @"binary";
        hit.level = level;
        hit.offset = offset;
        hit.context = XMContextAt(data, offset, 48);
        hit.editable = NO;
        [hits addObject:hit];
        found++;
    }
}

#pragma mark - Scanner

@implementation XMScanner

+ (NSArray<XMHit *> *)listKeysInFile:(NSString *)path collectAll:(BOOL)collectAll {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return @[];
    XMFileReport *report = [XMFileReport new];
    report.path = path;
    report.name = path.lastPathComponent;
    report.size = data.length;
    NSMutableArray<XMHit *> *hits = [NSMutableArray array];
    NSString *error = nil;
    if (XMParsePlist(data, report, hits, collectAll, &error)) return hits;
    if (XMParseJSON(data, report, hits, collectAll, &error)) return hits;
    XMScanBinary(data, report, hits);
    return hits;
}

+ (NSArray<XMHit *> *)findKey:(NSString *)key inDirectory:(NSString *)dir {
    NSMutableArray<XMHit *> *results = [NSMutableArray array];
    NSString *needle = key.lowercaseString;
    XMWalkStats stats = {0};
    XMWalk(dir, 6, 300000, 40.0, &stats, ^(NSString *full, NSString *name, BOOL isDir, int depth, BOOL *skip, BOOL *stop) {
        if (isDir) {
            if (XMShouldSkipDirectory(name, full, depth)) *skip = YES;
            return;
        }
        if (XMIsNoisePath(full)) return;
        NSString *ext = full.pathExtension.lowercaseString;
        if (ext.length && ![XMCandidateExtensions() containsObject:ext]) return;
        NSArray<XMHit *> *hits = [self listKeysInFile:full collectAll:YES];
        for (XMHit *hit in hits) {
            if ([hit.keyPath.lowercaseString containsString:needle]) {
                [results addObject:hit];
                if (results.count >= 200) *stop = YES;
            }
        }
    });
    return results;
}

+ (XMScanResult *)scanContainer:(NSString *)container
                       bundleID:(NSString *)bundleID
                       maxFiles:(NSUInteger)maxFiles
                         budget:(NSUInteger)budget
                        timeout:(NSTimeInterval)timeout {
    XMScanResult *result = [XMScanResult new];
    result.container = container;
    result.bundleID = bundleID;
    NSMutableString *log = [NSMutableString string];

    __block NSUInteger processed = 0;
    __block NSUInteger tooBig = 0;
    __block NSUInteger unreadable = 0;
    __block NSUInteger parsed = 0;
    __block NSUInteger binary = 0;
    __block NSUInteger empty = 0;

    XMWalkStats stats = {0};
    NSTimeInterval began = NSProcessInfo.processInfo.systemUptime;

    XMWalk(container, 6, budget, timeout, &stats, ^(NSString *full, NSString *name, BOOL isDir, int depth, BOOL *skip, BOOL *stop) {
        if (isDir) {
            if (XMShouldSkipDirectory(name, full, depth)) *skip = YES;
            return;
        }
        if (processed >= maxFiles) { *stop = YES; return; }
        if (XMIsNoisePath(full)) return;
        NSString *ext = full.pathExtension.lowercaseString;
        if (ext.length && ![XMCandidateExtensions() containsObject:ext]) return;

        NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:full error:nil];
        unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
        NSDate *modified = attrs[NSFileModificationDate];
        if (size == 0) { empty++; return; }
        if (size > 16ull * 1024 * 1024) { tooBig++; return; }

        NSData *data = [NSData dataWithContentsOfFile:full];
        if (!data.length) { unreadable++; return; }
        processed++;

        XMFileReport *report = [XMFileReport new];
        report.path = full;
        report.name = name;
        report.size = size;
        report.modified = modified;
        report.isPreferences = [full containsString:@"/Preferences/"];

        NSString *error = nil;
        BOOL didParse = XMParsePlist(data, report, report.hits, NO, &error);
        if (!didParse) didParse = XMParseJSON(data, report, report.hits, NO, &error);
        if (didParse) {
            parsed++;
        } else if (size <= 8ull * 1024 * 1024) {
            binary++;
            XMScanBinary(data, report, report.hits);
        } else {
            report.note = @"超过 8MB，未做字符串扫描";
        }

        if (report.hits.count == 0) return;
        XMHitLevel maxLevel = XMHitLevelNone;
        for (XMHit *hit in report.hits) maxLevel = MAX(maxLevel, hit.level);
        report.level = maxLevel;
        [report.hits sortUsingComparator:^NSComparisonResult(XMHit *a, XMHit *b) {
            if (a.level != b.level) return a.level > b.level ? NSOrderedAscending : NSOrderedDescending;
            return [a.keyPath compare:b.keyPath];
        }];
        [result.files addObject:report];
    });

    result.walkedEntries = stats.visited;
    result.scannedFiles = processed;
    result.parsedFiles = parsed;
    result.binaryFiles = binary;
    result.timedOut = stats.timedOut;
    result.budgetHit = stats.budgetHit;

    [result.files sortUsingComparator:^NSComparisonResult(XMFileReport *a, XMFileReport *b) {
        if (a.level != b.level) return a.level > b.level ? NSOrderedAscending : NSOrderedDescending;
        return [b.modified compare:a.modified ?: [NSDate distantPast]];
    }];

    NSUInteger high = 0, medium = 0, weak = 0;
    for (XMFileReport *file in result.files) {
        for (XMHit *hit in file.hits) {
            if (hit.level == XMHitLevelHigh) high++;
            else if (hit.level == XMHitLevelMedium) medium++;
            else if (hit.level == XMHitLevelWeak) weak++;
        }
    }

    [log appendFormat:@"容器：%@\n", container];
    [log appendFormat:@"目标：%@\n\n", bundleID ?: @"(未知)"];
    [log appendFormat:@"遍历条目 %lu，进入目录 %lu，读取文件 %lu（plist/json %lu，二进制 %lu）\n",
     (unsigned long)stats.visited, (unsigned long)stats.dirs,
     (unsigned long)processed, (unsigned long)parsed, (unsigned long)binary];
    [log appendFormat:@"跳过：空文件 %lu，超过 16MB %lu，读取失败 %lu，opendir 失败 %lu\n",
     (unsigned long)empty, (unsigned long)tooBig, (unsigned long)unreadable,
     (unsigned long)stats.openFailed];
    [log appendFormat:@"命中：高 %lu，中 %lu，低 %lu，涉及文件 %lu\n",
     (unsigned long)high, (unsigned long)medium, (unsigned long)weak,
     (unsigned long)result.files.count];
    [log appendFormat:@"用时 %.1fs%@%@\n",
     NSProcessInfo.processInfo.systemUptime - began,
     result.timedOut ? @"（超时中止，结果不完整）" : @"",
     result.budgetHit ? @"（条目预算用尽，结果不完整）" : @""];
    if (result.files.count == 0) {
        [log appendString:@"\n没有命中任何候选键。可能原因：\n"
                           @"· 喜马拉雅没有把 UI 开关落到本地（纯服务端下发、或根本没有这个开关）；\n"
                           @"· 配置存在数据库而不是 plist/JSON，且键名不在关键词表里；\n"
                           @"· 容器扫描权限不足，读不到 Preferences / Application Support。\n"
                           @"先看「诊断」页确认容器可读，再用「按 key 查找」试具体名字。"];
    }
    result.log = log;
    return result;
}

+ (NSArray<NSString *> *)printableStringsInData:(NSData *)data minimumLength:(NSUInteger)minLength {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSArray *run in XMExtractRuns(data, MAX(minLength, 2), 20000)) {
        [out addObject:run[1]];
    }
    return out;
}

+ (NSString *)hexDumpData:(NSData *)data offset:(unsigned long long)offset length:(NSUInteger)length {
    if (!data.length) return @"(空)";
    NSUInteger start = (NSUInteger)MIN(offset, (unsigned long long)data.length);
    NSUInteger end = MIN(data.length, start + (length ?: data.length));
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger row = start; row < end; row += 16) {
        NSUInteger rowEnd = MIN(end, row + 16);
        [out appendFormat:@"%08lx  ", (unsigned long)row];
        for (NSUInteger i = row; i < row + 16; i++) {
            if (i < rowEnd) [out appendFormat:@"%02x ", ((const uint8_t *)data.bytes)[i]];
            else [out appendString:@"   "];
            if (i == row + 7) [out appendString:@" "];
        }
        [out appendString:@" |"];
        for (NSUInteger i = row; i < rowEnd; i++) {
            uint8_t c = ((const uint8_t *)data.bytes)[i];
            [out appendFormat:@"%c", (c >= 0x20 && c < 0x7f) ? c : '.'];
        }
        [out appendString:@"|\n"];
    }
    return out;
}

+ (NSString *)reportTextForResult:(XMScanResult *)result {
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"# 喜马拉雅 UI 开关扫描报告\n\n%@\n", result.log];
    NSUInteger fileIndex = 0;
    for (XMFileReport *file in result.files) {
        if (fileIndex++ >= 60) {
            [out appendString:@"…（文件数超过 60，已截断）\n"];
            break;
        }
        [out appendFormat:@"\n## [%@] %@  (%@)\n%@\n",
         XMLevelName(file.level), file.name, XMHumanSize(file.size), file.path];
        NSUInteger hitIndex = 0;
        for (XMHit *hit in file.hits) {
            if (hitIndex++ >= 25) {
                [out appendFormat:@"…（另有 %lu 条命中）\n", (unsigned long)(file.hits.count - 25)];
                break;
            }
            if (hit.offset) {
                [out appendFormat:@"  @0x%llx  %@\n       %@\n",
                 hit.offset, hit.keyPath, hit.context ?: @""];
            } else {
                [out appendFormat:@"  %@ = %@  (%@, %@)\n",
                 hit.keyPath, hit.valueText ?: @"?", hit.valueKind, XMLevelName(hit.level)];
            }
        }
    }
    return out;
}

@end
