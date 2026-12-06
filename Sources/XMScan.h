//
//  XMScan.h
//  在喜马拉雅容器里找「可能控制 UI / 实验开关」的配置项。
//
//  喜马拉雅的内部开关名、存储格式都没有公开资料（和微信 mmexpt 那种已知格式不同），
//  所以这里不假设格式，改成三件事：
//    1. 把容器里像配置的文件找出来（plist / json / 小的二进制缓存）；
//    2. plist / json 解析成扁平 key 列表，标出现在是不是布尔、值是多少；
//    3. 二进制文件抽可打印字符串，给出偏移和上下文。
//  扫描结果只是候选，能不能让界面变玻璃要靠人判断，工具不替你做结论。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, XMHitLevel) {
    XMHitLevelNone = 0,
    XMHitLevelWeak = 1,     ///< config / enable / switch 这种泛词
    XMHitLevelMedium = 2,   ///< expt / abtest / blur / tabbar / theme
    XMHitLevelHigh = 3,     ///< glass / liquid / redesign / ios26 / duo
};

/// 一条命中：可能是 plist/json 里的一个键，也可能是二进制文件里的一段字符串。
@interface XMHit : NSObject
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, copy) NSString *fileName;
/// plist/json：扁平键路径（a.b.c）；二进制：命中的字符串本身。
@property (nonatomic, copy) NSString *keyPath;
/// 当前值的可读形式；二进制命中为 nil。
@property (nonatomic, copy, nullable) NSString *valueText;
/// 值类型：bool / int / double / string / array / dict / binary。
@property (nonatomic, copy) NSString *valueKind;
@property (nonatomic) XMHitLevel level;
/// 二进制命中在文件中的偏移；plist/json 为 0。
@property (nonatomic) unsigned long long offset;
/// 二进制命中前后各 40 字节的可读上下文。
@property (nonatomic, copy, nullable) NSString *context;
/// plist/json 里可以直接改（bool / 数字 / 字符串）。
@property (nonatomic) BOOL editable;
@end

@interface XMFileReport : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) unsigned long long size;
@property (nonatomic, copy, nullable) NSDate *modified;
@property (nonatomic) XMHitLevel level;
@property (nonatomic) BOOL isPreferences;
@property (nonatomic, copy, nullable) NSString *note;
@property (nonatomic, strong) NSMutableArray<XMHit *> *hits;
@property (nonatomic) NSUInteger totalKeys;   ///< plist/json 的叶子总数
@end

@interface XMScanResult : NSObject
@property (nonatomic, copy, nullable) NSString *container;
@property (nonatomic, copy, nullable) NSString *bundleID;
@property (nonatomic, strong) NSMutableArray<XMFileReport *> *files;
@property (nonatomic, strong) NSMutableArray<NSString *> *skipped;
@property (nonatomic, copy) NSString *log;
@property (nonatomic) NSUInteger walkedEntries;
@property (nonatomic) NSUInteger scannedFiles;
@property (nonatomic) NSUInteger parsedFiles;
@property (nonatomic) NSUInteger binaryFiles;
@property (nonatomic) BOOL timedOut;
@property (nonatomic) BOOL budgetHit;
@end

@interface XMScanner : NSObject

/// 扫描容器。maxFiles 限制真正打开解析的文件数（默认 1200），
/// budget 限制遍历条目数（默认 400000），timeout 秒（默认 50）。
+ (XMScanResult *)scanContainer:(NSString *)container
                       bundleID:(nullable NSString *)bundleID
                       maxFiles:(NSUInteger)maxFiles
                         budget:(NSUInteger)budget
                        timeout:(NSTimeInterval)timeout;

/// 列出单个文件里的键：collectAll=NO 时只返回命中关键词的，YES 时返回全部叶子。
+ (NSArray<XMHit *> *)listKeysInFile:(NSString *)path collectAll:(BOOL)collectAll;

/// 在目录里递归找指定 key（只读）。给「已知 key 名、验证它落在哪个文件」用。
+ (NSArray<XMHit *> *)findKey:(NSString *)key inDirectory:(NSString *)dir;

/// 可打印字符串抽取（>= 6 字符），用于导出和 hexdump 辅助。
+ (NSArray<NSString *> *)printableStringsInData:(NSData *)data minimumLength:(NSUInteger)minLength;

/// hexdump，返回带偏移的文本。
+ (NSString *)hexDumpData:(NSData *)data offset:(unsigned long long)offset length:(NSUInteger)length;

/// 把扫描结果导成可读报告（粘贴/分享用）。
+ (NSString *)reportTextForResult:(XMScanResult *)result;

@end

NS_ASSUME_NONNULL_END
