# Build a small self-contained Windows Python runtime for the zSD model downloader.
# The downloader (scripts/download_models.py) uses only the standard library.
param(
  [string]$Source = $env:ZSDCPP_PYTHON_SOURCE,
  [string]$Dest = ''
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $Dest) { $Dest = Join-Path $repo 'python' }
if (-not (Test-Path (Join-Path $Source 'python.exe'))) {
  throw "python.exe not found under $Source (pass -Source <python install dir>)"
}
New-Item -ItemType Directory -Force -Path $Dest | Out-Null
Get-ChildItem $Dest -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

Copy-Item (Join-Path $Source 'python.exe') $Dest -Force
Copy-Item (Join-Path $Source 'python314.dll') $Dest -Force -ErrorAction SilentlyContinue
Copy-Item (Join-Path $Source 'vcruntime140.dll') $Dest -Force -ErrorAction SilentlyContinue
Copy-Item (Join-Path $Source 'vcruntime140_1.dll') $Dest -Force -ErrorAction SilentlyContinue
Copy-Item (Join-Path $Source 'LICENSE.txt') $Dest -Force -ErrorAction SilentlyContinue

$skipDll = '^(?:_tkinter|tcl|tk|_test|sqlite|winsound|_ctypes|_asyncio|_overlapped|_remote_debugging|pyexpat|python_lib|py\.ico|pyc\.ico|pyd\.ico)'
Get-ChildItem (Join-Path $Source 'DLLs') -File | Where-Object { $_.Name -notmatch $skipDll } | ForEach-Object {
  Copy-Item $_.FullName $Dest -Force
}

# Pack the pure-Python standard library (skip tests/GUI/installers/site-packages).
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$lib = Join-Path $Source 'Lib'
$zipPath = Join-Path $Dest 'python314.zip'
$skipDirs = @(
  '__pycache__', 'site-packages', 'test', 'tests', 'idlelib', 'tkinter', 'turtledemo',
  'ensurepip', 'venv', 'lib2to3', 'pydoc_data', 'unittest', 'sqlite3', 'zoneinfo',
  'asyncio', 'concurrent', 'multiprocessing', 'ctypes', 'curses', 'dbm', 'wsgiref',
  'xmlrpc', 'distutils', 'pip', 'tomllib'
)
$zip = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
  $stack = New-Object System.Collections.Stack
  $stack.Push($lib)
  $baseLen = $lib.Length + 1
  while ($stack.Count -gt 0) {
    $dir = [string]$stack.Pop()
    foreach ($d in [System.IO.Directory]::GetDirectories($dir)) {
      $name = [System.IO.Path]::GetFileName($d)
      if ($skipDirs -contains $name) { continue }
      $stack.Push($d)
    }
    foreach ($f in [System.IO.Directory]::GetFiles($dir, '*.py')) {
      $rel = $f.Substring($baseLen).Replace('\', '/')
      [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f, $rel, [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
    }
  }
} finally {
  $zip.Dispose()
}
[System.IO.File]::WriteAllText((Join-Path $Dest 'python314._pth'), "python314.zip`r`n.`r`n")
$size = (Get-ChildItem $Dest -Recurse -File | Measure-Object Length -Sum).Sum
Write-Output ("embedded python -> {0} ({1:N1} MB)" -f $Dest, ($size / 1MB))
& (Join-Path $Dest 'python.exe') -I (Join-Path $repo 'scripts\download_models.py') --list | Select-Object -First 3
if ($LASTEXITCODE -ne 0) { throw "embedded python smoke test failed (exit $LASTEXITCODE)" }