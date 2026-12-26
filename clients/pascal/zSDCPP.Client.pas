unit zSDCPP.Client;
{ ============================================================================
  zSDCPP.Client - the Pascal side of the ZSD-LF image generation service.

  One TZSDClient object owns a reference to the process-wide LingoFuse client
  connection and turns JSON calls into typed records:

      Client := TZSDClient.Create(ZSD_DEFAULT_ENDPOINT, ZSD_SERVICE_APP_NAME);
      try
        if Client.Connect then
          begin
            R := Client.Generate(ZSDDefaultGenOptions('a red apple, studio photo'));
            // R.Ok, R.Images[0].Path_, R.ElapsedMs ...
          end;
      finally
        Client.Free;
      end;

  THREADING CONTRACT - read this before using the object from a GUI:
  * LingoFuse advances its network state on the thread that called
    PrepareDone. A GUI program pumps with Client.Sync from a timer (every
    20-50 ms). Calls block the calling thread, so a demo issues them from a
    worker thread and updates the UI when the result lands.
  * Connect / CallRaw / Sync are serialised by an internal critical section.
  * LingoFuse can be prepared only once per process. The mesh state is shared
    and reference counted: the last Disconnect tears it down. A service
    manager and a form client can therefore coexist in one process.
  ============================================================================ }
{$IFDEF FPC}
  {$MODE DELPHI}
{$ENDIF FPC}

interface

uses
  SysUtils, Classes, SyncObjs,
  {$IFDEF MSWINDOWS}
  {$IFDEF FPC}Windows{$ELSE}Winapi.Windows{$ENDIF},
  {$ENDIF}
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.Json, Z.UnicodeMixedLib, Z.ListEngine,
  lingofuse_import, lingofuse_helper,
  zSDCPP.Types, zSDCPP.Json, zSDCPP.Protocol;

type
  TZSDClient = class(TCore_Object)
  private
    FEndpoint: string;
    FServiceApp: string;
    FLock: TCritical;
    FConnected: Boolean;
    FPreparedAttempt: Boolean;
    FQuiet: Boolean;
    FWarm: Boolean;
    FSeq: Integer;
    FLastError: TPascalString;
    FLastRaw: TPascalString;
    FCallCount: Integer;
    FTimeoutCount: Integer;
    function NextSeq: Integer;
    function CallBytes(const Api: string; const ReqBytes: TBytes; TimeoutMs: uint64): TPascalString;
  public
    constructor Create(const Endpoint: string = ZSD_DEFAULT_ENDPOINT;
      const ServiceApp: string = ZSD_SERVICE_APP_NAME);
    destructor Destroy; override;

    { Prepare the process-wide LingoFuse client. Idempotent.
      SettleMs > 0 pumps the async link for that long before returning; GUI
      callers should pass 0 and pump with Sync instead. }
    function Connect(SettleMs: Integer = 0): Boolean;
    { Pump the LingoFuse network (call from a GUI timer). }
    procedure Sync;
    { Release this client's hold on the mesh; the last one tears it down. }
    procedure Disconnect;
    { Wait until the service publishes the ApiName on this App. }
    function WaitForApi(const ApiName: string; TimeoutMs: Integer = 15000): Boolean;
    { Cheap liveness check: is the service App publishing 'info'? }
    function ServicePresent(TimeoutMs: Integer = 800): Boolean;
    { info with an empty body; True when the service answered ok. }
    function Ping(TimeoutMs: uint64 = ZSD_TIMEOUT_INFO_MS): Boolean;

    { Raw JSON round trips. Return the UTF-8 response text ('' on transport
      failure, with LastError set). None of these raise. }
    function CallRaw(const Api: string; Request: TZ_JsonObject;
      TimeoutMs: uint64 = ZSD_TIMEOUT_GENERATE_MS): TPascalString;
    function CallRawText(const Api: string; const RequestJson: TPascalString;
      TimeoutMs: uint64 = ZSD_TIMEOUT_GENERATE_MS): TPascalString;

    { Typed wrappers (protocol v1). Generate picks img2img when
      Opts.InitImage <> '' and txt2img otherwise. }
    function Generate(const Opts: TZSDGenOptions;
      TimeoutMs: uint64 = ZSD_TIMEOUT_GENERATE_MS): TZSDGenResult;
    function GenerateText(const Prompt: string; const Model: string = 'auto';
      TimeoutMs: uint64 = ZSD_TIMEOUT_GENERATE_MS): TZSDGenResult;
    function Txt2Img(const Opts: TZSDGenOptions;
      TimeoutMs: uint64 = ZSD_TIMEOUT_GENERATE_MS): TZSDGenResult;
    function Img2Img(const Opts: TZSDGenOptions;
      TimeoutMs: uint64 = ZSD_TIMEOUT_GENERATE_MS): TZSDGenResult;
    function ListModels(TimeoutMs: uint64 = ZSD_TIMEOUT_INFO_MS): TZSDModelList;
    function Info(TimeoutMs: uint64 = ZSD_TIMEOUT_INFO_MS): TZSDServiceInfo;
    function Status(TimeoutMs: uint64 = ZSD_TIMEOUT_STATUS_MS): TZSDStatusInfo;
    function Shutdown: Boolean;

    property Connected: Boolean read FConnected;
    property Endpoint: string read FEndpoint;
    property ServiceApp: string read FServiceApp;
    property LastError: TPascalString read FLastError;
    property LastRaw: TPascalString read FLastRaw;
    property CallCount: Integer read FCallCount;
    property TimeoutCount: Integer read FTimeoutCount;
  end;

  { Compatibility alias. }
  TZSDLFClient = TZSDClient;

var
  { Process-wide mesh state (shared by every TZSDClient in this process). }
  ZSDMeshPrepared: Boolean = False;
  ZSDMeshRefCount: Integer = 0;

implementation

const
  ZSD_CONNECT_WAIT_MS = 5000;
  { With Wait_Connection_ReadyOk off the link settles asynchronously; the
    first call right after PrepareDone can miss the service. These retries
    (each pumping LF.Sync) cover that window. }
  ZSD_WARM_RETRIES = 48;
  ZSD_WARM_RETRY_DELAY_MS = 250;

function NowMs64: UInt64;
begin
{$IFDEF MSWINDOWS}
  Result := GetTickCount64;
{$ELSE}
  Result := UInt64(Trunc(Now * 86400000));
{$ENDIF}
end;

constructor TZSDClient.Create(const Endpoint, ServiceApp: string);
begin
  inherited Create;
  FEndpoint := Endpoint;
  FServiceApp := ServiceApp;
  FLock := TCritical.Create;
  FConnected := False;
  FPreparedAttempt := False;
  FQuiet := True;
  FWarm := True;
  FSeq := 0;
  FCallCount := 0;
  FTimeoutCount := 0;
end;

destructor TZSDClient.Destroy;
begin
  if FConnected or FPreparedAttempt then
    Disconnect;
  DisposeObject(FLock);
  inherited Destroy;
end;

function TZSDClient.NextSeq: Integer;
begin
  Inc(FSeq);
  Result := FSeq;
end;

function TZSDClient.Connect(SettleMs: Integer): Boolean;
var
  t0: UInt64;
begin
  FLock.Acquire;
  try
    if FConnected then
      Exit(True);
    if ZSDMeshPrepared then
      begin
        Inc(ZSDMeshRefCount);
        FConnected := True;
        FWarm := False;
        Exit(True);
      end;

    // Quiet keeps the LF banner off the console; Wait_Connection_ReadyOk off
    // makes PrepareDone return at once instead of blocking for seconds.
    LF.Set_Opt_Quiet(FQuiet);
    // Wait_Connection_ReadyOk=False: PrepareDone returns at once and the IPC
    // link settles asynchronously. This is required so a client can exist
    // before the service does (Service.Manager launches the service after
    // the first probe failed). CallBytes never issues LF_Call until
    // LF.CheckApi reports the target API published, which avoids the race
    // where a call sent on a half-open link is lost and the server logs
    // "Service Link Succeeded" followed by a 10s peer timeout.
    LF.Set_Opt_Wait_Connection_ReadyOk(False);
    LF.Set_Opt_Wait_Connection_Timeout(ZSD_CONNECT_WAIT_MS);
    LF.ResetPrepare;
    FPreparedAttempt := True;
    if LF.PrepareClient(FEndpoint, nil) < 0 then
      begin
        FLastError := 'LF_PrepareClient rejected the address: ' + FEndpoint;
        FPreparedAttempt := False;
        Exit(False);
      end;
    if not LF.PrepareDone then
      begin
        FLastError := 'LF_PrepareDone failed (service not running?): ' + FEndpoint;
        try
          LF.ExitMainThread;
        except
        end;
        try
          LF.Shutdown;
        except
        end;
        FPreparedAttempt := False;
        Exit(False);
      end;
    ZSDMeshPrepared := True;
    ZSDMeshRefCount := 1;
    if SettleMs > 0 then
      begin
        t0 := NowMs64;
        while (NowMs64 - t0) < UInt64(SettleMs) do
          begin
            LF.Sync;
            Sleep(20);
          end;
      end;
    FConnected := True;
    FWarm := True;
    FLastError := '';
    Result := True;
  finally
    FLock.Release;
  end;
end;

procedure TZSDClient.Sync;
begin
  if FConnected then
    LF.Sync;
end;

procedure TZSDClient.Disconnect;
begin
  FLock.Acquire;
  try
    if FConnected or FPreparedAttempt then
      begin
        if ZSDMeshRefCount > 1 then
          Dec(ZSDMeshRefCount)
        else
          begin
            try
              LF.ExitMainThread;
              LF.Shutdown;
            except
            end;
            ZSDMeshPrepared := False;
            ZSDMeshRefCount := 0;
          end;
        FConnected := False;
        FPreparedAttempt := False;
        FWarm := True;
      end;
  finally
    FLock.Release;
  end;
end;

function TZSDClient.WaitForApi(const ApiName: string; TimeoutMs: Integer): Boolean;
var
  t0: UInt64;
begin
  Result := False;
  if not Connect then
    Exit;
  t0 := NowMs64;
  repeat
    LF.Sync;
    if LF.CheckApi(FServiceApp, ApiName) then
      Exit(True);
    Sleep(50);
  until (NowMs64 - t0) >= UInt64(TimeoutMs);
end;

function TZSDClient.ServicePresent(TimeoutMs: Integer): Boolean;
var
  t0: UInt64;
begin
  Result := False;
  if not Connect then
    Exit;
  t0 := NowMs64;
  repeat
    LF.Sync;
    if LF.CheckApi(FServiceApp, ZSD_API_INFO) then
      Exit(True);
    Sleep(40);
  until (NowMs64 - t0) >= UInt64(TimeoutMs);
end;

function TZSDClient.Ping(TimeoutMs: uint64): Boolean;
var
  r: TZSDServiceInfo;
begin
  r := Info(TimeoutMs);
  Result := r.Ok;
end;

function TZSDClient.CallBytes(const Api: string; const ReqBytes: TBytes;
  TimeoutMs: uint64): TPascalString;
var
  hnd, res: LF.TDataHandle;
  resBytes: TBytes;
  attempt, attempts: Integer;
  isLeaving, gotIt: Boolean;
begin
  Result := '';
  if not Connect then
    Exit;

  isLeaving := SameText(Api, ZSD_API_SHUTDOWN);
  FLock.Acquire;
  try
    Inc(FCallCount);
    if FWarm and (not isLeaving) then
      attempts := ZSD_WARM_RETRIES
    else
      attempts := 1;
    gotIt := False;
    for attempt := 1 to attempts do
      begin
        LF.Sync;
        // Only issue the call when the service has actually published this
        // API on the (still settling) IPC link; a call sent earlier is
        // dropped and the server waits 10s for the payload before closing.
        if not LF.CheckApi(FServiceApp, Api) then
          begin
            if attempt < attempts then
              Sleep(ZSD_WARM_RETRY_DELAY_MS);
            Continue;
          end;
        hnd := LF.TDataHandle.Create(Api);
        try
          hnd.WriteStringBytes(ReqBytes);
          res := LF.CallApp(FServiceApp, hnd, TimeoutMs);
          try
            if (res <> nil) and (res.Handle <> nil) then
              begin
                resBytes := res.ReadStringBytes();
                // Empty body means the async link is still settling (or the
                // service vanished); treat it as a miss, never as an answer.
                if Length(resBytes) > 0 then
                  begin
                    Result.Bytes := resBytes;
                    FLastRaw := Result;
                    FLastError := '';
                    gotIt := True;
                  end;
              end;
          finally
            if res <> nil then
              res.Free;
          end;
        finally
          hnd.Free;
        end;
        if gotIt then
          begin
            FWarm := False;
            Break;
          end;
        if attempt < attempts then
          Sleep(ZSD_WARM_RETRY_DELAY_MS);
      end;
    if not gotIt then
      begin
        Inc(FTimeoutCount);
        FLastError := 'call timed out or service vanished: ' + Api;
      end;
  finally
    FLock.Release;
  end;
end;

function TZSDClient.CallRawText(const Api: string; const RequestJson: TPascalString;
  TimeoutMs: uint64): TPascalString;
begin
  Result := CallBytes(Api, RequestJson.Bytes, TimeoutMs);
end;

function TZSDClient.CallRaw(const Api: string; Request: TZ_JsonObject;
  TimeoutMs: uint64): TPascalString;
begin
  Result := CallBytes(Api, ZSDJsonBytes(Request), TimeoutMs);
end;

function TZSDClient.Generate(const Opts: TZSDGenOptions;
  TimeoutMs: uint64): TZSDGenResult;
var
  req: TZ_JsonObject;
  raw: TPascalString;
  root: TZ_JsonObject;
  t0: UInt64;
  wall: Double;
begin
  t0 := NowMs64;
  req := ZSDBuildGenerateRequest(Opts, NextSeq);
  try
    raw := CallRaw(ZSD_API_GENERATE, req, TimeoutMs);
  finally
    DisposeObject(req);
  end;
  wall := Int64(NowMs64 - t0);  // via signed Int64: direct QWord->Double gave NaN under FPC 3.2.2
  root := ZSDParseText(raw);
  try
    Result := ZSDParseGenerate(root, wall, raw);
  finally
    if root <> nil then
      DisposeObject(root);
  end;
end;

function TZSDClient.GenerateText(const Prompt: string; const Model: string;
  TimeoutMs: uint64): TZSDGenResult;
var
  opts: TZSDGenOptions;
begin
  opts := ZSDDefaultGenOptions(Prompt, Model);
  Result := Generate(opts, TimeoutMs);
end;

function TZSDClient.Txt2Img(const Opts: TZSDGenOptions;
  TimeoutMs: uint64): TZSDGenResult;
var
  req: TZ_JsonObject;
  raw: TPascalString;
  root: TZ_JsonObject;
  t0: UInt64;
  wall: Double;
begin
  t0 := NowMs64;
  req := ZSDBuildGenerateRequest(Opts, NextSeq);
  try
    raw := CallRaw(ZSD_API_TXT2IMG, req, TimeoutMs);
  finally
    DisposeObject(req);
  end;
  wall := Int64(NowMs64 - t0);  // via signed Int64: direct QWord->Double gave NaN under FPC 3.2.2
  root := ZSDParseText(raw);
  try
    Result := ZSDParseGenerate(root, wall, raw);
  finally
    if root <> nil then
      DisposeObject(root);
  end;
end;

function TZSDClient.Img2Img(const Opts: TZSDGenOptions;
  TimeoutMs: uint64): TZSDGenResult;
var
  req: TZ_JsonObject;
  raw: TPascalString;
  root: TZ_JsonObject;
  t0: UInt64;
  wall: Double;
begin
  t0 := NowMs64;
  req := ZSDBuildGenerateRequest(Opts, NextSeq);
  try
    raw := CallRaw(ZSD_API_IMG2IMG, req, TimeoutMs);
  finally
    DisposeObject(req);
  end;
  wall := Int64(NowMs64 - t0);  // via signed Int64: direct QWord->Double gave NaN under FPC 3.2.2
  root := ZSDParseText(raw);
  try
    Result := ZSDParseGenerate(root, wall, raw);
  finally
    if root <> nil then
      DisposeObject(root);
  end;
end;

function TZSDClient.ListModels(TimeoutMs: uint64): TZSDModelList;
var
  req: TZ_JsonObject;
  raw: TPascalString;
  root: TZ_JsonObject;
begin
  req := ZSDNewObject;
  try
    raw := CallRaw(ZSD_API_LIST_MODELS, req, TimeoutMs);
  finally
    DisposeObject(req);
  end;
  root := ZSDParseText(raw);
  try
    Result := ZSDParseModelList(root, raw);
  finally
    if root <> nil then
      DisposeObject(root);
  end;
end;

function TZSDClient.Info(TimeoutMs: uint64): TZSDServiceInfo;
var
  req: TZ_JsonObject;
  raw: TPascalString;
  root: TZ_JsonObject;
begin
  req := ZSDNewObject;
  try
    raw := CallRaw(ZSD_API_INFO, req, TimeoutMs);
  finally
    DisposeObject(req);
  end;
  root := ZSDParseText(raw);
  try
    Result := ZSDParseInfo(root, raw);
  finally
    if root <> nil then
      DisposeObject(root);
  end;
end;

function TZSDClient.Status(TimeoutMs: uint64): TZSDStatusInfo;
var
  req: TZ_JsonObject;
  raw: TPascalString;
  root: TZ_JsonObject;
begin
  req := ZSDNewObject;
  try
    raw := CallRaw(ZSD_API_STATUS, req, TimeoutMs);
  finally
    DisposeObject(req);
  end;
  root := ZSDParseText(raw);
  try
    Result := ZSDParseStatus(root, raw);
  finally
    if root <> nil then
      DisposeObject(root);
  end;
end;

function TZSDClient.Shutdown: Boolean;
var
  req: TZ_JsonObject;
  raw: TPascalString;
  root: TZ_JsonObject;
begin
  req := ZSDNewObject;
  try
    raw := CallRaw(ZSD_API_SHUTDOWN, req, 5000);
  finally
    DisposeObject(req);
  end;
  root := ZSDParseText(raw);
  try
    Result := ZSDEnvelopeOk(root);
  finally
    if root <> nil then
      DisposeObject(root);
  end;
end;

end.