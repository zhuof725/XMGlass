//
//  XMSandbox.m
//

#import "XMSandbox.h"
#import "worse_query.h"

#include <dlfcn.h>
#include <xpc/xpc.h>
#include <sys/stat.h>
#include <sys/mount.h>
#include <sys/fsgetpath.h>
#include <dirent.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <objc/message.h>

NSString *const XMBundleXimalaya     = @"com.gemd.iting";
NSString *const XMBundleXimalayaLite = @"com.ximalaya.tingLite";
NSString *const XMBundleXimalayaKids = @"com.xdsh.ximaoer";

static NSString *const kDefaultGroup = @"group.com.example.xmglass";

NSArray<NSString *> *XMBundleIDs(void) {
    return @[XMBundleXimalaya, XMBundleXimalayaLite, XMBundleXimalayaKids];
}

#pragma mark - Entitlements

static id XMCopyEntitlement(NSString *key) {
    void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW);
    if (!security) return nil;
    typedef void *(*create_fn)(CFAllocatorRef);
    typedef CFTypeRef (*copy_fn)(void *, CFStringRef, CFErrorRef *);
    create_fn createTask = (create_fn)dlsym(security, "SecTaskCreateFromSelf");
    copy_fn copyValue = (copy_fn)dlsym(security, "SecTaskCopyValueForEntitlement");
    id value = nil;
    if (createTask && copyValue) {
        void *task = createTask(kCFAllocatorDefault);
        if (task) {
            CFTypeRef raw = copyValue(task, (__bridge CFStringRef)key, NULL);
            value = CFBridgingRelease(raw);
            CFRelease(task);
        }
    }
    dlclose(security);
    return value;
}

NSArray<NSString *> *XMEntitledAppGroups(void) {
    id value = XMCopyEntitlement(@"com.apple.security.application-groups");
    NSMutableArray<NSString *> *groups = [NSMutableArray array];
    if ([value isKindOfClass:NSString.class]) [groups addObject:value];
    if ([value isKindOfClass:NSArray.class]) {
        for (id item in value) {
            if ([item isKindOfClass:NSString.class]) [groups addObject:item];
        }
    }
    return groups;
}

NSString *XMResolvedAppGroup(void) {
    static NSString *resolved;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSString *> *ordered = [NSMutableArray array];
        NSArray<NSString *> *entitled = XMEntitledAppGroups();
        // 优先本工程自己的组（侧载工具可能改名），其次任意可用组。
        for (NSString *g in entitled) {
            if ([g rangeOfString:@"xmglass" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [ordered addObject:g];
            }
        }
        for (NSString *g in entitled) {
            if (![ordered containsObject:g]) [ordered addObject:g];
        }
        if (![ordered containsObject:kDefaultGroup]) [ordered addObject:kDefaultGroup];
        NSFileManager *files = NSFileManager.defaultManager;
        for (NSString *g in ordered) {
            if ([files containerURLForSecurityApplicationGroupIdentifier:g]) {
                resolved = g;
                break;
            }
        }
    });
    return resolved;
}

#pragma mark - Grant

static NSString *XMDescribe(int64_t code) {
    switch (code) {
        case -1: return @"consume failed";
        case -2: return @"API missing";
        case -3: return @"query create failed";
        case -4: return @"symlink failed";
        case -5: return @"query rejected";
        case -6: return @"no token";
        case -8: return @"token does not open target";
        case -255: return @"target missing";
        default: return [NSString stringWithFormat:@"%lld", code];
    }
}

int64_t XMGrantAccess(NSString *path, NSString **method) {
    NSString *group = XMResolvedAppGroup();
    if (!group) {
        if (method) *method = @"no-app-group（没有任何可用的 App Group）";
        return -1;
    }
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0 && errno == ENOENT) {
        if (method) *method = XMDescribe(-255);
        return -1;
    }

    NSMutableArray<NSString *> *attempts = [NSMutableArray array];
    for (int pass = 0; pass < 2; ++pass) {
        BOOL alt = (pass == 1);
        int64_t handle = worse_query(path, group, alt, false);
        if (handle >= 0) {
            // 只有沙盒拒绝（EPERM）才说明 token 没生效；EACCES 是普通文件权限。
            int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
            if (fd >= 0) {
                close(fd);
                if (method) *method = alt ? @"alt flags" : @"std flags";
                return handle;
            }
            if (errno == EPERM) {
                worse_query_release(handle);
                handle = -8;
            } else {
                if (method) *method = alt ? @"alt flags" : @"std flags";
                return handle;
            }
        }
        [attempts addObject:[NSString stringWithFormat:@"%@: %@", alt ? @"alt" : @"std", XMDescribe(handle)]];
        if (handle == -2) break; // 系统不支持，换 flag 也没用
    }
    if (method) *method = [attempts componentsJoinedByString:@"; "];
    return -1;
}

void XMReleaseAccess(int64_t handle) {
    worse_query_release(handle);
}

#pragma mark - 容器定位

typedef void *(*q_create_fn)(void);
typedef void (*q_set_class_fn)(void *, uint64_t);
typedef void (*q_set_identifiers_fn)(void *, xpc_object_t);
typedef void (*q_set_flags_fn)(void *, uint64_t);
typedef void *(*q_get_one_fn)(void *);
typedef const char *(*q_obj_path_fn)(void *);
typedef void (*q_free_fn)(void *);

/// 用 fsgetpath 做 inode 反查。bundleID 每一段都会被当作子串在反向路径里匹配，
/// 例如 com.gemd.iting 会同时匹配 Containers/.../com.gemd.iting/ 以及 <UUID>/com.gemd.iting。
static NSString *XMInodeScanContainer(NSString *bundleID, NSMutableString *log) {
    struct statfs volume;
    if (statfs(NSHomeDirectory().fileSystemRepresentation, &volume) != 0) {
        [log appendString:@"inode 扫描：statfs 失败\n"];
        return nil;
    }
    uint64_t top = 0;
    NSString *probe = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    int fd = open(probe.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    if (fd >= 0) {
        struct stat st;
        if (fstat(fd, &st) == 0) top = st.st_ino;
        close(fd);
        unlink(probe.fileSystemRepresentation);
    }
    const uint64_t margin = 262144, fallbackTop = 40000000;
    uint64_t start = top ? top + margin : fallbackTop;

    char path[PATH_MAX];
    NSTimeInterval began = NSProcessInfo.processInfo.systemUptime;
    uint64_t scanned = 0, hits = 0;
    NSString *found = nil;
    const char *needle = bundleID.UTF8String;

    for (uint64_t inode = start; inode >= 16; --inode) {
        if ((inode & 4095) == 0 && NSProcessInfo.processInfo.systemUptime - began > 25.0) break;
        scanned++;
        if (fsgetpath(path, sizeof(path), &volume.f_fsid, inode) <= 0) continue;
        if (!strstr(path, "Containers/Data/Application/")) continue;
        if (!strstr(path, needle)) continue;
        hits++;
        NSString *full = [NSString stringWithUTF8String:path];
        if (!full.length) continue;
        if ([full hasPrefix:@"/var/"]) full = [@"/private" stringByAppendingString:full];
        NSArray<NSString *> *parts = [full componentsSeparatedByString:@"/"];
        NSUInteger idx = [parts indexOfObject:@"Application"];
        if (idx == NSNotFound || idx + 1 >= parts.count) continue;
        NSString *uuid = parts[idx + 1];
        if (![[NSUUID alloc] initWithUUIDString:uuid]) continue;
        NSString *container = [@"/private/var/mobile/Containers/Data/Application"
                               stringByAppendingPathComponent:uuid];
        [log appendFormat:@"inode %llu → %@\n  容器：%@\n", inode, full, container];
        found = container;
        break;
    }
    [log appendFormat:@"inode 扫描：从 %llu 向下扫 %llu 个 inode，命中路径 %llu 个，用时 %.2fs%@\n",
     start, scanned, hits, NSProcessInfo.processInfo.systemUptime - began,
     found ? @"" : @"（未找到）"];
    return found;
}

NSString *XMDataContainer(NSString *bundleID, NSString **diagnostic) {
    NSMutableString *log = [NSMutableString string];
    // 方法 1：LaunchServices 的 LSApplicationProxy。
    dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY | RTLD_LOCAL);
    Class proxy = NSClassFromString(@"LSApplicationProxy");
    SEL proxySel = NSSelectorFromString(@"applicationProxyForIdentifier:");
    if (proxy && [proxy respondsToSelector:proxySel]) {
        id appProxy = ((id (*)(id, SEL, NSString *))objc_msgSend)(proxy, proxySel, bundleID);
        if (appProxy) {
            for (NSString *key in @[@"dataContainerURL", @"containerURL", @"bundleURL"]) {
                SEL getter = NSSelectorFromString(key);
                if (![appProxy respondsToSelector:getter]) continue;
                id value = ((id (*)(id, SEL))objc_msgSend)(appProxy, getter);
                NSString *path = [value isKindOfClass:NSURL.class] ? ((NSURL *)value).path : nil;
                [log appendFormat:@"LSApplicationProxy.%@ = %@\n", key, path ?: @"(nil)"];
                if (path.length && [path hasPrefix:@"/private/var/mobile/Containers/Data/Application/"]) {
                    if (diagnostic) *diagnostic = log;
                    return path;
                }
            }
        } else {
            [log appendFormat:@"LSApplicationProxy 返回 nil —— %@ 可能没有安装\n", bundleID];
        }
    } else {
        [log appendString:@"LSApplicationProxy 不可用\n"];
    }

    // 方法 2：container_query 逐个 class 探测（兜底）。
    void *mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (mgr) {
        q_create_fn create = (q_create_fn)dlsym(mgr, "container_query_create");
        q_set_class_fn setClass = (q_set_class_fn)dlsym(mgr, "container_query_set_class");
        q_set_identifiers_fn setIdentifiers = (q_set_identifiers_fn)dlsym(mgr, "container_query_set_identifiers");
        q_set_flags_fn setFlags = (q_set_flags_fn)dlsym(mgr, "container_query_operation_set_flags");
        q_get_one_fn getOne = (q_get_one_fn)dlsym(mgr, "container_query_get_single_result");
        q_obj_path_fn getPath = (q_obj_path_fn)dlsym(mgr, "container_object_get_path");
        q_free_fn freeQuery = (q_free_fn)dlsym(mgr, "container_query_free");
        if (create && setClass && setIdentifiers && setFlags && getOne && getPath && freeQuery) {
            NSString *found = nil;
            for (uint64_t cls = 0; cls <= 32 && !found; ++cls) {
                void *q = create();
                if (!q) continue;
                setClass(q, cls);
                setIdentifiers(q, xpc_string_create(bundleID.UTF8String));
                setFlags(q, 0x100000000ULL); // metadata only，绝不创建
                void *obj = getOne(q);
                const char *raw = obj ? getPath(obj) : NULL;
                NSString *path = raw ? [NSString stringWithUTF8String:raw] : nil;
                freeQuery(q);
                if (!path.length) continue;
                if ([path hasPrefix:@"/var/"]) path = [@"/private" stringByAppendingString:path];
                [log appendFormat:@"container_query class %llu → %@\n", cls, path];
                if ([path hasPrefix:@"/private/var/mobile/Containers/Data/Application/"] ||
                    [path hasPrefix:@"/private/var/containers/Data/Application/"]) {
                    found = path;
                }
            }
            if (found) {
                dlclose(mgr);
                if (diagnostic) *diagnostic = log;
                return found;
            }
            [log appendString:@"container_query 未命中，改用 inode 反查\n"];
        } else {
            [log appendString:@"container_query 符号缺失\n"];
        }
        dlclose(mgr);
    } else {
        [log appendString:@"dlopen libsystem_containermanager 失败\n"];
    }

    // 方法 3：inode 反查。
    NSString *scanned = XMInodeScanContainer(bundleID, log);
    if (diagnostic) *diagnostic = log;
    return scanned;
}

NSString *XMFindContainer(NSArray<NSString *> *bundleIDs, NSString **diagnostic, NSString **resolvedBundleID) {
    NSMutableString *log = [NSMutableString string];
    for (NSString *bundleID in bundleIDs) {
        NSString *sub = nil;
        NSString *container = XMDataContainer(bundleID, &sub);
        [log appendFormat:@"── %@ ──\n%@\n", bundleID, sub ?: @"(无输出)"];
        if (container) {
            if (resolvedBundleID) *resolvedBundleID = bundleID;
            [log appendFormat:@"✅ 使用 %@\n  容器：%@\n", bundleID, container];
            if (diagnostic) *diagnostic = log;
            return container;
        }
    }
    if (resolvedBundleID) *resolvedBundleID = nil;
    if (diagnostic) *diagnostic = log;
    return nil;
}

#pragma mark - 遍历

void XMWalk(NSString *root,
            int maxDepth,
            NSUInteger budget,
            NSTimeInterval timeout,
            XMWalkStats *stats,
            void (^visitor)(NSString *, NSString *, BOOL, int, BOOL *, BOOL *)) {
    if (!stats) return;
    XMWalkStats local = *stats;
    NSUInteger remaining = budget;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + timeout;

    // 用显式栈而不是递归，深度上限只是防环，不再是安全边界。
    NSMutableArray<NSArray *> *stack = [NSMutableArray arrayWithObject:@[root, @0]];
    while (stack.count && !local.timedOut && !local.budgetHit) {
        NSArray *top = stack.lastObject;
        [stack removeLastObject];
        NSString *dir = top[0];
        int depth = [top[1] intValue];
        DIR *d = opendir(dir.fileSystemRepresentation);
        if (!d) {
            local.openFailed++;
            continue;
        }
        local.dirs++;
        struct dirent *entry;
        BOOL stop = NO;
        while ((entry = readdir(d)) != NULL) {
            const char *raw = entry->d_name;
            if (raw[0] == '.' && (raw[1] == '\0' || (raw[1] == '.' && raw[2] == '\0'))) continue;
            if (remaining == 0) { local.budgetHit = YES; break; }
            remaining--;
            local.visited++;
            if ((local.visited & 1023) == 0 && NSProcessInfo.processInfo.systemUptime > deadline) {
                local.timedOut = YES;
                break;
            }
            NSString *name = [NSString stringWithUTF8String:raw];
            if (!name.length) continue;
            NSString *full = [dir stringByAppendingPathComponent:name];
            BOOL isDir = NO, isLink = NO;
            if (entry->d_type == DT_DIR) {
                isDir = YES;
            } else if (entry->d_type == DT_LNK) {
                isLink = YES;
            } else if (entry->d_type == DT_UNKNOWN) {
                struct stat st;
                if (lstat(full.fileSystemRepresentation, &st) == 0) {
                    isDir = S_ISDIR(st.st_mode);
                    isLink = S_ISLNK(st.st_mode);
                }
            }
            BOOL skip = NO;
            if (depth < maxDepth) {
                visitor(full, name, isDir, depth, &skip, &stop);
            }
            if (stop || local.timedOut || local.budgetHit) break;
            if (isDir && !isLink && !skip && depth + 1 < maxDepth) {
                [stack addObject:@[full, @(depth + 1)]];
            } else if (isDir && !isLink && depth + 1 >= maxDepth) {
                local.depthLimited++;
            }
        }
        closedir(d);
        if (stop) break;
    }
    *stats = local;
}

NSString *XMTree(NSString *root, int maxDepth, NSUInteger lineLimit, XMWalkStats *stats) {
    NSMutableString *out = [NSMutableString string];
    __block NSUInteger lines = 0;
    XMWalk(root, maxDepth, 20000, 8.0, stats, ^(NSString *full, NSString *name, BOOL isDir, int depth, BOOL *skip, BOOL *stop) {
        if (lines >= lineLimit) { *stop = YES; return; }
        [out appendFormat:@"%@%@%@\n",
         [@"" stringByPaddingToLength:(NSUInteger)depth * 2 withString:@" " startingAtIndex:0],
         name, isDir ? @"/" : @""];
        lines++;
    });
    if (lines >= lineLimit) [out appendString:@"…（结构输出已达上限）\n"];
    return out;
}

NSString *XMDiagnoseContainer(NSString *bundleID) {
    NSString *diag = nil;
    NSString *container = XMDataContainer(bundleID, &diag);
    return [NSString stringWithFormat:@"%@\n结果：%@", diag ?: @"(无输出)", container ?: @"未找到"];
}

NSInteger XMCountEntries(NSString *path) {
    DIR *d = opendir(path.fileSystemRepresentation);
    if (!d) return -1;
    NSInteger count = 0;
    struct dirent *entry;
    while ((entry = readdir(d)) != NULL) {
        const char *raw = entry->d_name;
        if (raw[0] == '.' && (raw[1] == '\0' || (raw[1] == '.' && raw[2] == '\0'))) continue;
        count++;
    }
    closedir(d);
    return count;
}

NSString *XMReadHeadHex(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    uint8_t buffer[32];
    ssize_t got = read(fd, buffer, sizeof(buffer));
    close(fd);
    if (got <= 0) return nil;
    NSMutableString *out = [NSMutableString string];
    for (ssize_t i = 0; i < got; i++) [out appendFormat:@"%02x ", buffer[i]];
    return out;
}
