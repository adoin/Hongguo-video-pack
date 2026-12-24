# 电视端解析路径

核对日期：2026-12-24。依据是本机无缓存请求，不是安装包实播验收。设备号、安装号、签名值和带签名的媒体地址不写入本文。

## 机制

2.2.0 起客户端按在线规则包的 `directorySources` 调度目录来源，默认优先 player，其次 preload，再尝试旧版详情与两条官网路径。以下记录描述此前的探测顺序。具体配置见 [架构说明](../../docs/architecture.md#回退顺序)。

2026-12-09 可用的预加载目录和旧 v5 `sign` 播放模型，在 2026-12-24 的无缓存请求中都返回 HTTP 200 空正文。匿名注册仍然成功。当前真正返回目录和模型的是：

1. 向 `log5-applog-lf.fqnovel.com/service/2/device_register/` 提交 TTEncrypt 后的匿名设备资料，得到本机 `device_id`、`install_id`，并记住本次生成的 `cdid` 与 `openudid`。身份只保存在应用支持目录，不随安装包分发。
2. 分集目录先试 `POST /novel/player/multi_video_detail/preload/v1`。查询使用 v5 `signKeys`（查询字段排序，`_rticket` 放在最后，正文为未压缩 JSON），身份是一次性数字，不读取旧的 `visitor-v1.json`。这条在本次请求中四个主机都是空正文。
3. 预加载失败后，用已注册身份请求 `POST /novel/player/multi_video_detail/player/v1`。查询使用 MyDouyin 兼容的 v5 `signKeysMyDouyin`，`dr_scene` 为 `player`。成功响应仍在 `data[series_id].video_data.video_list`，要求业务码 0、剧集 ID 一致、分集 ID 不重复。声明的 `episode_cnt` 若存在必须等于列表长度。
4. 播放地址对 `POST /novel/player/multi_video_model/player/v1` 使用已注册身份和同一套 `signKeysMyDouyin`。正文是 gzip 后的 JSON，`mixed_video_id_map` 的内容类型为 `1004`，`dr_scene` 为 `player`。主站 `api5-normal-sinfonlineb` 空响应或失败时再试一次 `api5-normal-sinfonlinea`。模型位于 `data[episode_id].video_model`，沿用现有 `video_meta` / `spade_a` 解析。兼容编码包含 `bytevc1`，跳过 `bytevc2`。

签名在 `lib/data/v5_playback_signer.dart`，Android 与 Windows 共用这一份纯 Dart 实现，不依赖随包 Node。`signKeysMyDouyin` 移植自 GPL-3.0-only 的 `aston314/hongguo-tv`，其设备信封另注 Apache-2.0 的 MyDouyin 配置。安装包通过 `assets/protocol/v5/` 携带签名常量；程序优先使用已校验且版本更高的远程常量，否则用这份内置资源，不依赖当前工作目录下的源码文件。远程副本与规则包共用 `feed.json` 的 sha256、schema 和版本校验，坏文档回退到上一份或内置副本。内置解析失败后才按规则包尝试 OpenHongguo，再回退旧 POST / video-tab。网页若只返回预览分集，不能当作完整目录。发布位置和诊断见 [架构说明](../../docs/architecture.md)。

签名常量文件本身没有更换。只更新常量、不升级客户端，不能恢复这次的目录和播放。

## 和规则包的关系

搜索字段、推荐字段和 OpenHongguo / 旧签名的顺序仍由 API 规则包描述。规则包不能替换签名代码，也不能关掉上面的内置目录和播放模型。内置路径失败后才按规则包的播放列表继续。

## 本次实测

| 步骤 | 结果 |
|---|---|
| 匿名注册 | HTTP 200，返回非零设备号和安装号 |
| 《持械入宋：第一季》预加载目录 | HTTP 200，正文 0 字节 |
| 同一剧 `video_detail` | HTTP 200，正文 0 字节 |
| 同一剧 player 目录 + `signKeysMyDouyin` | HTTP 200，业务码 0，100 集 |
| 旧 `player/v1` gzip + Dart `sign` | HTTP 200，正文 0 字节 |
| `player/v1` gzip + `signKeysMyDouyin` | HTTP 200，业务码 0，5 档，地址为 https，带 `spade_a` |
| 第一档媒体范围请求 | HTTP 206，返回 `video/mp4` 字节 |
| 媒体下载与解码出帧 | 本次未做 |

旧 `POST /novel/player/video_detail/v1/` 与批量 `multi_video_model` 不再作为生产首选。注入了 HTTP 客户端、签名器或运行时提供者的测试仍走原来的接缝。

## 剩余风险

- 本机探测覆盖示例剧目录、第一集档位和一段媒体字节。没有做安装包出帧。
- 目录预加载仍保留为快路径。它恢复时不会改 player 目录的完整性校验。
- 清晰度档和密钥格式若再变，现有 `parseVariants` 会拒绝该集，不会伪造地址。
