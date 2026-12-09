# SDI 启动交换与会话交付

2026-11-19 使用本程序独立注册并持久化的身份、743 来源 profile 和独立 Dart 实现，完成一次真实 `POST /sdi/get_token`：HTTP 200，**内部状态 202，票据长度 25**。

请求没有 Cookie；显式安全头只有 `lc: 101`，另有实际正文的 MD5 stub、时间和已确认 SDK 常规头。没有导入手机或历史抓包身份、Cookie、票据。此次结果只证明该次 SDK 启动交换成功，不证明视频模型或 Windows 出帧已通过；没有为把状态变成 200 再发请求。

## 当前实现与证据

- `SdiType2Codec` 完成 AES-CBC/PKCS#7、内层 XTEA-CBC 和长度前缀 zlib。XTEA 轮数为 `32 + 8 * (nonceLE % 5)`，并非固定 48。许可的 `common_key` 作为调用者提供的已校验材料，不内置到源码。
- 独立编码→官方原生解码 60/60；实际 Dart→官方原生解码 12/12。普通测试只使用合成材料，历史 SDI 票据只曾在内存做解析对照。
- `SdiRequestPayload` 覆盖已确认 profile/版本/本机注册字段，其余保留官方构造器的未采集值。重复字段 89、107、108、118、123 各含一个 sentinel，**不是空数组**。修正后，合成 profile 的完整 protobuf 与官方构造器/packer 字节摘要一致。
- `SdkExchange` 使用固定 SDK HTTPS 端点、有界响应和超时，不自动更换身份或降级签名策略；只将内部 200/202 且非空票据视为成功。

## 会话接口

`SdiSessionCoordinator(exchange: ..., sdkMaterialVersion: ...)` 默认使用系统安全存储。调用：

```dart
final prepared = await coordinator.prepare(
  deviceId: installation.visitor.deviceId,
  installId: installation.visitor.installId,
  cdid: installation.cdid,
);
```

返回的 `PreparedSdiSession` 提供当前 `ticket`、`statusCode`、`installationBinding` 和本次 `verifiedAt`。它不推导或冒充 Medusa 的安装快照 ID。

绑定包含 DID、IID、CDID、许可 ID、完整 profile 以及调用者明确提供的 SDK 材料版本。没有已确认的 TTL，因此每次 `prepare` 都重新交换；并发的同一绑定共享一次交换。重启加载的票据只作为 `previousTicket`，不会凭持久化直接认定有效。刷新失败不覆盖原记录，也不返回旧票据作为成功结果。

官方原生接受条件为 `(code | 2) == 202` 且票据非空；200 与 202 均保存当前票据后返回，202 有额外的记录分支。未发现必须先再取得 200 才能使用票据的流程，因此可使用 202 的票据进入实际播放验证；具体视频是否可播放仍须实测。

## 可复现验证

- 会话适配、已有会话管理和 exchange 合计 16 项相关测试通过，静态检查通过。
- `test/live_v5_sdi_test.dart` 默认跳过。显式设置 `HONGGUO_V5_SDI_LIVE=1`，并提供 `HONGGUO_V5_LIVE_INSTALLATION` 和 `HONGGUO_V5_MATERIAL_CACHE` 后，执行一次真实交换。安装 JSON 必须属于本程序；材料缓存必须已经验证，测试不另行下载。
- 联网测试只报告内部状态和票据长度，票据仅保存在该测试进程的内存中，不写仓库。此 gated 测试在本次适配收尾中未再次联网运行；上述真实 202 来自此前同日的单次最小探针。
- 安全存储恢复、并发共享、身份/材料切换隔离和刷新失败行为通过模拟测试；Windows 安装包的系统存储及播放验收由整体接入继续验证。
