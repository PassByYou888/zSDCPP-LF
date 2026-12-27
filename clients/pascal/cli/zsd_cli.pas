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
  SysUtils, Classes,
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.Json, Z.UnicodeMixedLib, Z.ListEngine,
  zSDCPP.Types, zSDCPP.Json, zSDCPP.Protocol, zSDCPP.Client, zSDCPP.Service.Manager;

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
      if i >= ParamCount then raise EArgError.Create('missing value for ' + a);
      Inc(i);
      v := ParamStr(i);
      if a = '--endpoint' then Endpoint := v
      else if a = '--app' then App := v
      else if a = '--backend' then Backend := LowerCase(Trim(v))
      else if a = '--json' then JsonOut := v
      else if a = '--service-log' then ServiceLog := v
      else if a = '--timeout' then TimeoutMs := StrToIntDef(v, TimeoutMs)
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