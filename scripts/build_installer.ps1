# Build zSD Studio 2.1 Windows setups (CPU / Vulkan / CUDA, per-user, no admin required).
# Each setup bundles its own runtime dependencies (CPU baseline, Vulkan or CUDA) and the
# embedded Python model downloader, and contains ZERO model weights.
#
# Usage:
#   pwsh -File scripts\build_installer.ps1 -Variant all -Version 2.1.3
#   pwsh -File scripts\build_installer.ps1 -Variant vulkan
param(
    [ValidateSet('cpu', 'vulkan', 'cuda', 'all')]
    [string]$Variant = 'all',
    [string]$Version = '2.1.3',
    [string]$OutputDir = '',
    [string]$Iscc = '',
    [string]$PythonSource = $env:ZSDCPP_PYTHON_SOURCE,
    [switch]$SkipRuntimeCheck
)
$ErrorActionPreference = 'Stop'
if (-not $PythonSource) { $py = Get-Command python -ErrorAction SilentlyContinue; if ($py) { $PythonSource = Split-Path -Parent $py.Source } }
$Repo = Split-Path -Parent $PSScriptRoot
$Deploy = Join-Path $Repo 'deploy'
if (-not $OutputDir) { $OutputDir = Join-Path $Repo 'dist' }
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

function Find-Iscc {
    param([string]$Hint)
    $cands = @()
    if ($Hint) { $cands += $Hint }
    if ($env:INNO_SETUP_ISCC) { $cands += $env:INNO_SETUP_ISCC }
    $cmd = Get-Command 'ISCC.exe' -ErrorAction SilentlyContinue
    if ($cmd) { $cands += $cmd.Source }
    $cands += @(
        (Join-Path $env:ProgramFiles 'Inno Setup 7\ISCC.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 7\ISCC.exe')
    )
    foreach ($c in $cands) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return ''
}
$IsccExe = Find-Iscc -Hint $Iscc
if (-not $IsccExe) { throw 'ISCC.exe not found; pass -Iscc <path>' }

function Require-Files {
    param([string]$Dir, [string[]]$Names, [string]$Label)
    $missing = @()
    foreach ($n in $Names) {
        if (-not (Test-Path -LiteralPath (Join-Path $Dir $n))) { $missing += $n }
    }
    if ($missing.Count -gt 0) {
        throw ("{0} runtime is incomplete under {1}; missing: {2}" -f $Label, $Dir, ($missing -join ', '))
    }
}

$RequiredCommon = @(
    'zsd_lf_service.exe', 'stable-diffusion.dll', 'ggml.dll', 'ggml-base.dll',
    'ggml-cpu-x64.dll', 'ggml-cpu-sse42.dll', 'libwebp.dll', 'webm.dll',
    'LingoFuse64.dll', 'z_ipc_64.dll', 'mimalloc64.dll', 'mimalloc-redirect.dll'
)
$VariantDlls = @{
    cpu    = @()
    vulkan = @('ggml-vulkan.dll', 'vulkan-1.dll')
    cuda   = @('ggml-cuda.dll', 'cudart64_12.dll', 'cublas64_12.dll', 'cublasLt64_12.dll')
}
$VariantLabel = @{ cpu = 'CPU'; vulkan = 'Vulkan'; cuda = 'CUDA' }

# Embedded Python downloader runtime (18.9 MB, stdlib only).
$PyDir = Join-Path $Deploy 'python'
if (-not (Test-Path -LiteralPath (Join-Path $PyDir 'python.exe'))) {
    Write-Host '== 生成内嵌 Python 下载运行时 =='
    & (Join-Path $PSScriptRoot 'make_embedded_python.ps1') -Source $PythonSource -Dest $PyDir | Select-Object -Last 2
    if ($LASTEXITCODE -ne 0) { throw 'embedded python runtime build failed' }
}

$Variants = if ($Variant -eq 'all') { @('cpu', 'vulkan', 'cuda') } else { @($Variant) }
foreach ($v in $Variants) {
    $Label = $VariantLabel[$v]
    $RuntimeDir = Join-Path $Deploy $v
    if (-not $SkipRuntimeCheck) {
        Require-Files -Dir $RuntimeDir -Names ($RequiredCommon + $VariantDlls[$v]) -Label $Label
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Deploy 'zSDStudio.exe'))) { throw 'deploy\zSDStudio.exe missing; run pmmake first' }
    if (-not (Test-Path -LiteralPath (Join-Path $Deploy 'zsd.exe'))) { throw 'deploy\zsd.exe missing; run pmmake first' }
    if (-not (Test-Path -LiteralPath (Join-Path $Deploy 'zsd_mcp.exe'))) { throw 'deploy\zsd_mcp.exe missing; run pmmake first' }

    $Stage = Join-Path $OutputDir ("stage-" + $v)
    if (Test-Path -LiteralPath $Stage) { Remove-Item -LiteralPath $Stage -Recurse -Force }
    New-Item -ItemType Directory -Path $Stage -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $Stage 'scripts') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $Stage 'docs') -Force | Out-Null
    Write-Host ("== 组装 {0} 安装负载 ==" -f $Label)

    # Apps + CLI + MCP + root LingoFuse runtime DLLs.
    foreach ($f in @('zSDStudio.exe', 'zsd.exe', 'zsd_mcp.exe', 'LingoFuse64.dll', 'mimalloc64.dll', 'mimalloc-redirect.dll', 'z_ipc_64.dll')) {
        $src = Join-Path $Deploy $f
        if (-not (Test-Path -LiteralPath $src)) { throw "missing deploy file: $src" }
        Copy-Item -LiteralPath $src -Destination (Join-Path $Stage $f) -Force
    }
    # Variant runtime: single-variant folder installed flat next to the apps.
    Get-ChildItem -LiteralPath $RuntimeDir -File | ForEach-Object {
        if ($_.Extension -in @('.log', '.dmp')) { return }
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $Stage $_.Name) -Force
    }
    Set-Content -LiteralPath (Join-Path $Stage 'zsd_variant.txt') -Value $v -Encoding ASCII

    # Model catalog + downloader (no model weights anywhere in the stage).
    New-Item -ItemType Directory -Path (Join-Path $Stage 'model_packages') -Force | Out-Null
    Copy-Item -Path (Join-Path $Repo 'model_packages\*') -Destination (Join-Path $Stage 'model_packages') -Recurse -Force
    Copy-Item -LiteralPath (Join-Path $Repo 'scripts\download_models.py') -Destination (Join-Path $Stage 'scripts\download_models.py') -Force
    Copy-Item -LiteralPath (Join-Path $Repo 'scripts\model_files.json') -Destination (Join-Path $Stage 'scripts\model_files.json') -Force
    Copy-Item -LiteralPath (Join-Path $Repo 'scripts\download_models.py') -Destination (Join-Path $Stage 'download_models.py') -Force
    New-Item -ItemType Directory -Path (Join-Path $Stage 'python') -Force | Out-Null
    Get-ChildItem -LiteralPath $PyDir -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $Stage 'python') -Recurse -Force
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Stage 'python\python.exe') -PathType Leaf)) {
        throw 'embedded python runtime was not staged correctly (python\python.exe missing)'
    }

    # Assets (AI-generated wallpapers + brand icon), docs.
    Copy-Item -Path (Join-Path $Repo 'assets\*') -Destination (Join-Path $Stage 'assets') -Recurse -Force
    foreach ($f in @('README.md', 'README_EN.md', 'llms.txt', 'LICENSE')) {
        $src = Join-Path $Repo $f
        if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination (Join-Path $Stage $f) -Force }
    }
    Get-ChildItem -LiteralPath (Join-Path $Repo 'docs') -File -Filter '*.md' -ErrorAction SilentlyContinue | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $Stage 'docs') -Force
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Stage 'docs\INSTALL_WINDOWS.md'))) {
        throw 'docs\INSTALL_WINDOWS.md missing'
    }

    # Hard gate: no model weight files in any setup stage.
    $forbidden = Get-ChildItem -LiteralPath $Stage -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Extension -in @('.safetensors', '.gguf', '.ckpt', '.pt', '.pth', '.onnx', '.bin') -or
        $_.FullName -match '[\\\\/]models[\\\\/]'
    }
    if ($forbidden) {
        throw ("model weight files must not be staged: " + (($forbidden | Select-Object -First 5 -ExpandProperty FullName) -join ', '))
    }
    $stageSize = (Get-ChildItem -LiteralPath $Stage -Recurse -File | Measure-Object Length -Sum).Sum
    Write-Host ("   负载大小 {0:N1} MB" -f ($stageSize / 1MB))

    $Iss = Join-Path $Repo 'installer\zSDStudio.iss'
    & $IsccExe ("/DStageDir=" + $Stage) ("/DOutputDir=" + $OutputDir) ("/DMyAppVersion=" + $Version) ("/DVariantName=" + $Label) $Iss
    if ($LASTEXITCODE -ne 0) { throw ("ISCC failed for {0} (exit {1})" -f $Label, $LASTEXITCODE) }
    $SetupExe = Join-Path $OutputDir ("zSDStudio-Setup-{0}-{1}.exe" -f $Version, $Label)
    if (-not (Test-Path -LiteralPath $SetupExe)) { throw "expected setup not found: $SetupExe" }
    $len = (Get-Item -LiteralPath $SetupExe).Length
    $sha = (Get-FileHash -LiteralPath $SetupExe -Algorithm SHA256).Hash
    Write-Host ("安装程序已生成：{0}（{1:N1} MB）" -f $SetupExe, ($len / 1MB))
    Write-Host ("SHA-256：{0}" -f $sha)
}