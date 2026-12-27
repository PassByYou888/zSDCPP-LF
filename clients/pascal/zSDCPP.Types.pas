unit zSDCPP.Types;
{ ============================================================================
  zSDCPP.Types - value types shared by every unit of the zSDCPP Pascal client
  (Stable Diffusion / FLUX / Z-Image / Qwen-Image through stable-diffusion.cpp).

  Records are what a Pascal program touches: service health (TZSDServiceInfo),
  the model catalog (TZSDModelInfo / TZSDModelList), one generation job
  (TZSDGenOptions -> TZSDGenResult) and the live job status (TZSDStatusInfo).
  Nothing here knows about LingoFuse, JSON or a GUI, so the unit compiles
  unchanged under Delphi and FPC/Lazarus.

  Text fields are TPascalString (the Z family string). For an LCL control use
  .Text (native string); for bytes on the wire or a UTF-8 file use .Bytes.
  ============================================================================ }
{$IFDEF FPC}
  {$MODE DELPHI}
{$ENDIF FPC}

interface

uses
  SysUtils, Classes,
  Z.Core, Z.PascalStrings, Z.UPascalStrings;

const
  { Default LingoFuse address published by zsd_lf_service.exe. }
  ZSD_DEFAULT_ENDPOINT   = 'ipc:zsd';
  ZSD_SERVICE_APP_NAME   = 'ZSD';
  ZSD_PROTOCOL_VERSION   = 1;
  ZSD_SERVICE_VERSION    = '0.1.0';

  { API names (the App "ZSD" registers exactly these). }
  ZSD_API_TXT2IMG     = 'txt2img';
  ZSD_API_IMG2IMG     = 'img2img';
  ZSD_API_GENERATE    = 'generate';
  ZSD_API_LIST_MODELS = 'list_models';
  ZSD_API_INFO        = 'info';
  ZSD_API_STATUS      = 'status';
  ZSD_API_SHUTDOWN    = 'shutdown';

  { --backend values understood by the service. }
  ZSD_BACKEND_AUTO = 'auto';
  ZSD_BACKEND_CPU  = 'cpu';
  ZSD_BACKEND_GPU  = 'gpu';

  { Image defaults (a model package in list_models may override them). }
  ZSD_DEFAULT_WIDTH  = 512;
  ZSD_DEFAULT_HEIGHT = 512;
  ZSD_DEFAULT_STEPS  = 20;
  ZSD_DEFAULT_CFG    = 7.0;
  ZSD_DEFAULT_SEED   = 42;
  ZSD_DEFAULT_STRENGTH = 0.75;
  ZSD_DEFAULT_SAMPLER = 'euler_a';
  ZSD_DEFAULT_SCHEDULER = 'discrete';

  { Suggested client-side timeouts (ms). Quality models on CPU can take
    minutes: keep Generate at 10 minutes. }
  ZSD_TIMEOUT_FAST_MS     = 15000;
  ZSD_TIMEOUT_INFO_MS     = 10000;
  ZSD_TIMEOUT_STATUS_MS   = 5000;
  ZSD_TIMEOUT_GENERATE_MS = 600000;
  ZSD_TIMEOUT_STARTUP_MS  = 180000;

  { Exit code the service uses when --backend gpu was asked on a machine or
    build without a usable CUDA device. }
  ZSD_EXIT_BACKEND_UNAVAILABLE = 7;

type
  TZSDStringArray = array of TPascalString;

  { One image written by a generation job. Path is absolute. }
  TZSDImageInfo = record
    Index: Integer;
    Path_: TPascalString;
    Width: Integer;
    Height: Integer;
    Channels: Integer;
    Bytes: Int64;
  end;

  { One entry of the model catalog (list_models). }
  TZSDModelInfo = record
    Id: TPascalString;
    Name: TPascalString;
    Family: TPascalString;
    Description_: TPascalString;
    Aliases: TZSDStringArray;
    Tags: TZSDStringArray;
    IsDefault: Boolean;
    Loaded: Boolean;
    Installed: Boolean;
    Kind: TPascalString;
    DefaultWidth: Integer;
    DefaultHeight: Integer;
    DefaultSteps: Integer;
    DefaultCfg: Double;
    DefaultSampler: TPascalString;
    DefaultScheduler: TPascalString;
    DefaultClipSkip: Integer;
    ApproxBytes: Int64;
    Path_: TPascalString;
    function Summary: TPascalString;
  end;

  TZSDModelList = record
    Ok: Boolean;
    Models: array of TZSDModelInfo;
    DefaultModel: TPascalString;
    ErrorCode: TPascalString;
    ErrorMessage: TPascalString;
    RawJSON: TPascalString;
    function Count: Integer;
    { Index of the model registered under id or alias, or -1. }
    function IndexOf(const IdOrAlias: string): Integer;
    function HasModel(const IdOrAlias: string): Boolean;
  end;

  { Service health and backend description (info). Backend is the selected
    compute backend ("cpu" or "cuda"); BackendVariant is which exe is running
    ("cpu" or "gpu"); BackendRequested is what the launcher asked for. }
  TZSDServiceInfo = record
    Ok: Boolean;
    Service: TPascalString;
    Version: TPascalString;
    SdCpp: TPascalString;
    SdVersion: TPascalString;
    SdRevision: TPascalString;
    Protocol: Integer;
    Backend: TPascalString;
    BackendVariant: TPascalString;
    BackendRequested: TPascalString;
    BackendNote: TPascalString;
    Device: TPascalString;
    DeviceIndex: Integer;
    CudaDeviceCount: Integer;
    AvailableBackends: TZSDStringArray;
    Devices: TPascalString;
    Threads: Integer;
    ModelsLoaded: Integer;
    ActiveModel: TPascalString;
    ModelsRoot: TPascalString;
    OutputDir: TPascalString;
    Endpoint: TPascalString;
    App: TPascalString;
    UptimeS: Double;
    Requests: Int64;
    Errors: Int64;
    Busy: Boolean;
    LastError: TPascalString;
    ErrorCode: TPascalString;
    ErrorMessage: TPascalString;
    RawJSON: TPascalString;
    function HasBackend(const Name: string): Boolean;
    function UsingGPU: Boolean;
    function Summary: TPascalString;
  end;

  { Live job status (status API; cheap to poll from a GUI timer). }
  TZSDStatusInfo = record
    Ok: Boolean;
    Busy: Boolean;
    Stage: TPascalString;      // idle | loading | sampling
    Step: Integer;
    TotalSteps: Integer;
    ElapsedMs: Double;
    ActiveModel: TPascalString;
    LastJob: TPascalString;
    LastError: TPascalString;
    Device: TPascalString;
    Backend: TPascalString;
    ErrorCode: TPascalString;
    ErrorMessage: TPascalString;
    RawJSON: TPascalString;
    function ProgressPercent: Integer;
    function Summary: TPascalString;
  end;

  { Generation request options. Every Has* flag says whether the client sends
    that field; when False the service uses its own (package) default.
    RawOptionsJSON is an optional JSON object string passed verbatim as the
    service "options" object (any stable-diffusion.cpp generation option key,
    for example "sample.eta":0.0 and "vae_tiling.enabled":true). Canonical
    fields win. }
  TZSDGenOptions = record
    Model: TPascalString;
    Prompt: TPascalString;
    NegativePrompt: TPascalString;
    Width: Integer;
    Height: Integer;
    Steps: Integer;
    CfgScale: Double;
    Seed: Int64;
    Sampler: TPascalString;
    Scheduler: TPascalString;
    ClipSkip: Integer;
    BatchCount: Integer;
    Strength: Double;
    FlowShift: Double;
    VaeTiling: Boolean;
    InitImage: TPascalString;
    MaskImage: TPascalString;
    OutputDir: TPascalString;
    Filename: TPascalString;
    RawOptionsJSON: TPascalString;
    HasWidth: Boolean;
    HasHeight: Boolean;
    HasSteps: Boolean;
    HasCfg: Boolean;
    HasSeed: Boolean;
    HasSampler: Boolean;
    HasScheduler: Boolean;
    HasClipSkip: Boolean;
    HasBatchCount: Boolean;
    HasStrength: Boolean;
    HasFlowShift: Boolean;
    HasVaeTiling: Boolean;
    function ModeText: TPascalString;
  end;

  { One generation call. Ok=False carries ErrorCode/ErrorMessage from the
    envelope instead of raising. }
  TZSDGenResult = record
    Ok: Boolean;
    Model: TPascalString;
    Family: TPascalString;
    Mode: TPascalString;       // txt2img | img2img
    Prompt: TPascalString;
    NegativePrompt: TPascalString;
    Width: Integer;
    Height: Integer;
    Steps: Integer;
    CfgScale: Double;
    Seed: Int64;
    Sampler: TPascalString;
    Scheduler: TPascalString;
    BatchCount: Integer;
    Images: array of TZSDImageInfo;
    ElapsedMs: Double;         // service-side generation elapsed_ms
    WallMs: Double;            // measured by the client
    Backend: TPascalString;
    BackendVariant: TPascalString;
    Device: TPascalString;
    SdVersion: TPascalString;
    SdRevision: TPascalString;
    ErrorCode: TPascalString;
    ErrorMessage: TPascalString;
    RawJSON: TPascalString;
    function Count: Integer;
    function FirstPath: TPascalString;
    function Summary: TPascalString;
  end;

{ Ready-to-use options with only Prompt (and optional Model) filled:
  the service then applies the model package defaults. }
function ZSDDefaultGenOptions(const Prompt: string = ''; const Model: string = 'auto'): TZSDGenOptions;

implementation

{ ---------------------------------------------------------------- records }

function TZSDModelInfo.Summary: TPascalString;
begin
  Result := Id;
  if Family <> '' then
    Result := Result + ' [' + Family + ']';
  if IsDefault then
    Result := Result + ' (default)';
  if Installed then
    Result := Result + '  ready'
  else
    Result := Result + '  not-downloaded';
  if Loaded then
    Result := Result + '  loaded'
  else
    Result := Result + '  not loaded';
  if (DefaultWidth > 0) and (DefaultHeight > 0) then
    Result := Result + '  ' + IntToStr(DefaultWidth) + 'x' + IntToStr(DefaultHeight) +
      ' steps=' + IntToStr(DefaultSteps) + ' cfg=' + FormatFloat('0.##', DefaultCfg);
end;

function TZSDModelList.Count: Integer;
begin
  Result := Length(Models);
end;

function TZSDModelList.IndexOf(const IdOrAlias: string): Integer;
var
  i, k: Integer;
begin
  Result := -1;
  for i := 0 to High(Models) do
    begin
      if SameText(string(Models[i].Id), IdOrAlias) then
        Exit(i);
      for k := 0 to High(Models[i].Aliases) do
        if SameText(string(Models[i].Aliases[k]), IdOrAlias) then
          Exit(i);
    end;
end;

function TZSDModelList.HasModel(const IdOrAlias: string): Boolean;
begin
  Result := IndexOf(IdOrAlias) >= 0;
end;

function TZSDServiceInfo.HasBackend(const Name: string): Boolean;
var
  i: Integer;
begin
  for i := 0 to High(AvailableBackends) do
    if SameText(string(AvailableBackends[i]), Name) then
      Exit(True);
  Result := False;
end;

function TZSDServiceInfo.UsingGPU: Boolean;
begin
  Result := SameText(string(Backend), 'cuda') or SameText(string(Backend), 'gpu');
end;

function TZSDServiceInfo.Summary: TPascalString;
begin
  if not Ok then
    begin
      Result := 'INFO FAILED: ' + ErrorCode + ': ' + ErrorMessage;
      Exit;
    end;
  Result := 'ZSD-LF ' + Version + '  variant=' + BackendVariant + '  backend=' + Backend +
    ' (' + BackendRequested + ' -> ' + Device + ')  sd.cpp=' + SdRevision +
    '  threads=' + IntToStr(Threads) + '  models=' + IntToStr(ModelsLoaded);
end;

function TZSDStatusInfo.ProgressPercent: Integer;
begin
  if (not Busy) or (TotalSteps <= 0) then
    Exit(0);
  Result := (Step * 100) div TotalSteps;
  if Result < 0 then Result := 0;
  if Result > 100 then Result := 100;
end;

function TZSDStatusInfo.Summary: TPascalString;
begin
  if not Ok then
    begin
      Result := 'STATUS FAILED: ' + ErrorCode + ': ' + ErrorMessage;
      Exit;
    end;
  if Busy then
    Result := 'busy ' + Stage + ' ' + IntToStr(Step) + '/' + IntToStr(TotalSteps) +
      '  ' + FormatFloat('0.0', ElapsedMs) + ' ms  model=' + ActiveModel
  else
    Result := 'idle  model=' + ActiveModel + '  last=' + LastJob;
end;

function TZSDGenOptions.ModeText: TPascalString;
begin
  if InitImage <> '' then
    Result := 'img2img'
  else
    Result := 'txt2img';
end;

function TZSDGenResult.Count: Integer;
begin
  Result := Length(Images);
end;

function TZSDGenResult.FirstPath: TPascalString;
begin
  if Length(Images) > 0 then
    Result := Images[0].Path_
  else
    Result := '';
end;

function TZSDGenResult.Summary: TPascalString;
begin
  if not Ok then
    begin
      Result := 'FAILED: ' + ErrorCode + ': ' + ErrorMessage;
      Exit;
    end;
  Result := '[' + Model + ' ' + Mode + ' ' + IntToStr(Width) + 'x' + IntToStr(Height) +
    ' steps=' + IntToStr(Steps) + ' cfg=' + FormatFloat('0.##', CfgScale) +
    ' seed=' + IntToStr(Seed) + ' img=' + IntToStr(Count) + '] ' +
    FormatFloat('0.0', ElapsedMs) + ' ms  ' + FirstPath;
end;

function ZSDDefaultGenOptions(const Prompt: string; const Model: string): TZSDGenOptions;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Model := Model;
  Result.Prompt := Prompt;
  Result.Sampler := ZSD_DEFAULT_SAMPLER;
  Result.Scheduler := ZSD_DEFAULT_SCHEDULER;
end;

end.