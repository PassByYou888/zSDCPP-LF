unit zSDCPP.Service.Manager;
{ ============================================================================
  zSDCPP.Service.Manager - find, start and stop zsd_lf_service.exe.

  A demo may be launched on a machine where the service is not running yet.
  The manager gives the demo a two-line ritual:

      Mgr := TZSDServiceManager.Create(ZSDDefaultServiceConfig('', 'auto'));
      try
        if not Mgr.EnsureRunning(Msg) then ShowError(Msg);
      finally
        Mgr.Free;
      end;

  Layout convention (same shape as the deploy/ folder):
      deploy/cuda/zsd_lf_service.exe     CUDA build (also carries CPU fallback)
      deploy/vulkan/zsd_lf_service.exe   Vulkan build (also carries CPU fallback)
      deploy/cpu/zsd_lf_service.exe      CPU build
      deploy/gpu/zsd_lf_service.exe      legacy alias folder for CUDA (still accepted)
      zsd_lf_service.exe                 installed single-variant setup root

  In an installed setup, zsd_lf_service.exe and all runtime DLLs of the chosen
  variant (CPU, Vulkan or CUDA) live next to each other. An optional
  zsd_variant.txt ("cpu" / "vulkan" / "cuda") records the installed variant.

  The launcher resolves everything from the demo exe's own directory:

    * Backend "auto"    -> an installed single exe first, otherwise cuda, vulkan,
                           legacy gpu, cpu (GPU variants probe their device and
                           fall back to CPU by themselves).
    * Backend "gpu"     -> cuda, legacy gpu, or the single installed exe.
    * Backend "cuda"    -> cuda, legacy gpu, or the single installed exe.
    * Backend "vulkan"  -> vulkan, or the single installed exe.
    * Backend "cpu"     -> cpu, or the single installed exe.
    * Models root       -> ZSDCPP_MODELS, <dir>\models, then <dir>\../models.

  EnsureRunning first probes for a running service (short wait); when nothing
  answers it launches the chosen exe hidden with TShellRunner, streams the
  service's stdout/stderr lines into Config_.LogFile, and polls until the App
  publishes the "info" API. If the process exits early (for example exit code
  7 = GPU backend unavailable) the manager returns False and the message
  carries the exit code plus the tail of the service log.
  ============================================================================ }
{$IFDEF FPC}
  {$MODE DELPHI}
{$ENDIF FPC}

interface

uses
  SysUtils, Classes, SyncObjs,
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.Json, Z.UnicodeMixedLib, Z.ListEngine,
  Z.ShellRunner, lingofuse_import, lingofuse_helper,
  zSDCPP.Types, zSDCPP.Json, zSDCPP.Protocol, zSDCPP.Client;

type
  TZSDServiceConfig = record
    ExePath: string;          // service executable to launch (variant chosen by discovery)
    VariantLabel: string;     // "cuda" / "vulkan" / "cpu" / "single..." label of the chosen exe
    ModelsRoot: string;       // directory containing the model folders
    Endpoint: string;         // LingoFuse endpoint, default ipc:zsd
    App: string;              // LingoFuse app name, default ZSD
    Backend: string;          // auto / cpu / gpu / cuda / vulkan -> --backend
    ComputeType: string;      // auto or explicit ct2 type -> --compute-type (when not auto)
    ExtraArgs: string;        // appended verbatim
    LogFile: string;          // service stdout/stderr lines are appended here
    StartupTimeoutMs: Integer;
    SearchNote: string;       // human-readable list of where discovery looked
    function CommandLine: string;
  end;

{ Directory of the running exe (no trailing backslash). }
function ZSDExeDir: string;
{ Resolve the service exe for the given root directory and backend request. }
function ZSDFindServiceExe(const RootDir, Backend: string; out VariantLabel, Note: string): string;
function ZSDFindModelsRoot(const RootDir: string): string;
{ Build a ready-to-use config from the running exe's directory. BaseDir <= ''
  means the exe directory; LogFile <= '' means <BaseDir>\service.log. }
function ZSDDefaultServiceConfig(const BaseDir: string = '';
  const Backend: string = ZSD_BACKEND_AUTO;
  const LogFile: string = ''): TZSDServiceConfig;

type
  TZSDServiceManager = class(TCore_Object)
  private
    FCfg: TZSDServiceConfig;
    FRunner: TShellRunner;
    FProbe: TZSDClient;
    FStartedByUs: Boolean;
    FLaunchCount: Integer;
    FLastMessage: TPascalString;
    FServiceExitCode: Cardinal;
    FSawExit: Boolean;
    FLogLock: TCritical;
    FTrace: TListPascalString;
    procedure DoRunnerLine(Sender: TShellRunner; const Line: TPascalString; const IsError: Boolean);
    procedure DoRunnerExit(Sender: TShellRunner; const ExitCode: Cardinal);
    procedure AppendServiceLog(const Line: TPascalString);
    function ReadServiceLogTail(MaxLines: Integer): string;
    function ProbeAlive(WaitMs: Integer; out Info: TZSDServiceInfo): Boolean;
    function RunnerAlive: Boolean;
  public
    constructor Create(const Cfg: TZSDServiceConfig);
    destructor Destroy; override;

    { True when the service answers info right now. }
    function IsAlive: Boolean;
    { Probe only, never launch. }
    function Attach(out Msg: TPascalString): Boolean;
    { Probe; when nothing answers launch the configured exe and wait for it. }
    function EnsureRunning(out Msg: TPascalString): Boolean;
    { Raw launch, does not wait. }
    function StartProcess: Boolean;
    { Ask the service we launched to shut down and wait for its process.
      A service that this manager did not start is left untouched. }
    function StopService(TimeoutMs: Integer = 12000): Boolean;

    procedure Trace(const S: string);

    property Config_: TZSDServiceConfig read FCfg;
    property StartedByUs: Boolean read FStartedByUs;
    property ProcessRunning: Boolean read RunnerAlive;
    property ServiceExitCode: Cardinal read FServiceExitCode;
    property LastMessage: TPascalString read FLastMessage;
    property LaunchCount: Integer read FLaunchCount;
    property TraceLines: TListPascalString read FTrace;
  end;

implementation

{$IFDEF MSWINDOWS}
uses
  {$IFDEF FPC}Windows{$ELSE}Winapi.Windows{$ENDIF};

// Keep the child from inheriting our std handles (console pipe EOF problem,
// same guard as Laya.Service.Manager).
type
  TZSDStdHandleTriple = array[0..2] of THandle;

function StdGuardBegin: TZSDStdHandleTriple;
var
  i: Integer;
  h: THandle;
  flags: DWORD;
begin
  FillChar(Result, SizeOf(Result), 0);
  for i := 0 to 2 do
    begin
      case i of
        0: h := GetStdHandle(STD_INPUT_HANDLE);
        1: h := GetStdHandle(STD_OUTPUT_HANDLE);
      else
        h := GetStdHandle(STD_ERROR_HANDLE);
      end;
      Result[i] := h;
      if (h = 0) or (h = INVALID_HANDLE_VALUE) then
        Continue;
      flags := 0;
      if GetHandleInformation(h, flags) and ((flags and HANDLE_FLAG_INHERIT) <> 0) then
        SetHandleInformation(h, HANDLE_FLAG_INHERIT, 0);
    end;
end;

procedure StdGuardEnd(const Saved: TZSDStdHandleTriple);
var
  i: Integer;
begin
  for i := 0 to 2 do
    if (Saved[i] <> 0) and (Saved[i] <> INVALID_HANDLE_VALUE) then
      SetHandleInformation(Saved[i], HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
end;
{$ENDIF}

function NowMs64: UInt64;
begin
{$IFDEF MSWINDOWS}
  Result := GetTickCount64;
{$ELSE}
  Result := UInt64(Trunc(Now * 86400000));
{$ENDIF}
end;

function EnvVarValue(const Name: string): string;
begin
  Result := Trim(SysUtils.GetEnvironmentVariable(Name));
end;
function StripTrailingSlash(const P: string): string;
begin
  Result := P;
  while (Length(Result) > 3) and ((Result[Length(Result)] = '\') or (Result[Length(Result)] = '/')) do
    SetLength(Result, Length(Result) - 1);
end;

function ZSDExeDir: string;
begin
  Result := StripTrailingSlash(ExtractFileDir(ParamStr(0)));
end;

function JoinPath(const A, B: string): string;
begin
  if A = '' then
    Result := B
  else if (A[Length(A)] = '\') or (A[Length(A)] = '/') then
    Result := A + B
  else
    Result := A + '\' + B;
end;

function InstalledVariantTag(const RootDir: string): string;
var
  p: string;
  sl: TStringList;
begin
  Result := '';
  p := JoinPath(RootDir, 'zsd_variant.txt');
  if not FileExists(p) then
    Exit;
  sl := TStringList.Create;
  try
    try
      sl.LoadFromFile(p);
      if sl.Count > 0 then
        Result := LowerCase(Trim(sl[0]));
    except
    end;
  finally
    sl.Free;
  end;
  if (Result <> 'cpu') and (Result <> 'vulkan') and (Result <> 'cuda') then
    Result := '';
end;

function ZSDFindServiceExe(const RootDir, Backend: string; out VariantLabel, Note: string): string;
var
  root, req, tag: string;
  tried: string;
  function TryPick(const RelDir, RelFile, LabelName: string): string;
  var
    p: string;
  begin
    Result := '';
    if RelDir = '' then
      p := JoinPath(root, RelFile)
    else
      p := JoinPath(JoinPath(root, RelDir), RelFile);
    tried := tried + '  ' + p + #13#10;
    if FileExists(p) then
      begin
        VariantLabel := LabelName;
        Result := p;
      end;
  end;
  function TrySingle: string;
  var
    lbl: string;
  begin
    lbl := 'single';
    tag := InstalledVariantTag(root);
    if tag <> '' then
      lbl := 'installed-' + tag;
    Result := TryPick('', 'zsd_lf_service.exe', lbl);
  end;
begin
  root := RootDir;
  if root = '' then
    root := ZSDExeDir;
  req := LowerCase(Trim(Backend));
  VariantLabel := '';
  tried := '';
  Result := '';
  if (req = 'cuda') or (req = 'gpu') then
    begin
      Result := TryPick('cuda', 'zsd_lf_service.exe', 'cuda');
      if Result = '' then Result := TryPick('gpu', 'zsd_lf_service.exe', 'gpu');
      if Result = '' then Result := TrySingle;
    end
  else if req = 'vulkan' then
    begin
      Result := TryPick('vulkan', 'zsd_lf_service.exe', 'vulkan');
      if Result = '' then Result := TrySingle;
    end
  else if req = 'cpu' then
    begin
      Result := TryPick('cpu', 'zsd_lf_service.exe', 'cpu');
      if Result = '' then Result := TrySingle;
    end
  else
    begin
      // auto: an installed single-variant setup has priority (it only carries
      // one runtime and picks GPU/CPU by itself); in multi-variant deploy/ prefer
      // CUDA, then Vulkan, then legacy gpu, then cpu.
      Result := TrySingle;
      if Result = '' then Result := TryPick('cuda', 'zsd_lf_service.exe', 'cuda');
      if Result = '' then Result := TryPick('vulkan', 'zsd_lf_service.exe', 'vulkan');
      if Result = '' then Result := TryPick('gpu', 'zsd_lf_service.exe', 'gpu');
      if Result = '' then Result := TryPick('cpu', 'zsd_lf_service.exe', 'cpu');
    end;
  if Result <> '' then
    Note := 'resolved from ' + root + ':' + #13#10 + tried
  else
    Note := 'zsd_lf_service.exe not found under ' + root + '; looked for:' + #13#10 + tried;
end;

{ Stage every catalog descriptor (model_packages\*.json) under
  <ModelsRoot>\_zsd_packages\<id>\zsd_model.json before the service starts, so the
  model center lists the full catalog (downloaded or not) and can offer download. }
function ZSDSeedModelCatalog(const ModelsRoot, ExePath: string): Integer;
var
  cands: array of string;
  n, i: Integer;
  sr: TSearchRec;
  srcDir, src, pid, dstDir, dst, envDir, exeDir: string;

  procedure AddDir(const D: string);
  begin
    if (D = '') or (not DirectoryExists(D)) then Exit;
    Inc(n);
    if n > Length(cands) then SetLength(cands, n + 8);
    cands[n - 1] := D;
  end;

begin
  Result := 0;
  if (ModelsRoot = '') or (not DirectoryExists(ModelsRoot)) then Exit;
  n := 0;
  SetLength(cands, 0);
  envDir := Trim(EnvVarValue('ZSDCPP_PACKAGE_DIR'));
  AddDir(envDir);
  exeDir := '';
  if ExePath <> '' then exeDir := ExtractFileDir(ExePath);
  if exeDir <> '' then
    begin
      AddDir(JoinPath(exeDir, 'model_packages'));
      AddDir(JoinPath(ExtractFileDir(exeDir), 'model_packages'));
      AddDir(JoinPath(ExtractFileDir(ExtractFileDir(exeDir)), 'model_packages'));
    end;
  AddDir(JoinPath(ModelsRoot, 'model_packages'));
  AddDir(JoinPath(GetCurrentDir, 'model_packages'));
  for i := 0 to n - 1 do
    begin
      srcDir := cands[i];
      if FindFirst(JoinPath(srcDir, '*.json'), faAnyFile, sr) = 0 then
        try
          repeat
            if (sr.Name = '.') or (sr.Name = '..') or ((sr.Attr and faDirectory) <> 0) then Continue;
            src := JoinPath(srcDir, sr.Name);
            pid := ChangeFileExt(sr.Name, '');
            dstDir := JoinPath(JoinPath(ModelsRoot, '_zsd_packages'), pid);
            dst := JoinPath(dstDir, 'zsd_model.json');
            if FileExists(dst) and (FileAge(dst) = FileAge(src)) then Continue;
            ForceDirectories(dstDir);
            if CopyFile(PChar(src), PChar(dst), False) then Inc(Result);
          until FindNext(sr) <> 0;
        finally
          SysUtils.FindClose(sr);
        end;
    end;
end;

function ZSDFindModelsRoot(const RootDir: string): string;
var
  root, env: string;
  cands: array[0..2] of string;
  i: Integer;
begin
  root := RootDir;
  if root = '' then
    root := ZSDExeDir;
  cands[0] := JoinPath(root, 'models');
  cands[1] := JoinPath(ExtractFileDir(root), 'models');
  env := Trim(EnvVarValue('ZSDCPP_MODELS'));
  if env <> '' then
    cands[2] := env
  else
    cands[2] := '';
  // Explicit environment override wins over the default <app>\models folder.
  if (cands[2] <> '') and DirectoryExists(cands[2]) then
    Exit(cands[2]);
  for i := 0 to 1 do
    if (cands[i] <> '') and DirectoryExists(cands[i]) then
      Exit(cands[i]);
  // An explicitly configured (but not yet created) root is still reported so
  // the download tool can populate it.
  if cands[2] <> '' then
    Exit(cands[2]);
  // No implicit absolute-path fallback: the caller can pass --models or set ZSDCPP_MODELS.
  Result := cands[0];
end;

function TZSDServiceConfig.CommandLine: string;
var
  s: string;
begin
  Result := '"' + ExePath + '"';
  if Backend = '' then
    s := ZSD_BACKEND_AUTO
  else
    s := Backend;
  Result := Result + ' --backend ' + s;
  if Endpoint <> '' then
    Result := Result + ' --endpoint ' + Endpoint;
  if App <> '' then
    Result := Result + ' --app ' + App;
  if ModelsRoot <> '' then
    Result := Result + ' --models "' + ModelsRoot + '"';
  if (ComputeType <> '') and (not SameText(ComputeType, 'auto')) then
    Result := Result + ' --compute-type ' + ComputeType;
  if ExtraArgs <> '' then
    Result := Result + ' ' + ExtraArgs;
end;

function ZSDDefaultServiceConfig(const BaseDir, Backend, LogFile: string): TZSDServiceConfig;
var
  root, variantLabel, note: string;
begin
  root := BaseDir;
  if root = '' then
    root := ZSDExeDir;
  Result.ExePath := ZSDFindServiceExe(root, Backend, variantLabel, note);
  Result.VariantLabel := variantLabel;
  Result.SearchNote := note;
  Result.ModelsRoot := ZSDFindModelsRoot(root);
  Result.Endpoint := ZSD_DEFAULT_ENDPOINT;
  Result.App := ZSD_SERVICE_APP_NAME;
  if Backend = '' then
    Result.Backend := ZSD_BACKEND_AUTO
  else
    Result.Backend := LowerCase(Backend);
  Result.ComputeType := '';
  Result.ExtraArgs := '';
  if LogFile <> '' then
    Result.LogFile := LogFile
  else
    Result.LogFile := JoinPath(root, 'zsd_lf_service.log');
  Result.StartupTimeoutMs := ZSD_TIMEOUT_STARTUP_MS;
end;

{ ---------------------------------------------------------------- manager }

constructor TZSDServiceManager.Create(const Cfg: TZSDServiceConfig);
begin
  inherited Create;
  FCfg := Cfg;
  if FCfg.Endpoint = '' then
    FCfg.Endpoint := ZSD_DEFAULT_ENDPOINT;
  if FCfg.App = '' then
    FCfg.App := ZSD_SERVICE_APP_NAME;
  if FCfg.Backend = '' then
    FCfg.Backend := ZSD_BACKEND_AUTO;
  if FCfg.StartupTimeoutMs <= 0 then
    FCfg.StartupTimeoutMs := ZSD_TIMEOUT_STARTUP_MS;
  FProbe := TZSDClient.Create(FCfg.Endpoint, FCfg.App);
  FLogLock := TCritical.Create;
  FTrace := TListPascalString.Create;
  FStartedByUs := False;
  FLaunchCount := 0;
  FServiceExitCode := 0;
  FSawExit := False;
end;

destructor TZSDServiceManager.Destroy;
begin
  if FStartedByUs then
    StopService(12000);
  if FProbe <> nil then
    DisposeObject(FProbe);
  if (FRunner <> nil) and (not FRunner.Running) then
    begin
      DisposeObject(FRunner);
      FRunner := nil;
    end;
  if FTrace <> nil then
    DisposeObject(FTrace);
  if FLogLock <> nil then
    DisposeObject(FLogLock);
  inherited Destroy;
end;

procedure TZSDServiceManager.Trace(const S: string);
begin
  if FTrace <> nil then
    FTrace.Add(TPascalString(Format('%s  %s', [FormatDateTime('hh:nn:ss.zzz', Now), S])));
end;

function TZSDServiceManager.ProbeAlive(WaitMs: Integer; out Info: TZSDServiceInfo): Boolean;
begin
  FillChar(Info, SizeOf(Info), 0);
  Result := False;
  if FProbe = nil then
    Exit;
  if not FProbe.ServicePresent(WaitMs) then
    Exit;
  Info := FProbe.Info(ZSD_TIMEOUT_INFO_MS);
  Result := Info.Ok;
end;

function TZSDServiceManager.IsAlive: Boolean;
var
  info: TZSDServiceInfo;
begin
  Result := ProbeAlive(400, info);
end;

function TZSDServiceManager.Attach(out Msg: TPascalString): Boolean;
var
  info: TZSDServiceInfo;
begin
  Result := ProbeAlive(1200, info);
  if Result then
    Msg := 'attached to running service: ' + info.Summary
  else
    Msg := 'no service answered at ' + FCfg.Endpoint + ' (App ' + FCfg.App + ')';
  FLastMessage := Msg;
end;

function TZSDServiceManager.RunnerAlive: Boolean;
begin
  Result := (FRunner <> nil) and FRunner.Running;
end;

procedure TZSDServiceManager.AppendServiceLog(const Line: TPascalString);
var
  fs: TFileStream;
  bytes: TBytes;
  s: TPascalString;
begin
  if (FCfg.LogFile = '') or (Line = '') then
    Exit;
  s := TPascalString('[svc] ') + Line + #13#10;
  bytes := s.Bytes;
  if Length(bytes) = 0 then
    Exit;
  FLogLock.Acquire;
  try
    try
      if FileExists(FCfg.LogFile) then
        fs := TFileStream.Create(FCfg.LogFile, fmOpenReadWrite or fmShareDenyNone)
      else
        fs := TFileStream.Create(FCfg.LogFile, fmCreate or fmShareDenyNone);
      try
        fs.Seek(0, soEnd);
        fs.WriteBuffer(bytes[0], Length(bytes));
      finally
        fs.Free;
      end;
    except
    end;
  finally
    FLogLock.Release;
  end;
end;

procedure TZSDServiceManager.DoRunnerLine(Sender: TShellRunner; const Line: TPascalString;
  const IsError: Boolean);
begin
  AppendServiceLog(Line);
end;

procedure TZSDServiceManager.DoRunnerExit(Sender: TShellRunner; const ExitCode: Cardinal);
begin
  FServiceExitCode := ExitCode;
  FSawExit := True;
  Trace('service process exited, code=' + IntToStr(ExitCode));
end;

function TZSDServiceManager.ReadServiceLogTail(MaxLines: Integer): string;
var
  sl: TStringList;
  i, start: Integer;
begin
  Result := '';
  if (FCfg.LogFile = '') or (not FileExists(FCfg.LogFile)) then
    Exit;
  sl := TStringList.Create;
  try
    try
      sl.LoadFromFile(FCfg.LogFile);
    except
      Exit;
    end;
    start := sl.Count - MaxLines;
    if start < 0 then
      start := 0;
    for i := start to sl.Count - 1 do
      Result := Result + #13#10 + '    ' + sl[i];
  finally
    sl.Free;
  end;
end;

function TZSDServiceManager.StartProcess: Boolean;
var
  cmd, workDir: string;
{$IFDEF MSWINDOWS}
  guard: TZSDStdHandleTriple;
{$ENDIF}
begin
  Result := False;
  cmd := FCfg.CommandLine;
  workDir := ExtractFileDir(FCfg.ExePath);
  if FRunner <> nil then
    begin
      if not FRunner.Running then
        DisposeObject(FRunner);
      FRunner := nil;
    end;
  FSawExit := False;
  FServiceExitCode := 0;
  try
    FRunner := TShellRunner.Create(cmd, workDir);
    FRunner.HideWindow := True;
    FRunner.AutoShowStdOut := False;
    FRunner.AutoShowStdErr := False;
    FRunner.OnStdOutLine := DoRunnerLine;
    FRunner.OnStdErrLine := DoRunnerLine;
    FRunner.OnExit := DoRunnerExit;
{$IFDEF MSWINDOWS}
    guard := StdGuardBegin;
    try
      if not FRunner.Start then
        begin
          FLastMessage := 'cannot start: ' + cmd + ' (work dir ' + workDir + ') [' +
            FRunner.LastError + ']';
          Trace(FLastMessage);
          Exit(False);
        end;
    finally
      StdGuardEnd(guard);
    end;
{$ELSE}
    if not FRunner.Start then
      begin
        FLastMessage := 'cannot start: ' + cmd + ' (work dir ' + workDir + ') [' +
          FRunner.LastError + ']';
        Exit(False);
      end;
{$ENDIF}
  except
    on E: Exception do
      begin
        FLastMessage := 'cannot start: ' + cmd + ' [' + E.Message + ']';
        Trace(FLastMessage);
        Exit(False);
      end;
  end;
  Inc(FLaunchCount);
  FStartedByUs := True;
  FLastMessage := 'launched: ' + cmd;
  Trace('launched: ' + cmd);
  Result := True;
end;

function TZSDServiceManager.EnsureRunning(out Msg: TPascalString): Boolean;
var
  info: TZSDServiceInfo;
  t0: UInt64;
  tail: string;
begin
  Result := False;
  // 1. Something already answers? Attach instead of launching a duplicate.
  if ProbeAlive(1500, info) then
    begin
      Msg := 'already running: ' + info.Summary;
      FLastMessage := Msg;
      Trace(Msg);
      Exit(True);
    end;

  // 2. Validate the configured paths with an explanation a user can act on.
  if (FCfg.ExePath = '') or (not FileExists(FCfg.ExePath)) then
    begin
      Msg := 'service executable not configured/found.' + #13#10 + FCfg.SearchNote;
      FLastMessage := Msg;
      Trace('ensure failed: exe not found');
      Exit(False);
    end;
  if FCfg.ModelsRoot = '' then
    begin
      Msg := 'models root not configured (set ZSDCPP_MODELS or use --models)';
      FLastMessage := Msg;
      Trace('ensure failed: models root empty');
      Exit(False);
    end;
  if not DirectoryExists(FCfg.ModelsRoot) then
    if not ForceDirectories(FCfg.ModelsRoot) then
      begin
        Msg := 'models root not found and cannot be created: ' + FCfg.ModelsRoot;
        FLastMessage := Msg;
        Trace('ensure failed: models root missing');
        Exit(False);
      end;
  // Make the full catalog visible even when no model weights are downloaded yet.
  ZSDSeedModelCatalog(FCfg.ModelsRoot, FCfg.ExePath);

  // 3. Launch and wait until the App publishes the info API.
  if not StartProcess then
    begin
      Msg := FLastMessage;
      Exit(False);
    end;
  t0 := NowMs64;
  repeat
    if FProbe <> nil then
      FProbe.Sync;
    if (FProbe <> nil) and LF.CheckApi(FCfg.App, ZSD_API_INFO) then
      begin
        if ProbeAlive(1200, info) then
          begin
            Msg := 'started: ' + info.Summary;
            FLastMessage := Msg;
            Trace(Msg);
            Exit(True);
          end;
      end;
    if FSawExit or (not RunnerAlive) then
      begin
        tail := ReadServiceLogTail(10);
        Msg := 'service exited before becoming ready (exit code ' +
          IntToStr(FServiceExitCode) + ')' + ' - see ' + FCfg.LogFile;
        if FServiceExitCode = ZSD_EXIT_BACKEND_UNAVAILABLE then
          Msg := Msg + #13#10 + '  exit 7 = requested backend is unavailable on this machine/build';
        if tail <> '' then
          Msg := Msg + #13#10 + '  last service log lines:' + tail;
        FLastMessage := Msg;
        Trace('ensure failed: process exited');
        FStartedByUs := False;
        Exit(False);
      end;
    Sleep(100);
  until (NowMs64 - t0) >= UInt64(FCfg.StartupTimeoutMs);

  Msg := 'service did not become ready within ' + IntToStr(FCfg.StartupTimeoutMs) +
    ' ms - see ' + FCfg.LogFile;
  FLastMessage := Msg;
  Trace('ensure failed: timeout');
  if FRunner <> nil then
    try
      FRunner.Terminate;
    except
    end;
  FStartedByUs := False;
  Result := False;
end;

function TZSDServiceManager.StopService(TimeoutMs: Integer): Boolean;
var
  t0: UInt64;
  asked: Boolean;
begin
  if not FStartedByUs then
    begin
      FLastMessage := 'service was not started by this manager; left running';
      Result := True;
      Exit;
    end;
  asked := False;
  if (FProbe <> nil) and ZSDMeshPrepared then
    begin
      asked := FProbe.Shutdown;
      Trace('shutdown asked=' + BoolToStr(asked, True));
    end;
  t0 := NowMs64;
  repeat
    if not RunnerAlive then
      begin
        FStartedByUs := False;
        FLastMessage := 'service stopped';
        Trace(FLastMessage);
        Exit(True);
      end;
    // WaitForExit polls the child handle and flips Running; plain Sleep never
    // notices the exit, which used to make StopService wait the full timeout.
    if FRunner <> nil then
      FRunner.WaitForExit(100)
    else
      Sleep(100);
  until (NowMs64 - t0) >= UInt64(TimeoutMs);
  // Still alive: fall back to terminating the process we launched.
  if FRunner <> nil then
    try
      FRunner.Terminate;
      FRunner.WaitForExit(500);
    except
    end;
  if not RunnerAlive then
    begin
      FStartedByUs := False;
      FLastMessage := 'service stopped (terminated after timeout)';
      Trace(FLastMessage);
      Exit(True);
    end;
  FLastMessage := 'service still running after ' + IntToStr(TimeoutMs) + ' ms';
  Trace(FLastMessage);
  Result := False;
end;

end.
