#requires -Version 7.0
<#
把 x64 与 arm64 两个 MSIX 合成一个 .msixbundle 并签名。
bundle 只接受 Package/Identity 相同、架构不同的包，同一个提交打出来的两个包正好满足。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$SrcDir,
    [Parameter(Mandatory = $true)][string]$OutPath,
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$PfxPath
)

$ErrorActionPreference = 'Stop'

if ($Version -notmatch '^\d+\.\d+\.\d+\.\d+$') {
    throw "bundle 版本必须是四段数字，收到：$Version"
}
if (-not $env:MSIX_PFX_PASSWORD) {
    throw '没有设置 MSIX_PFX_PASSWORD'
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
$signtool = Find-SdkTool 'signtool.exe'

$packages = @(Get-ChildItem -LiteralPath $SrcDir -Recurse -Filter '*.msix' -File)
if ($packages.Count -ne 2) {
    throw "需要正好两个 MSIX，$SrcDir 下找到 $($packages.Count) 个"
}
foreach ($p in $packages) { Write-Output ("输入：" + $p.Name) }

$tempRoot = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { $env:TEMP }
$work = Join-Path $tempRoot ("msix-bundle-" + [guid]::NewGuid().ToString('N'))
$staging = Join-Path $work 'pkgs'
$staged = Join-Path $work 'staged.msixbundle'

try {
    New-Item -ItemType Directory -Path $staging -Force | Out-Null
    foreach ($p in $packages) { Copy-Item -LiteralPath $p.FullName -Destination $staging -Force }

    & $makeappx bundle /d $staging /p $staged /bv $Version /o | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "makeappx bundle 失败（$LASTEXITCODE）" }

    & $signtool sign /fd SHA256 /f $PfxPath /p $env:MSIX_PFX_PASSWORD $staged | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "signtool 签名失败（$LASTEXITCODE）" }

    $sig = Get-AuthenticodeSignature -LiteralPath $staged
    Write-Output "签名者：$($sig.SignerCertificate.Subject)"
    if (-not $sig.SignerCertificate) { throw 'bundle 没有签名' }
    if ($sig.SignerCertificate.Subject -notmatch 'CN=Waximell') {
        throw "签名者不是预期证书：$($sig.SignerCertificate.Subject)"
    }

    $outDir = Split-Path -Parent $OutPath
    if ($outDir) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
    Copy-Item -LiteralPath $staged -Destination $OutPath -Force
    Write-Output ("bundle：{0}（{1:N1} MB）" -f (Split-Path -Leaf $OutPath), ((Get-Item -LiteralPath $OutPath).Length / 1MB))
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
