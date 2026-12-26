unit zSDStudioForm;

{ zSDStudioForm - LCL GUI of the ZSD-LF (stable-diffusion.cpp) Pascal toolset.

  What the user sees
    Header with purpose + click path, backend selector (auto / gpu / cpu),
    model combo, prompt / negative / size / steps / cfg / seed / vae tiling
    inputs, the generated image preview, an info memo and the run log.

  Click path
    Pick backend -> [刷新模型] (attaches to or launches zsd_lf_service.exe) ->
    pick model -> type prompt -> [开始生成] -> preview + info + log.

  Command line
    --auto                       refresh models, generate once with the
                                 built-in prompt, capture the window to
                                 <exe>_screen.png, write <exe>_last.json and exit
    --backend=cpu|gpu|auto       preselect the backend radio (default auto)
    --model=ID --prompt=TEXT --width=N --height=N --steps=N --cfg=F --seed=N
                                 override the auto-run inputs

  Files beside the exe: <exe>_run.log, <exe>_last.json, <exe>_screen.png.
  The service (gpu\ or cpu\zsd_lf_service.exe) and the LingoFuse DLLs live
  beside the exe; models come from %ZSDCPP_MODELS% or the models root selected in the tool. }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, StdCtrls, ExtCtrls,
  Z.Core, Z.PascalStrings, Z.Json,
  zSDCPP.Types, zSDCPP.Json, zSDCPP.Protocol, zSDCPP.Client, zSDCPP.Service.Manager,
  ZSDDemo.Kit;

type
  TzSDStudioForm = class(TForm)
  published
    pnlHeader: TPanel;
    lblTitle: TLabel;
    lblPurpose: TLabel;
    gbBackend: TGroupBox;
    rbAuto: TRadioButton;
    rbGpu: TRadioButton;
    rbCpu: TRadioButton;
    btnRefresh: TButton;
    btnStatus: TButton;
    btnShutdown: TButton;
    lblStatus: TLabel;
    pnlLeft: TPanel;
    lblModel: TLabel;
    cbModel: TComboBox;
    lblPrompt: TLabel;
    memoPrompt: TMemo;
    lblNegative: TLabel;
    edNegative: TEdit;
    lblW: TLabel;
    edW: TEdit;
    lblH: TLabel;
    edH: TEdit;
    lblSteps: TLabel;
    edSteps: TEdit;
    lblCfg: TLabel;
    edCfg: TEdit;
    lblSeed: TLabel;
    edSeed: TEdit;
    chkVaeTiling: TCheckBox;
    lblOutDir: TLabel;
    edOutDir: TEdit;
    lblFilename: TLabel;
    edFilename: TEdit;
    lblHint: TLabel;
    btnGenerate: TButton;
    pnlRight: TPanel;
    lblResultCap: TLabel;
    imgPreview: TImage;
    lblInfoCap: TLabel;
    memoInfo: TMemo;
    pnlBottom: TPanel;
    lblLogCap: TLabel;
    memoLog: TMemo;
    Timer1: TTimer;
    TimerAuto: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure btnRefreshClick(Sender: TObject);
    procedure btnGenerateClick(Sender: TObject);
    procedure btnStatusClick(Sender: TObject);
    procedure btnShutdownClick(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
    procedure TimerAutoTimer(Sender: TObject);
  private
    FClient: TZSDClient;
    FMgr: TZSDServiceManager;
    FLog: TZSDRunLog;
    FModels: TZSDModelList;
    FLast: TZSDGenResult;
    FBusy: Boolean;
    FAutoStage: Integer;
    FAutoIn: Boolean;
    FShutdownOnClose: Boolean;
    function SelectedBackend: string;
    procedure SetStatus(const S: string);
    procedure Note(const S: string);
    procedure Pump(Ms: Integer);
    function DoRefreshModels: Boolean;
    function DoGenerate: Boolean;
    procedure DoStatus;
    procedure AutoPrepare;
    procedure AutoNext;
  public
  end;

var
  StudioForm: TzSDStudioForm;

implementation

{$R *.lfm}

function TzSDStudioForm.SelectedBackend: string;
begin
  if rbGpu.Checked then
    Result := ZSD_BACKEND_GPU
  else if rbCpu.Checked then
    Result := ZSD_BACKEND_CPU
  else
    Result := ZSD_BACKEND_AUTO;
end;

procedure TzSDStudioForm.SetStatus(const S: string);
begin
  lblStatus.Caption := S;
  lblStatus.Update;
end;

procedure TzSDStudioForm.Note(const S: string);
begin
  if FLog <> nil then
    FLog.Note(S);
end;

procedure TzSDStudioForm.Pump(Ms: Integer);
var
  t0: QWord;
begin
  t0 := GetTickCount64;
  repeat
    Application.ProcessMessages;
    Sleep(5);
  until (GetTickCount64 - t0) >= QWord(Ms);
end;

procedure TzSDStudioForm.FormCreate(Sender: TObject);
var
  be: string;
begin
  FLog := TZSDRunLog.Create(ZSDSideFile('run.log'));
  FClient := TZSDClient.Create(ZSD_DEFAULT_ENDPOINT, ZSD_SERVICE_APP_NAME);
  FMgr := nil;
  FBusy := False;
  FAutoStage := -1;
  FAutoIn := False;
  FShutdownOnClose := False;
  memoPrompt.Text := 'a red apple on a wooden table, studio photo';
  be := LowerCase(CmdValue('backend', 'auto'));
  rbAuto.Checked := be = 'auto';
  rbGpu.Checked := be = 'gpu';
  rbCpu.Checked := be = 'cpu';
  if not (rbAuto.Checked or rbGpu.Checked or rbCpu.Checked) then
    rbAuto.Checked := True;

  Note('=== zSDCPP Studio start ===');
  Note('exe dir: ' + ZSDExeDir);
  Note('run log: ' + ZSDSideFile('run.log'));
  Note('DLLs: LingoFuse64.dll and z_ipc_64.dll must sit beside zSDStudio.exe');
  Note('service: gpu\zsd_lf_service.exe or cpu\zsd_lf_service.exe beside the exe');

  if HasCmd('auto') then
    begin
      AutoPrepare;
      FAutoStage := 0;            // kick AutoNext from TimerAutoTimer
      TimerAuto.Enabled := True;
    end;
end;

procedure TzSDStudioForm.FormClose(Sender: TObject; var CloseAction: TCloseAction);
begin
  TimerAuto.Enabled := False;
  Timer1.Enabled := False;
  Note('=== zSDCPP Studio close ===');
  try
    if FClient <> nil then
      FreeAndNil(FClient);
    if FMgr <> nil then
      FreeAndNil(FMgr);
  except
    on E: Exception do
      Note('close error: ' + E.Message);
  end;
  if FLog <> nil then
    begin
      FLog.CloseFile;
      FLog.Free;
      FLog := nil;
    end;
  CloseAction := caFree;
end;

function TzSDStudioForm.DoRefreshModels: Boolean;
var
  cfg: TZSDServiceConfig;
  msg: TPascalString;
  i, pick: Integer;
  info: TZSDServiceInfo;
  line: string;
begin
  Result := False;
  if FBusy then
    Exit;
  FBusy := True;
  try
    SetStatus('正在连接 / 拉起服务…');
    Note('refresh: backend=' + SelectedBackend);
    Application.ProcessMessages;
    if FMgr <> nil then
      FreeAndNil(FMgr);
    cfg := ZSDDefaultServiceConfig('', SelectedBackend, '');
    FMgr := TZSDServiceManager.Create(cfg);
    if not FMgr.EnsureRunning(msg) then
      begin
        Note('service unavailable: ' + string(msg));
        SetStatus('服务不可用');
        Exit(False);
      end;
    Note('service: ' + string(msg));
    info := FClient.Info;
    if not info.Ok then
      begin
        Note('info failed: ' + string(info.ErrorCode) + ' ' + string(info.ErrorMessage));
        SetStatus('info 失败');
        Exit(False);
      end;
    FModels := FClient.ListModels;
    cbModel.Items.BeginUpdate;
    try
      cbModel.Items.Clear;
      pick := -1;
      for i := 0 to FModels.Count - 1 do
        begin
          line := string(FModels.Models[i].Id) + '  ' + string(FModels.Models[i].Name);
          if FModels.Models[i].IsDefault then
            begin
              line := line + '  (默认)';
              if pick < 0 then
                pick := i;
            end;
          cbModel.Items.Add(line);
        end;
      if pick < 0 then pick := 0;
      if FModels.Count > 0 then
        cbModel.ItemIndex := pick;
    finally
      cbModel.Items.EndUpdate;
    end;
    Note(Format('info: variant=%s backend=%s device=%s sd_version=%s models=%d',
      [string(info.BackendVariant), string(info.Backend), string(info.Device),
       string(info.SdVersion), FModels.Count]));
    for i := 0 to FModels.Count - 1 do
      Note('  model: ' + string(FModels.Models[i].Summary));
    memoInfo.Lines.Text :=
      string(info.Summary) + sLineBreak +
      'models_root=' + string(info.ModelsRoot) + sLineBreak +
      'output_dir=' + string(info.OutputDir) + sLineBreak +
      'sd_version=' + string(info.SdVersion) + '  sd_cpp=' + string(info.SdCpp);
    SetStatus(Format('已连接：%s 后端 %s，模型 %d 个',
      [string(info.BackendVariant), string(info.Backend), FModels.Count]));
    Result := True;
  finally
    FBusy := False;
    Pump(10);
    if FLog <> nil then FLog.DrainTo(memoLog);
  end;
end;

function TzSDStudioForm.DoGenerate: Boolean;
var
  opts: TZSDGenOptions;
  modelId: string;
  t0: QWord;
  i: Integer;
  info: string;
begin
  Result := False;
  if FBusy then
    Exit;
  if Trim(memoPrompt.Text) = '' then
    begin
      Note('generate: prompt is empty');
      SetStatus('请先填写提示词');
      Exit;
    end;
  FBusy := True;
  try
    if (cbModel.ItemIndex >= 0) and (cbModel.ItemIndex < FModels.Count) then
      modelId := string(FModels.Models[cbModel.ItemIndex].Id)
    else
      modelId := 'auto';
    opts := ZSDDefaultGenOptions(Trim(memoPrompt.Text), modelId);
    if Trim(edNegative.Text) <> '' then
      opts.NegativePrompt := TPascalString(Trim(edNegative.Text));
    opts.HasWidth := True;
    opts.Width := StrToIntDef(edW.Text, 512);
    opts.HasHeight := True;
    opts.Height := StrToIntDef(edH.Text, 512);
    opts.HasSteps := True;
    opts.Steps := StrToIntDef(edSteps.Text, 1);
    opts.HasCfg := True;
    opts.CfgScale := StrToFloatDef(edCfg.Text, 1.0);
    opts.HasSeed := True;
    opts.Seed := StrToInt64Def(edSeed.Text, 42);
    opts.HasVaeTiling := True;
    opts.VaeTiling := chkVaeTiling.Checked;
    if Trim(edOutDir.Text) <> '' then
      opts.OutputDir := TPascalString(Trim(edOutDir.Text));
    if Trim(edFilename.Text) <> '' then
      opts.Filename := TPascalString(Trim(edFilename.Text));

    SetStatus(Format('生成中：%s %dx%d • %d 步…', [modelId, opts.Width, opts.Height, opts.Steps]));
    Note(Format('generate: model=%s size=%dx%d steps=%d cfg=%.2f seed=%d prompt="%s"',
      [modelId, opts.Width, opts.Height, opts.Steps, opts.CfgScale, opts.Seed, string(opts.Prompt)]));
    Application.ProcessMessages;
    t0 := GetTickCount64;
    FLast := FClient.Generate(opts, 900000);
    if FLast.Ok then
      begin
        info := string(FLast.Summary) + sLineBreak +
          'model=' + string(FLast.Model) + '  family=' + string(FLast.Family) +
          '  mode=' + string(FLast.Mode) + sLineBreak +
          'backend=' + string(FLast.Backend) + '  variant=' + string(FLast.BackendVariant) +
          '  device=' + string(FLast.Device) + sLineBreak +
          'sd_version=' + string(FLast.SdVersion) + '  sd_revision=' + string(FLast.SdRevision) + sLineBreak +
          Format('elapsed_ms=%.1f  wall_ms=%.1f', [FLast.ElapsedMs, FLast.WallMs]) + sLineBreak;
        for i := 0 to FLast.Count - 1 do
          info := info + Format('image[%d]=%s (%dx%d, %d bytes)',
            [i, string(FLast.Images[i].Path_), FLast.Images[i].Width,
             FLast.Images[i].Height, FLast.Images[i].Bytes]) + sLineBreak;
        memoInfo.Lines.Text := info;
        Note('generate ok: ' + string(FLast.Summary));
        if FLast.Count > 0 then
          begin
            try
              imgPreview.Picture.LoadFromFile(string(FLast.Images[0].Path_));
              imgPreview.Refresh;
            except
              on E: Exception do
                Note('preview load failed: ' + E.Message);
            end;
          end;
        SetStatus(Format('完成：%.0f ms  %dx%d  seed=%d',
          [FLast.ElapsedMs, FLast.Width, FLast.Height, FLast.Seed]));
        Result := True;
      end
    else
      begin
        memoInfo.Lines.Text := 'generate failed: ' + string(FLast.ErrorCode) + ' ' + string(FLast.ErrorMessage);
        Note('generate failed: ' + string(FLast.ErrorCode) + ' ' + string(FLast.ErrorMessage));
        SetStatus('生成失败：' + string(FLast.ErrorCode));
      end;
    ZSDWriteFileText(ZSDSideFile('last.json'), string(FLast.RawJSON));
    Note(Format('generate roundtrip: %d ms', [GetTickCount64 - t0]));
  finally
    FBusy := False;
    Pump(10);
    if FLog <> nil then FLog.DrainTo(memoLog);
  end;
end;

procedure TzSDStudioForm.DoStatus;
var
  st: TZSDStatusInfo;
begin
  if FBusy then
    Exit;
  FBusy := True;
  try
    st := FClient.Status;
    if st.Ok then
      Note('status: ' + string(st.Summary))
    else
      Note('status: service not reachable (' + string(st.ErrorCode) + ')');
    if st.RawJSON <> '' then
      ZSDWriteFileText(ZSDSideFile('status.json'), string(st.RawJSON));
  finally
    FBusy := False;
    Pump(10);
    if FLog <> nil then FLog.DrainTo(memoLog);
  end;
end;

procedure TzSDStudioForm.btnRefreshClick(Sender: TObject);
begin
  DoRefreshModels;
end;

procedure TzSDStudioForm.btnGenerateClick(Sender: TObject);
begin
  DoGenerate;
end;

procedure TzSDStudioForm.btnStatusClick(Sender: TObject);
begin
  DoStatus;
end;

procedure TzSDStudioForm.btnShutdownClick(Sender: TObject);
begin
  if FBusy then
    Exit;
  if FMgr <> nil then
    begin
      Note('shutdown: ' + BoolWord(FMgr.StopService(12000)));
      SetStatus('服务已停止（或非本进程启动，保持运行）');
    end;
  Pump(10);
  if FLog <> nil then FLog.DrainTo(memoLog);
end;

procedure TzSDStudioForm.Timer1Timer(Sender: TObject);
begin
  if (FClient <> nil) and (not FBusy) then
    FClient.Sync;
  if FLog <> nil then
    FLog.DrainTo(memoLog);
end;

procedure TzSDStudioForm.AutoPrepare;
begin
  if CmdValue('prompt', '') <> '' then
    memoPrompt.Text := CmdValue('prompt', '');
  if CmdValue('width', '') <> '' then edW.Text := CmdValue('width', '512');
  if CmdValue('height', '') <> '' then edH.Text := CmdValue('height', '512');
  if CmdValue('steps', '') <> '' then edSteps.Text := CmdValue('steps', '1');
  if CmdValue('cfg', '') <> '' then edCfg.Text := CmdValue('cfg', '1.0');
  if CmdValue('seed', '') <> '' then edSeed.Text := CmdValue('seed', '42');
  if CmdValue('outdir', '') <> '' then edOutDir.Text := CmdValue('outdir', '');
  if CmdValue('filename', '') <> '' then edFilename.Text := CmdValue('filename', '');
end;

procedure TzSDStudioForm.AutoNext;
var
  detail: string;
  ok: Boolean;
  wanted: string;
  i: Integer;
begin
  // Re-entrancy guard: DoRefreshModels / DoGenerate pump the message loop
  // (Pump), which would otherwise fire TimerAuto again while a stage is
  // still running and skip the generate step.
  if FAutoIn then
    Exit;
  FAutoIn := True;
  try
  if FAutoStage = 0 then
    begin
      FAutoStage := 1;
      ok := DoRefreshModels;
      if ok then
        begin
          wanted := CmdValue('model', '');
          if wanted <> '' then
            for i := 0 to FModels.Count - 1 do
              if SameText(string(FModels.Models[i].Id), wanted) then
                cbModel.ItemIndex := i;
          DoGenerate;
        end
      else
        Note('auto: aborted, service not reachable');
    end
  else if FAutoStage = 1 then
    begin
      FAutoStage := 2;
      Pump(150);
      ok := ZSDCaptureForm(Self, ZSDSideFile('screen.png'), detail);
      Note('auto: screen capture ' + BoolWord(ok) + ' ' + detail);
      Note('auto: result=' + BoolWord(FLast.Ok) + ' json=' + ZSDSideFile('last.json'));
      if FLog <> nil then FLog.DrainTo(memoLog);
    end
  else if FAutoStage = 2 then
    begin
      FAutoStage := 3;
      TimerAuto.Enabled := False;
      Close;
    end;
  finally
    FAutoIn := False;
  end;
end;

procedure TzSDStudioForm.TimerAutoTimer(Sender: TObject);
begin
  if FBusy then
    Exit;
  AutoNext;
end;

end.