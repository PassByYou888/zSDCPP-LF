program zsd_cli;
{ ============================================================================
  zsd_cli - console front end for the ZSD-LF passthrough service
  (zsd_lf_service.exe / stable-diffusion.cpp).

  Examples
      zsd_cli.exe info
      zsd_cli.exe models
      zsd_cli.exe gen --prompt "a red apple on a wooden table, studio photo" \
                      --model sd-turbo --width 512 --height 512 --steps 1 \
                      --cfg 1.0 --seed 42 --json out.json
      zsd_cli.exe gen --prompt "..." --init input.png --strength 0.6
      zsd_cli.exe raw status
      zsd_cli.exe shutdown

  The CLI attaches to a running service or launches the one next to the exe
  (gpu\zsd_lf_service.exe when present, else cpu\zsd_lf_service.exe) through
  TZSDServiceManager. Exit codes: 0 ok, 2 request failed, 3 argument error,
  4 service unavailable.

  The program never calls Halt: every command returns its exit code through
  Dispatch(), the outer finally frees the client (which tears the LingoFuse
  mesh down through Client.Disconnect) and the process ends naturally.
  ============================================================================ }
{$IFDEF FPC}
  {$MODE DELPHI}{$H+}
{$ENDIF}
{$APPTYPE CONSOLE}

uses
  SysUtils, Classes, DateUtils, fphttpclient,
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.Json, Z.UnicodeMixedLib, Z.ListEngine,
  zSDCPP.Types, zSDCPP.Json, zSDCPP.Protocol, zSDCPP.Client, zSDCPP.Service.Manager,
  zSDCPP.MCP;

type
  TCli = class
  public
    Command: string;
    Endpoint: string;
    App: string;
    Backend: string;
    JsonOut: string;
    ServiceLog: string;
    NoStart: Boolean;
    TimeoutMs: Integer;
    Opts: TZSDGenOptions;
    RawApi: string;
    RawBody: TPascalString;
    ApiUrl: string;
    ApiToken: string;
    JobId: string;
    WaitApi: Boolean;
    IncludeData: Boolean;
    SaveImages: Boolean;
    CallbackUrl: string;
    CallbackToken: string;
    ApiTimeoutSec: Integer;
    JobTimeoutSec: Integer;
    ImageIndex: Integer;
    constructor Create;
    procedure ParseArgs;
    function MakeConfig: TZSDServiceConfig;
  end;

  EArgError = class(Exception);

constructor TCli.Create;
begin
  Command := '';
  Endpoint := ZSD_DEFAULT_ENDPOINT;
  App := ZSD_SERVICE_APP_NAME;
  Backend := ZSD_BACKEND_AUTO;
  JsonOut := '';
  ServiceLog := '';
  NoStart := False;
  TimeoutMs := ZSD_TIMEOUT_GENERATE_MS;
  Opts := ZSDDefaultGenOptions('', 'auto');
  RawApi := '';
  RawBody := '{}';
  ApiUrl := 'http://127.0.0.1:8795';
  ApiToken := '';
  JobId := '';
  WaitApi := False;
  IncludeData := False;
  SaveImages := False;
  CallbackUrl := '';
  CallbackToken := '';
  ApiTimeoutSec := 0;      // 0 = wait forever (for api-wait / api-gen --wait)
  JobTimeoutSec := 0;      // 0 = job execution has no timeout
  ImageIndex := 0;
end;

function NextArg(const argv: array of string; var i: Integer; const Name: string): string;
begin
  Inc(i);
  if i > High(argv) then
    raise EArgError.Create('missing value for ' + Name);
  Result := argv[i];
end;

procedure TCli.ParseArgs;
var
  i: Integer;
  a, v: string;
begin
  if ParamCount < 1 then
    begin
      Command := 'help';
      Exit;
    end;
  Command := LowerCase(Trim(ParamStr(1)));
  if Command = '--help' then
    begin
      Command := 'help';
      Exit;
    end;
  if Command = '-h' then
    begin
      Command := 'help';
      Exit;
    end;
  if Command = '/?' then
    begin
      Command := 'help';
      Exit;
    end;
  if (Command = 'raw') and (ParamCount >= 2) then
    begin
      RawApi := ParamStr(2);
      i := 2;
    end
  else
    i := 1;
  while i < ParamCount do
    begin
      Inc(i);
      a := LowerCase(ParamStr(i));
      if a = '--help' then begin Command := 'help'; Continue; end;
      if a = '--no-start' then begin NoStart := True; Continue; end;
      if a = '--vae-tiling' then begin Opts.HasVaeTiling := True; Opts.VaeTiling := True; Continue; end;
      if a = '--wait' then begin WaitApi := True; Continue; end;
      if a = '--include-data' then begin IncludeData := True; Continue; end;
      if a = '--save-images' then begin SaveImages := True; Continue; end;
      if i >= ParamCount then raise EArgError.Create('missing value for ' + a);
      Inc(i);
      v := ParamStr(i);
      if a = '--endpoint' then Endpoint := v
      else if a = '--app' then App := v
      else if a = '--backend' then Backend := LowerCase(Trim(v))
      else if a = '--json' then JsonOut := v
      else if a = '--service-log' then ServiceLog := v
      else if a = '--api-url' then ApiUrl := v
      else if a = '--api-token' then ApiToken := v
      else if a = '--id' then JobId := v
      else if a = '--callback-url' then CallbackUrl := v
      else if a = '--callback-token' then CallbackToken := v
      else if a = '--api-timeout' then ApiTimeoutSec := StrToIntDef(v, 0)
      else if a = '--job-timeout' then JobTimeoutSec := StrToIntDef(v, 0)
      else if a = '--index' then ImageIndex := StrToIntDef(v, 0)
      else if (a = '--timeout') and (Copy(Command, 1, 4) = 'api-') then
        ApiTimeoutSec := StrToIntDef(v, 0)
      else if a = '--timeout' then TimeoutMs := StrToIntDef(v, TimeoutMs)
      else if a = '--count' then begin Opts.HasBatchCount := True; Opts.BatchCount := StrToIntDef(v, 1); end
      else if a = '--prompt' then Opts.Prompt := TPascalString(v)
      else if a = '--negative' then Opts.NegativePrompt := TPascalString(v)
      else if a = '--model' then Opts.Model := TPascalString(v)
      else if a = '--width' then begin Opts.HasWidth := True; Opts.Width := StrToIntDef(v, 512); end
      else if a = '--height' then begin Opts.HasHeight := True; Opts.Height := StrToIntDef(v, 512); end
      else if a = '--steps' then begin Opts.HasSteps := True; Opts.Steps := StrToIntDef(v, 20); end
      else if a = '--cfg' then begin Opts.HasCfg := True; Opts.CfgScale := StrToFloatDef(v, 7.0); end
      else if a = '--seed' then begin Opts.HasSeed := True; Opts.Seed := StrToInt64Def(v, 42); end
      else if a = '--sampler' then begin Opts.HasSampler := True; Opts.Sampler := TPascalString(v); end
      else if a = '--scheduler' then begin Opts.HasScheduler := True; Opts.Scheduler := TPascalString(v); end
      else if a = '--clip-skip' then begin Opts.HasClipSkip := True; Opts.ClipSkip := StrToIntDef(v, 0); end
      else if a = '--batch' then begin Opts.HasBatchCount := True; Opts.BatchCount := StrToIntDef(v, 1); end
      else if a = '--strength' then begin Opts.HasStrength := True; Opts.Strength := StrToFloatDef(v, 0.75); end
      else if a = '--flow-shift' then begin Opts.HasFlowShift := True; Opts.FlowShift := StrToFloatDef(v, 0); end
      else if a = '--init' then Opts.InitImage := TPascalString(v)
      else if a = '--mask' then Opts.MaskImage := TPascalString(v)
      else if a = '--out-dir' then Opts.OutputDir := TPascalString(v)
      else if a = '--filename' then Opts.Filename := TPascalString(v)
      else if a = '--options' then Opts.RawOptionsJSON := TPascalString(v)
      else if a = '--body' then RawBody := TPascalString(v)
      else raise EArgError.Create('unknown option: ' + a);
    end;
  // Raster argv encoding: ParamStr returns the active ANSI/Unicode string; TPascalString(v) carries it.
end;

function TCli.MakeConfig: TZSDServiceConfig;
begin
  Result := ZSDDefaultServiceConfig('', Backend, ServiceLog);
  Result.Endpoint := Endpoint;
  Result.App := App;
  if ServiceLog = '' then
    Result.LogFile := IncludeTrailingPathDelimiter(ExtractFileDir(ParamStr(0))) + 'zsd_lf_service.log';
end;

procedure SaveJsonOut(const Path: string; const Raw: TPascalString);
var
  fs: TFileStream;
  bytes: TBytes;
begin
  if Path = '' then
    Exit;
  bytes := Raw.Bytes;
  fs := TFileStream.Create(Path, fmCreate);
  try
    if Length(bytes) > 0 then
      fs.WriteBuffer(bytes[0], Length(bytes));
  finally
    fs.Free;
  end;
end;

function ApiBase(const Cli: TCli): string;
begin
  Result := Trim(Cli.ApiUrl);
  while (Length(Result) > 1) and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
  if Result = '' then Result := 'http://127.0.0.1:8795';
end;

function ApiHttp(const Method, Url, Token, Body: string; TimeoutMs: Integer;
  out Status: Integer; out Resp, Err: string): Boolean;
var
  Client: TFPHTTPClient;
  MS: TMemoryStream;
  SendBody: string;
begin
  Result := False;
  Status := 0;
  Resp := '';
  Err := '';
  Client := TFPHTTPClient.Create(nil);
  MS := TMemoryStream.Create;
  try
    try
      Client.ConnectTimeout := 5000;
      if TimeoutMs > 0 then Client.IOTimeout := TimeoutMs;
      Client.AddHeader('Accept', 'application/json');
      Client.AddHeader('User-Agent', 'zsd-cli/2.1');
      if Token <> '' then
        begin
          Client.AddHeader('Authorization', 'Bearer ' + Token);
          Client.AddHeader('X-API-Key', Token);
        end;
      if UpperCase(Method) = 'POST' then
        begin
          if Body = '' then
            SendBody := '{}'
          else
            SendBody := Body;
          Client.AddHeader('Content-Type', 'application/json');
          MS.WriteBuffer(SendBody[1], Length(SendBody));
          MS.Position := 0;
          Client.RequestBody := MS;
          Resp := string(Client.Post(Url));
        end
      else
        Resp := string(Client.Get(Url));
      Status := Client.ResponseStatusCode;
      Result := True;
    except
      on E: Exception do Err := E.ClassName + ': ' + E.Message;
    end;
  finally
    MS.Free;
    Client.Free;
  end;
end;

function ApiDownload(const Url, Token: string; out Status: Integer;
  out Data, Err: string): Boolean;
var
  Client: TFPHTTPClient;
  MS: TMemoryStream;
  N: Int64;
begin
  Result := False;
  Status := 0;
  Data := '';
  Err := '';
  Client := TFPHTTPClient.Create(nil);
  MS := TMemoryStream.Create;
  try
    try
      Client.ConnectTimeout := 5000;
      Client.IOTimeout := 60000;
      if Token <> '' then
        begin
          Client.AddHeader('Authorization', 'Bearer ' + Token);
          Client.AddHeader('X-API-Key', Token);
        end;
      Client.Get(Url, MS);
      Status := Client.ResponseStatusCode;
      N := MS.Size;
      SetLength(Data, N);
      if N > 0 then
        begin
          MS.Position := 0;
          MS.ReadBuffer(Data[1], N);
        end;
      Result := (Status >= 200) and (Status < 300);
    except
      on E: Exception do Err := E.ClassName + ': ' + E.Message;
    end;
  finally
    MS.Free;
    Client.Free;
  end;
end;

procedure AddJStr(Root: TZSDMCPJson; const Key, Value: string);
var
  N: TZSDMCPJson;
begin
  N := Root.AddObjectItem(Key, jkString);
  N.StrVal := Value;
end;

procedure AddJInt(Root: TZSDMCPJson; const Key: string; Value: Int64);
var
  N: TZSDMCPJson;
begin
  N := Root.AddObjectItem(Key, jkNumber);
  N.NumVal := Value;
end;

procedure AddJNum(Root: TZSDMCPJson; const Key: string; Value: Double);
var
  N: TZSDMCPJson;
begin
  N := Root.AddObjectItem(Key, jkNumber);
  N.NumVal := Value;
end;

procedure AddJBool(Root: TZSDMCPJson; const Key: string; Value: Boolean);
var
  N: TZSDMCPJson;
begin
  N := Root.AddObjectItem(Key, jkBool);
  N.BoolVal := Value;
end;

function BuildApiJobJson(Cli: TCli): string;
var
  Root, OptRoot: TZSDMCPJson;
  JErr: string;
begin
  Result := '';
  Root := JsonObj;
  OptRoot := nil;
  try
    AddJStr(Root, 'prompt', string(Cli.Opts.Prompt));
    if string(Cli.Opts.NegativePrompt) <> '' then
      AddJStr(Root, 'negative_prompt', string(Cli.Opts.NegativePrompt));
    if string(Cli.Opts.Model) <> '' then
      AddJStr(Root, 'model', string(Cli.Opts.Model));
    if Cli.Opts.HasWidth then AddJInt(Root, 'width', Cli.Opts.Width);
    if Cli.Opts.HasHeight then AddJInt(Root, 'height', Cli.Opts.Height);
    if Cli.Opts.HasSteps then AddJInt(Root, 'steps', Cli.Opts.Steps);
    if Cli.Opts.HasCfg then AddJNum(Root, 'cfg_scale', Cli.Opts.CfgScale);
    if Cli.Opts.HasSeed then AddJInt(Root, 'seed', Cli.Opts.Seed);
    if Cli.Opts.HasSampler then AddJStr(Root, 'sampler', string(Cli.Opts.Sampler));
    if Cli.Opts.HasScheduler then AddJStr(Root, 'scheduler', string(Cli.Opts.Scheduler));
    if Cli.Opts.HasClipSkip then AddJInt(Root, 'clip_skip', Cli.Opts.ClipSkip);
    if Cli.Opts.HasBatchCount then AddJInt(Root, 'n', Cli.Opts.BatchCount);
    if Cli.Opts.HasStrength then AddJNum(Root, 'strength', Cli.Opts.Strength);
    if Cli.Opts.HasFlowShift then AddJNum(Root, 'flow_shift', Cli.Opts.FlowShift);
    if Cli.Opts.HasVaeTiling then AddJBool(Root, 'vae_tiling', Cli.Opts.VaeTiling);
    if string(Cli.Opts.InitImage) <> '' then AddJStr(Root, 'init_image', string(Cli.Opts.InitImage));
    if string(Cli.Opts.MaskImage) <> '' then AddJStr(Root, 'mask_image', string(Cli.Opts.MaskImage));
    if string(Cli.Opts.OutputDir) <> '' then AddJStr(Root, 'output_dir', string(Cli.Opts.OutputDir));
    if string(Cli.Opts.Filename) <> '' then AddJStr(Root, 'filename', string(Cli.Opts.Filename));
    if string(Cli.Opts.RawOptionsJSON) <> '' then
      if JsonParse(string(Cli.Opts.RawOptionsJSON), OptRoot, JErr) then
        begin
          Root.Keys.Add('options');
          Root.Values.Add(OptRoot);
          OptRoot := nil;
        end;
    if Cli.CallbackUrl <> '' then AddJStr(Root, 'callback_url', Cli.CallbackUrl);
    if Cli.CallbackToken <> '' then AddJStr(Root, 'callback_token', Cli.CallbackToken);
    if Cli.JobTimeoutSec > 0 then AddJInt(Root, 'job_timeout_seconds', Cli.JobTimeoutSec);
    AddJBool(Root, 'include_data', Cli.IncludeData);
    Result := Root.AsJson;
  finally
    OptRoot.Free;
    Root.Free;
  end;
end;

function WaitApiJob(Cli: TCli; out FinalJson: string; out FinalStatus: string): Boolean;
var
  Resp, Err, JErr, LastStatus: string;
  Code: Integer;
  Root: TZSDMCPJson;
  Deadline: TDateTime;
  HasDeadline: Boolean;
begin
  Result := False;
  FinalJson := '';
  FinalStatus := '';
  LastStatus := '';
  HasDeadline := Cli.ApiTimeoutSec > 0;
  Deadline := Now + Cli.ApiTimeoutSec / SecsPerDay;
  repeat
    if not ApiHttp('GET', ApiBase(Cli) + '/v1/jobs/' + Cli.JobId, Cli.ApiToken, '',
      15000, Code, Resp, Err) then
      begin
        WriteLn(ErrOutput, 'api-wait request failed: ', Err);
        Exit;
      end;
    FinalJson := Resp;
    if (Code < 200) or (Code >= 300) then
      begin
        WriteLn(ErrOutput, 'api-wait HTTP ', Code, ': ', Resp);
        Exit;
      end;
    FinalStatus := '';
    if JsonParse(Resp, Root, JErr) then
      try
        FinalStatus := Root.GetString('status', '');
      finally
        Root.Free;
      end;
    if FinalStatus <> LastStatus then
      begin
        WriteLn(Output, 'status: ', FinalStatus);
        LastStatus := FinalStatus;
      end;
    if (FinalStatus = 'completed') or (FinalStatus = 'failed') or (FinalStatus = 'cancelled') then
      begin
        Result := FinalStatus = 'completed';
        Exit;
      end;
    if HasDeadline and (Now >= Deadline) then
      begin
        WriteLn(ErrOutput, 'api-wait timeout after ', Cli.ApiTimeoutSec, 's (job still ', FinalStatus, ')');
        Exit;
      end;
    Sleep(500);
  until False;
end;

procedure SaveJobImages(Cli: TCli; const JsonText: string);
var
  Root, Imgs, It: TZSDMCPJson;
  JErr, OutDir, Name, Url, Data, Err, Path: string;
  Code, I: Integer;
  FS: TFileStream;
begin
  OutDir := string(Cli.Opts.OutputDir);
  if (OutDir = '') and (not Cli.SaveImages) then Exit;
  if OutDir = '' then OutDir := GetCurrentDir;
  if not DirectoryExists(OutDir) then ForceDirectories(OutDir);
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  if not JsonParse(JsonText, Root, JErr) then
    begin
      WriteLn(ErrOutput, 'save images: JSON parse failed: ', JErr);
      Exit;
    end;
  try
    Imgs := Root.Find('images');
    if (Imgs = nil) or (Imgs.Kind <> jkArray) then Exit;
    for I := 0 to Imgs.Values.Count - 1 do
      begin
        It := TZSDMCPJson(Imgs.Values[I]);
        Url := It.GetString('download_url', '');
        Name := It.GetString('filename', '');
        if Name = '' then Name := 'zsd_image_' + IntToStr(I) + '.png';
        if Url = '' then Continue;
        if Copy(Url, 1, 1) = '/' then Url := ApiBase(Cli) + Url;
        if not ApiDownload(Url, Cli.ApiToken, Code, Data, Err) then
          begin
            WriteLn(ErrOutput, 'download failed (', Code, '): ', Url, ' ', Err);
            Continue;
          end;
        Path := OutDir + Name;
        FS := TFileStream.Create(Path, fmCreate);
        try
          if Length(Data) > 0 then FS.WriteBuffer(Data[1], Length(Data));
        finally
          FS.Free;
        end;
        WriteLn(Output, 'saved: ', Path, ' (', Length(Data), ' bytes)');
      end;
  finally
    Root.Free;
  end;
end;

function IsApiCommand(const C: string): Boolean;
begin
  Result := Copy(LowerCase(C), 1, 4) = 'api-';
end;

function RunApiCommand(Cli: TCli): Integer;
var
  Url, Resp, Err, Body, FinalJson, FinalStatus, JErr, Data, Path: string;
  Code, RootStatus: Integer;
  Root: TZSDMCPJson;
  Ok: Boolean;
  FS: TFileStream;
  OutDir: string;
begin
  Result := 2;
  Url := ApiBase(Cli);
  if Cli.Command = 'api-health' then
    begin
      if not ApiHttp('GET', Url + '/health', Cli.ApiToken, '', 15000, Code, Resp, Err) then
        begin WriteLn(ErrOutput, 'api-health failed: ', Err); Exit(2); end;
      WriteLn(Output, Resp);
      SaveJsonOut(Cli.JsonOut, Resp);
      if (Code >= 200) and (Code < 300) then Result := 0 else Result := 2;
      Exit;
    end;

  if Cli.Command = 'api-gen' then
    begin
      if Trim(string(Cli.Opts.Prompt)) = '' then
        begin
          WriteLn(ErrOutput, 'api-gen needs --prompt');
          Exit(3);
        end;
      Body := BuildApiJobJson(Cli);
      if not ApiHttp('POST', Url + '/v1/jobs', Cli.ApiToken, Body, 30000, Code, Resp, Err) then
        begin WriteLn(ErrOutput, 'api-gen failed: ', Err); Exit(2); end;
      if (Code < 200) or (Code >= 300) then
        begin
          WriteLn(ErrOutput, 'api-gen HTTP ', Code, ': ', Resp);
          SaveJsonOut(Cli.JsonOut, Resp);
          Exit(2);
        end;
      SaveJsonOut(Cli.JsonOut, Resp);
      if not Cli.WaitApi then
        begin
          WriteLn(Output, Resp);
          Exit(0);
        end;
      Cli.JobId := '';
      if JsonParse(Resp, Root, JErr) then
        try
          Cli.JobId := Root.GetString('id', '');
          if Cli.JobId = '' then
            begin
              RootStatus := Root.GetInt('job_id', 0);
              if RootStatus > 0 then Cli.JobId := 'zsd-' + IntToStr(RootStatus);
            end;
        finally
          Root.Free;
        end;
      if Cli.JobId = '' then
        begin
          WriteLn(ErrOutput, 'api-gen: no job id in response: ', Resp);
          Exit(2);
        end;
      WriteLn(Output, 'job: ', Cli.JobId);
      Ok := WaitApiJob(Cli, FinalJson, FinalStatus);
      if FinalJson <> '' then
        begin
          WriteLn(Output, FinalJson);
          SaveJsonOut(Cli.JsonOut, FinalJson);
          SaveJobImages(Cli, FinalJson);
        end;
      if Ok then Result := 0 else Result := 2;
      Exit;
    end;

  if (Cli.Command = 'api-status') or (Cli.Command = 'api-wait') or
     (Cli.Command = 'api-cancel') or (Cli.Command = 'api-image') then
    begin
      if Cli.JobId = '' then
        begin
          WriteLn(ErrOutput, Cli.Command, ' needs --id zsd-N');
          Exit(3);
        end;
      if Cli.Command = 'api-status' then
        begin
          if not ApiHttp('GET', Url + '/v1/jobs/' + Cli.JobId, Cli.ApiToken, '', 15000, Code, Resp, Err) then
            begin WriteLn(ErrOutput, 'api-status failed: ', Err); Exit(2); end;
          WriteLn(Output, Resp);
          SaveJsonOut(Cli.JsonOut, Resp);
          if (Code >= 200) and (Code < 300) then Result := 0 else Result := 2;
          Exit;
        end;
      if Cli.Command = 'api-wait' then
        begin
          Ok := WaitApiJob(Cli, FinalJson, FinalStatus);
          if FinalJson <> '' then
            begin
              WriteLn(Output, FinalJson);
              SaveJsonOut(Cli.JsonOut, FinalJson);
              SaveJobImages(Cli, FinalJson);
            end;
          if Ok then Result := 0 else Result := 2;
          Exit;
        end;
      if Cli.Command = 'api-cancel' then
        begin
          if not ApiHttp('POST', Url + '/v1/jobs/' + Cli.JobId + '/cancel', Cli.ApiToken, '{}', 15000, Code, Resp, Err) then
            begin WriteLn(ErrOutput, 'api-cancel failed: ', Err); Exit(2); end;
          WriteLn(Output, Resp);
          SaveJsonOut(Cli.JsonOut, Resp);
          if (Code >= 200) and (Code < 300) then Result := 0 else Result := 2;
          Exit;
        end;
      // api-image: download one image by index
      Url := Url + '/v1/jobs/' + Cli.JobId + '/images/' + IntToStr(Cli.ImageIndex);
      if not ApiDownload(Url, Cli.ApiToken, Code, Data, Err) then
        begin
          WriteLn(ErrOutput, 'api-image failed (HTTP ', Code, '): ', Err);
          Exit(2);
        end;
      OutDir := string(Cli.Opts.OutputDir);
      if OutDir = '' then OutDir := GetCurrentDir;
      if not DirectoryExists(OutDir) then ForceDirectories(OutDir);
      OutDir := IncludeTrailingPathDelimiter(OutDir);
      Path := OutDir + Cli.JobId + '_' + IntToStr(Cli.ImageIndex) + '.png';
      FS := TFileStream.Create(Path, fmCreate);
      try
        if Length(Data) > 0 then FS.WriteBuffer(Data[1], Length(Data));
      finally
        FS.Free;
      end;
      WriteLn(Output, 'saved: ', Path, ' (', Length(Data), ' bytes)');
      Result := 0;
      Exit;
    end;

  if Cli.Command = 'api-shutdown' then
    begin
      if not ApiHttp('POST', Url + '/v1/shutdown', Cli.ApiToken, '{}', 15000, Code, Resp, Err) then
        begin WriteLn(ErrOutput, 'api-shutdown failed: ', Err); Exit(2); end;
      WriteLn(Output, Resp);
      if (Code >= 200) and (Code < 300) then Result := 0 else Result := 2;
      Exit;
    end;

  WriteLn(ErrOutput, 'unknown command: ', Cli.Command);
  Result := 3;
end;

procedure DoHelp;
begin
  WriteLn('zsd_cli - ZSD-LF stable-diffusion.cpp passthrough CLI');
  WriteLn('  zsd_cli info | models | status | shutdown');
  WriteLn('  zsd_cli gen --prompt TEXT [--model ID] [--negative TEXT] [--width N --height N]');
  WriteLn('              [--steps N] [--cfg F] [--seed N] [--sampler S] [--scheduler S]');
  WriteLn('              [--clip-skip N] [--batch N] [--strength F] [--flow-shift F] [--vae-tiling]');
  WriteLn('              [--init IMAGE] [--mask MASK] [--out-dir DIR] [--filename NAME]');
  WriteLn('              [--options JSON] [--json OUT.json] [--timeout MS]');
  WriteLn('  zsd_cli raw API [--body JSON] [--json OUT.json]');
  WriteLn('  --- async HTTP API (zSDStudio, default http://127.0.0.1:8795) ---');
  WriteLn('  zsd_cli api-health [--api-url URL] [--api-token TOKEN]');
  WriteLn('  zsd_cli api-gen --prompt TEXT [--model ID] [--count N] [--width N --height N]');
  WriteLn('                  [--steps N] [--cfg F] [--seed N] [--sampler S] [--scheduler S]');
  WriteLn('                  [--out-dir DIR] [--wait] [--timeout SEC] [--include-data]');
  WriteLn('                  [--callback-url URL] [--callback-token TOKEN] [--job-timeout SEC]');
  WriteLn('  zsd_cli api-status --id zsd-N [--json OUT.json]');
  WriteLn('  zsd_cli api-wait --id zsd-N [--timeout SEC] [--out-dir DIR] [--json OUT.json]');
  WriteLn('  zsd_cli api-cancel --id zsd-N');
  WriteLn('  zsd_cli api-image --id zsd-N [--index 0] [--out-dir DIR]');
  WriteLn('  zsd_cli api-shutdown');
  WriteLn('  api flags: --api-url http://127.0.0.1:8795 --api-token TOKEN');
  WriteLn('  timeout: --timeout SEC on api commands (0 = wait forever, default 0);');
  WriteLn('           on legacy gen it stays milliseconds. --wait implies polling for the result.');
  WriteLn('  common: --endpoint ipc:zsd  --app ZSD  --backend auto|cpu|gpu|cuda|vulkan');
  WriteLn('          --no-start  --service-log FILE');
  WriteLn('  models: built-in packages download from PassByYou888''s ModelScope repository at runtime.');
  WriteLn('          If that collection is not enough, you can download models from other sites;');
  WriteLn('          any model set compatible with stable-diffusion.cpp works.');
end;

{ Runs the parsed command against a reachable service and returns the
  process exit code (0 ok, 2 request failed, 3 argument error). }
function Dispatch(Cli: TCli; Mgr: TZSDServiceManager; Client: TZSDClient): Integer;
var
  res: TZSDGenResult;
  info: TZSDServiceInfo;
  models: TZSDModelList;
  st: TZSDStatusInfo;
  raw: TPascalString;
  i: Integer;
  api: string;
begin
  Result := 0;
  if Cli.Command = 'info' then
    begin
      info := Client.Info;
      WriteLn(Output, string(info.Summary));
      if info.Ok then
        begin
          WriteLn(Output, '  models_root=', string(info.ModelsRoot));
          WriteLn(Output, '  output_dir=', string(info.OutputDir));
          WriteLn(Output, '  sd_version=', string(info.SdVersion), '  sd_cpp=', string(info.SdCpp));
          api := '';
          for i := 0 to High(info.AvailableBackends) do
            begin
              if api <> '' then api := api + ',';
              api := api + string(info.AvailableBackends[i]);
            end;
          WriteLn(Output, '  available_backends=', api);
          Result := 0;
        end
      else
        Result := 2;
      SaveJsonOut(Cli.JsonOut, info.RawJSON);
    end
  else if Cli.Command = 'models' then
    begin
      models := Client.ListModels;
      if not models.Ok then
        begin
          WriteLn(ErrOutput, 'list_models failed: ', string(models.ErrorCode), ': ', string(models.ErrorMessage));
          Result := 2;
        end
      else
        begin
          WriteLn(Output, 'models=', models.Count);
          for i := 0 to models.Count - 1 do
            WriteLn(Output, '  ', string(models.Models[i].Summary));
          WriteLn(Output, 'hint: missing models are downloaded at runtime from PassByYou888''s ModelScope repository.');
          WriteLn(Output, '      If that collection is not enough, you can download compatible models from other sites;');
          WriteLn(Output, '      any model set supported by stable-diffusion.cpp works.');
          Result := 0;
        end;
      SaveJsonOut(Cli.JsonOut, models.RawJSON);
    end
  else if Cli.Command = 'status' then
    begin
      st := Client.Status;
      WriteLn(Output, string(st.Summary));
      SaveJsonOut(Cli.JsonOut, st.RawJSON);
      if st.Ok then Result := 0 else Result := 2;
    end
  else if Cli.Command = 'shutdown' then
    begin
      if Mgr.StartedByUs then
        begin
          Mgr.StopService(12000);
          WriteLn(Output, 'service stopped (started by this CLI)');
        end
      else
        WriteLn(Output, 'shutdown asked=', BoolToStr(Client.Shutdown, True));
      Result := 0;
    end
  else if Cli.Command = 'raw' then
    begin
      if Cli.RawApi = '' then
        begin
          WriteLn(ErrOutput, 'raw needs an API name');
          Result := 3;
        end
      else
        begin
          raw := Client.CallRawText(Cli.RawApi, Cli.RawBody, Cli.TimeoutMs);
          WriteLn(Output, string(raw));
          SaveJsonOut(Cli.JsonOut, raw);
          if raw <> '' then Result := 0 else Result := 2;
        end;
    end
  else if Cli.Command = 'gen' then
    begin
      if Cli.Opts.Prompt = '' then
        begin
          WriteLn(ErrOutput, 'gen needs --prompt');
          Result := 3;
        end
      else
        begin
          res := Client.Generate(Cli.Opts, Cli.TimeoutMs);
          WriteLn(Output, string(res.Summary));
          if res.Ok then
            begin
              WriteLn(Output, '  model=', string(res.Model), '  family=', string(res.Family), '  mode=', string(res.Mode));
              WriteLn(Output, '  backend=', string(res.Backend), '  variant=', string(res.BackendVariant),
                '  device=', string(res.Device));
              WriteLn(Output, '  sd_version=', string(res.SdVersion), '  sd_revision=', string(res.SdRevision));
              WriteLn(Output, '  wall_ms=', FormatFloat('0.0', res.WallMs));
              for i := 0 to res.Count - 1 do
                WriteLn(Output, '  image[', i, ']=', string(res.Images[i].Path_),
                  ' (', res.Images[i].Width, 'x', res.Images[i].Height, ', ',
                  res.Images[i].Bytes, ' bytes)');
              Result := 0;
            end
          else
            Result := 2;
          SaveJsonOut(Cli.JsonOut, res.RawJSON);
        end;
    end
  else
    begin
      WriteLn(ErrOutput, 'unknown command: ', Cli.Command);
      DoHelp;
      Result := 3;
    end;
end;

var
  Cli: TCli;
  Cfg: TZSDServiceConfig;
  Mgr: TZSDServiceManager;
  Client: TZSDClient;
  Msg: TPascalString;
  Code: Integer;

begin
  Cli := nil;
  Mgr := nil;
  Client := nil;
  Code := 0;
  Cli := TCli.Create;
  try
    try
      Cli.ParseArgs;
      if Cli.Command = 'help' then
        DoHelp
      else if IsApiCommand(Cli.Command) then
        Code := RunApiCommand(Cli)
      else
        begin
          Cfg := Cli.MakeConfig;
          Mgr := TZSDServiceManager.Create(Cfg);
          Client := TZSDClient.Create(Cli.Endpoint, Cli.App);
          if Cli.NoStart then
            begin
              if not Client.ServicePresent(8000) then
                begin
                  WriteLn(ErrOutput, 'service not reachable at ', Cli.Endpoint, ' (', Cli.App, ')');
                  Code := 4;
                end
              else
                begin
                  WriteLn(Output, 'attached to running service');
                  Code := Dispatch(Cli, Mgr, Client);
                end;
            end
          else if not Mgr.EnsureRunning(Msg) then
            begin
              WriteLn(ErrOutput, 'service unavailable: ', string(Msg));
              Code := 4;
            end
          else
            begin
              WriteLn(Output, 'service: ', string(Msg));
              Code := Dispatch(Cli, Mgr, Client);
            end;
        end;
    except
      on E: Exception do
        begin
          WriteLn(ErrOutput, E.Message);
          Code := 3;
        end;
    end;
  finally
    // Client.Free -> Disconnect -> LF.ExitMainThread + LF.Shutdown, so the
    // LingoFuse threads are stopped before the process ends naturally.
    Client.Free;
    Mgr.Free;
    Cli.Free;
  end;
  ExitCode := Code;
end.