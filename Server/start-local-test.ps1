#requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateRange(1024, 65535)]
    [int]$Port = 5080,
    [ValidatePattern('^[a-zA-Z0-9_-]{1,40}$')]
    [string]$InstanceName = 'default',
    [switch]$NoBuild,
    [switch]$SmokeTest
)

$ErrorActionPreference = 'Stop'
$serverDirectory = $PSScriptRoot
$project = Join-Path $serverDirectory 'StickyNote.Sync.Server.csproj'
$dll = Join-Path $serverDirectory 'bin/Debug/net10.0/StickyNote.Sync.Server.dll'
# 独立测试实例，不采用调用者的正式数据库、密钥或管理员配置。
$instanceDirectory = Join-Path $serverDirectory "data/local-test/$InstanceName"
$settingsPath = Join-Path $instanceDirectory 'local-settings.json'
$url = "http://127.0.0.1:$Port"
$names = @('Sync__ServerKey', 'Sync__DataDirectory', 'Sync__WebCookieSecure',
    'Sync__AllowRegistration', 'Sync__AdminUsername', 'Sync__AdminPassword',
    'ASPNETCORE_URLS', 'ASPNETCORE_ENVIRONMENT', 'Logging__LogLevel__Default')
$previous = @{}
foreach ($name in $names) { $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
$serverProcess = $null

try {
    if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { throw '请先安装 .NET 10 SDK。' }
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
    try { $listener.Start() }
    catch { throw "本机端口 $Port 已被占用或不可用，请通过 -Port 指定其他端口。" }
    finally { $listener.Stop() }

    if (-not $NoBuild) {
        & dotnet build $project --configuration Debug --nologo
        if ($LASTEXITCODE -ne 0) { throw '服务器构建失败。' }
    }
    if (-not (Test-Path -LiteralPath $dll)) { throw '没有找到服务器构建产物，请移除 -NoBuild 后重试。' }

    New-Item -ItemType Directory -Path $instanceDirectory -Force | Out-Null
    if (Test-Path -LiteralPath $settingsPath) {
        $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
        if ($settings.serverKey.Length -lt 32 -or $settings.adminUsername -ne 'localadmin' -or
            $settings.initialPassword.Length -lt 10) { throw "测试配置无效：$settingsPath" }
    } else {
        if (Test-Path -LiteralPath (Join-Path $instanceDirectory 'sync.db')) {
            throw '测试数据库存在但配置缺失，请使用新的 -InstanceName，避免覆盖已有数据。'
        }
        $settings = [pscustomobject]@{
            serverKey = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
            adminUsername = 'localadmin'
            initialPassword = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(16))
            initialized = $false
        }
        $settings | ConvertTo-Json | Set-Content -LiteralPath $settingsPath -Encoding utf8
    }

    $env:Sync__ServerKey = $settings.serverKey
    $env:Sync__DataDirectory = $instanceDirectory
    $env:Sync__WebCookieSecure = 'false'
    $env:Sync__AllowRegistration = 'true'
    $env:ASPNETCORE_URLS = $url
    $env:ASPNETCORE_ENVIRONMENT = 'Production'
    $env:Logging__LogLevel__Default = 'Warning'
    if (-not $settings.initialized) {
        $env:Sync__AdminUsername = $settings.adminUsername
        $env:Sync__AdminPassword = $settings.initialPassword
        try {
            & dotnet $dll --contentRoot $serverDirectory --initialize-admin
            if ($LASTEXITCODE -ne 0) { throw '初始化失败。若上次初始化后中断，请使用新的 -InstanceName。' }
            $settings.initialized = $true
            $settings | ConvertTo-Json | Set-Content -LiteralPath $settingsPath -Encoding utf8
        } finally {
            [Environment]::SetEnvironmentVariable('Sync__AdminUsername', $null, 'Process')
            [Environment]::SetEnvironmentVariable('Sync__AdminPassword', $null, 'Process')
        }
    }
    # 即使调用者已有管理员环境变量，也不传给长期运行的测试服务。
    $env:Sync__AdminUsername = $null
    $env:Sync__AdminPassword = $null
    Write-Host "网页入口：$url/account.html"
    Write-Host "测试管理员：$($settings.adminUsername)"
    Write-Host "初始密码：$($settings.initialPassword)"
    Write-Host "测试配置与连接密钥：$settingsPath"
    Write-Host '仅监听本机；测试凭据以明文保存，不能用于正式部署。改密后以新密码登录。'

    if (-not $SmokeTest) {
        Write-Host '按 Ctrl+C 停止；下次运行会保留此实例的账号和数据。'
        & dotnet $dll --contentRoot $serverDirectory
        if ($LASTEXITCODE -ne 0) { throw "服务器退出，退出码：$LASTEXITCODE" }
    } else {
        $stdout = Join-Path $instanceDirectory 'smoke-stdout.log'
        $stderr = Join-Path $instanceDirectory 'smoke-stderr.log'
        $serverProcess = Start-Process -FilePath (Get-Command dotnet).Source `
            -ArgumentList @('"' + $dll + '"', '--contentRoot', '"' + $serverDirectory + '"') `
            -WorkingDirectory $serverDirectory -WindowStyle Hidden -PassThru `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        $ready = $false
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            if ($serverProcess.HasExited) { throw "测试服务启动失败，请查看 $stderr 与 $stdout" }
            try {
                $health = Invoke-RestMethod "$url/health" -TimeoutSec 1
                if ($health.status -eq 'ok') { $ready = $true; break }
            } catch { Start-Sleep -Milliseconds 200 }
        }
        if (-not $ready) { throw "服务未就绪，请查看 $stderr 与 $stdout" }
        $page = Invoke-WebRequest "$url/account.html"
        if (-not $page.Content.Contains('账号工作台')) { throw '网页入口内容检查失败。' }
        $csrf = Invoke-RestMethod "$url/web/csrf" -SessionVariable browserSession
        $headers = @{ 'X-CSRF-Token' = $csrf.token }
        $body = @{ username = $settings.adminUsername; password = $settings.initialPassword } | ConvertTo-Json
        $null = Invoke-RestMethod "$url/web/login" -Method Post -WebSession $browserSession `
            -Headers $headers -ContentType 'application/json' -Body $body
        $me = Invoke-RestMethod "$url/web/me" -WebSession $browserSession
        if (-not $me.isAdmin) { throw '管理员登录检查失败。' }
        $null = Invoke-RestMethod "$url/web/admin/users" -WebSession $browserSession
        $null = Invoke-RestMethod "$url/web/logout" -Method Post -WebSession $browserSession `
            -Headers $headers -ContentType 'application/json' -Body '{}'
        Write-Host '本地冒烟检查通过：健康检查、网页入口、防伪校验、管理员登录、账号列表、退出。'
    }
} finally {
    if ($serverProcess -and -not $serverProcess.HasExited) {
        Stop-Process -Id $serverProcess.Id
        $serverProcess.WaitForExit()
    }
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process') }
}
