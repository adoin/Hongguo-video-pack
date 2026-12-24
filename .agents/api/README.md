# 红果来源 API 文档

客户端启动时可加载 [独立 API 规则包](https://github.com/adoin/Hongputao-api)。搜索请求参数及列表字段、推荐详情路径及字段、OpenHongguo / 旧签名的回退顺序可以独立更新。网页来源域名、支持的解析器和签名实现属于客户端。包以 Tag 自动部署到 Release 和静态更新入口，客户端校验包大小、摘要、版本和字段后才替换已安装规则。

发行版通过仓库 Actions 变量 `HONGPUTAO_API_FEED`、`HONGPUTAO_API_FALLBACK_FEED` 固定 EdgeOne 与 VPS 的公开 HTTPS `feed.json`。超时、非 200、重定向或内容验证失败时依次尝试备用源。配置任一地址的客户端不再直接访问 GitHub；两个地址都没配置时，使用 Release 或 Pages 作为开发兜底。包更新故障不影响已有配置和本地播放。

同一 feed 的 schema 3 可以附带 v5 签名常量。常量 feed 发布在 `resolver-data` 分支，规则版本固定为 `0.0.0`，因此不会盖过红葡萄 API 包。远程文档只含数据，不执行脚本。校验、缓存和回退见 [架构说明](../../docs/architecture.md)。

核对日期：2026-12-24（Asia/Shanghai）。生产取流仍是本机访客注册加 v5 播放模型，见 [电视端解析路径](tv-resolver.md)。预加载目录、旧 `video_detail` POST、旧 v5 `sign` 播放模型和 video-tab GET 在本次无缓存请求中为空正文。当前完整目录走注册身份的 player 目录，播放模型走 `signKeysMyDouyin`。规则包不承载签名代码。各页历史成功只代表对应日期。

| 文档 | 内容 |
|---|---|
| [网页接口](website.md) | 官网搜索、分类、榜单、详情、分集、受保护播放入口 |
| [App 核心接口](app-core.md) | 搜索与游标、详情、批量取流、媒体信息、签名、访客身份 |
| [官方运行时配置](official-runtime.md) | 官方 7.3.9.32 APK 的设置更新、场景路由、模型过期策略与会话边界 |
| [官方完整请求对照](official-request-schema.md) | 7.4.3.32 全字段结构、Cookie 生命周期及 MetaSec v5 缺口 |
| [独立 v5 实现](v5-independent.md) | 安装状态、签名字节绑定、材料与算法验证边界、当前发布门槛 |
| [其他观测及参考程序](observed-and-reference.md) | 本次其他抓包路径、guoguo-juku、MiniReel、livingroom、注册实验 |
| [内置播放与拼接衔接](playback.md) | 完整分集、实际画质、解密播放、状态隔离及任务入口 |
| [电视端解析路径](tv-resolver.md) | 2026-12-24 起的分集目录、MyDouyin 兼容 v5 播放模型和回退边界 |

状态定义：

- **实测有效**：读到并核对了业务数据；媒体另需下载和解码验证。
- **程序已验证**：自研请求或解析已通过相应验证，不代表已在发行版启用。
- **已观测**：抓到路径或请求，但尚未核对全部响应字段。
- **参考实现**：在其他程序源码找到，未在本项目中复验；参考程序测试不能当成本项目实测。
- **失败/限制**：空正文、重复页、无效身份、非零业务码或未完成验收。

所有示例均为结构示例。`<...>` 是占位符，不能直接发送。设备/安装标识、Cookie、签名值、证书私钥、媒体解密材料及带签名临时 URL 不进入本目录。原始记录在被忽略的 `.local/`，不随源码包、安装包分发。

本目录属于接口参考，产品行为仍以 [产品契约](../notes/active/hongguo-studio.md)、[搜索契约](../notes/active/search-and-source-integration.md) 和 [禁止方案](../notes/prohibited/search-fallbacks.md) 为准。新增证据应更新对应接口的验证状态，不能把“参考实现”直接改写为“已成功”。
