# 官方完整播放请求对照

日期：2026-11-17。来源为已授权雷电诊断实例中官方 `7.4.3.32 / 74332` 的 HTTPS 观测。只记录字段名称与可验证结构，不包含身份值、Cookie 值、签名值或媒体材料。

**验证状态**：这份模拟器样本的详情/搜索响应正常，但模型响应为空。它是完整结构基线，不能当作已验证成功的请求模板。手机同版本官方 App 实际能播放“全球死考”第 3、16 集；手机红葡萄 0.3.7 同剧仍失败。

## 查询参数：31 项

```text
_rticket, ac, aid, app_name, cdid, channel, compliance_status,
device_brand, device_id, device_platform, device_type, dpi,
dragon_device_type, host_abi, iid, is_android_pad_screen, klink_egdi,
language, manifest_version_code, need_personal_recommend, os,
os_api, os_version, player_so_load, pv_player, resolution,
rom_version, ssmix, update_version_code, version_code, version_name
```

- `device_id` / `iid` / `klink_egdi` 属于本机初始化或服务端返回状态，不能用另一台官方客户端的值充当所有安装的默认值。
- `cdid` 属于安装生命周期；版本、机型、ROM、分辨率、DPI、ABI 必须与注册、UA、SDK 内部环境保持一致。
- `_rticket` 是本次请求时间。当前观测没有 query `ts`；现有实验签名桥额外添加的 `ts` 不能宣称与官方逐字节一致。
- 参数顺序、百分号编码和最终 URL 均须在签名前确定，不能签完再换字段、网关或路径。

## 请求头：23 项

```text
accept, accept-encoding, content-encoding, content-length, content-type,
cookie, lc, passport-sdk-version, sdk-version, user-agent,
x-argus, x-gorgon, x-helios, x-khronos, x-ladon, x-medusa,
x-reading-request, x-ss-req-ticket, x-ss-stub,
x-tt-store-region, x-tt-store-region-src, x-vc-bdturing-sdk-version,
x-xs-from-web
```

- 观测存在 `content-encoding: gzip`。完整对照必须覆盖实际压缩字节、正文摘要及签名输入，不能仅对照解压后的 JSON。
- 本样本 `x-argus` / `x-ladon` 解码均为 4 字节；`x-argus` 与小端 `x-khronos` 一致，`x-ladon` 不是简单大端时间戳。短长度不是“不完整签名”的充分依据。
- `x-helios` / `x-medusa` 存在。通过解码 Medusa 外层版本字得到版本 **5**；2026-11-02 成功抓包也已使用版本 **5**。现有旧 Medusa 参考实现写入版本 **3**，默认播放采用的完整 Argus/Ladon 又是另一套头组合。不能把这些协议族混搭后声称已等价官方。
- 版本 5 的识别仅证明封装差异，不证明它是当前失败的唯一原因，更不能只把外层版本号改成 5。

## Cookie 名称：7 项

```text
install_id, odin_tt, passport_csrf_token, passport_csrf_token_default,
store-region, store-region-src, ttreq
```

字段名不证明已登录或未登录。后续应追踪其下发响应、Domain/Path、过期与替换时机，以本程序自己的会话产生和更新；不复制抓包值，不把未知票据填成固定字符串。现有实验仅保留四项注册 Cookie，与此完整状态不等价。

## 批量 player 正文结构

```text
biz_param
  detail_page_version
  device_level
  disable_digg_stat
  disable_video_relate_book
  need_all_video_definition
  need_mp4_align
  use_os_player
  use_server_dns
  video_platform
dr_scene
mixed_video_id_map
  1001
  1004
```

该样本使用 `/novel/player/multi_video_model/player/v1`；预取使用 `/novel/player/multi_video_model/preload/v1`，其样本 map 只有 `1004`。类型键应按真实内容类型生成，不能把所有视频都强制归入同一种类型。

单集 `video_model/v1/` 另含 `content_type`、`video_id`，业务参数增加 `from_video_id`、`source`、`use_server_dns_scene` 等；不能将单集、批量和预取的正文互换。

## 完整流程的缺口

- 官方初始化不止 `device_register` 和普通设置。2026-11-02 成功抓包还包含 `mssdk3-normal-lf.zijieapi.com/sdi/get_token` 的加密交换（HTTP 200；内部状态尚未由本项目独立解码）。
- 当前代码没有完整复现 MetaSec v5 的启动交换、SDK 会话 Token 更新、原生运行时环境和完整签名生成。
- 字段齐全、各字段的生成来源正确、跨请求状态连续、压缩与签名绑定一致，是不同的验收项。需要用本程序独立初始化的身份完成首次取流、连续切集、重启和过期恢复，并真实解码。
- 已找到 `it00021hot/hongguo-desktop` 的 MetaSec v5 参考实现。其许可标明 PolyForm Noncommercial；本项目保留 GPL，目前仅在隔离临时目录评估，不将其代码或官方 APK 材料并入本仓库。

## 完整 v5 流程的隔离验证结果

2026-11-17 使用上述参考实现的独立诊断程序，未使用手机、模拟器或参考作者既有的身份/会话档案：

1. 创建新的匿名注册资料，取得自己的有效设备身份。
2. 从手机提取的官方 7.4.3.32 APK 中读取所需 DEX / 原生 SDK 材料；压缩片段 SHA-256 与参考实现的预期完全一致。材料仅供本地验证。
3. 完成 MetaSec v5 启动交换，观察到 SDK 会话状态 202，随后 200。
4. 同一进程取得“全球死考”第 1、4 集的 1080P/bytevc1 模型，分别用本项目现有 `decodeContentKey` 与 FFmpeg 实际解码 2 秒，退出码均为 0。
5. 保存本次独立注册资料和 SDK 会话，退出并重新启动诊断程序；确认复用原身份，没有重新注册。第 13、16 集再次取到 1080P/bytevc1 模型并各自解码 2 秒，退出码均为 0。

这证明完整 v5 会话/签名路径在当前环境具有可行性，并通过了一次进程重启和跳集验证；不代表已经逐字段证明所有官方状态等价，也不代表隔天、长期过期恢复或 Android 正式包已验收。此次与旧实现同时存在签名、会话、请求构造等多项差异，不能把结果归因为某个单独字段。

正式红葡萄 0.3.7 未被替换；当前 GPL 工程中的实验入口仍不是这份 v5 实现。受参考实现许可约束，本轮只有隔离验证，未复制入项目、未发版。媒体临时地址和解密材料在解码结束后清理，独立测试身份及 SDK 会话仅保留在隔离目录供后续生命周期验证。
