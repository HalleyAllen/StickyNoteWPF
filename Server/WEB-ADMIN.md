# 网页管理后台部署与使用

网页入口为 `https://你的域名/account.html`（根路径 `/` 会跳转）。无需额外前端构建或外部 CDN；静态资源随服务发布。管理员与普通用户使用同一登录页，网页不需要填写服务器连接密钥。

## 一键本地测试

安装 .NET 10 SDK 和 PowerShell 7 后，在仓库根目录执行：

```powershell
pwsh -File Server/start-local-test.ps1
```

脚本自动构建服务器、生成独立测试密钥和随机管理员密码、初始化测试管理员，然后在前台启动服务。访问终端显示的 `http://127.0.0.1:5080/account.html`，使用终端显示的账号与初始密码登录；按 Ctrl+C 停止。

测试数据和明文测试凭据位于 `Server/data/local-test/default/`（已被 Git 忽略），不会采用正式服务的数据目录或连接密钥。重复运行会保留账号和快照，不会重置密码；网页改密后请用新密码。Windows 客户端也可填写终端显示的服务器地址，连接密钥从该目录的 `local-settings.json` 中读取。脚本仅绑定回环地址，退出时恢复当前进程原有的相关环境变量；不能用于正式部署。

```powershell
# 改用其他端口；指定实例名可创建互相独立的测试环境。
pwsh -File Server/start-local-test.ps1 -Port 5081 -InstanceName demo
# 已构建时跳过构建。
pwsh -File Server/start-local-test.ps1 -NoBuild
# 自动检查启动、网页、登录、账号列表与退出，然后停止测试服务。
pwsh -File Server/start-local-test.ps1 -SmokeTest -InstanceName smoke -Port 5082
```

冒烟模式使用保存的初始密码；若已在网页修改密码，请换一个新的 `-InstanceName` 进行自动检查。启动失败时可查看对应实例目录的 `smoke-stdout.log` 和 `smoke-stderr.log`。此脚本用于本地启动与基本检查，完整回归仍使用文末的验证命令。

## 首次初始化（只执行一次）

先配置与正式服务相同的 `Sync__ServerKey` 和 `Sync__DataDirectory`。初始化会自动迁移旧数据库；请先停服备份完整数据目录。所有旧账号保持普通用户，已有客户端 token 和快照继续有效。初始化只创建一个新管理员，不会提升或覆盖现有同名用户；已有管理员时拒绝再次初始化。

本机 PowerShell（在仓库根目录，延续上文密钥和数据目录设置）：

```powershell
$env:Sync__AdminUsername = 'operator'
$secret = Read-Host '首次管理员密码（10–128 位）' -AsSecureString
$env:Sync__AdminPassword = [System.Net.NetworkCredential]::new('', $secret).Password
try {
    dotnet run --project Server/StickyNote.Sync.Server.csproj -- --initialize-admin
    if ($LASTEXITCODE -ne 0) { throw '管理员初始化失败，请查看错误。' }
} finally {
    Remove-Item Env:Sync__AdminPassword -ErrorAction SilentlyContinue
    Remove-Variable secret -ErrorAction SilentlyContinue
}
# 仅本机 HTTP 开发时设置；线上保持默认 true。
$env:Sync__WebCookieSecure = 'false'
$env:ASPNETCORE_URLS = 'http://127.0.0.1:5080'
dotnet run --project Server/StickyNote.Sync.Server.csproj
```

然后访问 `http://127.0.0.1:5080/account.html`。请妥善保管管理员密码；没有邮箱找回密码功能。

Docker（在 `Server` 目录，先完成 `.env` 服务器密钥配置）：

```sh
docker compose build
# 交互读取密码，不写进命令参数或 .env；请使用 Bash。
read -rsp 'Initial administrator password: ' Sync__AdminPassword; echo
export Sync__AdminPassword
docker compose run --rm -e Sync__AdminUsername=operator -e Sync__AdminPassword sync --initialize-admin
unset Sync__AdminPassword
docker compose up -d
```

初始化和正式服务必须使用同一个命名卷。容器启动命令只负责启动，不会读取管理员密码进行自动提升。初始化成功后再通过 HTTPS 域名登录。容器环境变量可被宿主机管理员查看，初始化容器会在退出后删除；不要把密码长期保存在 Compose 或 `.env`。

## 权限与操作

- 普通账号：查看自己的同步版本、最近上传时间、JSON 快照字节数与有效会话；修改自己的密码；撤销指定会话或其他全部会话。注册仍通过 Windows 客户端并受 `Sync__AllowRegistration` 控制。
- 管理员：搜索账号（最多显示 200 条，超过时缩小范围）；查看同步概况和有效会话；禁用/启用、重置密码、撤销会话、删除普通账号。删除必须输入大小写完全一致的用户名，并级联删除账号、会话和快照。服务器不会删除客户端的离线数据。
- 管理员账号不能从网页禁用或删除。没有网页角色提升入口。修改管理员密码使用“我的账号”。
- 禁用、重置密码和自助改密都会撤销全部网页与客户端会话；启用不会恢复旧 token。改密后需重新登录。禁用账号须先启用才能重置密码。
- 会话只显示类型、创建时间、到期时间和“当前会话”标记；不展示或记录原始 token，也不臆测设备名称/IP/最后活动时间。旧会话创建时间和旧快照更新时间显示未知；第一次新上传后记录更新时间。用量指 UTF-8 JSON 字节数，不是磁盘总占用。
- 快照继续使用现有整份覆盖和版本冲突协议；管理页不提供内容编辑、历史版本恢复或自动同步。

## 认证与反向代理

`/api` 保持共享密钥 + 客户端 Bearer token 协议；`/web` 使用独立的 8 小时网页会话（HttpOnly、SameSite=Strict、默认 Secure），数据库仅存 token 摘要。两类会话不可互换。每次请求查验账号状态与会话，不靠共享服务器密钥授予管理员权限。已经进入处理过程的请求可能在撤销同时完成，撤销对后续认证请求生效。

所有 `/web` 写入操作（包括登录、退出）校验 ASP.NET Core 防伪 cookie + `X-CSRF-Token`，不开放跨域访问；响应不缓存，页面使用仅限本站资源的 CSP 并禁止嵌入框架。密码、连接密钥和 token 不放进 URL。不要在代理层启用请求体、Cookie 或 Authorization 头的日志采集。

生产环境必须用 HTTPS。`Sync__WebCookieSecure` 默认为 `true`，Caddy/Nginx 在外层终止 HTTPS、内部 HTTP 转发时仍保持 `true`，无需依赖外部转发头设置 Cookie。直接通过 HTTP 打开默认生产配置不能登录。`false` 仅用于回环地址开发，勿用于公网明文服务。建议将整个服务部署在独立域名根路径；代理配置不要剥离 `/web`、静态资源或 `/api` 路径。

网页登录、改密与管理员重置密码共用每个直连来源 IP 每分钟 20 次限流，客户端认证仍为每分钟 10 次。默认不信任转发头，代理后按代理 IP 计数；较大部署需在可信入口加真实来源限流并评估额度。

防伪数据保护密钥保存在数据目录 `keys/`，应与数据库一起持久化备份，仅允许运行服务的账号读取（默认未额外加密静态密钥）。继续使用单实例 SQLite 部署。还原备份会还原当时有效的会话，必要时在管理页撤销它们。升级前停服备份整个卷；不要删除卷。迁移新增列和索引，不能直接把迁移后的数据库交给旧版写入。

## 验证命令

```sh
dotnet build StickyNoteWPF.slnx -m:1
dotnet run --project Tests/StickyNote.Sync.Tests.csproj --no-build
dotnet test Tests/StickyNoteWPF.Tests.csproj --no-build
```

集成检查使用独立临时目录和本机端口，覆盖旧表结构迁移、重复初始化保护、权限隔离、防伪校验、禁用/启用、改密、会话撤销和级联删除；原有同步与免账号局域网回归继续运行。测试不会修改日常服务器数据。

防伪实现参考：[ASP.NET Core 防伪请求保护](https://learn.microsoft.com/aspnet/core/security/anti-request-forgery?view=aspnetcore-10.0)。
