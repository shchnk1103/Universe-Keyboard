#import "RimeDeployer.h"
#import "RimeLuaModuleShim.h"
#import "RimeOctagramModuleShim.h"
#include "rime_api.h"
#include <string.h>

@interface RimeDeploymentNotificationReceipt : NSObject
@property(nonatomic, assign) BOOL sawStart;
@property(nonatomic, assign) BOOL sawSuccess;
@property(nonatomic, assign) BOOL sawFailure;
@end

@implementation RimeDeploymentNotificationReceipt
@end

static void RimeDeploymentNotificationHandler(void *contextObject,
                                              RimeSessionId sessionId,
                                              const char *messageType,
                                              const char *messageValue) {
    if (!contextObject || sessionId != 0 || !messageType || !messageValue) return;
    if (strcmp(messageType, "deploy") != 0) return;

    RimeDeploymentNotificationReceipt *receipt = (__bridge RimeDeploymentNotificationReceipt *)contextObject;
    @synchronized(receipt) {
        if (strcmp(messageValue, "start") == 0) {
            receipt.sawStart = YES;
        } else if (receipt.sawStart && strcmp(messageValue, "failure") == 0) {
            receipt.sawFailure = YES;
        } else if (receipt.sawStart && strcmp(messageValue, "success") == 0) {
            receipt.sawSuccess = YES;
        }
    }
}

@implementation RimeDeployer {
    RimeApi *_api;
    BOOL _cleanedUp;
}

static NSString *RimeLogDirectory(NSString *userDir) {
    NSString *logDir = [userDir stringByAppendingPathComponent:@"logs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:logDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return logDir;
}

+ (NSArray<NSString *> *)configuredModules {
    NSMutableArray<NSString *> *modules = [NSMutableArray arrayWithObjects:@"core", @"dict", @"gears", nil];
#ifdef RIME_HAS_LUA
    [modules addObject:@"lua"];
#endif
#ifdef RIME_HAS_OCTAGRAM
    [modules addObject:@"octagram"];
#endif
    return modules;
}

+ (BOOL)luaModuleCompiledIn {
#ifdef RIME_HAS_LUA
    return YES;
#else
    return NO;
#endif
}

+ (BOOL)luaModuleRegistered {
    RimeEnsureLuaModuleLinked();
    RimeApi *api = rime_get_api();
    if (!api || !RIME_API_AVAILABLE(api, find_module)) return NO;
    return api->find_module("lua") != NULL;
}

+ (BOOL)luaComponentsRegistered {
    return RimeLuaComponentRegistered("lua_processor")
        && RimeLuaComponentRegistered("lua_translator")
        && RimeLuaComponentRegistered("lua_filter")
        && RimeLuaComponentRegistered("lua_segmentor");
}

+ (NSArray<NSString *> *)luaComponentRegistrySummary {
    NSArray<NSString *> *components = @[
        @"lua_processor",
        @"lua_translator",
        @"lua_filter",
        @"lua_segmentor",
    ];
    NSMutableArray<NSString *> *summary = [NSMutableArray arrayWithCapacity:components.count];
    for (NSString *component in components) {
        BOOL registered = RimeLuaComponentRegistered(component.UTF8String);
        [summary addObject:[NSString stringWithFormat:@"%@=%@", component, registered ? @"true" : @"false"]];
    }
    return summary;
}

+ (BOOL)octagramModuleCompiledIn {
#ifdef RIME_HAS_OCTAGRAM
    return YES;
#else
    return NO;
#endif
}

+ (BOOL)predictModuleCompiledIn {
#ifdef RIME_HAS_PREDICT
    return YES;
#else
    return NO;
#endif
}

+ (BOOL)octagramModuleRegistered {
    RimeEnsureOctagramModuleLinked();
    RimeApi *api = rime_get_api();
    if (!api || !RIME_API_AVAILABLE(api, find_module)) return NO;
    return api->find_module("octagram") != NULL;
}

+ (BOOL)grammarComponentRegistered {
    return RimeOctagramComponentRegistered("grammar");
}

#ifdef RIME_DIAGNOSTICS
+ (void)resetGrammarModelLoadReceiptForModelFileName:(NSString *)modelFileName {
    RimeResetGrammarModelLoadReceipt(modelFileName.UTF8String);
}

+ (NSDictionary<NSString *, NSNumber *> *)grammarModelLoadReceipt {
    RimeGrammarModelLoadReceipt receipt = RimeCopyGrammarModelLoadReceipt();
    return @{
        @"loadStarted": @(receipt.loadStarted),
        @"validDoubleArrayObserved": @(receipt.validDoubleArrayObserved),
        @"doubleArraySize": @(receipt.doubleArraySize),
    };
}

+ (BOOL)probeGrammarModelLoadForLanguage:(NSString *)language {
    return RimeProbeGrammarModelLoad(language.UTF8String);
}

+ (void)consumeGrammarModelLogLineForTesting:(NSString *)line {
    RimeConsumeGrammarModelLogLineForTesting(line.UTF8String);
}
#endif

- (instancetype)init {
    self = [super init];
    if (self) {
        RimeEnsureLuaModuleLinked();
        RimeEnsureOctagramModuleLinked();
        _api = rime_get_api();
        _cleanedUp = NO;
    }
    return self;
}

- (BOOL)deployWithSharedDataDir:(NSString *)sharedDir
                    userDataDir:(NSString *)userDir {
    // Existing callers keep the full-check default (production behaviour).
    return [self deployWithSharedDataDir:sharedDir userDataDir:userDir fullCheck:YES];
}

- (BOOL)deployWithSharedDataDir:(NSString *)sharedDir
                    userDataDir:(NSString *)userDir
                      fullCheck:(BOOL)fullCheck {
    if (!_api) return NO;
    RimeEnsureLuaModuleLinked();
    RimeEnsureOctagramModuleLinked();

    // 1. setup traits
    RIME_STRUCT(RimeTraits, traits);
    traits.shared_data_dir = [sharedDir UTF8String];
    traits.user_data_dir = [userDir UTF8String];
    traits.distribution_name = "UniverseKeyboard";
    traits.distribution_code_name = "UniverseKeyboard";
    traits.distribution_version = "1.0.0";
    traits.app_name = "rime.UniverseKeyboard";
    traits.min_log_level = 0;
    traits.log_dir = [RimeLogDirectory(userDir) UTF8String];

    // 2. 部署阶段注册已链接的插件模块。octagram 只证明 grammar 组件能力，不加载 .gram。
#if defined(RIME_HAS_LUA) && defined(RIME_HAS_OCTAGRAM)
    const char* modules[] = { "core", "dict", "gears", "lua", "octagram", NULL };
#elif defined(RIME_HAS_LUA)
    const char* modules[] = { "core", "dict", "gears", "lua", NULL };
#elif defined(RIME_HAS_OCTAGRAM)
    const char* modules[] = { "core", "dict", "gears", "octagram", NULL };
#else
    const char* modules[] = { "core", "dict", "gears", NULL };
#endif
    traits.modules = modules;

    NSLog(@"[RIME] deploy setup: modules=%@ luaCompiledIn=%@ luaModuleRegisteredBeforeSetup=%@ octagramCompiledIn=%@ octagramRegisteredBeforeSetup=%@",
          [[self.class configuredModules] componentsJoinedByString:@"+"],
          self.class.luaModuleCompiledIn ? @"YES" : @"NO",
          self.class.luaModuleRegistered ? @"YES" : @"NO",
          self.class.octagramModuleCompiledIn ? @"YES" : @"NO",
          self.class.octagramModuleRegistered ? @"YES" : @"NO");

    _api->setup(&traits);
    RimeEnsureLuaComponentsLoaded();
    RimeEnsureOctagramComponentsLoaded();
    NSLog(@"[RIME] deploy setup complete: luaComponents=%@ grammarComponent=%@",
          [self.class.luaComponentRegistrySummary componentsJoinedByString:@"+"],
          self.class.grammarComponentRegistered ? @"true" : @"false");

    // 3. 初始化引擎（不创建 session，不处理输入）
    // start_maintenance() 只表示维护任务被接受；最终结果必须来自 deploy 通知。
    RimeDeploymentNotificationReceipt *receipt = [[RimeDeploymentNotificationReceipt alloc] init];
    _api->set_notification_handler(RimeDeploymentNotificationHandler, (__bridge void *)receipt);
    _api->initialize(NULL);

    BOOL luaRuntimeAvailable = self.class.luaModuleCompiledIn
        && self.class.luaModuleRegistered
        && self.class.luaComponentsRegistered;

    NSLog(@"[RIME] deploy initialized: luaModuleRegisteredAfterInitialize=%@ luaComponents=%@ octagramRegistered=%@ grammarComponent=%@",
          self.class.luaModuleRegistered ? @"YES" : @"NO",
          [self.class.luaComponentRegistrySummary componentsJoinedByString:@"+"],
          self.class.octagramModuleRegistered ? @"YES" : @"NO",
          self.class.grammarComponentRegistered ? @"true" : @"false");

    // Lua 能力属于已部署运行时状态，由主 App 在交付键盘前持久化。
    // 这里必须写入运行时探测结果，而不是仅依赖编译宏，避免详情页虚报可用。
    NSUserDefaults *defs = [[NSUserDefaults alloc] initWithSuiteName:@"group.com.DoubleShy0N.Universe-Keyboard"];
    [defs setBool:luaRuntimeAvailable forKey:@"rime_lua_available"];
    [defs synchronize];

    // 4. 全量部署
    BOOL ok = _api->start_maintenance(/*full_check=*/fullCheck ? True : False);
    if (ok) {
        _api->join_maintenance_thread();
    }

    _api->set_notification_handler(NULL, NULL);
    BOOL terminalSuccess = NO;
    @synchronized(receipt) {
        // Failure is monotonic and wins if librime ever emits conflicting terminal events.
        terminalSuccess = ok && receipt.sawStart && receipt.sawSuccess && !receipt.sawFailure;
    }

    // 5. 清理
    [self cleanup];

    return terminalSuccess;
}

- (NSString *)librimeVersion {
    if (!_api) return @"(no api)";
    const char *v = _api->get_version();
    return v ? [NSString stringWithUTF8String:v] : @"(unknown)";
}

- (void)cleanup {
    if (_api && !_cleanedUp) {
        _api->finalize();
        _cleanedUp = YES;
    }
}

- (void)dealloc {
    [self cleanup];
}

@end
