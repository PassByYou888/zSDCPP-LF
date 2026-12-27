unit zSDCPP.Protocol;
{ ============================================================================
  zSDCPP.Protocol - request builders and response parsers for the ZSD-LF v1
  JSON envelope (zsd_lf_service.exe, App "ZSD", protocol v1).

  Envelope (JSON objects, shown here without braces):
      success  ok=true, v=1, api, data, meta
      failure  ok=false, v=1, api, error.code, error.message, meta

  Parsers never raise: a malformed payload fills Ok=False with
  ErrorCode/ErrorMessage so a demo can always show what went wrong.
  ============================================================================ }
{$IFDEF FPC}
  {$MODE DELPHI}
{$ENDIF FPC}

interface

uses
  SysUtils, Classes,
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.Json, Z.UnicodeMixedLib, Z.ListEngine,
  zSDCPP.Types, zSDCPP.Json;

{ Wrap a params object into the v/seq/data envelope. Params is cloned. }
function ZSDWrapRequest(const Params: TZ_JsonObject; Seq: Integer = 0): TZ_JsonObject;

{ Build the "generate" / "txt2img" / "img2img" params object from options.
  Canonical fields are written according to the Has* flags; RawOptionsJSON is
  cloned into "options" so any stable-diffusion.cpp parameter passes through. }
procedure ZSDWriteGenParams(Params: TZ_JsonObject; const Opts: TZSDGenOptions);
function ZSDBuildGenerateRequest(const Opts: TZSDGenOptions; Seq: Integer = 0): TZ_JsonObject;

{ Envelope helpers. }
function ZSDEnvelopeOk(root: TZ_JsonObject): Boolean;
procedure ZSDReadError(root: TZ_JsonObject; out Code, Msg: TPascalString);
procedure ZSDErrorFromRaw(const Raw: TPascalString; out Code, Msg: TPascalString);

{ Parsers. WallMs is measured by the client and only stored for status lines. }
function ZSDParseGenerate(root: TZ_JsonObject; WallMs: Double;
  const Raw: TPascalString): TZSDGenResult;
function ZSDParseInfo(root: TZ_JsonObject; const Raw: TPascalString): TZSDServiceInfo;
function ZSDParseModelList(root: TZ_JsonObject; const Raw: TPascalString): TZSDModelList;
function ZSDParseStatus(root: TZ_JsonObject; const Raw: TPascalString): TZSDStatusInfo;

implementation

{ ---------------------------------------------------------------- builders }

function ZSDWrapRequest(const Params: TZ_JsonObject; Seq: Integer): TZ_JsonObject;
var
  inner: TZ_JsonString;
  dataObj: TZ_JsonObject;
begin
  Result := TZ_JsonObject.Create;
  Result.I['v'] := ZSD_PROTOCOL_VERSION;
  Result.I['seq'] := Seq;
  if Params = nil then
    Exit;
  // Clone through compact JSON: children are never shared between roots.
  inner := Params.ToJSONString(False);
  dataObj := Result.O['data'];
  dataObj.ParseText(inner, True);
end;

procedure ZSDWriteGenParams(Params: TZ_JsonObject; const Opts: TZSDGenOptions);
var
  rawRoot, optObj: TZ_JsonObject;
  inner: TZ_JsonString;
begin
  if Params = nil then
    Exit;
  if Opts.Model <> '' then
    ZSDSetS(Params, 'model', Opts.Model);
  if Opts.Prompt <> '' then
    ZSDSetS(Params, 'prompt', Opts.Prompt);
  if Opts.NegativePrompt <> '' then
    ZSDSetS(Params, 'negative_prompt', Opts.NegativePrompt);
  if Opts.HasWidth then ZSDSetI(Params, 'width', Opts.Width);
  if Opts.HasHeight then ZSDSetI(Params, 'height', Opts.Height);
  if Opts.HasSteps then ZSDSetI(Params, 'steps', Opts.Steps);
  if Opts.HasCfg then ZSDSetF(Params, 'cfg_scale', Opts.CfgScale);
  if Opts.HasSeed then ZSDSetI64(Params, 'seed', Opts.Seed);
  if Opts.HasSampler and (Opts.Sampler <> '') then ZSDSetS(Params, 'sampler', Opts.Sampler);
  if Opts.HasScheduler and (Opts.Scheduler <> '') then ZSDSetS(Params, 'scheduler', Opts.Scheduler);
  if Opts.HasClipSkip then ZSDSetI(Params, 'clip_skip', Opts.ClipSkip);
  if Opts.HasBatchCount then ZSDSetI(Params, 'batch_count', Opts.BatchCount);
  if Opts.HasStrength then ZSDSetF(Params, 'strength', Opts.Strength);
  if Opts.HasFlowShift then ZSDSetF(Params, 'flow_shift', Opts.FlowShift);
  if Opts.HasVaeTiling then ZSDSetB(Params, 'vae_tiling', Opts.VaeTiling);
  if Opts.InitImage <> '' then ZSDSetS(Params, 'init_image', Opts.InitImage);
  if Opts.MaskImage <> '' then ZSDSetS(Params, 'mask_image', Opts.MaskImage);
  if Opts.OutputDir <> '' then ZSDSetS(Params, 'output_dir', Opts.OutputDir);
  if Opts.Filename <> '' then ZSDSetS(Params, 'filename', Opts.Filename);
  if Opts.RawOptionsJSON <> '' then
    begin
      rawRoot := ZSDParseText(Opts.RawOptionsJSON);
      if rawRoot <> nil then
        try
          inner := rawRoot.ToJSONString(False);
          optObj := Params.O['options'];
          optObj.ParseText(inner, True);
        finally
          DisposeObject(rawRoot);
        end;
    end;
end;

function ZSDBuildGenerateRequest(const Opts: TZSDGenOptions; Seq: Integer): TZ_JsonObject;
var
  params: TZ_JsonObject;
begin
  params := TZ_JsonObject.Create;
  try
    ZSDWriteGenParams(params, Opts);
    Result := ZSDWrapRequest(params, Seq);
  finally
    DisposeObject(params);
  end;
end;

{ ---------------------------------------------------------------- envelope }

function ZSDEnvelopeOk(root: TZ_JsonObject): Boolean;
begin
  Result := (root <> nil) and ZSDGetB(root, 'ok', False);
end;

procedure ZSDReadError(root: TZ_JsonObject; out Code, Msg: TPascalString);
var
  errObj: TZ_JsonObject;
begin
  Code := 'protocol_error';
  Msg := 'service returned ok=false without an error object';
  if root = nil then
    begin
      Code := 'transport_error';
      Msg := 'empty or unparseable response';
      Exit;
    end;
  errObj := ZSDObj(root, 'error');
  if errObj <> nil then
    begin
      Code := ZSDGetS(errObj, 'code', 'unknown_error');
      Msg := ZSDGetS(errObj, 'message', '');
    end;
end;

procedure ZSDErrorFromRaw(const Raw: TPascalString; out Code, Msg: TPascalString);
var
  root: TZ_JsonObject;
begin
  Code := 'transport_error';
  Msg := 'empty response (service not running or call timed out)';
  if Raw = '' then
    Exit;
  root := ZSDParseText(Raw);
  if root = nil then
    begin
      Code := 'protocol_error';
      Msg := 'response is not JSON';
      Exit;
    end;
  try
    ZSDReadError(root, Code, Msg);
  finally
    DisposeObject(root);
  end;
end;

{ ---------------------------------------------------------------- parsers }

function ZSDParseGenerate(root: TZ_JsonObject; WallMs: Double;
  const Raw: TPascalString): TZSDGenResult;
var
  data, item: TZ_JsonObject;
  arr: TZ_JsonArray;
  i: Integer;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.RawJSON := Raw;
  if WallMs > 0 then
    Result.WallMs := WallMs;
  if root = nil then
    begin
      Result.ErrorCode := 'transport_error';
      Result.ErrorMessage := 'empty or unparseable response';
      Exit;
    end;
  if not ZSDEnvelopeOk(root) then
    begin
      ZSDReadError(root, Result.ErrorCode, Result.ErrorMessage);
      Exit;
    end;
  data := ZSDObj(root, 'data');
  if data = nil then
    begin
      Result.ErrorCode := 'protocol_error';
      Result.ErrorMessage := 'response has no data object';
      Exit;
    end;
  Result.Ok := True;
  Result.Model := ZSDGetS(data, 'model');
  Result.Family := ZSDGetS(data, 'family');
  Result.Mode := ZSDGetS(data, 'mode');
  Result.Prompt := ZSDGetS(data, 'prompt');
  Result.NegativePrompt := ZSDGetS(data, 'negative_prompt');
  Result.Width := ZSDGetI(data, 'width', 0);
  Result.Height := ZSDGetI(data, 'height', 0);
  Result.Steps := ZSDGetI(data, 'steps', 0);
  Result.CfgScale := ZSDGetF(data, 'cfg_scale', 0);
  Result.Seed := ZSDGetI64(data, 'seed', 0);
  Result.Sampler := ZSDGetS(data, 'sampler');
  Result.Scheduler := ZSDGetS(data, 'scheduler');
  Result.BatchCount := ZSDGetI(data, 'batch_count', 0);
  Result.ElapsedMs := ZSDGetF(data, 'elapsed_ms', 0);
  if not (Result.WallMs > 0) then
    Result.WallMs := Result.ElapsedMs;
  Result.Backend := ZSDGetS(data, 'backend');
  Result.BackendVariant := ZSDGetS(data, 'backend_variant');
  Result.Device := ZSDGetS(data, 'device');
  Result.SdVersion := ZSDGetS(data, 'sd_version');
  Result.SdRevision := ZSDGetS(data, 'sd_revision');
  arr := ZSDArr(data, 'images');
  if arr <> nil then
    begin
      SetLength(Result.Images, arr.Count);
      for i := 0 to arr.Count - 1 do
        begin
          item := arr.O[i];
          if item = nil then
            Continue;
          Result.Images[i].Index := ZSDGetI(item, 'index', i);
          Result.Images[i].Path_ := ZSDGetS(item, 'path');
          Result.Images[i].Width := ZSDGetI(item, 'width', 0);
          Result.Images[i].Height := ZSDGetI(item, 'height', 0);
          Result.Images[i].Channels := ZSDGetI(item, 'channels', 0);
          Result.Images[i].Bytes := ZSDGetI64(item, 'bytes', 0);
        end;
    end;
end;

function ZSDParseInfo(root: TZ_JsonObject; const Raw: TPascalString): TZSDServiceInfo;
var
  data: TZ_JsonObject;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.RawJSON := Raw;
  if root = nil then
    begin
      Result.ErrorCode := 'transport_error';
      Result.ErrorMessage := 'empty or unparseable response';
      Exit;
    end;
  if not ZSDEnvelopeOk(root) then
    begin
      ZSDReadError(root, Result.ErrorCode, Result.ErrorMessage);
      Exit;
    end;
  data := ZSDObj(root, 'data');
  if data = nil then
    begin
      Result.ErrorCode := 'protocol_error';
      Result.ErrorMessage := 'response has no data object';
      Exit;
    end;
  Result.Ok := True;
  Result.Service := ZSDGetS(data, 'service');
  Result.Version := ZSDGetS(data, 'version');
  Result.SdCpp := ZSDGetS(data, 'sd_cpp');
  Result.SdVersion := ZSDGetS(data, 'sd_version');
  Result.Protocol := ZSDGetI(data, 'protocol', 0);
  Result.Backend := ZSDGetS(data, 'backend');
  Result.BackendVariant := ZSDGetS(data, 'backend_variant');
  Result.BackendRequested := ZSDGetS(data, 'backend_requested');
  Result.BackendNote := ZSDGetS(data, 'backend_note');
  Result.Device := ZSDGetS(data, 'device');
  Result.DeviceIndex := ZSDGetI(data, 'device_index', 0);
  Result.CudaDeviceCount := ZSDGetI(data, 'cuda_device_count', 0);
  Result.AvailableBackends := ZSDGetStrArray(data, 'available_backends');
  Result.Devices := ZSDGetS(data, 'devices');
  Result.Threads := ZSDGetI(data, 'threads', 0);
  Result.ModelsLoaded := ZSDGetI(data, 'models_loaded', 0);
  Result.ActiveModel := ZSDGetS(data, 'active_model');
  Result.ModelsRoot := ZSDGetS(data, 'models_root');
  Result.OutputDir := ZSDGetS(data, 'output_dir');
  Result.Endpoint := ZSDGetS(data, 'endpoint');
  Result.App := ZSDGetS(data, 'app');
  Result.UptimeS := ZSDGetF(data, 'uptime_s', 0);
  Result.Requests := ZSDGetI64(data, 'requests', 0);
  Result.Errors := ZSDGetI64(data, 'errors', 0);
  Result.Busy := ZSDGetB(data, 'busy', False);
  Result.LastError := ZSDGetS(data, 'last_error');
  Result.SdRevision := ZSDGetS(data, 'sd_revision');
  if Result.SdRevision = '' then
    Result.SdRevision := ZSDGetS(data, 'sd_cpp');
end;

function ZSDParseModelList(root: TZ_JsonObject; const Raw: TPascalString): TZSDModelList;
var
  data, item, defs: TZ_JsonObject;
  arr: TZ_JsonArray;
  i: Integer;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.RawJSON := Raw;
  if root = nil then
    begin
      Result.ErrorCode := 'transport_error';
      Result.ErrorMessage := 'empty or unparseable response';
      Exit;
    end;
  if not ZSDEnvelopeOk(root) then
    begin
      ZSDReadError(root, Result.ErrorCode, Result.ErrorMessage);
      Exit;
    end;
  data := ZSDObj(root, 'data');
  if data = nil then
    begin
      Result.ErrorCode := 'protocol_error';
      Result.ErrorMessage := 'response has no data object';
      Exit;
    end;
  arr := ZSDArr(data, 'models');
  if arr = nil then
    begin
      Result.ErrorCode := 'protocol_error';
      Result.ErrorMessage := 'response data has no models array';
      Exit;
    end;
  Result.Ok := True;
  Result.DefaultModel := ZSDGetS(data, 'default', 'auto');
  SetLength(Result.Models, arr.Count);
  for i := 0 to arr.Count - 1 do
    begin
      item := arr.O[i];
      if item = nil then
        Continue;
      Result.Models[i].Id := ZSDGetS(item, 'id');
      Result.Models[i].Name := ZSDGetS(item, 'name');
      Result.Models[i].Family := ZSDGetS(item, 'family');
      Result.Models[i].Description_ := ZSDGetS(item, 'description');
      Result.Models[i].Aliases := ZSDGetStrArray(item, 'aliases');
      Result.Models[i].Tags := ZSDGetStrArray(item, 'tags');
      Result.Models[i].IsDefault := ZSDGetB(item, 'default', False);
      Result.Models[i].Loaded := ZSDGetB(item, 'loaded', False);
      Result.Models[i].Installed := ZSDGetB(item, 'installed', False);
      Result.Models[i].Kind := ZSDGetS(item, 'kind', 'image');
      Result.Models[i].ApproxBytes := ZSDGetI64(item, 'approx_bytes', 0);
      Result.Models[i].Path_ := ZSDGetS(item, 'path');
      defs := ZSDObj(item, 'defaults');
      if defs <> nil then
        begin
          Result.Models[i].DefaultWidth := ZSDGetI(defs, 'width', 0);
          Result.Models[i].DefaultHeight := ZSDGetI(defs, 'height', 0);
          Result.Models[i].DefaultSteps := ZSDGetI(defs, 'steps', 0);
          Result.Models[i].DefaultCfg := ZSDGetF(defs, 'cfg_scale', 0);
          Result.Models[i].DefaultSampler := ZSDGetS(defs, 'sampler');
          Result.Models[i].DefaultScheduler := ZSDGetS(defs, 'scheduler');
          Result.Models[i].DefaultClipSkip := ZSDGetI(defs, 'clip_skip', 0);
        end;
    end;
end;

function ZSDParseStatus(root: TZ_JsonObject; const Raw: TPascalString): TZSDStatusInfo;
var
  data: TZ_JsonObject;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.RawJSON := Raw;
  if root = nil then
    begin
      Result.ErrorCode := 'transport_error';
      Result.ErrorMessage := 'empty or unparseable response';
      Exit;
    end;
  if not ZSDEnvelopeOk(root) then
    begin
      ZSDReadError(root, Result.ErrorCode, Result.ErrorMessage);
      Exit;
    end;
  data := ZSDObj(root, 'data');
  if data = nil then
    begin
      Result.ErrorCode := 'protocol_error';
      Result.ErrorMessage := 'response has no data object';
      Exit;
    end;
  Result.Ok := True;
  Result.Busy := ZSDGetB(data, 'busy', False);
  Result.Stage := ZSDGetS(data, 'stage', 'idle');
  Result.Step := ZSDGetI(data, 'step', 0);
  Result.TotalSteps := ZSDGetI(data, 'total_steps', 0);
  Result.ElapsedMs := ZSDGetF(data, 'elapsed_ms', 0);
  Result.ActiveModel := ZSDGetS(data, 'active_model');
  Result.LastJob := ZSDGetS(data, 'last_job');
  Result.LastError := ZSDGetS(data, 'last_error');
  Result.Device := ZSDGetS(data, 'device');
  Result.Backend := ZSDGetS(data, 'backend');
end;

end.