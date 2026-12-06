//
//  XMSandbox.h
//  沙盒扩展获取 + 喜马拉雅数据容器定位。
//
//  与 WCDuoGlass 的差异：微信的容器定位里硬编码了 com.tencent.xin 和 mmexpt 目录，
//  这里改成按 bundle id 参数化，并把「递归找 mmexpt」换成通用的容器遍历。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 喜马拉雅主客户端；后两个是极速版 / 儿童版，作为兜底目标。
extern NSString *const XMBundleXimalaya;
extern NSString *const XMBundleXimalayaLite;
extern NSString *const XMBundleXimalayaKids;

/// 依次尝试的 bundle id 列表（主客户端优先）。
NSArray<NSString *> *XMBundleIDs(void);

/// 本 App 签名里带的所有 App Group。
NSArray<NSString *> *XMEntitledAppGroups(void);

/// 选出一个可用的 App Group（优先本工程自己的）。
NSString *_Nullable XMResolvedAppGroup(void);

/// 为 path 申请沙盒扩展。成功返回 handle（>=0），失败返回负的错误码。
int64_t XMGrantAccess(NSString *path, NSString *_Nullable *_Nullable method);

/// 释放 XMGrantAccess 拿到的 handle。
void XMReleaseAccess(int64_t handle);

/// 定位 bundleID 的 Data 容器根目录。失败返回 nil，diagnostic 输出尝试过程。
NSString *_Nullable XMDataContainer(NSString *bundleID, NSString *_Nullable *_Nullable diagnostic);

/// 在 bundleIDs 里按顺序找第一个装了的、能定位到容器的 App。
NSString *_Nullable XMFindContainer(NSArray<NSString *> *bundleIDs,
                                    NSString *_Nullable *_Nullable diagnostic,
                                    NSString *_Nullable *_Nullable resolvedBundleID);

/// 容器遍历的预算与结果统计。
typedef struct {
    NSUInteger visited;
    NSUInteger dirs;
    NSUInteger openFailed;
    NSUInteger depthLimited;
    BOOL timedOut;
    BOOL budgetHit;
} XMWalkStats;

/// 递归遍历容器。visitor 收到每个条目（含目录）：
///   *skip 置 YES 表示不进这个目录（对文件无效），*stop 置 YES 结束整次遍历。
/// 单次遍历有条目预算与超时，避免在几十万条目的容器里卡死。
void XMWalk(NSString *root,
            int maxDepth,
            NSUInteger budget,
            NSTimeInterval timeout,
            XMWalkStats *stats,
            void (^visitor)(NSString *fullPath, NSString *name, BOOL isDir, int depth, BOOL *skip, BOOL *stop));

/// 生成浅层结构文本（深度 <= 2，最多 400 行），用于诊断面板。
NSString *XMTree(NSString *root, int maxDepth, NSUInteger lineLimit, XMWalkStats *stats);

/// 诊断用：返回定位 bundleID 容器的完整尝试日志（含结果）。
NSString *XMDiagnoseContainer(NSString *bundleID);

/// 数一下目录下有多少个条目（只读）。返回 -1 表示 opendir 失败。
NSInteger XMCountEntries(NSString *path);

/// 读一个文件的头 32 字节的十六进制（只读），失败返回 nil。
NSString *_Nullable XMReadHeadHex(NSString *path);

NS_ASSUME_NONNULL_END
