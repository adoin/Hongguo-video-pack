# 官方 APK 的运行时配置与播放调用链

核对日期：2026-11-17（Asia/Shanghai）。本页记录静态分析和历史抓包相互印证的事实，不代表今日自研取流已恢复。

## 2026-11-17 自研运行时流程实验

后续手机实测更新：官方版本为 7.4.3.32，系统记录其上次更新时间为 2026-11-02；第 3 集持续出画，选择第 16 集也出画。用户确认没有主动切换网络。手机红葡萄 0.3.7 同剧仍显示初始化失败，日志记录主、兼容入口均无可用数据。通过手机自带 curl 发送本程序独立生成的注册、设置、AB 和取流请求，前三阶段成功，模型仍为空；这不是直接运行官方 SDK 的请求，也不足以完全排除应用级路由或网络库差异。

雷电升级到同一 7.4.3.32 后曾显示推荐视频画面，但“全球死考”指定分集在代理和恢复直连后均失败，不能把推荐画面当作无缓存取流成功。已恢复该诊断实例原 HTTP 代理 `:0`、撤销临时系统 CA 挂载和 ADB 反向端口；手机未安装证书或修改网络设置。完整请求观测与签名版本纠正见 [官方完整请求对照](official-request-schema.md)。

- `lib/data/official_runtime_session.dart` 实现独立编写的设置请求、上下文/时间戳缓存、两项播放 AB 配置读取、路由选择、串行会话处理与阶段化错误。可通过 `HongguoClient(runtime: session)` 注入；默认来源不启用此实验，没有据此发版。
- 设置缓存绑定当前访客的摘要，换身份不复用；重启必须联网复核。只保留已知播放开关及过期参数，不保存完整配置正文。请求时限 25 秒、响应上限 2 MiB、默认本地刷新预算 10 分钟；后者是本项目实验限制，不是已还原的官方刷新周期。
- 注册会话 Cookie 仅保留 `install_id`、`ttreq`、`store-region`、`store-region-src`，只发给固定播放网关，不导入账号 Cookie、不持久化 Cookie。
- Windows/Android 现有签名桥增加受目标域名/路径、身份和正文大小约束的实验请求入口，仍使用本项目已有 Argus/Ladon 算法，并绑定实际查询与正文。它不等于官方原生安全 SDK 的完整运行状态。
- 真实联网：本程序此前独立注册的诊断身份成功取得约 652 KiB 设置响应及 AB 响应，路由采用普通批量入口，但视频模型仍为 HTTP 200 空正文。改用 MiniReel APK 声明的另一套 GPL 参考签名，结果相同。
- 独立参考注册探针另取得新的有效身份，再完成约 651 KiB 设置响应及 AB 响应，仍在模型阶段空正文。该参考 Java 仅运行在隔离诊断目录，未加入产品依赖。程序自身的全新 Dart 注册在本轮仍出现无有效身份的响应，不能将对照探针的注册成功替代它的验收。
- `test/live_runtime_protocol_test.dart` 用 `HONGGUO_RUNTIME_LIVE_TEST=1` 显式启用，必须同时指定 `HONGGUO_FFMPEG` 并实际解码未缓存第 1、4 集，才算成功。本轮此联网验收未通过；普通测试默认跳过它并明确显示 skip。
- 本地代码验证：126 项 Dart 测试通过、5 项跳过，静态检查通过；5 项 JavaScript 签名测试、10 项 Android JVM 单元测试通过。上述通过不代表真实播放恢复。
- 另启动已有雷电诊断实例 `hongputao-init-diagnostic`，确认官方 `7.3.9.32 / 73932` 未更新、无锁屏、全局 HTTP 代理为 `:0`。官方能搜索到“全球死考”，但推荐视频及目标第一集均显示“网络错误，请稍后重试”。这不是有效的成功播放对照，也不能推广为用户手机官方 App 同样失败。完成观察后关闭本次启动的诊断实例。
- 下一步需取得当前能成功播放的官方运行对照，区分设备/网络条件与初始化、会话和请求校验差异。不能继续将某个开关、随机身份重建或未经验证的新签名当作确定修复。

## 样本与方法

- 本地既有官方包：`com.phoenix.read`，版本 `7.3.9.32 / 73932`。
- SHA-256：`ba53a2fd2f85d73d0c6713da6385064f17a4ebed71065ff924b2eb41f71c8c4b`。
- 与 2026-11-02 从模拟器提取的 `hongguo-installed.apk` 哈希一致。本次复用同一旧包，没有将不同版本的行为混为一谈。
- 使用 JADX 1.5.6 定向检查相关类，并核对 2026-11-02 已捕获的 HTTPS 明文。反编译可能丢失类型或控制流；以下只记录可明确追踪的字段、分支和接口。
- APK、反编译结果、工具与原始抓包保留在本地诊断目录；源码库仅保存这份概括。身份、Cookie、上下文值、原始签名和媒体材料不进入本文。

## 1. 配置更新有明确实现，不只是推测

调用关系：

`SsConfigInitTask` → 启动任务初始化 → `SettingsConfigProviderImpl` / `SettingsManager` → `RequestV3Service` 实现 `wf3.f`。

- 业务设置入口为 `https://is.snssdk.com/service/settings/v3/`。`wf3.f.requestV3` 构造查询并经应用网络层发请求；历史 HAR 同一入口既有 GET 也有 POST，不能将所有 SDK 的设置请求视为同一调用。
- 请求上下文包含 `aid`、设备/安装身份、平台、渠道、`settings_time` 与可选 `ctx_infos`。推送触发更新还存在 `pull_task_data` / `pull_task_ids` 分支。
- 客户端保存 `key_settings_time` 和 `key_ctx_info`，检查更新间隔、网络状态并防止重复更新。间隔来自配置，不能擅自写成固定分钟数。
- 响应处理更新设置缓存、本地存储和实验信息，再通知订阅者。另有局部键更新及 `__null` 删除列表处理。
- 2026-11-02 HAR 确有该接口的 HTTP 200 JSON 响应，包含 `data.settings_time` 和 `data.settings`；其中一次设置正文约 328 KB。这证明当时实际下发过配置，不证明今天使用的值相同。

其他已观测设置通道包括 `/reading/ugc/ab/config/v`、`/reading/bookapi/biz_static_config/get/v`、`/vod/settings/v1`。它们用途不同，不应把所有配置无差别复制进自研客户端。

## 2. 播放路径确实受配置控制

静态调用链：

`VideoPlayerApiDrSceneV715` → `ISeriesAbValueApi.getABValue2` → `SeriesAbValueServiceImpl` → `SsConfigMgr.getABValueJson`。

- 配置键为 `video_player_api_dr_scene`，结构包含 `enable`，类中的缺省值为 false。
- `x85.t0` 的实际批量取流分支读取该值：开启时使用 V2 请求并携带 `drScene`，缺少场景时填 `default`；关闭时转换为普通批量请求。
- `bk8.a` 的 RPC 接口声明同时包含：
  - `POST /novel/player/video_model/v1/`
  - `POST /novel/player/multi_video_model/v1/`
  - `POST /novel/player/multi_video_model/:dr_scene/v1/`
- 历史 HAR 已观测 `/multi_video_model/player/v1` 和 `/multi_video_model/preload/v1` 返回有效模型。因此旧包无需新增代码就有能力使用这些场景路径。
- **尚未核实**该次运行的 `video_player_api_dr_scene` 最终配置来源和值；不能仅凭观察到 V2 路径，就认定今日自研失败由这个开关造成。

## 3. 视频模型过期与预取策略也可配置

- `VideoFeedVideoModelExpireStrategyV699` 读取 `video_feed_video_model_expire_strategy_699`，包含 `enable_extend_expire_time` 和 `advance_request_time`。
- 历史设置响应包含该配置键，以及 `video_model_read_opt`、`fqv_video_model_disk_cache_v643`、`video_data_and_video_model_preload_v651`、`enable_remove_video_model_for_play_error_697` 等。
- 部分字段在历史响应中为空对象，不能由字段名推出其已开启，也不能把本机 80% 完整媒体缓存直接称为等价官方策略。
- 当前故障发生在取得视频模型之前，单独补充媒体 URL 过期刷新不能解释或解决 HTTP 200 空正文。

## 4. 身份与安全 SDK 是另一层状态

- `DeviceRegisterManager` 提供等待设备初始化、读取备份身份、更新设备信息、更新 DID/IID、配置更新监听等入口，实际工作委派给其 SDK 实现。
- APK 包含 `libmetasec_ml.so`。Java 层 `MSManager` 提供 `setDeviceID`、`setInstallID`、`setSessionID`、`setMsSettingConfig`、`getToken`、`frameSign` 等接口。
- `MSManager.report` 中可见通过设置回调取得配置，再交给安全 SDK 的调用链。
- 这证明官方不仅有一份请求参数表；但接口存在不等于每次播放都会使用，更不证明服务端必然要求硬件证明。具体生效条件、原生内部状态及本次失败原因尚未完成动态验证。

## 与当前自研链路的差距及下一步

当前自研实现负责独立访客注册、持久化两个身份字段、签名和动态媒体解析；没有上述完整设置同步、实验配置及官方安全 SDK 会话生命周期。

继续实施应先建立同设备、同网络、同剧集的成功/失败对照：记录冷启动注册、设置下发、实际路由选择、签名调用时机、连续切集和身份过期后的处理。分别验证注册、设置、模型、媒体、解码五个阶段，定位失败发生在哪一层；不要用 HTTP 200 或单次两集解码替代长期验收。

可以自行实现已验证的配置同步、缓存和路由规则；本次没有将反编译代码或官方原生库复制进产品，也没有宣称配置同步本身已修复播放。2026-11-17 的空正文与 MiniReel 单集接入实验见 [App 核心接口](app-core.md)。
