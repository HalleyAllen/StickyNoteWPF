# StickyNote · HarmonyOS

ArkTS / ArkUI 手机客户端。工程 SDK 配置沿用创建项目时的 `26.0.1`，最低兼容版本为 `26.0.0`。

## 当前功能

界面已应用「纸感卡片」方案：卡片圆角 8vp、未配置主题时默认深色（保留已有选择），便签支持双列卡片 / 列表切换，清单显示完成进度，设置按组展示，服务器同步在独立详情页打开。编辑页的归档、删除与子任务等次要操作放入明确可点的更多菜单，保留原有确认和错误处理。

- 便签新建、编辑、显式保存、删除及标题/正文搜索。
- 底部固定「便签 / 清单 / 归档 / 设置」导航，编辑页通过独立路由打开。
- 清单新建、编辑、任务勾选、16 层子任务、子树删除、完成进度、搜索与完成项筛选。
- 一周模板将已有任务归入今天；分组 ID 持久保存，每张清单只应用一次。
- 便签和清单统一归档浏览与恢复，归档清单展示全部完成项而不改写原偏好。
- 归档、只读查看和恢复；锁定便签只读。
- 返回前确认未保存修改；写盘失败保留草稿并允许重试。
- 设置支持跟随系统、浅色、深色，选择持久保存；列表按可见区域创建内容。
- 原生 RDB 持久化；读取错误显示重试入口，不当作空数据覆盖。

设置页已接入服务器注册、登录、退出及手动同步，支持首次关联选择、单端自动判定、双端冲突选择、版本保护和覆盖前持久备份。尚未实现逐张外观设置和局域网直连。未保存的草稿目前仅保存在页面内存中，应用被系统终止后不保证恢复。

## 分层与依赖

```text
entry                  应用初始化与 Navigation 容器
common/ui              共享组件、深浅色语义资源
common/util            日志与错误工具
core/model             完整快照模型、校验与旧字段兼容
core/data              Repository、RDB 存储适配器
core/navigation        路由名与参数
core/sync              HTTPS 客户端、账号会话、同步决策与摘要
feature/notes          View、ViewModel、便签及归档交互
feature/tasks          清单、嵌套任务、模板及归档交互
feature/settings       主题选择与本地设置
```

各目录是实际 HAR 模块，通过 `Index.ets` 导出。`entry/bootstrap/AppServices.ets` 创建并注入共享 Repository。页面不直接访问数据库，也不获取全局 Ability Context。

状态采用 `@ComponentV2`、`@ObservedV2`、`@Trace`。ViewModel 管理页面状态，Repository 执行业务操作，SnapshotStore 提供存储实现。界面层使用独立草稿和只读 DTO；列表通过替换集合刷新。

依赖方向为 `entry → feature → core`，`core/data → core/model`，`core/sync → core/model`。通用 UI 和工具层不依赖业务功能。便签与清单共用同一个 Repository 实例和串行保存队列，防止两种内容互相覆盖。主题通过独立 Preferences 保存，不参与同步快照。

## 存储与协议边界

应用沙箱的 `stickynote.db` 中，`snapshot` 表保存一份包含 `notes` 和 `taskLists` 的完整 JSON 快照，`schema_version` 为 1。单条 SQL 更新会同时把旧内容移入 `previous_payload`；当前没有备份恢复界面，也没有自动用空数据修复损坏内容。

Repository 串行执行修改，在写盘成功后更新内存快照；读出的数据为副本，调用方修改不会直接污染已保存内容。保存便签时保留完整任务树、归档、样式和一周模板元数据。

字段按 [设备同步协议](../Docs/设备同步协议.md) 使用 camelCase，ID 为 GUID 字符串，日期为 ISO 8601。服务器同步对接现有 `/api/auth/*` 与 `/api/sync`，请求上限 2 MiB，禁用重定向，不绕过系统 HTTPS 证书校验；仅本机回环允许 HTTP。摘要由客户端用于与自己的同步基线比较，不要求复现 .NET JSON 的字节顺序。

入口为「设置 → 服务器同步」。填写 HTTPS 地址、服务器连接密钥、账号和密码；登录本身不上传数据，再点击「立即同步」。同步期间暂停应用内导航与编辑，仓库仍以本机修订号防止并发替换。账号 Token、连接密钥和同步基线仅在当前进程内保留，重启需重新登录，首次关联已有数据时可能再次要求选择整份数据。账号密码在登录请求结束后清空，不写入 Preferences 或数据库。

每次下载替换前，原内容会写入同一数据库的独立 `sync_backup` 表（时间和完整 JSON），后续普通保存不会轮转掉此备份；备份或保存失败不切换内存。当前没有备份恢复界面。局域网配对/TLS 指纹直连还未实现，当前不能粘贴 `sn1:` 配对码连接 Windows。

## 构建与检查

在 DevEco Studio 中打开本目录并同步 OHPM 依赖。运行设备前，在 IDE 中配置自己的签名；仓库不包含证书，也不引用尚未定义的签名配置。

Windows PowerShell 可运行：

```powershell
# ohpm 已在 PATH 中时自动定位 DevEco Studio；也可显式指定安装目录
.\scripts\check.ps1 -DevEcoHome 'D:\path\to\DevEco Studio'

# 只执行核心检查
.\scripts\check.ps1 -DevEcoHome 'D:\path\to\DevEco Studio' -CoreOnly
```

脚本使用 DevEco 自带 Node、JDK 和 SDK，执行 25 项核心检查后构建未签名 HAP，环境变量仅在当前进程临时修改。核心检查通过 SDK TypeScript 编译器执行生产 ETS，覆盖并发保存、失败重试、数据隔离、归档恢复、损坏数据、草稿保护，以及 SQLite 实际执行的快照写入和回滚。同步检查另外启动独立回环 HTTP 协议测试服务，需要本机网络权限；不连接真实服务器，不访问用户便签。当前主机只有 .NET 6，尚未与仓库的 .NET 10 服务端实际联调，也未验证鸿蒙真机 HTTP/TLS。

主机检查替代了平台适配器与响应式装饰器，不验证 ArkUI 渲染、设备生命周期或鸿蒙原生 RDB 行为。设备验收应包含：新建保存后重启、编辑返回确认、删除取消、归档恢复、搜索、深浅色、小屏/横屏、大字号，以及软键盘弹出时表单滚动。

参考实现：[CoolMallArkTS](https://github.com/Joker-x-dev/CoolMallArkTS)、[DungeonTask](https://github.com/HalleyAllen/DungeonTask)、[keep_accounts](https://github.com/HalleyAllen/keep_accounts)。平台依据：[V2 状态管理](https://developer.huawei.com/consumer/en/doc/HarmonyOS-Guides/arkts-state-management-overview/)、[RDB 持久化](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/data-persistence-by-rdb-store/)。
