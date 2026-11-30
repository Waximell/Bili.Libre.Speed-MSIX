#requires -Version 7.0
<#
把 msix:create 产出的包补齐壳层资源：解包、补 targetsize-32 两组图标、生成 resources.pri、
重新打包并用同一张证书签名。图标组与 resources.pri 缺一个，任务栏和开始菜单就只剩白框。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$MsixPath,
    [Parameter(Mandatory = $true)][string]$PfxPath,
    [Parameter(Mandatory = $true)][ValidateSet('x64', 'arm64')][string]$Arch,
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$LogoPath = 'windows/packaging/msix/app_icon.png'
)

$ErrorActionPreference = 'Stop'

if ($Version -notmatch '^\d+\.\d+\.\d+\.\d+$') {
    throw "MSIX 版本必须是四段数字，收到：$Version"
}

function Find-SdkTool([string]$Name) {
    $onPath = Get-Command $Name -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }

    $roots = @(
        "${env:ProgramFiles(x86)}\Windows Kits\10\bin",
        "$env:ProgramFiles\Windows Kits\10\bin"
    )
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $hit = Get-ChildItem $root -Recurse -Filter $Name -ErrorAction SilentlyContinue |
            Where-Object { $_.DirectoryName -match '\\x64$' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    throw "找不到 $Name，runner 上可能没装 Windows SDK"
}

$makeappx = Find-SdkTool 'makeappx.exe'
$makepri = Find-SdkTool 'makepri.exe'
$signtool = Find-SdkTool 'signtool.exe'

$MsixPath = (Resolve-Path -LiteralPath $MsixPath).Path
$tempRoot = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { $env:TEMP }
$work = Join-Path $tempRoot ("msix-complete-" + [guid]::NewGuid().ToString('N'))
$pkg = Join-Path $work 'pkg'

try {
    New-Item -ItemType Directory -Path $pkg -Force | Out-Null
    & $makeappx unpack /p $MsixPath /d $pkg /o | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "makeappx unpack 失败（$LASTEXITCODE），包：$MsixPath" }

    # msix:create 读 pubspec 的 version 时会把 +提交数 当成 semver 的 build metadata 丢掉，
    # 写进清单的会是 x.y.z.0，所以要在这里把四段版本号补回去。
    $manifestPath = Join-Path $pkg 'AppxManifest.xml'
    [xml]$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8
    $before = $manifest.Package.Identity.Version
    $manifest.Package.Identity.Version = $Version
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $settings.Indent = $true
    $writer = [System.Xml.XmlWriter]::Create($manifestPath, $settings)
    try {
        $manifest.Save($writer)
    } finally {
        $writer.Dispose()
    }
    Write-Output "清单版本：$before -> $Version"

    $assets = Join-Path $pkg 'Assets'
    New-Item -ItemType Directory -Path $assets -Force | Out-Null

    $targets = [ordered]@{
        'Square44x44Logo.targetsize-32.png'                   = 32
        'Square44x44Logo.targetsize-32_altform-unplated.png'  = 32
    }

    Add-Type -AssemblyName System.Drawing
    $src = [System.Drawing.Image]::FromFile((Resolve-Path -LiteralPath $LogoPath).Path)
    try {
        foreach ($name in $targets.Keys) {
            $out = Join-Path $assets $name
            if (Test-Path -LiteralPath $out) { Write-Output "已存在：$name"; continue }
            $size = $targets[$name]
            $bmp = New-Object System.Drawing.Bitmap $size, $size
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            try {
                $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                $g.DrawImage($src, 0, 0, $size, $size)
            } finally {
                $g.Dispose()
            }
            $bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
            $bmp.Dispose()
            Write-Output "已补：$name（$size x $size）"
        }
    } finally {
        $src.Dispose()
    }

    $priConfig = Join-Path $work 'priconfig.xml'
    & $makepri createconfig /cf $priConfig /dq zh-CN /o | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "makepri createconfig 失败（$LASTEXITCODE）" }

    $pri = Join-Path $work 'resources.pri'
    & $makepri new /pr $pkg /cf $priConfig /of $pri /o
    if ($LASTEXITCODE -ne 0) { throw "makepri new 失败（$LASTEXITCODE）" }
    if (-not (Test-Path -LiteralPath $pri)) { throw 'makepri 没有产出 resources.pri' }
    Copy-Item -LiteralPath $pri -Destination (Join-Path $pkg 'resources.pri') -Force
    Write-Output ("resources.pri：{0:N1} KB" -f ((Get-Item -LiteralPath $pri).Length / 1KB))

    $staged = Join-Path $work 'staged.msix'
    & $makeappx pack /d $pkg /p $staged /o | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "makeappx pack 失败（$LASTEXITCODE）" }

    & $signtool sign /fd SHA256 /f $PfxPath /p $env:MSIX_PFX_PASSWORD $staged | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "signtool 签名失败（$LASTEXITCODE）" }

    Copy-Item -LiteralPath $staged -Destination $MsixPath -Force
    Write-Output "补齐并重签完成：$MsixPath"
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
