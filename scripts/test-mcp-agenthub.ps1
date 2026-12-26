#requires -Version 5.1
<#
.SYNOPSIS
  End-to-end test for the zSDCPP MCP gateway + zSDCPP-LF service + Z-AgentHub.

.DESCRIPTION
  Starts real processes:
    1. zsd_lf_service.exe  - stable-diffusion.cpp LingoFuse service
                             (GPU or CPU build, unique IPC endpoint)
    2. zsd_mcp.exe         - zSDCPP MCP gateway (Streamable HTTP on /mcp)
    3. Z-AgentHub hub_server.py - our own Z-AgentHub backend configured with
       sources.mcp_servers=[{id:"zsd", transport:"http", url:<gateway>}]
  Then verifies:
    * MCP initialize / notifications / tools/list / tools/call over HTTP
    * Bearer token rejection, unknown tool, malformed JSON
    * zsd_status / zsd_info / zsd_list_models / zsd_generate / zsd_img2img /
      zsd_download_model
    * stdio transport (newline-delimited JSON-RPC)
    * Z-AgentHub /mcp exposes mcp__zsd__* tools and proxies status + generate

  Requires: deploy\zsd_mcp.exe, deploy\gpu|deploy\cpu\zsd_lf_service.exe,
  a models root with at least the sd-turbo package, and a Z-AgentHub checkout.
#>
param(
    [string]$RepoRoot = '',
    [string]$AgentHubDir = '',
    [string]$PythonExe = '',
    [string]$ModelsRoot = '',
    [ValidateSet('gpu', 'cpu')]
    [string]$Backend = 'gpu',
    [int]$PortBase = 0,
    [switch]$SkipHub,
    [switch]$KeepWork
)

Set-StrictMode -Version 1.0
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
    $RepoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
}
$RepoRoot = [System.IO.Path]::GetFullPath($RepoRoot)
$deploy = Join-Path $RepoRoot 'deploy'

function Resolve-Python {
    param([string]$Hint)
    $cands = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Hint)) { $cands.Add($Hint) }
    if (-not [string]::IsNullOrWhiteSpace($env:Z_AGENTHUB_PYTHON)) { $cands.Add($env:Z_AGENTHUB_PYTHON) }
    $cmd = Get-Command python -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { $cands.Add($cmd.Source) }
    if (-not [string]::IsNullOrWhiteSpace($env:SystemDrive)) {
        $cands.Add((Join-Path $env:SystemDrive 'Python314\python.exe'))
    }
    foreach ($c in $cands) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and (Test-Path -LiteralPath $c -PathType Leaf)) { return $c }
    }
    throw 'python.exe not found. Pass -PythonExe <path-to-python.exe>.'
}

if ([string]::IsNullOrWhiteSpace($ModelsRoot)) {
    if (-not [string]::IsNullOrWhiteSpace($env:ZSDCPP_MODELS)) {
        $ModelsRoot = $env:ZSDCPP_MODELS
    }
    else {
        $guess = Join-Path $RepoRoot 'models'
        if (Test-Path -LiteralPath $guess -PathType Container) { $ModelsRoot = $guess }
    }
}
if ([string]::IsNullOrWhiteSpace($ModelsRoot) -or -not (Test-Path -LiteralPath $ModelsRoot -PathType Container)) {
    throw 'Models root not found. Pass -ModelsRoot <dir> or set ZSDCPP_MODELS.'
}
$ModelsRoot = [System.IO.Path]::GetFullPath($ModelsRoot)

if ([string]::IsNullOrWhiteSpace($AgentHubDir)) {
    if (-not [string]::IsNullOrWhiteSpace($env:Z_AGENTHUB_DIR)) {
        $AgentHubDir = $env:Z_AGENTHUB_DIR
    }
    else {
        $guess = Join-Path (Split-Path -Parent $RepoRoot) 'Z-AgentHub'
        if (Test-Path -LiteralPath (Join-Path $guess 'src\hub_server.py') -PathType Leaf) { $AgentHubDir = $guess }
    }
}
$PythonExe = Resolve-Python $PythonExe

$mcpExe = Join-Path $deploy 'zsd_mcp.exe'
$svcExe = Join-Path $deploy ($Backend + '\zsd_lf_service.exe')
if (-not (Test-Path -LiteralPath $mcpExe -PathType Leaf)) { throw ('missing ' + $mcpExe) }
if (-not (Test-Path -LiteralPath $svcExe -PathType Leaf)) { throw ('missing ' + $svcExe) }
$useHub = $false
if (-not $SkipHub) {
    if ([string]::IsNullOrWhiteSpace($AgentHubDir) -or -not (Test-Path -LiteralPath (Join-Path $AgentHubDir 'src\hub_server.py') -PathType Leaf)) {
        throw 'Z-AgentHub checkout not found. Pass -AgentHubDir <dir>, set Z_AGENTHUB_DIR, or use -SkipHub.'
    }
    $AgentHubDir = [System.IO.Path]::GetFullPath($AgentHubDir)
    $useHub = $true
}

if ($PortBase -le 0) { $PortBase = 22000 + (($PID % 500) * 4) }
$McpPort = $PortBase + 1
$HubPort = $PortBase + 2
$McpToken = 'mcp-test-token-' + ($PID % 10000)
$HubToken = 'hub-test-token-' + ($PID % 10000)
$LfEndpoint = 'ipc:zsd_mcp_' + $PID
$LfApp = 'ZSD'

$WorkId = [Guid]::NewGuid().ToString('N').Substring(0, 8)
$Work = Join-Path ([System.IO.Path]::GetTempPath()) ('zsd-mcp-test-' + $WorkId)
$OutDir = Join-Path $Work 'out'
$HubWs = Join-Path $Work 'hub_ws'
New-Item -ItemType Directory -Force -Path $Work, $OutDir, $HubWs | Out-Null

$script:Pass = 0
$script:Fail = 0
$script:FailLines = New-Object System.Collections.Generic.List[string]

function Check {
    param([string]$Name, [bool]$Cond, [string]$Detail = '')
    if ($Cond) {
        $script:Pass++
        Write-Host ('PASS  ' + $Name)
    }
    else {
        $script:Fail++
        $line = $Name + $(if ($Detail) { '  [' + $Detail + ']' } else { '' })
        $script:FailLines.Add($line)
        Write-Host ('FAIL  ' + $line)
    }
}

function Read-SharedText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    try {
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true)
        try { return $sr.ReadToEnd() } finally { $sr.Close() }
    }
    finally { $fs.Close() }
}

function Wait-FileMatch {
    param([string]$Path, [string]$Pattern, [int]$TimeoutSec = 20)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            $txt = Read-SharedText $Path
            if ($txt -match $Pattern) { return $true }
        }
        catch { }
        Start-Sleep -Milliseconds 150
    }
    return $false
}

function Invoke-HttpJson {
    param(
        [string]$Method,
        [string]$Url,
        [string]$Token = '',
        [object]$Payload = $null,
        [string]$RawBody = '',
        [int]$TimeoutSec = 120
    )
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = $Method
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    if (-not [string]::IsNullOrWhiteSpace($Token)) {
        $req.Headers.Add('Authorization', 'Bearer ' + $Token)
    }
    $bodyText = ''
    if ($null -ne $Payload) { $bodyText = ($Payload | ConvertTo-Json -Depth 30 -Compress) }
    elseif (-not [string]::IsNullOrWhiteSpace($RawBody)) { $bodyText = $RawBody }
    if ($Method -ne 'GET') {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($bodyText)
        $req.ContentType = 'application/json'
        $req.Accept = 'application/json, text/event-stream'
        $req.ContentLength = $bytes.Length
        $stream = $req.GetRequestStream()
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Close() }
    }
    $status = 0
    $respText = ''
    try {
        $resp = $req.GetResponse()
        try {
            $status = [int]$resp.StatusCode
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            try { $respText = $reader.ReadToEnd() } finally { $reader.Close() }
        }
        finally { $resp.Close() }
    }
    catch [System.Net.WebException] {
        $webResp = $_.Exception.Response
        if ($null -eq $webResp) { throw }
        try {
            $status = [int]$webResp.StatusCode
            $reader = New-Object System.IO.StreamReader($webResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            try { $respText = $reader.ReadToEnd() } finally { $reader.Close() }
        }
        finally { $webResp.Close() }
    }
    $parsed = $null
    if (-not [string]::IsNullOrWhiteSpace($respText)) {
        try { $parsed = $respText | ConvertFrom-Json } catch { $parsed = $null }
    }
    return [pscustomobject]@{ Status = $status; Body = $respText; Json = $parsed }
}

function Mcp-Post {
    param([string]$Url, [string]$Token, [object]$Payload, [int]$TimeoutSec = 120)
    return Invoke-HttpJson -Method 'POST' -Url $Url -Token $Token -Payload $Payload -TimeoutSec $TimeoutSec
}

function Call-McpTool {
    param([string]$Url, [string]$Token, [string]$Name, [object]$Arguments, [int]$Id = 10, [int]$TimeoutSec = 180)
    $payload = @{
        jsonrpc = '2.0'
        id = $Id
        method = 'tools/call'
        params = @{ name = $Name; arguments = $Arguments }
    }
    return Mcp-Post -Url $Url -Token $Token -Payload $payload -TimeoutSec $TimeoutSec
}

function Get-DirectToolJson {
    param($Resp)
    $res = $Resp.Json.result
    if ($null -eq $res) { return $null }
    $txt = $res.content[0].text
    try { return ($txt | ConvertFrom-Json) } catch { return $null }
}

function Get-HubInnerJson {
    param($Resp)
    $res = $Resp.Json.result
    if ($null -eq $res) { return $null }
    $content = @($res.content)
    if ($content.Count -eq 0) { return $null }
    $outerText = $content[0].text
    try { $outer = $outerText | ConvertFrom-Json } catch { return $null }
    if ($null -eq $outer) { return $null }
    $inner = $outer.result
    if ($null -eq $inner) { return $null }
    if ($inner -is [string]) {
        try { return ($inner | ConvertFrom-Json) } catch { return $null }
    }
    if ($null -ne $inner.content) {
        $innerText = @($inner.content)[0].text
        try { return ($innerText | ConvertFrom-Json) } catch { return $null }
    }
    return $inner
}
$svcProc = $null
$mcpProc = $null
$hubProc = $null
$stdioProc = $null
$svcOut = Join-Path $Work 'service.out'
$svcErr = Join-Path $Work 'service.err'
$mcpOut = Join-Path $Work 'mcp.out'
$mcpErr = Join-Path $Work 'mcp.err'
$hubOut = Join-Path $Work 'hub.out'
$hubErr = Join-Path $Work 'hub.err'
$mcpUrl = 'http://127.0.0.1:' + $McpPort + '/mcp'
$healthUrl = 'http://127.0.0.1:' + $McpPort + '/health'
$hubBase = 'http://127.0.0.1:' + $HubPort
$hubMcp = $hubBase + '/mcp'

try {
    Write-Host ('work dir : ' + $Work)
    Write-Host ('root     : ' + $RepoRoot)
    Write-Host ('backend  : ' + $Backend)
    Write-Host ('models   : ' + $ModelsRoot)

    # 1) zSDCPP-LF service ------------------------------------------------
    $svcArgs = @('--backend', $(if ($Backend -eq 'cpu') { 'cpu' } else { 'auto' }),
                 '--endpoint', $LfEndpoint, '--app', $LfApp,
                 '--models', $ModelsRoot, '--output-dir', $OutDir)
    $svcProc = Start-Process -FilePath $svcExe -PassThru -WindowStyle Hidden `
        -ArgumentList $svcArgs -RedirectStandardOutput $svcOut -RedirectStandardError $svcErr
    Check 'service: zsd_lf_service.exe started' ($null -ne $svcProc) ''

    # 2) zSDCPP MCP gateway (Streamable HTTP) ----------------------------
    $mcpArgs = @('--endpoint', $LfEndpoint, '--app', $LfApp,
                 '--models-root', $ModelsRoot, '--base-dir', $RepoRoot, '--python', $PythonExe,
                 '--http', ('127.0.0.1:' + $McpPort), '--token', $McpToken, '--run-ms', '240000')
    $mcpProc = Start-Process -FilePath $mcpExe -PassThru -WindowStyle Hidden `
        -ArgumentList $mcpArgs -RedirectStandardOutput $mcpOut -RedirectStandardError $mcpErr
    Check 'gateway: MCP HTTP server ready' (Wait-FileMatch $mcpErr '\[ready\] zSDCPP MCP http=' 20) 'mcp.err'

    # wait for service to publish its API through the gateway
    $statusReady = $false
    $deadline = (Get-Date).AddSeconds(40)
    while ((Get-Date) -lt $deadline) {
        try {
            $probe = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_status' -Arguments @{} -Id 99 -TimeoutSec 10
            $pj = Get-DirectToolJson $probe
            if ($null -ne $pj -and $pj.ok -eq $true) { $statusReady = $true; break }
        }
        catch { }
        Start-Sleep -Milliseconds 500
    }
    Check 'service: status reachable through MCP gateway' ($statusReady) ''

    # --- direct MCP HTTP protocol checks ---------------------------------
    $r = Invoke-HttpJson -Method 'GET' -Url $healthUrl
    Check 'mcp http: GET /health ok' ($r.Status -eq 200 -and $r.Json.ok -eq $true -and $r.Json.tools -eq 6) ('status=' + $r.Status)

    $initPayload = @{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = @{ protocolVersion = '2025-06-18'; capabilities = @{}; clientInfo = @{ name = 'zsd-test'; version = '1.0' } } }
    $r = Mcp-Post -Url $mcpUrl -Token '' -Payload $initPayload
    Check 'mcp auth: missing token -> 401' ($r.Status -eq 401) ('status=' + $r.Status)
    $r = Mcp-Post -Url $mcpUrl -Token 'wrong-token' -Payload $initPayload
    Check 'mcp auth: wrong token -> 401' ($r.Status -eq 401) ('status=' + $r.Status)

    $r = Mcp-Post -Url $mcpUrl -Token $McpToken -Payload $initPayload
    Check 'mcp initialize: protocol + serverInfo' ($r.Status -eq 200 -and $r.Json.result.protocolVersion -eq '2025-06-18' -and $r.Json.result.serverInfo.name -eq 'zsd-mcp') ('status=' + $r.Status)

    $r = Mcp-Post -Url $mcpUrl -Token $McpToken -Payload @{ jsonrpc = '2.0'; method = 'notifications/initialized'; params = @{} }
    Check 'mcp notifications/initialized -> 202 empty' ($r.Status -eq 202 -and $r.Body -eq '') ('status=' + $r.Status)

    $r = Mcp-Post -Url $mcpUrl -Token $McpToken -Payload @{ jsonrpc = '2.0'; id = 2; method = 'tools/list' }
    $toolNames = @()
    if ($null -ne $r.Json.result) { $toolNames = @($r.Json.result.tools | ForEach-Object { $_.name }) }
    $expected = @('zsd_status', 'zsd_info', 'zsd_list_models', 'zsd_generate', 'zsd_img2img', 'zsd_download_model')
    $missing = @($expected | Where-Object { $toolNames -notcontains $_ })
    Check 'mcp tools/list: six zSD tools' ($r.Status -eq 200 -and $missing.Count -eq 0 -and $toolNames.Count -eq 6) ('got=' + ($toolNames -join ','))

    $r = Mcp-Post -Url $mcpUrl -Token $McpToken -RawBody '{"jsonrpc": "2.0", "id": 3, "method": '
    Check 'mcp malformed JSON -> -32700' ($r.Status -eq 200 -and $r.Json.error.code -eq -32700) ('status=' + $r.Status)

    $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_status' -Arguments @{} -Id 4
    $sj = Get-DirectToolJson $r
    Check 'tool zsd_status: ok + backend' ($r.Status -eq 200 -and $r.Json.result.isError -eq $false -and $sj.ok -eq $true -and $sj.data.backend -match 'cuda|cpu') ('text=' + $r.Body.Substring(0, [Math]::Min(200, $r.Body.Length)))

    $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_info' -Arguments @{} -Id 5
    $ij = Get-DirectToolJson $r
    Check 'tool zsd_info: ok + variant + sd revision' ($r.Status -eq 200 -and $r.Json.result.isError -eq $false -and $ij.ok -eq $true -and $ij.data.backend_variant -eq $Backend -and $ij.data.sd_revision -ne '') ('variant=' + $ij.data.backend_variant)

    $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_list_models' -Arguments @{} -Id 6
    $mj = Get-DirectToolJson $r
    $modelIds = @()
    if ($null -ne $mj -and $null -ne $mj.data -and $null -ne $mj.data.models) { $modelIds = @($mj.data.models | ForEach-Object { $_.id }) }
    Check 'tool zsd_list_models: includes sd-turbo' ($r.Status -eq 200 -and $r.Json.result.isError -eq $false -and $mj.ok -eq $true -and $modelIds -contains 'sd-turbo') ('ids=' + ($modelIds -join ','))

    $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_generate' -Arguments @{
        prompt = 'a small red apple on a wooden table, product photo'; model = 'sd-turbo';
        width = 384; height = 384; steps = 1; cfg_scale = 1.0; seed = 42;
        output_dir = $OutDir
    } -Id 7 -TimeoutSec 180
    $gj = Get-DirectToolJson $r
    $imgPath = ''
    if ($null -ne $gj -and $gj.ok -eq $true -and $gj.data.images.Count -gt 0) { $imgPath = $gj.data.images[0].path }
    Check 'tool zsd_generate: ok + output image exists' ($r.Status -eq 200 -and $r.Json.result.isError -eq $false -and $gj.ok -eq $true -and $imgPath -ne '' -and (Test-Path -LiteralPath $imgPath -PathType Leaf)) ('path=' + $imgPath)

    if ($imgPath -ne '') {
        $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_img2img' -Arguments @{
            init_image = $imgPath; prompt = 'a small red apple, soft light'; model = 'sd-turbo';
            width = 384; height = 384; steps = 1; cfg_scale = 1.0; seed = 43; strength = 0.6;
            output_dir = $OutDir
        } -Id 8 -TimeoutSec 180
        $i2j = Get-DirectToolJson $r
        $img2Path = ''
        if ($null -ne $i2j -and $i2j.ok -eq $true -and $i2j.data.images.Count -gt 0) { $img2Path = $i2j.data.images[0].path }
        Check 'tool zsd_img2img: ok + output image exists' ($r.Status -eq 200 -and $r.Json.result.isError -eq $false -and $i2j.ok -eq $true -and $img2Path -ne '' -and (Test-Path -LiteralPath $img2Path -PathType Leaf)) ('path=' + $img2Path)
    }
    else {
        Check 'tool zsd_img2img: ok + output image exists' $false 'no source image from zsd_generate'
    }

    $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_download_model' -Arguments @{
        model = 'sd-turbo'; dest = $ModelsRoot; source = 'modelscope'; timeout_s = 300
    } -Id 9 -TimeoutSec 180
    $dj = Get-DirectToolJson $r
    Check 'tool zsd_download_model: verify existing package ok' ($r.Status -eq 200 -and $r.Json.result.isError -eq $false -and $dj.ok -eq $true -and $dj.data.exit_code -eq 0) ('text=' + $r.Body.Substring(0, [Math]::Min(200, $r.Body.Length)))

    $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_download_model' -Arguments @{
        model = 'no_such_model_xyz'; dest = $ModelsRoot; source = 'modelscope'; timeout_s = 60
    } -Id 10 -TimeoutSec 90
    $dj2 = Get-DirectToolJson $r
    Check 'tool zsd_download_model: unknown model -> isError' ($r.Status -eq 200 -and $r.Json.result.isError -eq $true -and $dj2.ok -eq $false -and $dj2.error.code -eq 'download_failed') ('text=' + $r.Body.Substring(0, [Math]::Min(200, $r.Body.Length)))

    $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'no_such_tool' -Arguments @{} -Id 11
    Check 'tool unknown: isError=true' ($r.Status -eq 200 -and $r.Json.result.isError -eq $true) ('text=' + $r.Body.Substring(0, [Math]::Min(160, $r.Body.Length)))

    $r = Call-McpTool -Url $mcpUrl -Token $McpToken -Name 'zsd_generate' -Arguments @{ model = 'sd-turbo' } -Id 12
    $bj = Get-DirectToolJson $r
    Check 'tool zsd_generate: missing prompt -> bad_request' ($r.Status -eq 200 -and $r.Json.result.isError -eq $true -and $bj.error.code -eq 'bad_request') ('text=' + $r.Body.Substring(0, [Math]::Min(160, $r.Body.Length)))

    # --- stdio transport --------------------------------------------------
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $mcpExe
    $psi.Arguments = '--endpoint ' + $LfEndpoint + ' --app ' + $LfApp + ' --models-root "' + $ModelsRoot + '" --base-dir "' + $RepoRoot + '" --python "' + $PythonExe + '" --stdio'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $stdioProc = [System.Diagnostics.Process]::Start($psi)
    $stdioIn = @(
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"stdio-test","version":"1"}}}',
        '{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}',
        '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}',
        '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"zsd_status","arguments":{}}}'
    )
    $stdinText = ($stdioIn -join "`n") + "`n"
    $stdinBytes = [System.Text.Encoding]::UTF8.GetBytes($stdinText)
    $stdinStream = $stdioProc.StandardInput.BaseStream
    $stdinStream.Write($stdinBytes, 0, $stdinBytes.Length)
    $stdinStream.Flush()
    $stdioProc.StandardInput.Close()
    $stdioOut = $stdioProc.StandardOutput.ReadToEnd()
    $stdioErr = $stdioProc.StandardError.ReadToEnd()
    $stdioProc.WaitForExit(20000) | Out-Null
    $stdioLines = @($stdioOut -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
    $stdioOk = ($stdioLines.Count -eq 3)
    $stdioInit = $false
    $stdioTools = $false
    $stdioPing = $false
    foreach ($l in $stdioLines) {
        try {
            $o = $l | ConvertFrom-Json
            if ($o.id -eq 1 -and $o.result.serverInfo.name -eq 'zsd-mcp') { $stdioInit = $true }
            if ($o.id -eq 2 -and @($o.result.tools).Count -eq 6) { $stdioTools = $true }
            if ($o.id -eq 3 -and $o.result.isError -eq $false) {
                $txt = $o.result.content[0].text | ConvertFrom-Json
                if ($txt.ok -eq $true) { $stdioPing = $true }
            }
        }
        catch { }
    }
    Check 'stdio: 3 JSON-RPC responses on stdout only' ($stdioOk -and $stdioInit -and $stdioTools -and $stdioPing) ('lines=' + $stdioLines.Count + ' init=' + $stdioInit + ' tools=' + $stdioTools + ' ping=' + $stdioPing + ' out=' + $stdioOut.Substring(0, [Math]::Min(300, $stdioOut.Length)))

    # --- Z-AgentHub backend with zSDCPP MCP server registered -------------
    if ($useHub) {
        $hubCfgSrc = Join-Path $AgentHubDir 'z_agenthub.json'
        $hubCfg = [System.IO.File]::ReadAllText($hubCfgSrc, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $hubCfg.workspace = $HubWs
        $hubCfg.deployment.host = '127.0.0.1'
        $hubCfg.deployment.port = $HubPort
        $hubCfg.deployment.auth = @{
            enabled = $true
            tokens = @(
                @{ token = $HubToken; user = 'admin'; role = 'admin'; tenant = 'default' }
            )
        }
        $hubCfg.context.memory_file = Join-Path $HubWs '.z_agenthub\memory.jsonl'
        $hubCfg.context.plan_file = Join-Path $HubWs '.z_agenthub\plan.json'
        $hubCfg.context.audit_file = Join-Path $HubWs '.z_agenthub\audit.jsonl'
        $hubCfg.evaluation.trace_file = Join-Path $HubWs '.z_agenthub\traces.jsonl'
        $hubCfg.evaluation.report_dir = Join-Path $HubWs '.z_agenthub\reports'
        if ($null -eq $hubCfg.sources) {
            $hubCfg | Add-Member -NotePropertyName sources -NotePropertyValue ([pscustomobject]@{})
        }
        $mcpServerCfg = @{
            id = 'zsd'
            language = 'pascal'
            transport = 'http'
            url = $mcpUrl
            headers = @{ Authorization = ('Bearer ' + $McpToken) }
            risk = 'execute'
            timeout_s = 180
        }
        $hubCfg.sources | Add-Member -NotePropertyName mcp_servers -NotePropertyValue @($mcpServerCfg) -Force
        $hubCfgPath = Join-Path $Work 'agenthub.zsd.json'
        $hubJsonText = $hubCfg | ConvertTo-Json -Depth 40
        [System.IO.File]::WriteAllText($hubCfgPath, $hubJsonText, (New-Object System.Text.UTF8Encoding($false)))

        $hubScript = Join-Path $AgentHubDir 'src\hub_server.py'
        $hubProc = Start-Process -FilePath $PythonExe -PassThru -WindowStyle Hidden `
            -ArgumentList @('-X', 'utf8', $hubScript, '--config', $hubCfgPath, '--quiet') `
            -RedirectStandardOutput $hubOut -RedirectStandardError $hubErr -WorkingDirectory $AgentHubDir

        $hubUp = $false
        $hubDeadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $hubDeadline) {
            try {
                $hr = Invoke-HttpJson -Method 'GET' -Url ($hubBase + '/api/health') -Token $HubToken -TimeoutSec 5
                if ($hr.Status -eq 200 -and $hr.Json.ok -eq $true) { $hubUp = $true; break }
            }
            catch { }
            Start-Sleep -Milliseconds 400
        }
        $hubErrTail = ''
        try { $hubErrTail = Read-SharedText $hubErr } catch { $hubErrTail = '' }
        Check 'agenthub: hub HTTP server up with auth' ($hubUp) ('stderr=' + $hubErrTail.Substring(0, [Math]::Min(200, $hubErrTail.Length)))

        if ($hubUp) {
            $hr = Invoke-HttpJson -Method 'GET' -Url ($hubBase + '/api/tools') -Token $HubToken
            $apiTools = @()
            if ($null -ne $hr.Json -and $null -ne $hr.Json.tools) { $apiTools = @($hr.Json.tools | ForEach-Object { $_.name }) }
            $missingHub = @()
            foreach ($s in $expected) {
                $n = 'mcp__zsd__' + $s
                if ($apiTools -notcontains $n) { $missingHub += $n }
            }
            Check 'agenthub /api/tools: registers six mcp__zsd__* tools' ($hr.Status -eq 200 -and $missingHub.Count -eq 0) ('missing=' + ($missingHub -join ','))

            $r = Mcp-Post -Url $hubMcp -Token $HubToken -Payload $initPayload
            Check 'agenthub /mcp initialize: serverInfo z-agenthub' ($r.Status -eq 200 -and $r.Json.result.serverInfo.name -eq 'z-agenthub') ('status=' + $r.Status)

            $r = Mcp-Post -Url $hubMcp -Token $HubToken -Payload @{ jsonrpc = '2.0'; id = 12; method = 'tools/list' }
            $hubToolNames = @($r.Json.result.tools | ForEach-Object { $_.name })
            $missingHub2 = @()
            foreach ($s in $expected) {
                $n = 'mcp__zsd__' + $s
                if ($hubToolNames -notcontains $n) { $missingHub2 += $n }
            }
            Check 'agenthub /mcp tools/list: exposes zSD tools via Hub' ($r.Status -eq 200 -and $missingHub2.Count -eq 0) ('missing=' + ($missingHub2 -join ','))

            $r = Call-McpTool -Url $hubMcp -Token $HubToken -Name 'mcp__zsd__zsd_status' -Arguments @{} -Id 13
            $hp = Get-HubInnerJson $r
            Check 'agenthub /mcp -> zsd_status returns ok' ($r.Status -eq 200 -and $r.Json.result.isError -eq $false -and $null -ne $hp -and $hp.ok -eq $true) ('text=' + $r.Body.Substring(0, [Math]::Min(240, $r.Body.Length)))

            $r = Call-McpTool -Url $hubMcp -Token $HubToken -Name 'mcp__zsd__zsd_generate' -Arguments @{
                prompt = 'a blue ceramic cup on a white desk, clean product shot'; model = 'sd-turbo';
                width = 384; height = 384; steps = 1; cfg_scale = 1.0; seed = 77;
                output_dir = $OutDir
            } -Id 14 -TimeoutSec 180
            $hg = Get-HubInnerJson $r
            $hubImg = ''
            if ($null -ne $hg -and $hg.ok -eq $true -and $hg.data.images.Count -gt 0) { $hubImg = $hg.data.images[0].path }
            Check 'agenthub /mcp -> zsd_generate creates image' ($r.Status -eq 200 -and $r.Json.result.isError -eq $false -and $null -ne $hg -and $hg.ok -eq $true -and $hubImg -ne '' -and (Test-Path -LiteralPath $hubImg -PathType Leaf)) ('path=' + $hubImg)
        }
    }
}
finally {
    foreach ($proc in @($stdioProc, $mcpProc, $hubProc, $svcProc)) {
        if ($null -ne $proc) {
            try {
                if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
            }
            catch { }
        }
    }
    $total = $script:Pass + $script:Fail
    Write-Host ''
    Write-Host ('RESULT  pass={0} fail={1} total={2}' -f $script:Pass, $script:Fail, $total)
    if ($script:Fail -eq 0) {
        Write-Host 'RESULT  zSDCPP mcp + agenthub: PASS'
    }
    else {
        Write-Host 'RESULT  zSDCPP mcp + agenthub: FAIL'
        foreach ($fl in $script:FailLines) { Write-Host ('  - ' + $fl) }
        try {
            Write-Host '--- mcp.err ---'; Write-Host (Read-SharedText $mcpErr)
            Write-Host '--- service.err (tail) ---'; $se = Read-SharedText $svcErr; Write-Host ($se.Substring([Math]::Max(0, $se.Length - 1200)))
            Write-Host '--- hub.err ---'; Write-Host (Read-SharedText $hubErr)
        }
        catch { }
    }
    if ($KeepWork -or $script:Fail -gt 0) {
        Write-Host ('work dir kept: ' + $Work)
    }
    else {
        try { Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
if ($script:Fail -gt 0) { exit 1 }
exit 0