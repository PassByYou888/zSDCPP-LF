# zSDCPP-LF - build both service variants (CPU + GPU) and the Pascal tools
# Usage (from the repository root; VS2022 + CMake 3.24+, optional CUDA toolkit, Lazarus/FPC):
#   powershell -ExecutionPolicy Bypass -File scripts\build.ps1             # build + stage deploy
#   powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What cpu   # only CPU variant
#   powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What pascal
#
# Tool and SDK locations are taken from parameters or environment variables; no
# machine-specific absolute path is hard-coded:
#   ZSDCPP_FPC, ZSDCPP_LAZBUILD, ZSDCPP_CMAKE, ZSDCPP_CUDA_BIN,
#   ZSDCPP_SD_RUNTIME    (folder with stable-diffusion.dll + ggml*.dll),
#   ZSDCPP_LINGOFUSE_BIN (folder with LingoFuse64.dll + z_ipc_64.dll + mimalloc*.dll)
param(
  [ValidateSet('all', 'cpu', 'gpu', 'pascal')]
  [string]$What = 'all',
  [string]$Config = 'Release',
  [string]$CudaBin = $env:ZSDCPP_CUDA_BIN,
  [string]$Fpc = $env:ZSDCPP_FPC,
  [string]$LazBuild = $env:ZSDCPP_LAZBUILD,
  [string]$Cmake = $env:ZSDCPP_CMAKE,
  [string]$SdRuntime = $env:ZSDCPP_SD_RUNTIME,
  [string]$LingoFuseBin = $env:ZSDCPP_LINGOFUSE_BIN
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

function Find-CommandPath([string]$Name) {
  $c = Get-Command $Name -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($null -ne $c -and -not [string]::IsNullOrWhiteSpace($c.Source)) { return $c.Source }
  return ''
}

if ([string]::IsNullOrWhiteSpace($LazBuild)) {
  $LazBuild = Find-CommandPath 'lazbuild.exe'
  if ([string]::IsNullOrWhiteSpace($LazBuild) -and -not [string]::IsNullOrWhiteSpace($env:LAZARUS_DIR)) {
    $LazBuild = Join-Path $env:LAZARUS_DIR 'lazbuild.exe'
  }
}
if ([string]::IsNullOrWhiteSpace($Fpc)) {
  $Fpc = Find-CommandPath 'fpc.exe'
  if ([string]::IsNullOrWhiteSpace($Fpc) -and -not [string]::IsNullOrWhiteSpace($LazBuild)) {
    $lazRoot = Split-Path -Parent $LazBuild
    $found = Get-ChildItem (Join-Path $lazRoot 'fpc') -Recurse -Filter 'fpc.exe' -ErrorAction SilentlyContinue |
      Where-Object { $_.FullName -match 'x86_64-win64' } | Select-Object -First 1
    if ($null -ne $found) { $Fpc = $found.FullName }
  }
}
if ([string]::IsNullOrWhiteSpace($Cmake)) {
  $Cmake = Find-CommandPath 'cmake.exe'
  if ([string]::IsNullOrWhiteSpace($Cmake) -and -not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) {
    $guess = Join-Path $env:ProgramFiles 'CMake\bin\cmake.exe'
    if (Test-Path -LiteralPath $guess) { $Cmake = $guess }
  }
}
if ([string]::IsNullOrWhiteSpace($CudaBin) -and -not [string]::IsNullOrWhiteSpace($env:CUDA_PATH)) {
  $CudaBin = Join-Path $env:CUDA_PATH 'bin'
}

function Build-Cpp([string]$variant) {
  if ([string]::IsNullOrWhiteSpace($Cmake)) { throw 'cmake not found: pass -Cmake or set ZSDCPP_CMAKE' }
  $dir = Join-Path $root "build-$variant"
  if (-not (Test-Path $dir)) {
    if ([string]::IsNullOrWhiteSpace($SdRuntime)) {
      throw 'SD runtime folder not set: pass -SdRuntime or set ZSDCPP_SD_RUNTIME (must contain stable-diffusion.dll and ggml*.dll)'
    }
    $cfgArgs = @('-S', $root, '-B', $dir, '-G', 'Visual Studio 17 2022', '-A', 'x64',
                 "-DZSDCPP_BACKEND=$variant", "-DSD_RUNTIME_DIR=$SdRuntime")
    if (-not [string]::IsNullOrWhiteSpace($LingoFuseBin)) { $cfgArgs += "-DLINGOFUSE_BIN_DIR=$LingoFuseBin" }
    if ($variant -eq 'gpu' -and -not [string]::IsNullOrWhiteSpace($CudaBin)) { $cfgArgs += "-DCUDA_BIN_DIR=$CudaBin" }
    & $Cmake @cfgArgs
    if ($LASTEXITCODE -ne 0) { throw "cmake configure failed for $variant" }
  }
  & $Cmake --build $dir --config $Config
  if ($LASTEXITCODE -ne 0) { throw "cmake build failed for $variant" }
  $src = Join-Path $dir "$Config\zsd_lf_service.exe"
  $dstDir = Join-Path $root "deploy\$variant"
  New-Item -ItemType Directory -Force -Path $dstDir | Out-Null
  Copy-Item $src (Join-Path $dstDir 'zsd_lf_service.exe') -Force
  Write-Host "[build] $variant staged -> deploy\$variant\zsd_lf_service.exe"
}

function Build-Pascal {
  if ([string]::IsNullOrWhiteSpace($Fpc) -or -not (Test-Path $Fpc)) {
    throw 'fpc not found: pass -Fpc or set ZSDCPP_FPC'
  }
  New-Item -ItemType Directory -Force -Path (Join-Path $root 'deploy\dcu_cli') | Out-Null
  & $Fpc -Mdelphi -O2 -B "-Fu$root\clients\pascal" "-FU$root\deploy\dcu_cli" "-o$root\deploy\zsd.exe" "$root\clients\pascal\cli\zsd_cli.pas"
  if ($LASTEXITCODE -ne 0) { throw 'CLI build failed' }

  $studioDir = Join-Path $root 'demos\zSDStudio2'
  $windres = Join-Path (Split-Path -Parent $Fpc) 'windres.exe'
  if ((Test-Path $windres) -and (Test-Path (Join-Path $studioDir 'zSDStudio.manifest.rc'))) {
    & $windres -i (Join-Path $studioDir 'zSDStudio.manifest.rc') -o (Join-Path $studioDir 'zSDStudio_manifest.res')
  }
  if (-not [string]::IsNullOrWhiteSpace($LazBuild) -and (Test-Path $LazBuild)) {
    foreach ($proj in 'demos\zSDStudio2\zSDStudio.lpi', 'demos\zSDMCP\zsd_mcp.lpi') {
      & $LazBuild --build-all (Join-Path $root $proj)
      if ($LASTEXITCODE -ne 0) { throw "Pascal build failed: $proj" }
    }
  } else {
    Write-Warning 'lazbuild not found: pass -LazBuild or set ZSDCPP_LAZBUILD; skipped GUI and MCP gateway'
  }

  if (-not [string]::IsNullOrWhiteSpace($LingoFuseBin) -and (Test-Path $LingoFuseBin)) {
    foreach ($d in 'LingoFuse64.dll', 'z_ipc_64.dll', 'mimalloc64.dll', 'mimalloc-redirect.dll') {
      $srcDll = Join-Path $LingoFuseBin $d
      if (Test-Path $srcDll) { Copy-Item $srcDll (Join-Path $root 'deploy') -Force }
    }
  } else {
    Write-Warning 'LingoFuse runtime folder not set (ZSDCPP_LINGOFUSE_BIN); deploy DLLs were not refreshed'
  }
  New-Item -ItemType Directory -Force -Path (Join-Path $root 'deploy\scripts'), (Join-Path $root 'deploy\model_packages') | Out-Null
  Copy-Item (Join-Path $root 'scripts\download_models.py') (Join-Path $root 'deploy\download_models.py') -Force
  Copy-Item (Join-Path $root 'scripts\download_models.py') (Join-Path $root 'deploy\scripts\download_models.py') -Force
  Copy-Item (Join-Path $root 'scripts\model_files.json') (Join-Path $root 'deploy\scripts\model_files.json') -Force
  Copy-Item (Join-Path $root 'model_packages\*.json') (Join-Path $root 'deploy\model_packages') -Force
  Write-Host '[build] Pascal tools -> deploy\zsd.exe, deploy\zSDStudio.exe, deploy\zsd_mcp.exe'
}

if ($What -eq 'all' -or $What -eq 'cpu') { Build-Cpp 'cpu' }
if ($What -eq 'all' -or $What -eq 'gpu') { Build-Cpp 'gpu' }
if ($What -eq 'all' -or $What -eq 'pascal') { Build-Pascal }
Write-Host '[build] done'