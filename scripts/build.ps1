# zSDCPP-LF - build the three service variants (CPU / Vulkan / CUDA) and Pascal tools
# Usage (from the repository root; VS2022 + CMake 3.24+, optional Vulkan SDK / CUDA toolkit, Lazarus/FPC):
#   powershell -ExecutionPolicy Bypass -File scripts\build.ps1               # build CPU+Vulkan+CUDA+deploy+Pascal
#   powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What cpu     # only CPU runtime
#   powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What vulkan
#   powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What cuda
#   powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -What pascal
#
# Tool and SDK locations are taken from parameters or environment variables; no
# machine-specific absolute path is hard-coded:
#   ZSDCPP_FPC, ZSDCPP_LAZBUILD, ZSDCPP_CMAKE,
#   ZSDCPP_CUDA_BIN, ZSDCPP_VULKAN_BIN,
#   ZSDCPP_SD_RUNTIME          (CPU/CUDA runtime: stable-diffusion.dll + ggml*.dll + ggml-cuda.dll),
#   ZSDCPP_SD_VULKAN_RUNTIME   (Vulkan build runtime; falls back to ZSDCPP_SD_RUNTIME),
#   ZSDCPP_LINGOFUSE_BIN       (LingoFuse64.dll + z_ipc_64.dll + mimalloc*.dll)
param(
  [ValidateSet('all', 'cpu', 'gpu', 'cuda', 'vulkan', 'pascal')]
  [string]$What = 'all',
  [string]$Config = 'Release',
  [string]$CudaBin = $env:ZSDCPP_CUDA_BIN,
  [string]$VulkanBin = $env:ZSDCPP_VULKAN_BIN,
  [string]$Fpc = $env:ZSDCPP_FPC,
  [string]$LazBuild = $env:ZSDCPP_LAZBUILD,
  [string]$Cmake = $env:ZSDCPP_CMAKE,
  [string]$SdRuntime = $env:ZSDCPP_SD_RUNTIME,
  [string]$SdVulkanRuntime = $env:ZSDCPP_SD_VULKAN_RUNTIME,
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
  $runtime = $SdRuntime
  if ($variant -eq 'vulkan' -and -not [string]::IsNullOrWhiteSpace($SdVulkanRuntime)) { $runtime = $SdVulkanRuntime }
  if ([string]::IsNullOrWhiteSpace($runtime)) {
    throw 'SD runtime folder not set: pass -SdRuntime / -SdVulkanRuntime or set ZSDCPP_SD_RUNTIME / ZSDCPP_SD_VULKAN_RUNTIME'
  }
  $dir = Join-Path $root "build-$variant-v21"
  $cfgArgs = @('-S', $root, '-B', $dir, '-G', 'Visual Studio 17 2022', '-A', 'x64',
               "-DZSDCPP_BACKEND=$variant", "-DSD_RUNTIME_DIR=$runtime")
  if (-not [string]::IsNullOrWhiteSpace($LingoFuseBin)) { $cfgArgs += "-DLINGOFUSE_BIN_DIR=$LingoFuseBin" }
  if ($variant -eq 'cuda' -and -not [string]::IsNullOrWhiteSpace($CudaBin)) { $cfgArgs += "-DCUDA_BIN_DIR=$CudaBin" }
  if ($variant -eq 'vulkan' -and -not [string]::IsNullOrWhiteSpace($VulkanBin)) { $cfgArgs += "-DVULKAN_BIN_DIR=$VulkanBin" }
  & $Cmake @cfgArgs | Select-Object -Last 2
  if ($LASTEXITCODE -ne 0) { throw "cmake configure failed for $variant" }
  & $Cmake --build $dir --config $Config --target zsd_lf_service -- /m /nologo /verbosity:minimal | Select-Object -Last 4
  if ($LASTEXITCODE -ne 0) { throw "cmake build failed for $variant" }
  $rel = Join-Path $dir $Config
  $dstDir = Join-Path $root "deploy\$variant"
  if (Test-Path -LiteralPath $dstDir) { Remove-Item -LiteralPath $dstDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $dstDir | Out-Null
  Copy-Item (Join-Path $rel '*') $dstDir -Force
  Write-Host "[build] $variant staged -> deploy\$variant\ ($((Get-ChildItem $dstDir -File).Count) files)"
}

function Build-Pascal {
  if ([string]::IsNullOrWhiteSpace($Fpc) -or -not (Test-Path $Fpc)) {
    throw 'fpc not found: pass -Fpc or set ZSDCPP_FPC'
  }
  New-Item -ItemType Directory -Force -Path (Join-Path $root 'deploy\dcu_cli') | Out-Null
  & $Fpc -Mdelphi -O2 -B "-Fu$root\clients\pascal" "-FU$root\deploy\dcu_cli" "-o$root\deploy\zsd.exe" "$root\clients\pascal\cli\zsd_cli.pas" | Select-Object -Last 2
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
  New-Item -ItemType Directory -Force -Path (Join-Path $root 'deploy\assets') | Out-Null
  Copy-Item (Join-Path $root 'assets\*') (Join-Path $root 'deploy\assets') -Recurse -Force
  Write-Host '[build] Pascal tools -> deploy\zsd.exe, deploy\zSDStudio.exe, deploy\zsd_mcp.exe'
}

if ($What -in @('all', 'cpu')) { Build-Cpp 'cpu' }
if ($What -in @('all', 'vulkan')) { Build-Cpp 'vulkan' }
if ($What -in @('all', 'cuda', 'gpu')) { Build-Cpp 'cuda' }
if ($What -in @('all', 'pascal')) { Build-Pascal }
Write-Host '[build] done'