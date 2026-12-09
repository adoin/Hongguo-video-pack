# 电视端解析路径

核对日期：2026-12-09。依据是本机无缓存请求，不是安装包实播验收。设备号、安装号、签名值和带签名的媒体地址不写入本文。

## 机制

上游公开播放修复脚本的第一条 video-tab GET 在本次请求中返回 HTTP 200 空正文。随后真正返回模型的是：

1. 向 `log5-applog-lf.fqnovel.com/service/2/device_register/` 提交 TTEncrypt 后的匿名设备资料，得到本机 `device_id`、`install_id`，并记住本次生成的 `cdid`。身份只保存在应用支持目录，不随安装包分发。
2. 分集目录对 `POST /novel/player/multi_video_detail/preload/v1` 使用一次性数字身份和 v5 `signKeys`（查询字段排序，`_rticket` 放在最后，正文为未压缩 JSON）。成功响应在 `data[series_id].video_data.video_list`，要求业务码 0、剧集 ID 一致、分集 ID 不重复。声明的 `episode_cnt` 若存在必须等于列表长度。
3. 播放地址对 `POST /novel/player/multi_video_model/player/v1` 使用已注册身份和 v5 `sign`。正文是 gzip 后的 JSON，`mixed_video_id_map` 的内容类型为 `1004`，`dr_scene` 为 `player`。主站 `api5-normal-sinfonlineb` 空响应或失败时再试一次 `api5-normal-sinfonlinea`。模型位于 `data[episode_id].video_model`，沿用现有 `video_meta` / `spade_a` 解析。兼容编码包含 `bytevc1`，跳过 `bytevc2`。

签名实现是 GPL-3.0-only 的播放 v5 模块（`assets/protocol/v5/playback-v5-sign.js` 及其 carrier、常量）。它只向本地垫片要 SM3 和分支混合，不打包无许可证的整份 passport 脚本。桌面和测试通过随包 Node 运行该模块。Android 仍先走这条 Dart 请求；签名进程不可用时回退 OpenHongguo，再回退旧 POST / video-tab。

## 和规则包的关系

搜索字段、推荐字段和 OpenHongguo / 旧签名的顺序仍由 API 规则包描述。规则包不能替换签名代码，也不能关掉上面的内置目录和播放模型。内置路径失败后才按规则包的播放列表继续。

## 本次实测

| 步骤 | 结果 |
|---|---|
| 匿名注册 | HTTP 200，返回非零设备号和安装号 |
| 《持械入宋：第一季》预加载目录 | HTTP 200，业务码 0，100 集 |
| video-tab GET（官方查询 + `signOfficial`） | HTTP 200，空正文 |
| `player/v1` gzip + `sign` | HTTP 200，业务码 0，5 档（360P–1080P），地址为 https，带 `spade_a` |
| 媒体下载与解码出帧 | 本次未做 |

旧 `POST /novel/player/video_detail/v1/` 与批量 `multi_video_model` 不再作为生产首选。注入了 HTTP 客户端、签名器或运行时提供者的测试仍走原来的接缝。

## 剩余风险

- 只确认了一个剧的目录和一集模型，没有确认切集、重启后的身份以及 Windows / Android 安装包出帧。
- Android 上若没有可用的 Node 签名进程，会落到 OpenHongguo 或旧签名，这两条在当前上游上都可能继续空响应。
- 清晰度档和密钥格式若再变，现有 `parseVariants` 会拒绝该集，不会伪造地址。
