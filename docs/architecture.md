# 红葡萄架构说明

本文说明当前程序怎么分层、电视端 v5 解析怎么走、哪些资源打进安装包、哪些可以在线更新，以及上游变更后怎么发布和怎么诊断。设备号、安装号、Cookie、签名值和带签名的媒体地址不写入本文。

## 程序分层

红葡萄是一个 Flutter / Dart 程序，Windows 与 Android 共用同一套界面和任务编排。它分成两层：

- **应用本体。** `lib/main.dart` 和界面、发现页、播放页、下载与拼接任务。搜索和推荐由 `DiscoveryClient` 按规则包里的路径和字段发请求。应用更新是另一条路：`lib/services/app_updater.dart` 检查 GitHub / Gitee 上的正式安装包，校验后再交给系统安装。它不携带解析数据。
- **解析层。** `HongguoClient` 是入口。默认情况下它使用内置的 `TvResolver` / `CatalogSession` 读取分集和播放模型，签名由 `V5PlaybackSigner` 在本机完成。Android 与 Windows 共用这一份 Dart 实现，不依赖随包 Node 来做 v5 签名。规则包只描述搜索字段、推荐字段、剧场频道，以及内置解析失败之后 OpenHongguo 与旧签名的顺序。

调用方如果注入了 HTTP 客户端、签名器或运行时播放器，内置 v5 不会启用。那是测试接缝，发行包不走这条路。

## 当前电视端 v5 路径

内置目录和播放按下面的顺序请求。签名常量来自 `playback-v5-constants.json`（见下一节的内置副本和远程副本）。

1. **分集目录。** 先试 `POST /novel/player/multi_video_detail/preload/v1`。查询使用 v5 `signKeys`：字段按固定顺序排列，`_rticket` 放在最后。正文是未压缩 JSON。身份是一次性数字，不读取旧的 `visitor-v1.json`。主机依次为 `api5-normal-sinfonlineb`、`api5-normal-sinfonlinea`、`api5-normal-lf`、`api5-normal-hl`。成功时业务码为 0，分集在 `data[series_id].video_data.video_list`。若响应声明了 `episode_cnt`，它必须等于列表长度。2026-12-24 起这条常见为空正文。
2. **设备注册。** 目录在一次性身份下为空或失败时，以及播放取流时，向 `https://log5-applog-lf.fqnovel.com/service/2/device_register/` 提交 TTEncrypt 后的匿名设备资料；失败再试 `log5-applog.fqnovel.com`。返回的 `device_id`、`install_id` 和本次生成的 `cdid`、`openudid` 只写在应用支持目录。诊断里只会写“新注册”或“沿用本机记录”，不写身份本身。
3. **播放器目录。** 预加载没有完整目录时，用已注册身份请求 `POST /novel/player/multi_video_detail/player/v1`。查询使用 MyDouyin 兼容的 v5 `signKeysMyDouyin`，`dr_scene` 为 `player`。目录字段和完整性校验与预加载相同。
4. **播放模型。** `POST /novel/player/multi_video_model/player/v1`。查询使用已注册身份和 `signKeysMyDouyin`。正文是 gzip 后的 JSON，`mixed_video_id_map` 的内容类型为 `1004`，`dr_scene` 为 `player`。模型在 `data[episode_id].video_model`。`bytevc1` 保留，`bytevc2` 跳过。`spade_a` 仍由现有媒体解密处理。旧的 v5 `sign` 播放查询在 2026-12-24 的对照里返回空正文。

`sign` / `signKeys` / `signKeysMyDouyin` 的实现在 `lib/data/v5_playback_signer.dart`。固定熵向量与 `assets/protocol/v5/` 里的 Node 签名器逐字节对照，生产请求使用当次生成的随机数和时间。签名常量文件没有因这次目录和播放修复而更换。

## 回退顺序

分集目录由 API 包 schema 5 的 `directorySources` 控制。客户端在一次目录请求开始时固定顺序，逐一尝试已启用的来源，首个完整目录胜出。列表只能使用下列内置名称，省略的来源停用。空列表、重复项或未知名称会使更新被拒绝。旧规则包使用以下默认顺序。

1. `player` 使用内置 player 目录。
2. `preload` 使用内置预加载目录。
3. `legacy` 使用旧版详情接口。
4. `webDetail` 和 `webPlayer` 分别使用官网详情页和播放页，拒绝不完整的预览目录。

静态更新文件同时保留 schema 2 外层、schema 4 的 `catalogPackage` 和 schema 5 的 `directoryPackage`，各自校验摘要。目录顺序与搜索、推荐、播放取址顺序相互独立。

播放地址：

1. 内置 v5 `player/v1`，使用 `signKeysMyDouyin`。
2. 规则包 `playback` 列表中的来源，默认先 OpenHongguo，再旧签名。OpenHongguo 不可用时直接走旧签名。
3. 旧签名仍是原来的 video-tab / POST 链，只在前面的来源失败后使用。

任何一步失败都会留下不含身份和链接的诊断，再尝试下一步。全部失败时，界面看到的是这些诊断叠在一起，而不是一句笼统的失败。

## 内置资源与在线更新

| 资源 | 安装包里 | 在线更新 | 说明 |
|---|---|---|---|
| Dart 签名器和界面 | 有 | 随应用版本 | 不从网络加载代码 |
| `assets/protocol/v5/playback-v5-constants.json` | 有，离线回退 | 有 | 上游变更时会变的签名常量 |
| `assets/protocol/v5/resolver-version.txt` | 有 | 版本号写在远程文档里 | 当前内置版本是 `1.0.0` |
| `assets/protocol/v5/` 下的 GPL 签名脚本 | 有 | 无 | 只给本机 Node 对照和旧路径使用，不远程执行 |
| 搜索 / 推荐 / 剧场 / 播放顺序规则 | 有一份 `0.0.0` | 有 | [红葡萄 API 包](https://github.com/adoin/Hongputao-api) 的 `feed.json` |
| Windows / Android 安装包 | 发布物 | 应用更新器 | GitHub Release，国内镜像在 Gitee |

规则包和签名常量走同一套校验，不另起一套更新器。

- 入口仍是 HTTPS 的 `feed.json`。构建期可以用 `HONGPUTAO_API_FEED` 和 `HONGPUTAO_API_FALLBACK_FEED` 固定规则包地址；都没配置时，开发兜底是 `https://adoin.github.io/Hongputao-api/feed.json`。签名常量还会再读 `https://raw.githubusercontent.com/adoin/Hongguo-video-pack/resolver-data/feed.json`。请求不跟随重定向，因此发布位置必须直接返回 200，不能只放一个会跳转的 Release 附件。
- 规则包 schema 1 和 schema 2 保持原样，只含规则字段。schema 3 在同样的规则字段之外增加 `resolver`。现有红葡萄 API 包继续用 schema 1/2，不会因为这次改动被清空。
- `resolver` 含 `schema`（目前为 1）、`version`、`digest`（`sha256:` 加 64 位十六进制）和 `body`。`body` 是 `playback-v5-constants.json` 的原始字节的 base64，不是重新排版后的 JSON。
- 使用前依次检查：feed 摘要、包大小、schema、版本号格式、常量摘要、字段形状（`magic` / `key` / `sbox` / `hashTable`）。通过之后才写入本地缓存 `data/api-package.json`。缓存里的规则和常量分开保存。
- 远程常量版本必须高于安装包内的 `resolver-version.txt`。相同或更低的版本不替换内置副本。损坏的摘要、无法识别的 schema、形状不对或下载失败，都不覆盖上一份已经验证的常量；没有上一份时继续用安装包里的副本。
- schema 1/2 的规则更新不会删掉已缓存的常量。常量更新也不会改写已经验证的更高版本规则。这份常量 feed 里的规则版本固定为 `0.0.0`，避免它盖过红葡萄 API 包。

诊断文案是 `签名常量=内置 1.0.0` 或 `签名常量=远程 x.y.z`。开发者日志的“签名常量”分类会写远程副本不可用、不高于当前版本，或已经改用某一版本。日志不记录常量正文。

## 上游变更后怎么发布

只替换数据，不把签名脚本放到更新通道里。

1. 用上游新的常量覆盖 `assets/protocol/v5/playback-v5-constants.json`，保持文件原始字节。
2. 把 `assets/protocol/v5/resolver-version.txt` 调高一个语义化版本，例如 `1.0.0` 改为 `1.0.1`。已经发出去的安装包仍把 `1.0.0` 当作内置版本，因此会接受这个更高的远程版本。下一次应用发版再把新文件和新版本号一起打进安装包。
3. 在仓库根目录执行 `python3 scripts/pack_v5_resolver.py --out dist/resolver`，得到 `feed.json`。提交常量、版本号和打包脚本后，合并到 `main` 会触发 `.github/workflows/publish-resolver.yml`。也可以在 Actions 里手动运行 “Publish v5 resolver data”。
4. 工作流把 `feed.json` 推到本仓库的 `resolver-data` 分支。这个分支只放这一份数据，不承载程序历史。客户端读取的地址是上面的 raw 链接。

Gitee 继续镜像应用安装包，不镜像这份 `feed.json`。规则包仓库的发布方式不变。

本地可以先看打包结果：

```powershell
python3 scripts/pack_v5_resolver.py --stdout
```

## 怎么诊断

在仓库根目录运行：

```powershell
dart run tool/catalog_probe.dart
```

默认探测两部示例剧的目录和第一集档位。输出可以粘贴，里面没有身份、链接和密钥。开头一行说明本次用的是内置常量还是远程常量；远程副本无效或并不比内置更新时，会写明原因并继续用内置文件。随后每一部剧有目录是否成功、分集数、播放档位数，以及带“签名常量”“目录路径”“预加载”“目录”“设备注册”“播放”的跟踪。

每日播放健康检查在 `.github/workflows/playback-healthcheck.yml`。它每天 09:00（Asia/Shanghai）用 `main` 上的代码跑 `dart run tool/playback_healthcheck.dart`：先读热播榜，再取完整分集、解析带密钥的播放地址，最后下载一段媒体并用 ffmpeg/ffprobe 解出视频帧。失败时日志会写明阶段是热播榜、分集目录、取流解析还是播放解码。`--playback-acceptance` 仍是带窗口的本机验收，不作为这条无头检查。

发行包里的失败会进“设置 → 开发者日志”。关注这几类：

- `签名常量`：远程文档有没有被接受。
- `分集` / `取流`：内置 v5 失败后的回退。
- `API 包`：规则包下载或校验失败，当前规则保持不变。

安装包若没有打进 `assets/protocol/v5/`，日志和错误会写“内置 v5 签名资源没有打进程序”。这时工作目录里的源码文件不会被安装包使用。

## 许可

程序源码按 GPL-3.0-only 发布。`assets/protocol/v5/playback-v5-sign.js`、`playback-v5-carrier.js` 和 `playback-v5-constants.json` 来自 GPL-3.0-only 的 [aston314/hongguo-tv](https://github.com/aston314/hongguo-tv)，出处和本地改动写在 [第三方声明](../THIRD_PARTY_NOTICES.md)。Dart 签名器是这些模块的移植。在线更新只发布常量 JSON，不发布、不执行远程脚本。

未随上游许可证一起提供的参考实现不会整份拷进本仓库。软件许可证不授予视频内容的使用权；只处理你有权使用的内容。本程序不是红果官方客户端。
