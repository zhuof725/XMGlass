//
//  XMPatch.h
//  改写喜马拉雅的本地配置文件：先备份、再写入、写完回读校验，失败自动还原。
//
//  只做三种写入：
//    · plist / json 里某个键的值（bool / number / string）；
//    · 文件指定偏移的原始字节（给 MMKV / protobuf 这类看不懂的格式用）；
//    · 从备份还原。
//  别的都不碰。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface XMBackupEntry : NSObject
@property (nonatomic, copy) NSString *name;          ///< 备份批次目录名（时间戳）
@property (nonatomic, copy) NSString *originalPath;
@property (nonatomic, copy) NSString *payloadPath;
@property (nonatomic, copy, nullable) NSString *note;
@property (nonatomic, strong, nullable) NSDate *date;
@property (nonatomic) unsigned long long size;
@property (nonatomic, copy, nullable) NSString *sha256;
@end

@interface XMPatch : NSObject

/// App 沙盒里的备份根目录（Documents/Backups），可用「文件」App 导出。
+ (NSString *)backupRoot;

/// 把一个文件整份备份。成功返回备份批次目录名。
+ (nullable NSString *)backupFileAtPath:(NSString *)path
                                   note:(nullable NSString *)note
                             diagnostic:(NSString *_Nullable *_Nullable)diag;

/// 列出备份，按时间倒序。
+ (NSArray<XMBackupEntry *> *)listBackups;

/// 从备份还原到原路径。会先给原路径申请沙盒扩展。
+ (BOOL)restoreEntry:(XMBackupEntry *)entry diagnostic:(NSString *_Nullable *_Nullable)diag;

/// 删掉一个备份批次。
+ (BOOL)deleteEntry:(XMBackupEntry *)entry;

/// 读取 plist/json 某个键的当前值（不可解析时返回 nil）。
+ (nullable id)valueForKeyPath:(NSString *)keyPath inFile:(NSString *)path;

/// 设置 plist/json 某个键的值。会备份、写后回读校验，失败自动还原。
+ (BOOL)setValue:(id)value
      forKeyPath:(NSString *)keyPath
          inFile:(NSString *)path
      diagnostic:(NSString *_Nullable *_Nullable)diag;

/// 在指定偏移写入原始字节。会备份、写后回读校验，失败自动还原。
+ (BOOL)patchBytes:(NSData *)bytes
          atOffset:(unsigned long long)offset
            inFile:(NSString *)path
        diagnostic:(NSString *_Nullable *_Nullable)diag;

/// 判断文件能不能被 plist/json 解析，返回 @"plist" / @"json" / nil。
+ (nullable NSString *)serializationKindOfFile:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
