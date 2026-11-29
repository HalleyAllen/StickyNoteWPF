param([string]$DevEcoHome, [switch]$CoreOnly)
$ErrorActionPreference = 'Stop'
if (-not $DevEcoHome) {
    $ohpmCommand = Get-Command ohpm -ErrorAction SilentlyContinue
    if ($ohpmCommand) {
        $DevEcoHome = Split-Path (Split-Path (Split-Path (Split-Path $ohpmCommand.Source -Parent) -Parent) -Parent) -Parent
    }
}
if (-not $DevEcoHome -or -not (Test-Path -LiteralPath (Join-Path $DevEcoHome 'tools/node/node.exe'))) {
    throw 'Provide -DevEcoHome with your DevEco Studio installation directory.'
}
$projectRoot = Split-Path $PSScriptRoot -Parent
$nodePath = Join-Path $DevEcoHome 'tools/node/node.exe'
$compilerPath = Join-Path $DevEcoHome 'sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'
& $nodePath (Join-Path $PSScriptRoot 'test-core.cjs') $compilerPath
if ($LASTEXITCODE -ne 0) { throw 'Core checks failed.' }
if ($CoreOnly) { return }

# Process-scoped tool paths; no user/system settings or signing files are changed.
$previousSdk = $env:DEVECO_SDK_HOME
$previousJava = $env:JAVA_HOME
$previousPath = $env:PATH
try {
    $env:DEVECO_SDK_HOME = Join-Path $DevEcoHome 'sdk'
    $env:JAVA_HOME = Join-Path $DevEcoHome 'jbr'
    $env:PATH = "$(Join-Path $DevEcoHome 'jbr/bin');$(Join-Path $DevEcoHome 'tools/node');$previousPath"
    Push-Location $projectRoot
    try {
        & (Join-Path $DevEcoHome 'tools/ohpm/bin/ohpm.bat') install --all
        if ($LASTEXITCODE -ne 0) { throw 'OHPM install failed.' }
        & (Join-Path $DevEcoHome 'tools/hvigor/bin/hvigorw.bat') --mode module -p product=default -p module=entry@default assembleHap --no-daemon
        if ($LASTEXITCODE -ne 0) { throw 'HarmonyOS build failed.' }
    } finally { Pop-Location }
} finally {
    $env:DEVECO_SDK_HOME = $previousSdk
    $env:JAVA_HOME = $previousJava
    $env:PATH = $previousPath
}
