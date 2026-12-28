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

  TZSDJobImageSnapshot = record
    Index: Integer;
    Path_: string;
    Width: Integer;
    Height: Integer;
    Bytes: Int64;
  end;

  TZSDJobSnapshot = record
    Found: Boolean;
    Id: Integer;
    Source: string;
    State: TZSDJobState;
    StateText: string;
    Model: string;
    Prompt: string;
    NegativePrompt: string;
    Width: Integer;
    Height: Integer;
    Steps: Integer;
    CfgScale: Double;
    Seed: Int64;
    BatchCount: Integer;
    Sampler: string;
    Scheduler: string;
    Strength: Double;
    WorkerIndex: Integer;
    ElapsedMs: Double;
    ErrorMessage: string;
    OutputPath: string;
    CreatedAt: string;
    StartedAt: string;
    FinishedAt: string;
    Backend: string;
    BackendVariant: string;
    Device: string;
    Images: array of TZSDJobImageSnapshot;
  end;

  TZSDJob = class
  public
    Id: Integer;
    Title: string;
    Source: string;
    TimeoutMs: UInt64;
    Opts: TZSDGenOptions;
    State: TZSDJobState;
    WorkerIndex: Integer;
    GenResult: TZSDGenResult;
    StartTick: QWord;
    EndTick: QWord;
    ElapsedMs: Double;
    ErrorMessage: string;
    OutputPath: string;
    CreatedAt: string;
    StartedAt: string;
    FinishedAt: string;
    function StateText: string;
    function ImageCount: Integer;
  end;

  TZSDWorkerThread = class;
  TZSDCore = class;

  TZSDWorker = class
  public
    Index: Integer;
    Owner: TZSDCore;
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
    FJobsLock: TCriticalSection;
    FNextId: Integer;
    FPoolSize: Integer;
    FStarter: TZSDStarterThread;
    FDLocker: TCriticalSection;
    FDownloads: TList;
    FDownloadFinishedSerial: Integer;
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
    procedure LockJobs;
    procedure UnlockJobs;
    function Submit(const AOpts: TZSDGenOptions; const ATitle: string;
      const ASource: string = 'ui'; ATimeoutMs: UInt64 = 0): TZSDJob;
    procedure Tick;
    procedure CancelJob(J: TZSDJob);
    procedure CancelJobById(AJobId: Integer; out AFound, ACancelled: Boolean);
    procedure RetryJob(J: TZSDJob);
    procedure RemoveJob(J: TZSDJob);
    procedure ClearFinished;
    function JobCount: Integer;
    function Job(I: Integer): TZSDJob;
    function JobById(AJobId: Integer): TZSDJob;
    function CountState(S: TZSDJobState): Integer;
    function SnapshotJob(AJobId: Integer; out Snap: TZSDJobSnapshot): Boolean;
    function RefreshModels(out List: TZSDModelList; out ErrMsg: string): Boolean;
    function StartDownload(const ModelId: string; out ErrMsg: string): Boolean;
    function ActiveDownloadCount: Integer;
    function DownloadCount: Integer;
    function DownloadModelAt(Index: Integer; out ModelId, Status: string;
      out Progress, ExitCode: Integer): Boolean;
    function DownloadInfoForModel(const ModelId: string; out Progress: Integer;
      out Status: string; out ExitCode: Integer): Boolean;
    procedure PollDownloads;
    function DrainDownloadLinesFor(const ModelId: string): string;
    function ConsumeDownloadFinishedSerial: Integer;
    procedure ClearFinishedDownloads;
    procedure StopAll;
    function PoolSummary: string;
  end;

implementation

const
  ZSD_MAX_CONCURRENT_DOWNLOADS = 4;

type
  TZSDDownloadTask = class
  public
    ModelId: string;
    Runner: TShellRunner;
    Lines: TStringList;
    Lock: TCriticalSection;
    Progress: Integer;
    FileCount: Integer;
    FilesDone: Integer;
    Running: Boolean;
    Done: Boolean;
    ExitCode: Integer;
    SerialAssigned: Boolean;
    constructor Create(const AModelId: string);
    destructor Destroy; override;
    procedure HandleLine(Sender: TShellRunner; const Line: TPascalString; const IsError: Boolean);
    procedure HandleExit(Sender: TShellRunner; const AExitCode: Cardinal);
    procedure AddLine(const S: string);
  end;

procedure FreeDownloadTask(T: TZSDDownloadTask);
begin
  if T = nil then Exit;
  if T.Runner <> nil then
    begin
      try
        if T.Runner.Running then
          begin
            T.Runner.Terminate;
            T.Runner.WaitForExit(800);
          end;
      except
      end;
      try
        DisposeObject(T.Runner);
      except
      end;
      T.Runner := nil;
    end;
  T.Free;
end;

function ParsePctPercent(const S: string; out Pct: Integer): Boolean;
var
  P, I, J: Integer;
  T: string;
  V: Double;
begin
  Result := False;
  Pct := 0;
  P := Pos('%', S);
  if P <= 1 then Exit;
  I := P - 1;
  while (I >= 1) and (S[I] in ['0'..'9', '.', ' ']) do
    begin
      if S[I] = ' ' then Break;
      Dec(I);
    end;
  J := I + 1;
  while (J < P) and (S[J] = ' ') do Inc(J);
  T := Trim(Copy(S, J, P - J));
  if T = '' then Exit;
  V := StrToFloatDef(T, -1);
  if V < 0 then Exit;
  if V > 100 then V := 100;
  Pct := Round(V);
  Result := True;
end;

constructor TZSDDownloadTask.Create(const AModelId: string);
begin
  inherited Create;
  ModelId := AModelId;
  Lines := TStringList.Create;
  Lock := TCriticalSection.Create;
  Progress := 0;
  FileCount := 0;
  FilesDone := 0;
  Running := False;
  Done := False;
  ExitCode := -1;
  SerialAssigned := False;
end;

destructor TZSDDownloadTask.Destroy;
begin
  Lock.Free;
  Lines.Free;
  inherited Destroy;
end;

procedure TZSDDownloadTask.AddLine(const S: string);
begin
  Lock.Acquire;
  try
    Lines.Add(S);
    while Lines.Count > 400 do Lines.Delete(0);
  finally
    Lock.Release;
  end;
end;

procedure TZSDDownloadTask.HandleLine(Sender: TShellRunner; const Line: TPascalString; const IsError: Boolean);
var
  S: string;
  P, Pct: Integer;
begin
  S := Line.Text;
  Lock.Acquire;
  try
    Lines.Add(S);
    while Lines.Count > 400 do Lines.Delete(0);
    P := Pos('files=', S);
    if P > 0 then
      begin
        P := P + Length('files=');
        Pct := StrToIntDef(Copy(S, P, 6), 0);
        if Pct > 0 then FileCount := Pct;
      end;
    if ParsePctPercent(S, Pct) then
      begin
        if FileCount <= 1 then
          Progress := Pct
        else
          begin
            Progress := Round(((FilesDone + Pct / 100.0) / FileCount) * 100.0);
            if Progress > 99 then Progress := 99;
          end;
        if Progress < 0 then Progress := 0;
      end;
    if (Pos(': ok (', S) > 0) or (Pos(': 完成', S) > 0) then
      begin
        Inc(FilesDone);
        if (FileCount > 0) and (FilesDone >= FileCount) then
          Progress := 99;
      end;
    if Pos('done:', S) > 0 then Progress := 100;
  finally
    Lock.Release;
  end;
end;

procedure TZSDDownloadTask.HandleExit(Sender: TShellRunner; const AExitCode: Cardinal);
begin
  Lock.Acquire;
  try
    ExitCode := Integer(AExitCode);
    Done := True;
    Running := False;
    if AExitCode = 0 then
      begin
        Progress := 100;
        Lines.Add('[完成] 下载进程已退出，退出码 0');
      end
    else
      Lines.Add('[结束] 下载进程已退出，退出码 ' + IntToStr(Integer(AExitCode)));
    while Lines.Count > 400 do Lines.Delete(0);
  finally
    Lock.Release;
  end;
end;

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

function ExtractCliImagePathAt(const Text: string; AIndex: Integer): string;
var
  p, q: Integer;
  Key, S: string;
begin
  Result := '';
  Key := 'image[' + IntToStr(AIndex) + ']=';
  p := Pos(Key, Text);
  if p <= 0 then Exit;
  S := Copy(Text, p + Length(Key), MaxInt);
  q := Pos(' (', S);
  if q > 0 then S := Copy(S, 1, q - 1);
  q := Pos(#13, S);
  if q > 0 then S := Copy(S, 1, q - 1);
  q := Pos(#10, S);
  if q > 0 then S := Copy(S, 1, q - 1);
  Result := Trim(S);
end;

function ExtractCliImageMeta(const Text: string; AIndex: Integer;
  out AWidth, AHeight: Integer; out ABytes: Int64): Boolean;
var
  p, q, e: Integer;
  Key, S, Dims, BytesTxt: string;
begin
  Result := False;
  AWidth := 0; AHeight := 0; ABytes := 0;
  Key := 'image[' + IntToStr(AIndex) + ']=';
  p := Pos(Key, Text);
  if p <= 0 then Exit;
  S := Copy(Text, p, MaxInt);
  q := Pos('(', S);
  if q <= 0 then Exit;
  e := Pos(')', S);
  if e <= q then Exit;
  S := Copy(S, q + 1, e - q - 1);
  q := Pos(',', S);
  Dims := Trim(S);
  if q > 0 then
    begin
      Dims := Trim(Copy(S, 1, q - 1));
      BytesTxt := Trim(Copy(S, q + 1, MaxInt));
      q := Pos(' ', BytesTxt);
      if q > 0 then BytesTxt := Copy(BytesTxt, 1, q - 1);
      ABytes := StrToInt64Def(BytesTxt, 0);
    end;
  q := Pos('x', LowerCase(Dims));
  if q > 0 then
    begin
      AWidth := StrToIntDef(Trim(Copy(Dims, 1, q - 1)), 0);
      AHeight := StrToIntDef(Trim(Copy(Dims, q + 1, MaxInt)), 0);
    end;
  Result := True;
end;

function JobTimeoutMs(J: TZSDJob): UInt64;
begin
  // 0 means caller asked for no timeout. LingoFuse takes a millisecond
  // value, so use ~24.8 days as a practical "unlimited" sentinel.
  if (J <> nil) and (J.TimeoutMs > 0) then
    Result := J.TimeoutMs
  else
    Result := 2147483647;
end;

{ Runs one generation job in a dedicated zsd.exe child process.  Used by
  extra worker slots because the Pascal LingoFuse client owns one mesh per
  process; the child gets its own mesh + endpoint + service process. }
procedure RunCliJob(W: TZSDWorker; J: TZSDJob);
var
  P: TProcess;
  ExePath, OutText, ImgPath, Tmp: string;
  I, K, ExitCode, ImgW, ImgH: Integer;
  ImgBytes: Int64;
  Buf: array[0..8191] of AnsiChar;
  N: LongInt;
  Chunk: string;
  Be, Variant, Dev: string;
  Imgs: array of string;
begin
  W.Owner.LockJobs;
  try
    J.StartTick := GetTickCount64;
    J.StartedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
  finally
    W.Owner.UnlockJobs;
  end;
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
      P.Parameters.Add('--timeout'); P.Parameters.Add(IntToStr(JobTimeoutMs(J)));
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
    W.Owner.LockJobs;
    try
      J.EndTick := GetTickCount64;
      J.ElapsedMs := J.EndTick - J.StartTick;
      J.FinishedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
      J.GenResult := Default(TZSDGenResult);
      Be := ExtractCliField(OutText, 'backend=');
      Variant := ExtractCliField(OutText, 'variant=');
      Dev := ExtractCliField(OutText, 'device=');
      if Be <> '' then J.GenResult.Backend := TPascalString(Be);
      if Variant <> '' then J.GenResult.BackendVariant := TPascalString(Variant);
      if Dev <> '' then J.GenResult.Device := TPascalString(Dev);
      SetLength(Imgs, 0);
      for K := 0 to 7 do
        begin
          ImgPath := ExtractCliImagePathAt(OutText, K);
          if ImgPath <> '' then
            begin
              SetLength(Imgs, Length(Imgs) + 1);
              Imgs[High(Imgs)] := ImgPath;
            end;
        end;
      if (ExitCode = 0) and (Length(Imgs) > 0) and FileExists(Imgs[0]) then
        begin
          J.OutputPath := Imgs[0];
          J.GenResult.Ok := True;
          J.GenResult.WallMs := J.ElapsedMs;
          J.GenResult.ElapsedMs := J.ElapsedMs;
          SetLength(J.GenResult.Images, Length(Imgs));
          for K := 0 to High(Imgs) do
            begin
              ExtractCliImageMeta(OutText, K, ImgW, ImgH, ImgBytes);
              J.GenResult.Images[K].Index := K;
              J.GenResult.Images[K].Path_ := TPascalString(Imgs[K]);
              J.GenResult.Images[K].Width := ImgW;
              J.GenResult.Images[K].Height := ImgH;
              J.GenResult.Images[K].Bytes := ImgBytes;
              J.GenResult.Images[K].Channels := 3;
            end;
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
    finally
      W.Owner.UnlockJobs;
    end;
  except
    on E: Exception do
      begin
        W.Owner.LockJobs;
        try
          J.ErrorMessage := E.ClassName + ': ' + E.Message;
          J.State := jsFailed;
          J.EndTick := GetTickCount64;
          J.ElapsedMs := J.EndTick - J.StartTick;
          J.FinishedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
        finally
          W.Owner.UnlockJobs;
        end;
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
            FWorker.Owner.LockJobs;
            try
              J.StartTick := GetTickCount64;
              J.StartedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
            finally
              FWorker.Owner.UnlockJobs;
            end;
            try
              R := FWorker.Client.Generate(J.Opts, JobTimeoutMs(J));
              FWorker.Owner.LockJobs;
              try
                J.GenResult := R;
                J.EndTick := GetTickCount64;
                J.ElapsedMs := R.WallMs;
                if J.ElapsedMs <= 0 then
                  J.ElapsedMs := J.EndTick - J.StartTick;
                J.FinishedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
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
              finally
                FWorker.Owner.UnlockJobs;
              end;
            except
              on E: Exception do
                begin
                  FWorker.Owner.LockJobs;
                  try
                    J.ErrorMessage := E.ClassName + ': ' + E.Message;
                    J.State := jsFailed;
                    J.EndTick := GetTickCount64;
                    J.ElapsedMs := J.EndTick - J.StartTick;
                    J.FinishedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
                  finally
                    FWorker.Owner.UnlockJobs;
                  end;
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
  FJobsLock := TCriticalSection.Create;
  FDLocker := TCriticalSection.Create;
  FDownloads := TList.Create;
  FDownloadFinishedSerial := 0;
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
  FJobsLock.Free;
  if FDownloads <> nil then
    begin
      for I := 0 to FDownloads.Count - 1 do
        FreeDownloadTask(TZSDDownloadTask(FDownloads[I]));
      FDownloads.Free;
    end;
  FDLocker.Free;
  inherited Destroy;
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
      FSlots[I].Owner := Self;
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

procedure TZSDCore.LockJobs;
begin
  FJobsLock.Acquire;
end;

procedure TZSDCore.UnlockJobs;
begin
  FJobsLock.Release;
end;

function TZSDCore.Submit(const AOpts: TZSDGenOptions; const ATitle: string;
  const ASource: string; ATimeoutMs: UInt64): TZSDJob;
var
  S: string;
begin
  FJobsLock.Acquire;
  try
    Result := TZSDJob.Create;
    Result.Id := FNextId;
    Inc(FNextId);
    Result.Opts := AOpts;
    S := ATitle;
    if Length(S) > 60 then S := Copy(S, 1, 57) + '...';
    Result.Title := S;
    Result.Source := ASource;
    Result.TimeoutMs := ATimeoutMs;
    Result.CreatedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
    Result.State := jsQueued;
    Result.WorkerIndex := -1;
    FJobs.Add(Result);
  finally
    FJobsLock.Release;
  end;
end;

procedure TZSDCore.Tick;
var
  I, K: Integer;
  J: TZSDJob;
  Assigned: Boolean;
begin
  FJobsLock.Acquire;
  try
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
  finally
    FJobsLock.Release;
  end;
end;

procedure TZSDCore.CancelJob(J: TZSDJob);
begin
  if J = nil then Exit;
  FJobsLock.Acquire;
  try
    if J.State = jsQueued then
      begin
        J.State := jsCancelled;
        J.FinishedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
      end;
  finally
    FJobsLock.Release;
  end;
end;

procedure TZSDCore.CancelJobById(AJobId: Integer; out AFound, ACancelled: Boolean);
var
  I: Integer;
  J: TZSDJob;
begin
  AFound := False;
  ACancelled := False;
  FJobsLock.Acquire;
  try
    for I := 0 to FJobs.Count - 1 do
      begin
        J := TZSDJob(FJobs[I]);
        if J.Id = AJobId then
          begin
            AFound := True;
            if J.State = jsQueued then
              begin
                J.State := jsCancelled;
                J.FinishedAt := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
                ACancelled := True;
              end;
            Exit;
          end;
      end;
  finally
    FJobsLock.Release;
  end;
end;

procedure TZSDCore.RetryJob(J: TZSDJob);
begin
  if J = nil then Exit;
  FJobsLock.Acquire;
  try
    if (J.State = jsFailed) or (J.State = jsCancelled) then
      begin
        J.ErrorMessage := '';
        J.OutputPath := '';
        J.ElapsedMs := 0;
        J.WorkerIndex := -1;
        J.FinishedAt := '';
        J.StartedAt := '';
        J.State := jsQueued;
      end;
  finally
    FJobsLock.Release;
  end;
end;

procedure TZSDCore.RemoveJob(J: TZSDJob);
var
  I: Integer;
begin
  if J = nil then Exit;
  FJobsLock.Acquire;
  try
    if J.State = jsRunning then Exit;
    for I := 0 to FJobs.Count - 1 do
      if TZSDJob(FJobs[I]) = J then
        begin
          FJobs.Delete(I);
          J.Free;
          Exit;
        end;
  finally
    FJobsLock.Release;
  end;
end;

procedure TZSDCore.ClearFinished;
var
  I: Integer;
begin
  FJobsLock.Acquire;
  try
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
  finally
    FJobsLock.Release;
  end;
end;

function TZSDCore.JobCount: Integer;
begin
  FJobsLock.Acquire;
  try
    Result := FJobs.Count;
  finally
    FJobsLock.Release;
  end;
end;

function TZSDCore.Job(I: Integer): TZSDJob;
begin
  FJobsLock.Acquire;
  try
    if (I >= 0) and (I < FJobs.Count) then Result := TZSDJob(FJobs[I]) else Result := nil;
  finally
    FJobsLock.Release;
  end;
end;

function TZSDCore.JobById(AJobId: Integer): TZSDJob;
var
  I: Integer;
begin
  Result := nil;
  FJobsLock.Acquire;
  try
    for I := 0 to FJobs.Count - 1 do
      if TZSDJob(FJobs[I]).Id = AJobId then
        begin
          Result := TZSDJob(FJobs[I]);
          Exit;
        end;
  finally
    FJobsLock.Release;
  end;
end;

function TZSDCore.CountState(S: TZSDJobState): Integer;
var
  I: Integer;
begin
  Result := 0;
  FJobsLock.Acquire;
  try
    for I := 0 to FJobs.Count - 1 do
      if TZSDJob(FJobs[I]).State = S then Inc(Result);
  finally
    FJobsLock.Release;
  end;
end;

function TZSDCore.SnapshotJob(AJobId: Integer; out Snap: TZSDJobSnapshot): Boolean;
var
  I, K: Integer;
  J: TZSDJob;
begin
  Result := False;
  Snap := Default(TZSDJobSnapshot);
  FJobsLock.Acquire;
  try
    for I := 0 to FJobs.Count - 1 do
      begin
        J := TZSDJob(FJobs[I]);
        if J.Id <> AJobId then Continue;
        Snap.Found := True;
        Snap.Id := J.Id;
        Snap.Source := J.Source;
        Snap.State := J.State;
        Snap.StateText := J.StateText;
        Snap.Model := string(J.Opts.Model);
        if string(J.GenResult.Model) <> '' then Snap.Model := string(J.GenResult.Model);
        Snap.Prompt := string(J.Opts.Prompt);
        Snap.NegativePrompt := string(J.Opts.NegativePrompt);
        Snap.Width := J.Opts.Width;
        if J.GenResult.Width > 0 then Snap.Width := J.GenResult.Width;
        Snap.Height := J.Opts.Height;
        if J.GenResult.Height > 0 then Snap.Height := J.GenResult.Height;
        Snap.Steps := J.Opts.Steps;
        if J.GenResult.Steps > 0 then Snap.Steps := J.GenResult.Steps;
        Snap.CfgScale := J.Opts.CfgScale;
        if J.GenResult.CfgScale > 0 then Snap.CfgScale := J.GenResult.CfgScale;
        Snap.Seed := J.Opts.Seed;
        if J.GenResult.Seed <> 0 then Snap.Seed := J.GenResult.Seed;
        Snap.BatchCount := J.Opts.BatchCount;
        if J.GenResult.BatchCount > 0 then Snap.BatchCount := J.GenResult.BatchCount;
        if Snap.BatchCount <= 0 then Snap.BatchCount := 1;
        Snap.Sampler := string(J.Opts.Sampler);
        Snap.Scheduler := string(J.Opts.Scheduler);
        Snap.Strength := J.Opts.Strength;
        Snap.WorkerIndex := J.WorkerIndex;
        Snap.ElapsedMs := J.ElapsedMs;
        Snap.ErrorMessage := J.ErrorMessage;
        Snap.OutputPath := J.OutputPath;
        Snap.CreatedAt := J.CreatedAt;
        Snap.StartedAt := J.StartedAt;
        Snap.FinishedAt := J.FinishedAt;
        Snap.Backend := string(J.GenResult.Backend);
        Snap.BackendVariant := string(J.GenResult.BackendVariant);
        Snap.Device := string(J.GenResult.Device);
        Snap.Images := nil;
        if Length(J.GenResult.Images) > 0 then
          begin
            SetLength(Snap.Images, Length(J.GenResult.Images));
            for K := 0 to High(J.GenResult.Images) do
              begin
                Snap.Images[K].Index := K;
                Snap.Images[K].Path_ := string(J.GenResult.Images[K].Path_);
                Snap.Images[K].Width := J.GenResult.Images[K].Width;
                Snap.Images[K].Height := J.GenResult.Images[K].Height;
                Snap.Images[K].Bytes := J.GenResult.Images[K].Bytes;
              end;
          end
        else if J.OutputPath <> '' then
          begin
            SetLength(Snap.Images, 1);
            Snap.Images[0].Index := 0;
            Snap.Images[0].Path_ := J.OutputPath;
          end;
        Result := True;
        Exit;
      end;
  finally
    FJobsLock.Release;
  end;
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

function TZSDCore.StartDownload(const ModelId: string; out ErrMsg: string): Boolean;
var
  ScriptPath, Cmd, Id: string;
  T: TZSDDownloadTask;
  I, Active: Integer;
  O: TZSDDownloadTask;
begin
  Result := False;
  ErrMsg := '';
  Id := Trim(ModelId);
  if Id = '' then
    begin
      ErrMsg := '模型 ID 为空。';
      Exit;
    end;
  ScriptPath := IncludeTrailingPathDelimiter(BaseDir) + 'scripts\download_models.py';
  if not FileExists(ScriptPath) then
    ScriptPath := IncludeTrailingPathDelimiter(BaseDir) + 'download_models.py';
  if not FileExists(ScriptPath) then
    begin
      ErrMsg := '找不到下载脚本：' + ScriptPath;
      Exit;
    end;

  Active := 0;
  FDLocker.Acquire;
  try
    for I := 0 to FDownloads.Count - 1 do
      begin
        O := TZSDDownloadTask(FDownloads[I]);
        O.Lock.Acquire;
        try
          if (O.ModelId = Id) and (not O.Done) then
            begin
              ErrMsg := '模型 ' + Id + ' 已在后台下载中。';
              Exit;
            end;
          if not O.Done then Inc(Active);
        finally
          O.Lock.Release;
        end;
      end;
    if Active >= ZSD_MAX_CONCURRENT_DOWNLOADS then
      begin
        ErrMsg := Format('最多同时下载 %d 个模型，请等待已有任务完成后再继续。',
          [ZSD_MAX_CONCURRENT_DOWNLOADS]);
        Exit;
      end;
  finally
    FDLocker.Release;
  end;

  Cmd := '"' + PythonExe + '" "' + ScriptPath + '" --dest "' + ModelsRoot +
    '" --models ' + Id + ' --source modelscope';
  T := TZSDDownloadTask.Create(Id);
  T.AddLine('[下载] 模型 ' + Id + ' -> ' + ModelsRoot);
  T.AddLine('[命令] ' + Cmd);
  try
    T.Runner := TShellRunner.Create(Cmd, BaseDir);
    T.Runner.HideWindow := True;
    T.Runner.AutoShowStdOut := False;
    T.Runner.AutoShowStdErr := False;
    T.Runner.OnStdOutLine := @T.HandleLine;
    T.Runner.OnStdErrLine := @T.HandleLine;
    T.Runner.OnExit := @T.HandleExit;
    T.Running := True;
    if not T.Runner.Start then
      begin
        ErrMsg := '无法启动下载进程：' + T.Runner.LastError;
        T.Lock.Acquire;
        try
          T.Lines.Add('[错误] ' + ErrMsg);
          T.Running := False;
          T.Done := True;
          T.ExitCode := -1;
        finally
          T.Lock.Release;
        end;
        FreeDownloadTask(T);
        Exit;
      end;
    FDLocker.Acquire;
    try
      FDownloads.Add(T);
    finally
      FDLocker.Release;
    end;
    Result := True;
  except
    on E: Exception do
      begin
        ErrMsg := E.ClassName + ': ' + E.Message;
        if T.Runner = nil then
          FreeDownloadTask(T)
        else
          begin
            T.Lock.Acquire;
            try
              T.Lines.Add('[错误] ' + ErrMsg);
              T.Running := False;
              T.Done := True;
              T.ExitCode := -1;
            finally
              T.Lock.Release;
            end;
            FDLocker.Acquire;
            try
              if FDownloads.IndexOf(T) < 0 then FDownloads.Add(T);
            finally
              FDLocker.Release;
            end;
          end;
      end;
  end;
end;

function TZSDCore.ActiveDownloadCount: Integer;
var
  I: Integer;
  T: TZSDDownloadTask;
begin
  Result := 0;
  FDLocker.Acquire;
  try
    for I := 0 to FDownloads.Count - 1 do
      begin
        T := TZSDDownloadTask(FDownloads[I]);
        T.Lock.Acquire;
        try
          if not T.Done then Inc(Result);
        finally
          T.Lock.Release;
        end;
      end;
  finally
    FDLocker.Release;
  end;
end;

function TZSDCore.DownloadCount: Integer;
begin
  FDLocker.Acquire;
  try
    Result := FDownloads.Count;
  finally
    FDLocker.Release;
  end;
end;

function TZSDCore.DownloadModelAt(Index: Integer; out ModelId, Status: string;
  out Progress, ExitCode: Integer): Boolean;
var
  T: TZSDDownloadTask;
begin
  Result := False;
  ModelId := '';
  Status := '';
  Progress := 0;
  ExitCode := -1;
  FDLocker.Acquire;
  try
    if (Index < 0) or (Index >= FDownloads.Count) then Exit;
    T := TZSDDownloadTask(FDownloads[Index]);
  finally
    FDLocker.Release;
  end;
  T.Lock.Acquire;
  try
    ModelId := T.ModelId;
    Progress := T.Progress;
    ExitCode := T.ExitCode;
    if T.Done then
      begin
        if T.ExitCode = 0 then Status := 'done'
        else Status := 'failed';
      end
    else if T.Running then Status := 'running'
    else Status := 'queued';
    Result := True;
  finally
    T.Lock.Release;
  end;
end;

function TZSDCore.DownloadInfoForModel(const ModelId: string; out Progress: Integer;
  out Status: string; out ExitCode: Integer): Boolean;
var
  I: Integer;
  T: TZSDDownloadTask;
begin
  Result := False;
  Progress := 0;
  Status := '';
  ExitCode := -1;
  FDLocker.Acquire;
  try
    for I := FDownloads.Count - 1 downto 0 do
      begin
        T := TZSDDownloadTask(FDownloads[I]);
        if T.ModelId <> ModelId then Continue;
        T.Lock.Acquire;
        try
          Progress := T.Progress;
          ExitCode := T.ExitCode;
          if T.Done then
            begin
              if T.ExitCode = 0 then Status := 'done'
              else Status := 'failed';
            end
          else if T.Running then Status := 'running'
          else Status := 'queued';
          Result := True;
        finally
          T.Lock.Release;
        end;
        Break;
      end;
  finally
    FDLocker.Release;
  end;
end;

procedure TZSDCore.PollDownloads;
var
  I: Integer;
  Arr: array of TZSDDownloadTask;
begin
  FDLocker.Acquire;
  try
    SetLength(Arr, FDownloads.Count);
    for I := 0 to FDownloads.Count - 1 do
      Arr[I] := TZSDDownloadTask(FDownloads[I]);
  finally
    FDLocker.Release;
  end;
  for I := 0 to High(Arr) do
    if (Arr[I].Runner <> nil) and (not Arr[I].Done) then
      begin
        // Non-blocking reap: fires OnExit (HandleExit) once the child exits.
        Arr[I].Runner.WaitForExit(0);
      end;
end;

function TZSDCore.DrainDownloadLinesFor(const ModelId: string): string;
var
  I: Integer;
  T: TZSDDownloadTask;
begin
  Result := '';
  FDLocker.Acquire;
  try
    for I := FDownloads.Count - 1 downto 0 do
      begin
        T := TZSDDownloadTask(FDownloads[I]);
        if T.ModelId <> ModelId then Continue;
        T.Lock.Acquire;
        try
          if T.Lines.Count > 0 then
            begin
              Result := T.Lines.Text;
              T.Lines.Clear;
            end;
        finally
          T.Lock.Release;
        end;
        Break;
      end;
  finally
    FDLocker.Release;
  end;
end;

function TZSDCore.ConsumeDownloadFinishedSerial: Integer;
var
  I: Integer;
  T: TZSDDownloadTask;
begin
  FDLocker.Acquire;
  try
    for I := 0 to FDownloads.Count - 1 do
      begin
        T := TZSDDownloadTask(FDownloads[I]);
        T.Lock.Acquire;
        try
          if T.Done and (not T.SerialAssigned) then
            begin
              T.SerialAssigned := True;
              Inc(FDownloadFinishedSerial);
            end;
        finally
          T.Lock.Release;
        end;
      end;
    Result := FDownloadFinishedSerial;
  finally
    FDLocker.Release;
  end;
end;

procedure TZSDCore.ClearFinishedDownloads;
var
  I: Integer;
  T: TZSDDownloadTask;
begin
  FDLocker.Acquire;
  try
    for I := FDownloads.Count - 1 downto 0 do
      begin
        T := TZSDDownloadTask(FDownloads[I]);
        if not T.Done then Continue;
        T.Lock.Acquire;
        try
          if not T.Done then Continue;
          if not T.SerialAssigned then
            begin
              T.SerialAssigned := True;
              Inc(FDownloadFinishedSerial);
            end;
        finally
          T.Lock.Release;
        end;
        FDownloads.Delete(I);
        FreeDownloadTask(T);
      end;
  finally
    FDLocker.Release;
  end;
end;

procedure TZSDCore.StopAll;
var
  Arr: array of TZSDDownloadTask;
  I, N: Integer;
begin
  if FDLocker <> nil then
    begin
      FDLocker.Acquire;
      try
        N := FDownloads.Count;
        SetLength(Arr, N);
        for I := 0 to N - 1 do
          Arr[I] := TZSDDownloadTask(FDownloads[I]);
        FDownloads.Clear;
      finally
        FDLocker.Release;
      end;
      for I := 0 to N - 1 do
        FreeDownloadTask(Arr[I]);
    end;
  StopPool;
end;

function TZSDCore.PoolSummary: string;
begin
  Result := Format('工作进程 %d/%d 就绪 · %d 在线', [PoolReadyCount, FSlotCount, PoolConnectedCount]);
end;

end.