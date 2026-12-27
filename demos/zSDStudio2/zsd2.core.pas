{ zSD Studio 2.0 control plane: one main process + N worker child processes.

  Main process (the LCL app) is the only control plane and the owner of every
  child process lifecycle:
    * workers are zsd_lf_service.exe child processes spawned and supervised by
      zShell (TShellRunner via TZSDServiceManager);
    * every worker listens on its own LingoFuse endpoint (ipc:zsd, ipc:zsd.1, ...)
      and the main process calls it through TZSDClient over LingoFuse only;
    * the job queue dispatches generation jobs onto idle workers (multi-task);
    * model downloads run as one more zShell child process (download_models.py)
      whose stdout/stderr lines are collected for the UI. }

{$mode objfpc}{$H+}{$CODEPAGE UTF8}

unit zsd2.core;

interface

uses
  Classes, SysUtils, SyncObjs, Math, Process,
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.ShellRunner,
  zSDCPP.Types, zSDCPP.Json, zSDCPP.Protocol, zSDCPP.Client, zSDCPP.Service.Manager;

type
  TZSDJobState = (jsQueued, jsRunning, jsDone, jsFailed, jsCancelled);

  TZSDJob = class
  public
    Id: Integer;
    Title: string;
    Opts: TZSDGenOptions;
    State: TZSDJobState;
    WorkerIndex: Integer;
    GenResult: TZSDGenResult;
    StartTick: QWord;
    EndTick: QWord;
    ElapsedMs: Double;
    ErrorMessage: string;
    OutputPath: string;
    function StateText: string;
    function ImageCount: Integer;
  end;

  TZSDWorkerThread = class;

  TZSDWorker = class
  public
    Index: Integer;
    Endpoint: string;
    AppName: string;
    BaseDir: string;
    Backend: string;
    Mgr: TZSDServiceManager;
    Client: TZSDClient;
    ThreadRef: TZSDWorkerThread;
    Busy: Boolean;
    ServiceReady: Boolean;
    Connected: Boolean;
    CurrentJob: TZSDJob;
    ErrorText: string;
    destructor Destroy; override;
  end;

  TZSDWorkerThread = class(TThread)
  private
    FWorker: TZSDWorker;
  protected
    procedure Execute; override;
  public
    constructor CreateWorker(AWorker: TZSDWorker);
  end;

  TZSDStarterThread = class(TThread)
  private
    FSlots: array of TZSDWorker;
  protected
    procedure Execute; override;
  public
    constructor CreateSlots(const ASlots: array of TZSDWorker);
  end;

  TZSDCore = class
  private
    FSlots: array of TZSDWorker;
    FSlotCount: Integer;
    FJobs: TList;
    FNextId: Integer;
    FPoolSize: Integer;
    FStarter: TZSDStarterThread;
    FDLocker: TCriticalSection;
    FDLines: TStringList;
    FDownloadRunner: TShellRunner;
    FDownloadRunning: Boolean;
    FDownloadExit: Integer;
    FDownloadDone: Boolean;
    FDownloadModel: string;
    procedure DoDownloadLine(Sender: TShellRunner; const Line: TPascalString; const IsError: Boolean);
    procedure DoDownloadExit(Sender: TShellRunner; const ExitCode: Cardinal);
    procedure StopDownloadRunner;
    procedure EnsureWorkerThreads;
  public
    BaseDir: string;
    ModelsRoot: string;
    OutputDir: string;
    Backend: string;
    PythonExe: string;
    constructor Create(const ABaseDir: string; const AModelsOverride: string = '');
    destructor Destroy; override;
    procedure ConfigurePool(N: Integer; const ABackend: string);
    procedure StopPool;
    function SlotCount: Integer;
    function Slot(I: Integer): TZSDWorker;
    function PoolReadyCount: Integer;
    function PoolConnectedCount: Integer;
    function SlotBusyCount: Integer;
    function Submit(const AOpts: TZSDGenOptions; const ATitle: string): TZSDJob;
    procedure Tick;
    procedure CancelJob(J: TZSDJob);
    procedure RetryJob(J: TZSDJob);
    procedure RemoveJob(J: TZSDJob);
    procedure ClearFinished;
    function JobCount: Integer;
    function Job(I: Integer): TZSDJob;
    function CountState(S: TZSDJobState): Integer;
    function RefreshModels(out List: TZSDModelList; out ErrMsg: string): Boolean;
    procedure StartDownload(const ModelId: string);
    function DownloadRunningNow: Boolean;
    function DownloadModelId: string;
    function DrainDownloadLines: string;
    procedure StopAll;
    function PoolSummary: string;
  end;

implementation

function SetEnvW(lpName, lpValue: PWideChar): LongBool; stdcall; external 'kernel32.dll' name 'SetEnvironmentVariableW';

function TZSDJob.StateText: string;
begin
  case State of
    jsQueued: Result := '排队中';
    jsRunning: Result := '生成中';
    jsDone: Result := '已完成';
    jsFailed: Result := '失败';
    jsCancelled: Result := '已取消';
  end;
end;

function TZSDJob.ImageCount: Integer;
begin
  Result := Length(Self.GenResult.Images);
end;

destructor TZSDWorker.Destroy;
begin
  if ThreadRef <> nil then
    begin
      ThreadRef.Terminate;
      ThreadRef.WaitFor;
      FreeAndNil(ThreadRef);
    end;
  if Client <> nil then
    FreeAndNil(Client);
  if Mgr <> nil then
    FreeAndNil(Mgr);
  inherited Destroy;
end;

constructor TZSDWorkerThread.CreateWorker(AWorker: TZSDWorker);
begin
  FWorker := AWorker;
  FreeOnTerminate := False;
  inherited Create(False);
end;

function ExtractCliField(const Text, Key: string): string;
var
  p, q: Integer;
  S: string;
begin
  Result := '';
  p := Pos(Key, Text);
  if p <= 0 then Exit;
  Inc(p, Length(Key));
  q := Pos(#10, Copy(Text, p, MaxInt));
  S := Copy(Text, p, MaxInt);
  if q > 0 then S := Copy(S, 1, q - 1);
  // stop at the next "  key=" pair on the same line
  q := Pos('  ', S);
  if q > 0 then S := Copy(S, 1, q - 1);
  Result := Trim(StringReplace(S, #13, '', [rfReplaceAll]));
end;

function ExtractCliImagePath(const Text: string): string;
var
  p, q: Integer;
  S: string;
begin
  Result := '';
  p := Pos('image[0]=', Text);
  if p <= 0 then Exit;
  S := Copy(Text, p + Length('image[0]='), MaxInt);
  q := Pos(' (', S);
  if q > 0 then S := Copy(S, 1, q - 1);
  q := Pos(#13, S);
  if q > 0 then S := Copy(S, 1, q - 1);
  q := Pos(#10, S);
  if q > 0 then S := Copy(S, 1, q - 1);
  Result := Trim(S);
end;

{ Runs one generation job in a dedicated zsd.exe child process.  Used by
  extra worker slots because the Pascal LingoFuse client owns one mesh per
  process; the child gets its own mesh + endpoint + service process. }
procedure RunCliJob(W: TZSDWorker; J: TZSDJob);
var
  P: TProcess;
  ExePath, OutText, ImgPath, Tmp: string;
  I, ExitCode: Integer;
  Buf: array[0..8191] of AnsiChar;
  N: LongInt;
  Chunk: string;
  Be, Variant, Dev: string;
begin
  J.StartTick := GetTickCount64;
  try
    ExePath := IncludeTrailingPathDelimiter(W.BaseDir) + 'zsd.exe';
    P := TProcess.Create(nil);
    try
      P.Executable := ExePath;
      P.CurrentDirectory := W.BaseDir;
      P.Options := [poNoConsole, poUsePipes];
      P.Parameters.Add('gen');
      P.Parameters.Add('--model'); P.Parameters.Add(string(J.Opts.Model));
      P.Parameters.Add('--prompt'); P.Parameters.Add(string(J.Opts.Prompt));
      if J.Opts.NegativePrompt <> '' then
        begin P.Parameters.Add('--negative'); P.Parameters.Add(string(J.Opts.NegativePrompt)); end;
      if J.Opts.HasWidth then
        begin P.Parameters.Add('--width'); P.Parameters.Add(IntToStr(J.Opts.Width)); end;
      if J.Opts.HasHeight then
        begin P.Parameters.Add('--height'); P.Parameters.Add(IntToStr(J.Opts.Height)); end;
      if J.Opts.HasSteps then
        begin P.Parameters.Add('--steps'); P.Parameters.Add(IntToStr(J.Opts.Steps)); end;
      if J.Opts.HasCfg then
        begin P.Parameters.Add('--cfg'); P.Parameters.Add(FormatFloat('0.######', J.Opts.CfgScale)); end;
      if J.Opts.HasSeed then
        begin P.Parameters.Add('--seed'); P.Parameters.Add(IntToStr(J.Opts.Seed)); end;
      if J.Opts.HasSampler and (J.Opts.Sampler <> '') then
        begin P.Parameters.Add('--sampler'); P.Parameters.Add(string(J.Opts.Sampler)); end;
      if J.Opts.HasScheduler and (J.Opts.Scheduler <> '') then
        begin P.Parameters.Add('--scheduler'); P.Parameters.Add(string(J.Opts.Scheduler)); end;
      if J.Opts.HasClipSkip then
        begin P.Parameters.Add('--clip-skip'); P.Parameters.Add(IntToStr(J.Opts.ClipSkip)); end;
      if J.Opts.HasBatchCount then
        begin P.Parameters.Add('--batch'); P.Parameters.Add(IntToStr(J.Opts.BatchCount)); end;
      if J.Opts.HasStrength then
        begin P.Parameters.Add('--strength'); P.Parameters.Add(FormatFloat('0.######', J.Opts.Strength)); end;
      if J.Opts.HasFlowShift then
        begin P.Parameters.Add('--flow-shift'); P.Parameters.Add(FormatFloat('0.######', J.Opts.FlowShift)); end;
      if J.Opts.HasVaeTiling and J.Opts.VaeTiling then
        P.Parameters.Add('--vae-tiling');
      if J.Opts.InitImage <> '' then
        begin P.Parameters.Add('--init'); P.Parameters.Add(string(J.Opts.InitImage)); end;
      if J.Opts.MaskImage <> '' then
        begin P.Parameters.Add('--mask'); P.Parameters.Add(string(J.Opts.MaskImage)); end;
      if J.Opts.OutputDir <> '' then
        begin P.Parameters.Add('--out-dir'); P.Parameters.Add(string(J.Opts.OutputDir)); end;
      if J.Opts.Filename <> '' then
        begin P.Parameters.Add('--filename'); P.Parameters.Add(string(J.Opts.Filename)); end;
      if J.Opts.RawOptionsJSON <> '' then
        begin P.Parameters.Add('--options'); P.Parameters.Add(string(J.Opts.RawOptionsJSON)); end;
      if W.Backend <> '' then
        begin P.Parameters.Add('--backend'); P.Parameters.Add(W.Backend); end;
      P.Parameters.Add('--endpoint'); P.Parameters.Add(W.Endpoint);
      P.Parameters.Add('--app'); P.Parameters.Add(W.AppName);
      P.Parameters.Add('--service-log');
      P.Parameters.Add(IncludeTrailingPathDelimiter(W.BaseDir) + 'zSDStudio_worker' + IntToStr(W.Index) + '.log');
      P.Parameters.Add('--timeout'); P.Parameters.Add('900000');
      P.Execute;
      OutText := '';
      while P.Running do
        begin
          while P.Output.NumBytesAvailable > 0 do
            begin
              N := P.Output.Read(Buf, SizeOf(Buf));
              if N > 0 then
                begin
                  SetLength(Chunk, N);
                  Move(Buf[0], Chunk[1], N);
                  OutText := OutText + Chunk;
                end;
            end;
          Sleep(30);
        end;
      while P.Output.NumBytesAvailable > 0 do
        begin
          N := P.Output.Read(Buf, SizeOf(Buf));
          if N > 0 then
            begin
              SetLength(Chunk, N);
              Move(Buf[0], Chunk[1], N);
              OutText := OutText + Chunk;
            end;
        end;
      ExitCode := P.ExitStatus;
    finally
      P.Free;
    end;
    J.EndTick := GetTickCount64;
    J.ElapsedMs := J.EndTick - J.StartTick;
    J.GenResult := Default(TZSDGenResult);
    ImgPath := ExtractCliImagePath(OutText);
    Be := ExtractCliField(OutText, 'backend=');
    Variant := ExtractCliField(OutText, 'variant=');
    Dev := ExtractCliField(OutText, 'device=');
    if Be <> '' then J.GenResult.Backend := TPascalString(Be);
    if Variant <> '' then J.GenResult.BackendVariant := TPascalString(Variant);
    if Dev <> '' then J.GenResult.Device := TPascalString(Dev);
    if (ExitCode = 0) and (ImgPath <> '') and FileExists(ImgPath) then
      begin
        J.OutputPath := ImgPath;
        J.GenResult.Ok := True;
        J.GenResult.WallMs := J.ElapsedMs;
        SetLength(J.GenResult.Images, 1);
        J.GenResult.Images[0].Path_ := TPascalString(ImgPath);
        J.State := jsDone;
      end
    else
      begin
        Tmp := Trim(OutText);
        if Tmp = '' then Tmp := 'CLI exit code ' + IntToStr(ExitCode);
        if Length(Tmp) > 600 then Tmp := Copy(Tmp, Length(Tmp) - 599, 600);
        J.ErrorMessage := Tmp;
        J.State := jsFailed;
      end;
  except
    on E: Exception do
      begin
        J.ErrorMessage := E.ClassName + ': ' + E.Message;
        J.State := jsFailed;
        J.EndTick := GetTickCount64;
        J.ElapsedMs := J.EndTick - J.StartTick;
      end;
  end;
end;

procedure TZSDWorkerThread.Execute;
var
  J: TZSDJob;
  R: TZSDGenResult;
  Waited: Integer;
begin
  if FWorker.Index > 0 then
    begin
      // Extra slot: ready immediately, one zsd.exe child per job.
      FWorker.Connected := True;
      while not Terminated do
        begin
          if FWorker.Busy and (FWorker.CurrentJob <> nil) then
            begin
              J := FWorker.CurrentJob;
              RunCliJob(FWorker, J);
              FWorker.CurrentJob := nil;
              FWorker.Busy := False;
            end
          else
            Sleep(20);
        end;
      FWorker.Connected := False;
      Exit;
    end;
  FWorker.Client := TZSDClient.Create(FWorker.Endpoint, FWorker.AppName);
  try
    FWorker.Connected := False;
    Waited := 0;
    while (not Terminated) and (not FWorker.Client.Connect(60)) do
      begin
        Inc(Waited, 60);
        if Waited > 30000 then Exit;
        Sleep(60);
      end;
    if Terminated then Exit;
    FWorker.Client.WaitForApi(ZSD_API_GENERATE, 15000);
    FWorker.Connected := True;
    while not Terminated do
      begin
        if FWorker.Busy and (FWorker.CurrentJob <> nil) then
          begin
            J := FWorker.CurrentJob;
            J.StartTick := GetTickCount64;
            try
              R := FWorker.Client.Generate(J.Opts, 900000);
              J.GenResult := R;
              J.EndTick := GetTickCount64;
              J.ElapsedMs := R.WallMs;
              if J.ElapsedMs <= 0 then
                J.ElapsedMs := J.EndTick - J.StartTick;
              if R.Ok then
                begin
                  if Length(R.Images) > 0 then
                    J.OutputPath := R.Images[0].Path_.Text;
                  J.State := jsDone;
                end
              else
                begin
                  J.ErrorMessage := R.ErrorCode.Text + ': ' + R.ErrorMessage.Text;
                  J.State := jsFailed;
                end;
            except
              on E: Exception do
                begin
                  J.ErrorMessage := E.ClassName + ': ' + E.Message;
                  J.State := jsFailed;
                  J.EndTick := GetTickCount64;
                  J.ElapsedMs := J.EndTick - J.StartTick;
                end;
            end;
            FWorker.CurrentJob := nil;
            FWorker.Busy := False;
          end
        else
          begin
            try
              FWorker.Client.Sync;
            except
            end;
            Sleep(12);
          end;
      end;
  finally
    try
      FWorker.Client.Disconnect;
    except
    end;
    FWorker.Connected := False;
  end;
end;

constructor TZSDStarterThread.CreateSlots(const ASlots: array of TZSDWorker);
var
  I: Integer;
begin
  SetLength(FSlots, Length(ASlots));
  for I := 0 to High(ASlots) do
    FSlots[I] := ASlots[I];
  FreeOnTerminate := False;
  inherited Create(False);
end;

procedure TZSDStarterThread.Execute;
var
  I: Integer;
  Msg: TPascalString;
begin
  for I := 0 to High(FSlots) do
    begin
      if Terminated then Exit;
      if FSlots[I] = nil then Continue;
      if I > 0 then
        begin
          // Extra slots run one zsd.exe generation child per job (each child
          // owns its own LingoFuse mesh/endpoint); they do not keep a
          // long-lived service, so they are ready as soon as configured.
          FSlots[I].ServiceReady := True;
          Continue;
        end;
      try
        if FSlots[I].Mgr.EnsureRunning(Msg) then
          FSlots[I].ServiceReady := True
        else
          begin
            FSlots[I].ErrorText := Msg.Text;
            FSlots[I].ServiceReady := False;
          end;
      except
        on E: Exception do
          begin
            FSlots[I].ErrorText := E.ClassName + ': ' + E.Message;
            FSlots[I].ServiceReady := False;
          end;
      end;
    end;
end;

constructor TZSDCore.Create(const ABaseDir: string; const AModelsOverride: string = '');
var
  Cand: string;
  WName, WVal: UnicodeString;
begin
  inherited Create;
  BaseDir := ExcludeTrailingPathDelimiter(ABaseDir);
  FJobs := TList.Create;
  FDLocker := TCriticalSection.Create;
  FDLines := TStringList.Create;
  FNextId := 1;
  FPoolSize := 0;
  if Trim(AModelsOverride) <> '' then
    ModelsRoot := ExpandFileName(Trim(AModelsOverride))
  else
    ModelsRoot := ZSDFindModelsRoot(BaseDir);
  // Extra workers spawn zsd.exe children; pass the resolved models root via env.
  WName := UTF8Decode('ZSDCPP_MODELS');
  WVal := UTF8Decode(ModelsRoot);
  SetEnvW(PWideChar(WName), PWideChar(WVal));
  OutputDir := IncludeTrailingPathDelimiter(BaseDir) + 'output';
  ForceDirectories(OutputDir);
  Backend := ZSD_BACKEND_AUTO;
  PythonExe := Trim(GetEnvironmentVariable('ZSDCPP_PYTHON'));
  if PythonExe = '' then
    begin
      // Installed setup ships a small standard-library Python under <app>\python;
      // dev deploy/ can carry one too. Fall back to python on PATH.
      Cand := IncludeTrailingPathDelimiter(BaseDir) + 'python\python.exe';
      if FileExists(Cand) then
        PythonExe := Cand
      else
        begin
          Cand := IncludeTrailingPathDelimiter(ExtractFileDir(ExcludeTrailingPathDelimiter(BaseDir))) + 'python\python.exe';
          if FileExists(Cand) then
            PythonExe := Cand
          else
            PythonExe := 'python';
        end;
    end;
end;

destructor TZSDCore.Destroy;
var
  I: Integer;
begin
  StopAll;
  for I := 0 to FJobs.Count - 1 do
    TZSDJob(FJobs[I]).Free;
  FJobs.Free;
  FDLines.Free;
  FDLocker.Free;
  inherited Destroy;
end;

procedure TZSDCore.StopDownloadRunner;
begin
  if FDownloadRunner <> nil then
    begin
      try
        if FDownloadRunner.Running then FDownloadRunner.WaitForExit(500);
      except
      end;
      DisposeObject(FDownloadRunner);
      FDownloadRunner := nil;
    end;
end;

procedure TZSDCore.StopPool;
var
  I: Integer;
begin
  if FStarter <> nil then
    begin
      FStarter.Terminate;
      FStarter.WaitFor;
      FreeAndNil(FStarter);
    end;
  for I := 0 to FSlotCount - 1 do
    if FSlots[I] <> nil then
      begin
        try
          if FSlots[I].Mgr <> nil then FSlots[I].Mgr.StopService(8000);
        except
        end;
      end;
  for I := 0 to FSlotCount - 1 do
    if FSlots[I] <> nil then
      begin
        FreeAndNil(FSlots[I]);
        FSlots[I] := nil;
      end;
  SetLength(FSlots, 0);
  FSlotCount := 0;
end;

procedure TZSDCore.ConfigurePool(N: Integer; const ABackend: string);
var
  I: Integer;
  Cfg: TZSDServiceConfig;
begin
  if N < 1 then N := 1;
  if N > 4 then N := 4;
  Backend := ABackend;
  StopPool;
  FPoolSize := N;
  SetLength(FSlots, N);
  FSlotCount := N;
  for I := 0 to N - 1 do
    begin
      FSlots[I] := TZSDWorker.Create;
      FSlots[I].Index := I;
      FSlots[I].BaseDir := BaseDir;
      FSlots[I].Backend := ABackend;
      if I = 0 then
        begin
          FSlots[I].Endpoint := ZSD_DEFAULT_ENDPOINT;
          FSlots[I].AppName := ZSD_SERVICE_APP_NAME;
          Cfg := ZSDDefaultServiceConfig(BaseDir, ABackend,
            IncludeTrailingPathDelimiter(BaseDir) + 'zSDStudio_worker0.log');
          Cfg.Endpoint := FSlots[I].Endpoint;
          Cfg.App := FSlots[I].AppName;
          Cfg.ModelsRoot := ModelsRoot;
          FSlots[I].Mgr := TZSDServiceManager.Create(Cfg);
        end
      else
        begin
          // Extra workers: LingoFuse's Pascal client keeps one mesh per
          // process, so a second endpoint cannot be reached from this process.
          // Each extra slot instead launches a zsd.exe child per job with its
          // own endpoint/app/mesh, giving true parallel subprocess execution.
          FSlots[I].Endpoint := 'ipc:zsdw' + IntToStr(I + 1);
          FSlots[I].AppName := ZSD_SERVICE_APP_NAME + IntToStr(I);
          FSlots[I].Mgr := nil;
        end;
    end;
  FStarter := TZSDStarterThread.CreateSlots(FSlots);
end;

function TZSDCore.SlotCount: Integer;
begin
  Result := FSlotCount;
end;

function TZSDCore.Slot(I: Integer): TZSDWorker;
begin
  if (I >= 0) and (I < FSlotCount) then Result := FSlots[I] else Result := nil;
end;

function TZSDCore.PoolReadyCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FSlotCount - 1 do
    if FSlots[I].ServiceReady then Inc(Result);
end;

function TZSDCore.PoolConnectedCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FSlotCount - 1 do
    if FSlots[I].Connected then Inc(Result);
end;

function TZSDCore.SlotBusyCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FSlotCount - 1 do
    if FSlots[I].Busy then Inc(Result);
end;

procedure TZSDCore.EnsureWorkerThreads;
var
  I: Integer;
begin
  for I := 0 to FSlotCount - 1 do
    if FSlots[I].ServiceReady and (FSlots[I].ThreadRef = nil) then
      FSlots[I].ThreadRef := TZSDWorkerThread.CreateWorker(FSlots[I]);
end;

function TZSDCore.Submit(const AOpts: TZSDGenOptions; const ATitle: string): TZSDJob;
var
  S: string;
begin
  Result := TZSDJob.Create;
  Result.Id := FNextId;
  Inc(FNextId);
  Result.Opts := AOpts;
  S := ATitle;
  if Length(S) > 60 then S := Copy(S, 1, 57) + '...';
  Result.Title := S;
  Result.State := jsQueued;
  Result.WorkerIndex := -1;
  FJobs.Add(Result);
end;

procedure TZSDCore.Tick;
var
  I, K: Integer;
  J: TZSDJob;
  Assigned: Boolean;
begin
  EnsureWorkerThreads;
  for I := 0 to FSlotCount - 1 do
    begin
      if (not FSlots[I].Connected) or FSlots[I].Busy or (FSlots[I].CurrentJob <> nil) then
        Continue;
      Assigned := False;
      for K := 0 to FJobs.Count - 1 do
        begin
          J := TZSDJob(FJobs[K]);
          if J.State = jsQueued then
            begin
              J.WorkerIndex := I;
              J.State := jsRunning;
              FSlots[I].CurrentJob := J;
              FSlots[I].Busy := True;
              Assigned := True;
              Break;
            end;
        end;
      if Assigned then Continue;
    end;
end;

procedure TZSDCore.CancelJob(J: TZSDJob);
begin
  if (J <> nil) and (J.State = jsQueued) then
    J.State := jsCancelled;
end;

procedure TZSDCore.RetryJob(J: TZSDJob);
begin
  if J = nil then Exit;
  if (J.State = jsFailed) or (J.State = jsCancelled) then
    begin
      J.ErrorMessage := '';
      J.OutputPath := '';
      J.ElapsedMs := 0;
      J.WorkerIndex := -1;
      J.State := jsQueued;
    end;
end;

procedure TZSDCore.RemoveJob(J: TZSDJob);
var
  I: Integer;
begin
  if J = nil then Exit;
  if J.State = jsRunning then Exit;
  for I := 0 to FJobs.Count - 1 do
    if TZSDJob(FJobs[I]) = J then
      begin
        FJobs.Delete(I);
        J.Free;
        Exit;
      end;
end;

procedure TZSDCore.ClearFinished;
var
  I: Integer;
begin
  I := FJobs.Count - 1;
  while I >= 0 do
    begin
      if TZSDJob(FJobs[I]).State in [jsDone, jsFailed, jsCancelled] then
        begin
          TZSDJob(FJobs[I]).Free;
          FJobs.Delete(I);
        end;
      Dec(I);
    end;
end;

function TZSDCore.JobCount: Integer;
begin
  Result := FJobs.Count;
end;

function TZSDCore.Job(I: Integer): TZSDJob;
begin
  if (I >= 0) and (I < FJobs.Count) then Result := TZSDJob(FJobs[I]) else Result := nil;
end;

function TZSDCore.CountState(S: TZSDJobState): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FJobs.Count - 1 do
    if TZSDJob(FJobs[I]).State = S then Inc(Result);
end;

function TZSDCore.RefreshModels(out List: TZSDModelList; out ErrMsg: string): Boolean;
var
  I: Integer;
  C: TZSDClient;
  Done: Boolean;
begin
  Result := False;
  ErrMsg := '';
  FillChar(List, SizeOf(List), 0);
  Done := False;
  for I := 0 to FSlotCount - 1 do
    begin
      if not FSlots[I].ServiceReady then Continue;
      C := TZSDClient.Create(FSlots[I].Endpoint, FSlots[I].AppName);
      try
        if C.Connect(60) and C.WaitForApi(ZSD_API_LIST_MODELS, 8000) then
          begin
            List := C.ListModels(20000);
            Result := Length(List.Models) >= 0;
            if Result then
              begin
                Done := True;
              end;
          end
        else
          ErrMsg := '无法连接工作进程 ' + FSlots[I].Endpoint;
      except
        on E: Exception do
          ErrMsg := E.ClassName + ': ' + E.Message;
      end;
      if C.Connected then
        begin
          try C.Disconnect; except end;
        end;
      C.Free;
      if Done then Break;
    end;
  if not Done and (ErrMsg = '') then
    ErrMsg := '工作进程尚未就绪';
end;

procedure TZSDCore.DoDownloadLine(Sender: TShellRunner; const Line: TPascalString; const IsError: Boolean);
var
  S: string;
begin
  S := Line.Text;
  FDLocker.Acquire;
  try
    FDLines.Add(S);
    while FDLines.Count > 400 do FDLines.Delete(0);
  finally
    FDLocker.Release;
  end;
end;

procedure TZSDCore.DoDownloadExit(Sender: TShellRunner; const ExitCode: Cardinal);
begin
  FDownloadExit := ExitCode;
  FDownloadDone := True;
end;

procedure TZSDCore.StartDownload(const ModelId: string);
var
  ScriptPath, Cmd, WorkDir: string;
begin
  if FDownloadRunning then Exit;
  ScriptPath := IncludeTrailingPathDelimiter(BaseDir) + 'scripts\download_models.py';
  if not FileExists(ScriptPath) then
    ScriptPath := IncludeTrailingPathDelimiter(BaseDir) + 'download_models.py';
  if not FileExists(ScriptPath) then
    begin
      FDLocker.Acquire;
      try
        FDLines.Add('[错误] 找不到下载脚本：' + ScriptPath);
      finally
        FDLocker.Release;
      end;
      Exit;
    end;
  Cmd := '"' + PythonExe + '" "' + ScriptPath + '" --dest "' + ModelsRoot + '" --models ' + ModelId + ' --source modelscope';
  WorkDir := BaseDir;
  FDLocker.Acquire;
  try
    FDLines.Clear;
    FDLines.Add('[下载] 模型 ' + ModelId + ' -> ' + ModelsRoot);
    FDLines.Add('[命令] ' + Cmd);
  finally
    FDLocker.Release;
  end;
  FDownloadModel := ModelId;
  FDownloadExit := -1;
  FDownloadDone := False;
  FDownloadRunning := True;
  try
    FDownloadRunner := TShellRunner.Create(Cmd, WorkDir);
    FDownloadRunner.HideWindow := True;
    FDownloadRunner.AutoShowStdOut := False;
    FDownloadRunner.AutoShowStdErr := False;
    FDownloadRunner.OnStdOutLine := @DoDownloadLine;
    FDownloadRunner.OnStdErrLine := @DoDownloadLine;
    FDownloadRunner.OnExit := @DoDownloadExit;
    if not FDownloadRunner.Start then
      begin
        FDLocker.Acquire;
        try
          FDLines.Add('[错误] 无法启动下载进程：' + FDownloadRunner.LastError);
        finally
          FDLocker.Release;
        end;
        FDownloadRunning := False;
        FDownloadDone := True;
        StopDownloadRunner;
      end;
  except
    on E: Exception do
      begin
        FDLocker.Acquire;
        try
          FDLines.Add('[错误] ' + E.ClassName + ': ' + E.Message);
        finally
          FDLocker.Release;
        end;
        FDownloadRunning := False;
        FDownloadDone := True;
      end;
  end;
end;

function TZSDCore.DownloadRunningNow: Boolean;
begin
  Result := FDownloadRunning;
  if FDownloadRunning and FDownloadDone then
    begin
      FDownloadRunning := False;
      FDLocker.Acquire;
      try
        if FDownloadExit = 0 then
          FDLines.Add('[完成] 下载进程已退出，退出码 0')
        else
          FDLines.Add('[结束] 下载进程已退出，退出码 ' + IntToStr(FDownloadExit));
      finally
        FDLocker.Release;
      end;
      StopDownloadRunner;
    end;
end;

function TZSDCore.DownloadModelId: string;
begin
  Result := FDownloadModel;
end;

function TZSDCore.DrainDownloadLines: string;
begin
  Result := '';
  FDLocker.Acquire;
  try
    if FDLines.Count > 0 then
      begin
        Result := FDLines.Text;
        FDLines.Clear;
      end;
  finally
    FDLocker.Release;
  end;
end;

procedure TZSDCore.StopAll;
begin
  StopDownloadRunner;
  FDownloadRunning := False;
  StopPool;
end;

function TZSDCore.PoolSummary: string;
begin
  Result := Format('工作进程 %d/%d 就绪 · %d 在线', [PoolReadyCount, FSlotCount, PoolConnectedCount]);
end;

end.