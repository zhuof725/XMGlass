//
//  XMPatch.m
//

#import "XMPatch.h"
#import "XMSandbox.h"

#import <CommonCrypto/CommonDigest.h>

@implementation XMBackupEntry
@end

static NSString *XMSHA256(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *out = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [out appendFormat:@"%02x", digest[i]];
    return out;
}

static NSString *XMDateStamp(void) {
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss-SSS";
    return [formatter stringFromDate:[NSDate date]];
}

#pragma mark - plist / json 读写

/// "a.b[0].c" → @[@"a", @"b", @0, @"c"]
static NSArray *XMKeyPathComponents(NSString *keyPath) {
    NSMutableArray *components = [NSMutableArray array];
    for (NSString *raw in [keyPath componentsSeparatedByString:@"."]) {
        if (!raw.length) continue;
        NSRange bracket = [raw rangeOfString:@"["];
        if (bracket.location == NSNotFound) {
            [components addObject:raw];
            continue;
        }
        NSString *name = [raw substringToIndex:bracket.location];
        NSRange close = [raw rangeOfString:@"]" options:NSBackwardsSearch];
        if (name.length) [components addObject:name];
        if (close.location != NSNotFound && close.location > bracket.location + 1) {
            NSString *index = [raw substringWithRange:NSMakeRange(bracket.location + 1,
                                                                 close.location - bracket.location - 1)];
            [components addObject:@(index.integerValue)];
        }
    }
    return components;
}

/// 只改已存在的键，不做新增。返回新树；*ok 表示路径是否走通。
static id XMSetInNode(id node, NSArray *components, NSUInteger index, id value, BOOL *ok) {
    if (index >= components.count) return value;
    id component = components[index];

    if ([component isKindOfClass:NSNumber.class]) {
        if (![node isKindOfClass:NSArray.class]) { *ok = NO; return node; }
        NSMutableArray *array = [node mutableCopy];
        NSUInteger slot = [component unsignedIntegerValue];
        if (slot >= array.count) { *ok = NO; return node; }
        array[slot] = XMSetInNode(array[slot], components, index + 1, value, ok);
        return array;
    }
    if (![node isKindOfClass:NSDictionary.class]) { *ok = NO; return node; }
    NSMutableDictionary *dict = [node mutableCopy];
    if (!dict[component]) { *ok = NO; return node; }
    dict[component] = XMSetInNode(dict[component], components, index + 1, value, ok);
    return dict;
}

static id XMValueAtNode(id node, NSArray *components, NSUInteger index) {
    if (index >= components.count) return node;
    id component = components[index];
    if ([component isKindOfClass:NSNumber.class]) {
        if (![node isKindOfClass:NSArray.class]) return nil;
        NSUInteger slot = [component unsignedIntegerValue];
        NSArray *array = node;
        if (slot >= array.count) return nil;
        return XMValueAtNode(array[slot], components, index + 1);
    }
    if (![node isKindOfClass:NSDictionary.class]) return nil;
    id next = ((NSDictionary *)node)[component];
    if (!next) return nil;
    return XMValueAtNode(next, components, index + 1);
}

#pragma mark - 备份

@implementation XMPatch

+ (NSString *)backupRoot {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documents = paths.firstObject ?: NSTemporaryDirectory();
    return [documents stringByAppendingPathComponent:@"Backups"];
}

+ (NSString *)backupFileAtPath:(NSString *)path note:(NSString *)note diagnostic:(NSString **)diag {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) {
        if (diag) *diag = [NSString stringWithFormat:@"原文件读取失败或为空：%@", path];
        return nil;
    }
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *root = [self backupRoot];
    [files createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *name = XMDateStamp();
    NSString *dir = [root stringByAppendingPathComponent:name];
    NSUInteger suffix = 1;
    while ([files fileExistsAtPath:dir]) {
        dir = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%lu", name, (unsigned long)suffix++]];
    }
    [files createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *payload = [dir stringByAppendingPathComponent:@"payload"];
    if (![data writeToFile:payload atomically:YES]) {
        if (diag) *diag = @"备份写入失败";
        return nil;
    }
    NSDictionary *manifest = @{
        @"originalPath": path,
        @"note": note ?: @"",
        @"size": @(data.length),
        @"sha256": XMSHA256(data),
        @"date": @([[NSDate date] timeIntervalSince1970]),
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:nil];
    [json writeToFile:[dir stringByAppendingPathComponent:@"manifest.json"] atomically:YES];

    // 最多保留 20 份，按目录名（时间）倒序删旧的。
    NSArray *existing = [[files contentsOfDirectoryAtPath:root error:nil]
                         sortedArrayUsingSelector:@selector(compare:)];
    if (existing.count > 20) {
        for (NSUInteger i = 0; i + 20 < existing.count; i++) {
            [files removeItemAtPath:[root stringByAppendingPathComponent:existing[i]] error:nil];
        }
    }
    return dir.lastPathComponent;
}

+ (NSArray<XMBackupEntry *> *)listBackups {
    NSString *root = [self backupRoot];
    NSFileManager *files = NSFileManager.defaultManager;
    NSArray *names = [files contentsOfDirectoryAtPath:root error:nil];
    NSMutableArray<XMBackupEntry *> *entries = [NSMutableArray array];
    for (NSString *name in names ?: @[]) {
        if ([name hasPrefix:@"."]) continue;
        NSString *dir = [root stringByAppendingPathComponent:name];
        NSString *manifestPath = [dir stringByAppendingPathComponent:@"manifest.json"];
        NSString *payload = [dir stringByAppendingPathComponent:@"payload"];
        NSData *json = [NSData dataWithContentsOfFile:manifestPath];
        if (!json) continue;
        NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
        if (![manifest isKindOfClass:NSDictionary.class]) continue;
        XMBackupEntry *entry = [XMBackupEntry new];
        entry.name = name;
        entry.originalPath = manifest[@"originalPath"] ?: @"";
        entry.note = manifest[@"note"];
        entry.size = [manifest[@"size"] unsignedLongLongValue];
        entry.sha256 = manifest[@"sha256"];
        entry.date = [NSDate dateWithTimeIntervalSince1970:[manifest[@"date"] doubleValue]];
        entry.payloadPath = payload;
        [entries addObject:entry];
    }
    [entries sortUsingComparator:^NSComparisonResult(XMBackupEntry *a, XMBackupEntry *b) {
        return [b.name compare:a.name];
    }];
    return entries;
}

+ (BOOL)restoreEntry:(XMBackupEntry *)entry diagnostic:(NSString **)diag {
    if (!entry.originalPath.length || ![NSFileManager.defaultManager fileExistsAtPath:entry.payloadPath]) {
        if (diag) *diag = @"备份不完整：找不到原始路径或 payload";
        return NO;
    }
    NSData *payload = [NSData dataWithContentsOfFile:entry.payloadPath];
    if (!payload.length) {
        if (diag) *diag = @"备份内容为空";
        return NO;
    }
    int64_t handle = XMGrantAccess(entry.originalPath, NULL);
    BOOL ok = [payload writeToFile:entry.originalPath atomically:YES];
    if (handle >= 0) XMReleaseAccess(handle);
    if (diag) *diag = ok ? [NSString stringWithFormat:@"已还原 %@", entry.originalPath]
                        : [NSString stringWithFormat:@"还原失败（沙盒拒绝？）：%@", entry.originalPath];
    return ok;
}

+ (BOOL)deleteEntry:(XMBackupEntry *)entry {
    NSString *dir = [[self backupRoot] stringByAppendingPathComponent:entry.name];
    return [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
}

#pragma mark - 值读写

+ (NSString *)serializationKindOfFile:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                        options:NSPropertyListImmutable
                                                         format:NULL
                                                          error:nil];
    if ([plist isKindOfClass:NSDictionary.class] || [plist isKindOfClass:NSArray.class]) return @"plist";
    id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil];
    if ([json isKindOfClass:NSDictionary.class] || [json isKindOfClass:NSArray.class]) return @"json";
    return nil;
}

+ (id)valueForKeyPath:(NSString *)keyPath inFile:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    NSArray *components = XMKeyPathComponents(keyPath);
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                        options:NSPropertyListImmutable
                                                         format:NULL
                                                          error:nil];
    if ([plist isKindOfClass:NSDictionary.class] || [plist isKindOfClass:NSArray.class]) {
        return XMValueAtNode(plist, components, 0);
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil];
    if ([json isKindOfClass:NSDictionary.class] || [json isKindOfClass:NSArray.class]) {
        return XMValueAtNode(json, components, 0);
    }
    return nil;
}

/// 写入 → 回读比对 → 不一致就用备份还原。返回是否成功。
static BOOL XMWriteVerified(NSData *data, NSString *path, NSString *backupName, NSString **diag) {
    if (![data writeToFile:path atomically:YES]) {
        if (diag) *diag = @"写入被拒绝（沙盒或权限问题）";
        return NO;
    }
    NSData *readBack = [NSData dataWithContentsOfFile:path];
    if (![readBack isEqualToData:data]) {
        if (diag) *diag = @"写后回读不一致，已尝试还原";
        NSString *backupPath = [[[XMPatch backupRoot] stringByAppendingPathComponent:backupName]
                                stringByAppendingPathComponent:@"payload"];
        NSData *original = [NSData dataWithContentsOfFile:backupPath];
        if (original) [original writeToFile:path atomically:YES];
        return NO;
    }
    return YES;
}

+ (BOOL)setValue:(id)value
      forKeyPath:(NSString *)keyPath
          inFile:(NSString *)path
      diagnostic:(NSString **)diag {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) {
        if (diag) *diag = @"文件读不到";
        return NO;
    }
    NSArray *components = XMKeyPathComponents(keyPath);
    if (!components.count) {
        if (diag) *diag = @"键路径为空";
        return NO;
    }

    NSPropertyListFormat format = NSPropertyListXMLFormat_v1_0;
    NSError *error = nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                        options:NSPropertyListMutableContainersAndLeaves
                                                         format:&format
                                                          error:&error];
    BOOL ok = NO;
    NSData *encoded = nil;
    if ([plist isKindOfClass:NSDictionary.class] || [plist isKindOfClass:NSArray.class]) {
        id updated = XMSetInNode(plist, components, 0, value, &ok);
        if (!ok) {
            if (diag) *diag = [NSString stringWithFormat:@"键不存在：%@", keyPath];
            return NO;
        }
        NSPropertyListFormat outFormat = (format == NSPropertyListBinaryFormat_v1_0)
            ? NSPropertyListBinaryFormat_v1_0 : NSPropertyListXMLFormat_v1_0;
        encoded = [NSPropertyListSerialization dataWithPropertyList:updated
                                                             format:outFormat
                                                            options:0
                                                              error:&error];
    } else {
        id json = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&error];
        if (![json isKindOfClass:NSDictionary.class] && ![json isKindOfClass:NSArray.class]) {
            if (diag) *diag = [NSString stringWithFormat:@"既不是 plist 也不是 json：%@",
                               error.localizedDescription ?: @"格式不识别"];
            return NO;
        }
        id updated = XMSetInNode(json, components, 0, value, &ok);
        if (!ok) {
            if (diag) *diag = [NSString stringWithFormat:@"键不存在：%@", keyPath];
            return NO;
        }
        encoded = [NSJSONSerialization dataWithJSONObject:updated options:0 error:&error];
    }
    if (!encoded.length) {
        if (diag) *diag = [NSString stringWithFormat:@"重新编码失败：%@", error.localizedDescription ?: @"未知错误"];
        return NO;
    }

    NSString *backupName = [self backupFileAtPath:path note:[NSString stringWithFormat:@"set %@", keyPath] diagnostic:diag];
    if (!backupName) return NO;

    BOOL wrote = XMWriteVerified(encoded, path, backupName, diag);
    if (wrote && diag) *diag = [NSString stringWithFormat:@"已写入 %@ = %@（备份 %@）",
                                keyPath, value, backupName];
    return wrote;
}

+ (BOOL)patchBytes:(NSData *)bytes
          atOffset:(unsigned long long)offset
            inFile:(NSString *)path
        diagnostic:(NSString **)diag {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) {
        if (diag) *diag = @"文件读不到";
        return NO;
    }
    if (offset + bytes.length > data.length) {
        if (diag) *diag = [NSString stringWithFormat:@"偏移越界：文件 %lu 字节，要写 0x%llx+%lu",
                           (unsigned long)data.length, offset, (unsigned long)bytes.length];
        return NO;
    }
    NSMutableData *mutated = [data mutableCopy];
    [mutated replaceBytesInRange:NSMakeRange((NSUInteger)offset, bytes.length) withBytes:bytes.bytes];

    NSString *backupName = [self backupFileAtPath:path
                                             note:[NSString stringWithFormat:@"raw 0x%llx", offset]
                                       diagnostic:diag];
    if (!backupName) return NO;
    BOOL wrote = XMWriteVerified(mutated, path, backupName, diag);
    if (wrote && diag) *diag = [NSString stringWithFormat:@"已在 0x%llx 写入 %lu 字节（备份 %@）",
                                offset, (unsigned long)bytes.length, backupName];
    return wrote;
}

@end
