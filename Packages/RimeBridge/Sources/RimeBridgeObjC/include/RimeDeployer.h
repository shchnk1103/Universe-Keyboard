#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 主 App 端最小 RIME 部署封装。
/// 仅负责全量部署（start_maintenance + join_maintenance_thread），
/// 将耗时编译从键盘扩展移到主 App 中执行。
@interface RimeDeployer : NSObject

/// 当前部署器会传给 librime 的模块列表。
+ (NSArray<NSString *> *)configuredModules;

/// 当前二进制是否在 ObjC 桥接层启用了 Lua 模块。
+ (BOOL)luaModuleCompiledIn;

/// librime 运行时是否已经注册 Lua 模块。
/// 这比编译宏更接近真实可用性：模块被 dead-strip 或目标未链接时会返回 NO。
+ (BOOL)luaModuleRegistered;

/// Lua 组件是否已经进入 librime 的组件 Registry。
+ (BOOL)luaComponentsRegistered;

/// 返回关键 Lua 组件的 Registry 状态，便于 App 侧诊断日志记录。
+ (NSArray<NSString *> *)luaComponentRegistrySummary;

/// 当前二进制是否在 ObjC 桥接层启用了 octagram 模块（G1 grammar capability）。
+ (BOOL)octagramModuleCompiledIn;

/// 当前二进制是否链接了 librime-predict 静态读取器（仅 mmap 只读，不进会话模块列表）。
+ (BOOL)predictModuleCompiledIn;

/// librime 运行时是否已经注册 octagram 模块。
+ (BOOL)octagramModuleRegistered;

/// Registry 是否已发现 concrete `grammar` 组件（不加载任何 `.gram` 模型文件）。
+ (BOOL)grammarComponentRegistered;

/// Arms and reads a test/evidence-only, content-free grammar loader receipt.
#if DEBUG
+ (void)resetGrammarModelLoadReceiptForModelFileName:(NSString *)modelFileName;
+ (NSDictionary<NSString *, NSNumber *> *)grammarModelLoadReceipt;
+ (BOOL)probeGrammarModelLoadForLanguage:(NSString *)language;
+ (void)consumeGrammarModelLogLineForTesting:(NSString *)line;
#endif

/// 执行全量部署。
/// @param sharedDir RIME shared_data_dir（App Group 中 Rime/shared）
/// @param userDir RIME user_data_dir（App Group 中 Rime/user）
/// @return 是否成功
- (BOOL)deployWithSharedDataDir:(NSString *)sharedDir
                    userDataDir:(NSString *)userDir;

/// RIME-PERF-107-P5-U1-SPIKE-001: 部署并显式指定 `full_check`。
/// 既有两参数入口等价于 `fullCheck:YES`；本包不改变生产默认值。
/// @param fullCheck NO 时跳过全量校验（实验用，生产默认仍为 YES）
- (BOOL)deployWithSharedDataDir:(NSString *)sharedDir
                    userDataDir:(NSString *)userDir
                      fullCheck:(BOOL)fullCheck;

/// 返回 librime 版本号
- (NSString *)librimeVersion;

@end

NS_ASSUME_NONNULL_END
