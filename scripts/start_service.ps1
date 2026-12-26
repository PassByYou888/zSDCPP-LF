# zSDCPP-LF - start one service variant in the foreground (logs to console)
# Usage (from the repository root):
#   powershell -ExecutionPolicy Bypass -File scripts\start_service.ps1 -Backend gpu -Models <models-root>
#   powershell -ExecutionPolicy Bypass -File scripts\start_service.ps1 -Backend cpu -Models <models-root> -BackendMode cpu
# If -Models is omitted, ZSDCPP_MODELS is used.
param(
  [ValidateSet('gpu', 'cpu')]
  [string]$Backend = 'gpu',
  [ValidateSet('auto', 'cuda', 'cpu')]
  [string]$BackendMode = 'auto',
  [string]$Models = $env:ZSDCPP_MODELS,
  [string]$OutputDir = '',
  [string]$Endpoint = 'ipc:zsd'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$exe = Join-Path $root "deploy\$Backend\zsd_lf_service.exe"
if (-not (Test-Path $exe)) { throw "service exe not found: $exe (run scripts\build.ps1 first)" }
if ([string]::IsNullOrWhiteSpace($Models)) {
  throw 'models root not set: pass -Models <dir> or set ZSDCPP_MODELS (run scripts\download_models.py --dest <dir> --models sd-turbo)'
}
if (-not (Test-Path $Models)) { throw "models root not found: $Models" }
$svcArgs = @('--backend', $BackendMode, '--endpoint', $Endpoint, '--models', $Models)
if ($OutputDir -ne '') { $svcArgs += @('--output-dir', $OutputDir) }
Write-Host "[zSDCPP] $exe $($svcArgs -join ' ')"
Push-Location (Split-Path -Parent $exe)
try {
  & $exe @svcArgs
} finally {
  Pop-Location
}