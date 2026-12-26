# zSDCPP-LF - run the Pascal tools end to end without the GUI
# Usage (from the repository root):
#   powershell -ExecutionPolicy Bypass -File scripts\run_demo.ps1 -Models <models-root>
#   powershell -ExecutionPolicy Bypass -File scripts\run_demo.ps1 -Backend cpu -Models <models-root>
#   powershell -ExecutionPolicy Bypass -File scripts\run_demo.ps1 -Studio -Models <models-root>
# If -Models is omitted, ZSDCPP_MODELS is used.
param(
  [ValidateSet('gpu', 'cpu')]
  [string]$Backend = 'gpu',
  [string]$Model = 'sd-turbo',
  [string]$Prompt = 'a red apple on a wooden table, studio photo',
  [int]$Width = 512,
  [int]$Height = 512,
  [int]$Steps = 1,
  [double]$Cfg = 1.0,
  [int]$Seed = 42,
  [string]$Models = $env:ZSDCPP_MODELS,
  [string]$OutDir = '',
  [switch]$Studio
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$deploy = Join-Path $root 'deploy'
$cli = Join-Path $deploy 'zsd.exe'
if (-not (Test-Path $cli)) { throw "CLI not found: $cli (run scripts\build.ps1 -What pascal)" }
if ([string]::IsNullOrWhiteSpace($Models)) {
  throw 'models root not set: pass -Models <dir> or set ZSDCPP_MODELS'
}
if (-not (Test-Path $Models)) { throw "models root not found: $Models" }
if ($OutDir -eq '') { $OutDir = Join-Path $root "source-data\output_$Backend" }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$env:ZSDCPP_BACKEND = $Backend
$env:ZSDCPP_MODELS = $Models

Write-Host "[zSDCPP] 1/3 info (auto-start $Backend service)"
& $cli info --json (Join-Path $root 'source-data\info_last.json')
if ($LASTEXITCODE -ne 0) { throw "zsd.exe info failed with $LASTEXITCODE" }

Write-Host "[zSDCPP] 2/3 models"
& $cli models
if ($LASTEXITCODE -ne 0) { throw "zsd.exe models failed with $LASTEXITCODE" }

Write-Host "[zSDCPP] 3/3 generate"
& $cli gen --prompt $Prompt --model $Model --width $Width --height $Height --steps $Steps `
  --cfg $Cfg --seed $Seed --out-dir $OutDir --timeout 600000 `
  --json (Join-Path $root "source-data\gen_${Backend}_last.json")
if ($LASTEXITCODE -ne 0) { throw "zsd.exe gen failed with $LASTEXITCODE" }

if ($Studio) {
  $studio = Join-Path $deploy 'zSDStudio.exe'
  if (Test-Path $studio) {
    Write-Host '[zSDCPP] Studio --auto'
    $p = Start-Process -FilePath $studio -ArgumentList @('--auto', "--backend=$Backend", "--model=$Model",
      "--width=$Width", "--height=$Height", "--steps=$Steps", "--cfg=$Cfg", "--seed=$Seed", "--outdir=$OutDir") `
      -WorkingDirectory $deploy -PassThru
    if (-not $p.WaitForExit(300000)) { throw 'zSDStudio.exe timed out' }
  }
}
Write-Host "[zSDCPP] done -> $OutDir"