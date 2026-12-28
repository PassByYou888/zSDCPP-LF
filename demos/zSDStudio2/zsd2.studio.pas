unit zsd2.studio;

{ zSD Studio 2.1 - main form (LCL design file zsd2.studio.lfm paired).
  Image-rich modern light UI (AI-generated wallpapers themed for the studio).
  Main process control surface: job queue, multi-worker pool (LingoFuse IPC),
  model catalog + download subprocess, and the Z-Raster post editor entry. }

{$mode objfpc}{$H+}{$CODEPAGE UTF8}

interface

uses
  Classes, SysUtils, IniFiles, Forms, Controls, Graphics, Dialogs, ExtCtrls, StdCtrls, ComCtrls, Grids, Math,
  Windows,
  Z.Core, Z.PascalStrings, Z.UPascalStrings,
  ZSDCPP.Types, ZSDCPP.Client, ZSDCPP.Service.Manager,
  ZSDDemo.Kit,
  zsd2.theme, zsd2.raster, zsd2.core, zsd2.api, zsd2.editor;

type
  TzSDStudioForm = class(TForm)
    pnlHeader: TPanel;
    imgBrandIcon: TImage;
    lblBrand: TLabel;
    lblSub: TLabel;
    lblSvcState: TLabel;
    btnRefreshAll: TButton;
    btnThemeToggle: TButton;
    pnlSide: TPanel;
    lblNavTitle: TLabel;
    btnNavCreate: TButton;
    btnNavJobs: TButton;
    btnNavModels: TButton;
    btnNavEdit: TButton;
    pnlSideDivider: TPanel;
    pnlSideTip: TPanel;
    lblSideTip: TLabel;
    imgSideArt: TImage;
    lblSideHint: TLabel;
    lblVersion: TLabel;
    pnlMain: TPanel;
    pgCreate: TPanel;
    pnlCreateForm: TPanel;
    lblHeroKicker: TLabel;
    lblHeading: TLabel;
    lblCreateSub: TLabel;
    lblPromptTitle: TLabel;
    memoPrompt: TMemo;
    btnIdeaProduct: TButton;
    btnIdeaArt: TButton;
    btnIdeaCity: TButton;
    lblNegTitle: TLabel;
    editNegative: TEdit;
    lblModelTitle: TLabel;
    comboModel: TComboBox;
    btnModelMgr: TButton;
    lblModelSourceHint: TLabel;
    lblParamsTitle: TLabel;
    lblWidth: TLabel;
    editWidth: TEdit;
    lblHeight: TLabel;
    editHeight: TEdit;
    lblSteps: TLabel;
    editSteps: TEdit;
    lblCfg: TLabel;
    editCfg: TEdit;
    lblSeed: TLabel;
    editSeed: TEdit;
    lblSampler: TLabel;
    comboSampler: TComboBox;
    lblScheduler: TLabel;
    comboScheduler: TComboBox;
    lblOutputTitle: TLabel;
    editOutDir: TEdit;
    btnOutDir: TButton;
    pnlDivider: TPanel;
    btnGenerate: TButton;
    btnReset: TButton;
    lblWorkers: TLabel;
    comboWorkers: TComboBox;
    lblWorkersHint: TLabel;
    lblCreateHint: TLabel;
    pnlPreviewCard: TPanel;
    lblPreviewKicker: TLabel;
    lblPreviewTitle: TLabel;
    imgPreview: TImage;
    lblPreviewMeta: TLabel;
    btnPreviewEdit: TButton;
    btnPreviewFolder: TButton;
    pgJobs: TPanel;
    pnlJobsHero: TPanel;
    lblJobsTitle: TLabel;
    lblJobsSummary: TLabel;
    lblJobsDesc: TLabel;
    imgJobsHero: TImage;
    gridJobs: TStringGrid;
    pnlJobsRight: TPanel;
    lblJobPreviewTitle: TLabel;
    imgJobPreview: TImage;
    memoJobDetail: TMemo;
    btnJobEdit: TButton;
    btnRetryJob: TButton;
    btnCancelJob: TButton;
    btnRemoveJob: TButton;
    btnClearDone: TButton;
    lblJobsHint: TLabel;
    pgModels: TPanel;
    pnlModelsHero: TPanel;
    lblModelsTitle: TLabel;
    lblModelsSub: TLabel;
    pnlModelHintBox: TPanel;
    lblModelHint: TLabel;
    imgModelsHero: TImage;
    pnlModelFilter: TPanel;
    lblModelFilterKind: TLabel;
    comboModelCategory: TComboBox;
    lblModelFilterSearch: TLabel;
    editModelSearch: TEdit;
    btnModelFilterClear: TButton;
    lblModelFilterInfo: TLabel;
    gridModels: TStringGrid;
    pnlModelsRight: TPanel;
    lblModelDescTitle: TLabel;
    memoModelDesc: TMemo;
    btnSetModel: TButton;
    btnDownloadModel: TButton;
    btnRefreshModels: TButton;
    btnOpenModelDir: TButton;
    lblDownloadTitle: TLabel;
    btnClearFinishedDownloads: TButton;
    lstDownloads: TListBox;
    pbDownload: TProgressBar;
    memoDownloadLog: TMemo;
    stbMain: TStatusBar;
    Timer1: TTimer;
    TimerStartup: TTimer;
    TimerAuto: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure btnNavClick(Sender: TObject);
    procedure btnRefreshAllClick(Sender: TObject);
  procedure btnThemeToggleClick(Sender: TObject);
    procedure comboModelChange(Sender: TObject);
    procedure btnModelMgrClick(Sender: TObject);
    procedure btnOutDirClick(Sender: TObject);
    procedure btnGenerateClick(Sender: TObject);
    procedure btnResetClick(Sender: TObject);
    procedure btnIdeaClick(Sender: TObject);
    procedure btnPreviewEditClick(Sender: TObject);
    procedure btnPreviewFolderClick(Sender: TObject);
    procedure gridJobsClick(Sender: TObject);
    procedure gridJobsDblClick(Sender: TObject);
    procedure btnJobEditClick(Sender: TObject);
    procedure btnRetryJobClick(Sender: TObject);
    procedure btnCancelJobClick(Sender: TObject);
    procedure btnRemoveJobClick(Sender: TObject);
    procedure btnClearDoneClick(Sender: TObject);
    procedure gridModelsClick(Sender: TObject);
    procedure comboModelCategoryChange(Sender: TObject);
    procedure editModelSearchChange(Sender: TObject);
    procedure btnModelFilterClearClick(Sender: TObject);
    procedure lstDownloadsClick(Sender: TObject);
    procedure btnClearFinishedDownloadsClick(Sender: TObject);
    procedure btnSetModelClick(Sender: TObject);
    procedure btnDownloadModelClick(Sender: TObject);
    procedure btnRefreshModelsClick(Sender: TObject);
    procedure btnOpenModelDirClick(Sender: TObject);
    procedure comboWorkersChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
    procedure TimerStartupTimer(Sender: TObject);
    procedure TimerAutoTimer(Sender: TObject);
  private
    FCore: TZSDCore;
    FEditForm: TzSDEditForm;
    FModels: TZSDModelList;
    FModelsLoaded: Boolean;
    FModelsError: string;
    FCurrentModel: string;
    FSelectedModel: Integer;
    FCurrentPreview: string;
    FJobsSig: string;
    FSelectedJobId: Integer;
    FLoading: Boolean;
    FModelView: array of Integer;
    FSelectedDownload: string;
    FDownloadsSig: string;
    FDownloadFinishedSerial: Integer;
    FPoolWorkers: Integer;
    FBackend: string;
    FAuto: Boolean;
    FAutoUIOnly: Boolean;
    FAutoDownloads: string;
  FThemeIni: string;
    FAutoStage: Integer;
    FAutoSeed: Int64;
    FAutoPrompt: string;
    FAutoOutDir: string;
    FAutoJobs: array of Integer;
    FAutoNotes: TStringList;
    FClosed: Boolean;
    FAPI: TZSDJobApiServer;
    FAPIOnly: Boolean;
    FAPIShutdownSeen: Boolean;
    procedure StartApiServer;
    procedure EnsureEditorForm;
    procedure ApplyTheme;
    procedure LoadInitialArt;
    procedure ShowPage(Page: Integer);
    procedure UpdateNavStyle(Page: Integer);
    procedure UpdateHeaderState;
    function BuildOptions(const APrompt: string; ASeed: Int64; const ATitleSuffix: string): TZSDGenOptions;
    procedure ApplyModelDefaults(Idx: Integer);
    function RefreshModelsNow(Quiet: Boolean): Boolean;
    procedure PopulateModelCombos;
    function ModelMatchesFilter(const M: TZSDModelInfo): Boolean;
    procedure UpdateModelFilterInfo;
    procedure ShowDownloadLogFor(const ModelId: string; ClearFirst: Boolean);
    procedure UpdateDownloadsUI;
    procedure UpdateModelsGrid;
    procedure ShowModelDetail(Idx: Integer);
    procedure UpdateJobsUI;
    procedure ShowJobDetail(J: TZSDJob);
    procedure SetPreviewImage(const APath, AMeta: string);
    procedure LoadPreviewFromFile(const APath: string);
    procedure AppendLogLines(Lines: TStrings);
    procedure OpenPathInExplorer(const APath: string);
    function FindJobById(Id: Integer): TZSDJob;
    function SelectedJob: TZSDJob;
    function ModelPresent(const M: TZSDModelInfo): Boolean;
    function ModelIdOf(Idx: Integer): string;
    procedure StartPool;
    procedure StepAuto;
    procedure DoAutoFinish;
    function JsonEsc(const S: string): string;
  end;

var
  StudioForm: TzSDStudioForm;

function SizeOfFile(const AFile: string): Int64;

implementation

{$R *.lfm}

const
  ZSDThirdPartyModelHint =
    '其他兼容模型：如果 PassByYou888 ModelScope 收录的模型不够用，可自行前往其他网站下载兼容 stable-diffusion.cpp 的模型，' +
    '按 zsd_model.json 目录格式放入模型目录即可使用。';

function ModelKindLabel(const K: string): string;
begin
  if K = 'video' then Result := '视频生成'
  else if K = 'upscaler' then Result := '超分/放大'
  else if K = 'lora' then Result := 'LoRA 适配'
  else if K = 'component' then Result := '共享组件'
  else if K = 'taesd' then Result := 'TAESD 预览'
  else Result := '图像生成/编辑';
end;

function TzSDStudioForm.JsonEsc(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    case S[I] of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #10: Result := Result + '\n';
      #13: ;
      #9: Result := Result + '\t';
    else
      Result := Result + S[I];
    end;
end;

procedure TzSDStudioForm.FormCreate(Sender: TObject);
var
  I, W, H, St: Integer;
  Bk: string;
begin
  FCore := nil;
  FAPI := nil;
  FEditForm := nil;
  FAPIShutdownSeen := False;
  FModelsLoaded := False;
  FModelsError := '';
  FSelectedModel := -1;
  FSelectedDownload := '';
  FDownloadsSig := '<init>';
  FDownloadFinishedSerial := 0;
  SetLength(FModelView, 0);
  FSelectedJobId := -1;
  FLoading := True;
  FClosed := False;
  FAutoNotes := TStringList.Create;
  Application.Scaled := False;
  FAPIOnly := HasCmd('api-only');
  FAutoUIOnly := HasCmd('auto-ui');
  FAuto := (HasCmd('auto') or FAutoUIOnly) and (not FAPIOnly);
  FAutoDownloads := CmdValue('auto-downloads', '');

  Bk := CmdValue('backend', ZSD_BACKEND_AUTO);
  if Bk = '' then Bk := ZSD_BACKEND_AUTO;
  FBackend := Bk;
  FPoolWorkers := EnsureRange(CmdInt('workers', 2), 1, 4);
  FAutoSeed := CmdInt('seed', 42);
  W := CmdInt('width', 512);
  H := CmdInt('height', 512);
  St := CmdInt('steps', 2);
  FAutoPrompt := CmdValue('prompt', 'a red apple on a wooden table, soft natural light, product photo');
  FAutoOutDir := CmdValue('outdir', '');

  FThemeIni := IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + 'zsd_ui.ini';
  ForceDirectories(ExtractFileDir(FThemeIni));
  try
    with TIniFile.Create(FThemeIni) do
    try
      ZSDSetTheme(ReadBool('ui', 'light', True));
    finally
      Free;
    end;
  except
    ZSDSetTheme(True);
  end;
  ApplyTheme;
  LoadInitialArt;
  lblPreviewMeta.Caption := '示例视觉由 zSDCPP 在本机 GPU 生成；填写左侧提示词并点击「开始生成」后，这里会显示你的作品。';
  memoJobDetail.Text := '尚未选择任务。'#13#10'任务完成后可在此查看参数并一键进入后期编辑。';

  memoPrompt.Text := FAutoPrompt;
  editWidth.Text := IntToStr(W);
  editHeight.Text := IntToStr(H);
  editSteps.Text := IntToStr(St);
  editCfg.Text := CmdValue('cfg', '1.0');
  editSeed.Text := IntToStr(FAutoSeed);

  comboSampler.Items.Clear;
  comboSampler.Items.Add('euler_a');
  comboSampler.Items.Add('euler');
  comboSampler.Items.Add('dpm++2m');
  comboSampler.Items.Add('dpm++2s_a');
  comboSampler.Items.Add('lcm');
  comboSampler.Items.Add('ddpm');
  comboSampler.ItemIndex := 0;

  comboScheduler.Items.Clear;
  comboScheduler.Items.Add('discrete');
  comboScheduler.Items.Add('karras');
  comboScheduler.Items.Add('exponential');
  comboScheduler.Items.Add('ays');
  comboScheduler.ItemIndex := 0;

  comboWorkers.Items.Clear;
  comboWorkers.Items.Add('1');
  comboWorkers.Items.Add('2');
  comboWorkers.Items.Add('3');
  comboWorkers.Items.Add('4');
  comboWorkers.ItemIndex := FPoolWorkers - 1;

  comboModelCategory.Items.Clear;
  comboModelCategory.Items.Add('全部类型');
  comboModelCategory.Items.Add('图像生成 / 编辑');
  comboModelCategory.Items.Add('视频生成');
  comboModelCategory.Items.Add('超分 / 放大');
  comboModelCategory.Items.Add('LoRA 适配');
  comboModelCategory.Items.Add('共享组件');
  comboModelCategory.Items.Add('TAESD 预览');
  comboModelCategory.ItemIndex := 0;
  editModelSearch.Text := '';

  gridJobs.ColWidths[0] := 44;
  gridJobs.ColWidths[1] := 96;
  gridJobs.ColWidths[2] := 112;
  gridJobs.ColWidths[3] := 316;
  gridJobs.ColWidths[4] := 96;
  gridJobs.ColWidths[5] := 90;
  gridJobs.ColWidths[6] := 92;
  gridJobs.Cells[0, 0] := '#';
  gridJobs.Cells[1, 0] := '状态';
  gridJobs.Cells[2, 0] := '模型';
  gridJobs.Cells[3, 0] := '提示词';
  gridJobs.Cells[4, 0] := '尺寸';
  gridJobs.Cells[5, 0] := '用时';
  gridJobs.Cells[6, 0] := '输出文件';
  gridJobs.RowCount := 2;
  gridJobs.Rows[1].Clear;

  gridModels.ColWidths[0] := 92;
  gridModels.ColWidths[1] := 186;
  gridModels.ColWidths[2] := 126;
  gridModels.ColWidths[3] := 364;
  gridModels.Cells[0, 0] := '状态';
  gridModels.Cells[1, 0] := '模型 ID';
  gridModels.Cells[2, 0] := '类型';
  gridModels.Cells[3, 0] := '说明';
  gridModels.RowCount := 2;

  FCore := TZSDCore.Create(ZSDExeDir, CmdValue('models', ''));
  if FAutoOutDir <> '' then
    FCore.OutputDir := FAutoOutDir;
  editOutDir.Text := FCore.OutputDir;
  ForceDirectories(FCore.OutputDir);

  FLoading := False;

  ShowPage(0);
  lblSvcState.Caption := '● 正在启动工作进程…';
  StartApiServer;
  StartPool;
  stbMain.SimpleText := '工作空间：' + FCore.BaseDir + ' ｜ 模型目录：' + FCore.ModelsRoot;

  if FAuto then
    FAutoStage := 0
  else
    FAutoStage := -1;
  TimerAuto.Enabled := FAuto;
end;

procedure TzSDStudioForm.ApplyTheme;
begin
  ZSDApplyFormChrome(Self);
  pnlHeader.Color := ZClrSurface;
  pnlSide.Color := ZClrSurfaceAlt;
  pnlSide.BorderStyle := bsNone;
  pnlMain.Color := ZClrBg;
  pgCreate.Color := ZClrBg;
  pgJobs.Color := ZClrBg;
  pgModels.Color := ZClrBg;
  pnlCreateForm.Color := ZClrSurface;
  pnlPreviewCard.Color := ZClrSurface;
  pnlJobsHero.Color := ZClrSurface;
  pnlJobsRight.Color := ZClrSurface;
  pnlModelsHero.Color := ZClrSurface;
  pnlModelFilter.Color := ZClrSurface;
  pnlModelsRight.Color := ZClrSurface;
  pnlSideTip.Color := ZClrAccentSoft;
  pnlSideDivider.Color := ZClrDivider;
  pnlDivider.Color := ZClrDivider;
  pnlModelHintBox.Color := ZClrAccentSoft;

  ZSDStyleLabel(lblBrand, ZClrText, -28, True);
  ZSDStyleLabel(lblSub, ZClrMuted, -15);
  ZSDStyleLabel(lblSvcState, ZClrMuted, -15, True);
  ZSDStyleLabel(lblNavTitle, ZClrMuted, -15);
  ZSDStyleLabel(lblSideTip, ZClrText, -14);
  ZSDStyleLabel(lblSideHint, ZClrMuted, -14);
  ZSDStyleLabel(lblVersion, ZClrMuted, -14);

  ZSDStyleLabel(lblHeroKicker, ZClrAccentText, -14, True);
  ZSDStyleLabel(lblHeading, ZClrText, -23, True);
  ZSDStyleLabel(lblCreateSub, ZClrMuted, -14);
  ZSDStyleLabel(lblPromptTitle, ZClrText, -17, True);
  ZSDStyleLabel(lblNegTitle, ZClrText, -17, True);
  ZSDStyleLabel(lblModelTitle, ZClrText, -17, True);
  ZSDStyleLabel(lblModelSourceHint, ZClrMuted, -14);
  ZSDStyleLabel(lblParamsTitle, ZClrText, -17, True);
  ZSDStyleLabel(lblOutputTitle, ZClrText, -17, True);
  ZSDStyleLabel(lblWidth, ZClrText, -15);
  ZSDStyleLabel(lblHeight, ZClrText, -15);
  ZSDStyleLabel(lblSteps, ZClrText, -15);
  ZSDStyleLabel(lblCfg, ZClrText, -15);
  ZSDStyleLabel(lblSeed, ZClrText, -15);
  ZSDStyleLabel(lblSampler, ZClrText, -15);
  ZSDStyleLabel(lblScheduler, ZClrText, -15);
  ZSDStyleLabel(lblWorkers, ZClrText, -15);
  ZSDStyleLabel(lblWorkersHint, ZClrMuted, -14);
  ZSDStyleLabel(lblCreateHint, ZClrMuted, -14);

  ZSDStyleLabel(lblPreviewKicker, ZClrAccentText, -14, True);
  ZSDStyleLabel(lblPreviewTitle, ZClrText, -23, True);
  ZSDStyleLabel(lblPreviewMeta, ZClrMuted, -15);

  ZSDStyleLabel(lblJobsTitle, ZClrText, -23, True);
  ZSDStyleLabel(lblJobsSummary, ZClrMuted, -15);
  ZSDStyleLabel(lblJobsDesc, ZClrMuted, -15);
  ZSDStyleLabel(lblJobPreviewTitle, ZClrText, -19, True);
  ZSDStyleLabel(lblJobsHint, ZClrMuted, -14);

  ZSDStyleLabel(lblModelsTitle, ZClrText, -23, True);
  ZSDStyleLabel(lblModelsSub, ZClrMuted, -15);
  ZSDStyleLabel(lblModelHint, ZClrAccentText, -14);
  ZSDStyleLabel(lblModelFilterKind, ZClrMuted, -14, True);
  ZSDStyleLabel(lblModelFilterSearch, ZClrMuted, -14, True);
  ZSDStyleLabel(lblModelFilterInfo, ZClrMuted, -14);
  ZSDStyleLabel(lblModelDescTitle, ZClrText, -19, True);
  ZSDStyleLabel(lblDownloadTitle, ZClrText, -17, True);

  ZSDStyleMemo(memoPrompt, False);
  ZSDStyleMemo(memoJobDetail, True);
  ZSDStyleMemo(memoModelDesc, True);
  ZSDStyleMemo(memoDownloadLog, True);
  ZSDStyleEdit(editNegative);
  ZSDStyleEdit(editWidth);
  ZSDStyleEdit(editHeight);
  ZSDStyleEdit(editSteps);
  ZSDStyleEdit(editCfg);
  ZSDStyleEdit(editSeed);
  ZSDStyleEdit(editOutDir);
  ZSDStyleEdit(editModelSearch);
  ZSDStyleListBox(lstDownloads);
  ZSDStyleCombo(comboModel);
  ZSDStyleCombo(comboModelCategory);
  ZSDStyleCombo(comboSampler);
  ZSDStyleCombo(comboScheduler);
  ZSDStyleCombo(comboWorkers);
  ZSDStyleGrid(gridJobs, 40);
  ZSDStyleGrid(gridModels, 40);

  ZSDStyleSecondary(btnRefreshAll);
  ZSDStyleSecondary(btnThemeToggle);
  if ZSDThemeLight then btnThemeToggle.Caption := '深色主题' else btnThemeToggle.Caption := '浅色主题';
  ZSDStyleSecondary(btnModelMgr);
  ZSDStyleSecondary(btnIdeaProduct);
  ZSDStyleSecondary(btnIdeaArt);
  ZSDStyleSecondary(btnIdeaCity);
  ZSDStyleSecondary(btnOutDir);
  ZSDStyleSecondary(btnPreviewFolder);
  ZSDStylePrimary(btnPreviewEdit);
  ZSDStyleSecondary(btnReset);
  ZSDStylePrimary(btnGenerate);
  ZSDStylePrimary(btnJobEdit);
  ZSDStyleSecondary(btnRetryJob);
  ZSDStyleSecondary(btnCancelJob);
  ZSDStyleSecondary(btnRemoveJob);
  ZSDStyleSecondary(btnClearDone);
  ZSDStylePrimary(btnDownloadModel);
  ZSDStyleSecondary(btnSetModel);
  ZSDStyleSecondary(btnRefreshModels);
  ZSDStyleSecondary(btnOpenModelDir);
  ZSDStyleSecondary(btnModelFilterClear);
  ZSDStyleSecondary(btnClearFinishedDownloads);

  lblSvcState.Anchors := [akTop, akRight];
  imgPreview.Color := ZClrSurfaceAlt;
  imgJobPreview.Color := ZClrSurfaceAlt;
  imgJobsHero.Color := ZClrBorder;
  imgModelsHero.Color := ZClrBorder;
  imgSideArt.Color := ZClrBorder;
end;

procedure TzSDStudioForm.LoadInitialArt;
begin
  ZSDLoadArt(imgBrandIcon, 'ui_brand_icon.png');
  ZSDLoadArt(imgSideArt, 'ui_sidebar_studio.png');
  ZSDLoadArt(imgPreview, 'ui_hero_welcome.png');
  ZSDLoadArt(imgJobsHero, 'ui_jobs_flow.png');
  ZSDLoadArt(imgModelsHero, 'ui_models_gallery.png');
  ZSDLoadArt(imgJobPreview, 'ui_jobs_flow.png');
end;

function TzSDStudioForm.ModelIdOf(Idx: Integer): string;
begin
  if (Idx >= 0) and (Idx < Length(FModels.Models)) then
    Result := FModels.Models[Idx].Id.Text
  else
    Result := '';
end;

procedure TzSDStudioForm.StartApiServer;
var
  Host, Token, Env: string;
  P: Integer;
begin
  if FCore = nil then Exit;
  if HasCmd('no-api') then Exit;
  Env := SysUtils.GetEnvironmentVariable('ZSDCPP_API_DISABLED');
  if (Env = '1') or (LowerCase(Env) = 'true') then Exit;

  Host := CmdValue('api-host', '');
  if Host = '' then Host := SysUtils.GetEnvironmentVariable('ZSDCPP_API_HOST');
  if Host = '' then Host := '127.0.0.1';

  P := CmdInt('api-port', -1);
  if P < 0 then
    P := StrToIntDef(SysUtils.GetEnvironmentVariable('ZSDCPP_API_PORT'), 8795);
  if (P <= 0) or (P > 65535) then P := 8795;

  Token := CmdValue('api-token', '');
  if Token = '' then Token := SysUtils.GetEnvironmentVariable('ZSDCPP_API_TOKEN');

  FAPI := TZSDJobApiServer.Create(FCore, Host, P, Token,
    FAPIOnly or HasCmd('api-allow-shutdown'));
  try
    FAPI.Start;
  except
    on E: Exception do
      FAPI.LastError := E.ClassName + ': ' + E.Message;
  end;
end;

procedure TzSDStudioForm.StartPool;
begin
  FModelsLoaded := False;
  FModelsError := '';
  FCurrentPreview := '';
  FJobsSig := '';
  FSelectedJobId := -1;
  FDownloadsSig := '<init>';
  FCore.ConfigurePool(FPoolWorkers, FBackend);
  lblSvcState.Caption := '● 工作进程启动中…（' + IntToStr(FPoolWorkers) + ' 个推理槽）';
  ZSDStyleLabel(lblSvcState, ZClrWarning, -13, True);
end;

procedure TzSDStudioForm.btnNavClick(Sender: TObject);
var
  Page: Integer;
begin
  Page := 0;
  if Sender = btnNavJobs then Page := 1
  else if Sender = btnNavModels then Page := 2
  else if Sender = btnNavEdit then Page := 3;
  ShowPage(Page);
end;

procedure TzSDStudioForm.ShowPage(Page: Integer);
begin
  if (Page = 3) then
    begin
      EnsureEditorForm;
      FEditForm.Show;
      FEditForm.BringToFront;
      UpdateNavStyle(-1);
      Exit;
    end;
  pgCreate.Visible := Page = 0;
  pgJobs.Visible := Page = 1;
  pgModels.Visible := Page = 2;
  UpdateNavStyle(Page);
  if (Page = 1) then UpdateJobsUI;
  if (Page = 2) and FModelsLoaded then UpdateModelsGrid;
end;

procedure TzSDStudioForm.UpdateNavStyle(Page: Integer);
begin
  ZSDStyleSide(btnNavCreate, Page = 0);
  ZSDStyleSide(btnNavJobs, Page = 1);
  ZSDStyleSide(btnNavModels, Page = 2);
  ZSDStyleSide(btnNavEdit, False);
end;

procedure TzSDStudioForm.btnRefreshAllClick(Sender: TObject);
begin
  if FCore = nil then Exit;
  FCore.Tick;
  UpdateHeaderState;
  if FCore.PoolConnectedCount > 0 then
    RefreshModelsNow(False);
  UpdateJobsUI;
end;

procedure TzSDStudioForm.btnModelMgrClick(Sender: TObject);
begin
  ShowPage(2);
end;

procedure TzSDStudioForm.btnOutDirClick(Sender: TObject);
var
  D: TSelectDirectoryDialog;
begin
  D := TSelectDirectoryDialog.Create(Self);
  try
    D.InitialDir := editOutDir.Text;
    if D.Execute then
      begin
        editOutDir.Text := D.FileName;
        if FCore <> nil then
          begin
            FCore.OutputDir := editOutDir.Text;
            ForceDirectories(FCore.OutputDir);
          end;
      end;
  finally
    D.Free;
  end;
end;

function TzSDStudioForm.BuildOptions(const APrompt: string; ASeed: Int64; const ATitleSuffix: string): TZSDGenOptions;
var
  Opts: TZSDGenOptions;
begin
  FillChar(Opts, SizeOf(Opts), 0);
  Opts.Model := FCurrentModel;
  Opts.Prompt := APrompt;
  Opts.NegativePrompt := Trim(editNegative.Text);
  Opts.Width := StrToIntDef(Trim(editWidth.Text), 512);
  Opts.Height := StrToIntDef(Trim(editHeight.Text), 512);
  Opts.Steps := StrToIntDef(Trim(editSteps.Text), 2);
  Opts.CfgScale := StrToFloatDef(Trim(editCfg.Text), 1.0);
  Opts.Seed := ASeed;
  Opts.Sampler := comboSampler.Text;
  Opts.Scheduler := comboScheduler.Text;
  Opts.BatchCount := 1;
  Opts.OutputDir := Trim(editOutDir.Text);
  if Opts.OutputDir = '' then Opts.OutputDir := FCore.OutputDir;
  Opts.HasWidth := True;
  Opts.HasHeight := True;
  Opts.HasSteps := True;
  Opts.HasCfg := True;
  Opts.HasSeed := True;
  Opts.HasSampler := True;
  Opts.HasScheduler := True;
  Opts.HasBatchCount := True;
  ForceDirectories(Opts.OutputDir.Text);
  Result := Opts;
end;

procedure TzSDStudioForm.btnGenerateClick(Sender: TObject);
var
  Prompt: string;
  J: TZSDJob;
  Opts: TZSDGenOptions;
begin
  if FCore = nil then Exit;
  Prompt := Trim(memoPrompt.Text);
  if Prompt = '' then
    begin
      MessageDlg('请先填写提示词。', mtInformation, [mbOK], 0);
      memoPrompt.SetFocus;
      Exit;
    end;
  if FCurrentModel = '' then
    begin
      MessageDlg('模型列表尚未就绪，请稍候或到「模型中心」刷新模型列表。', mtInformation, [mbOK], 0);
      Exit;
    end;
  if FCore.PoolConnectedCount = 0 then
    begin
      MessageDlg('推理工作进程尚未就绪，请稍候片刻再试。', mtInformation, [mbOK], 0);
      Exit;
    end;
  Opts := BuildOptions(Prompt, StrToInt64Def(Trim(editSeed.Text), 42), '');
  J := FCore.Submit(Opts, Copy(Prompt, 1, 40));
  if J <> nil then
    begin
      FCore.Tick;
      stbMain.SimpleText := Format('任务 #%d 已提交到队列。', [J.Id]);
      UpdateJobsUI;
    end;
end;

procedure TzSDStudioForm.btnResetClick(Sender: TObject);
begin
  FLoading := True;
  try
    editWidth.Text := '512';
    editHeight.Text := '512';
    editSteps.Text := '2';
    editCfg.Text := '1.0';
    editSeed.Text := '42';
    comboSampler.ItemIndex := 0;
    comboScheduler.ItemIndex := 0;
    editNegative.Text := '';
  finally
    FLoading := False;
  end;
  stbMain.SimpleText := '参数已重置为默认值。';
end;

procedure TzSDStudioForm.btnIdeaClick(Sender: TObject);
var
  P, N: string;
  W, H: Integer;
begin
  if Sender = btnIdeaProduct then
    begin
      P := 'a minimalist ceramic coffee cup on a warm wooden table, soft morning window light, ' +
        'product photography, shallow depth of field, clean background, high detail';
      N := 'text, watermark, logo, blurry, low quality';
      W := 512; H := 512;
      stbMain.SimpleText := '已填入灵感模板：产品摄影';
    end
  else if Sender = btnIdeaArt then
    begin
      P := 'fantasy floating island with a glowing waterfall, ancient trees, sunset clouds, ' +
        'dreamy concept art, rich color, high detail';
      N := 'text, watermark, low quality, blurry, deformed';
      W := 512; H := 512;
      stbMain.SimpleText := '已填入灵感模板：奇幻插画';
    end
  else
    begin
      P := 'futuristic eco city at golden hour, glass towers with rooftop gardens, gentle river, ' +
        'cinematic wide shot, clean detail';
      N := 'text, watermark, low quality, blurry';
      W := 768; H := 512;
      stbMain.SimpleText := '已填入灵感模板：未来城市';
    end;
  memoPrompt.Text := P;
  editNegative.Text := N;
  editWidth.Text := IntToStr(W);
  editHeight.Text := IntToStr(H);
  editSteps.Text := '2';
  editCfg.Text := '1.0';
  if comboSampler.Items.IndexOf('euler_a') >= 0 then comboSampler.ItemIndex := comboSampler.Items.IndexOf('euler_a');
  if comboScheduler.Items.IndexOf('discrete') >= 0 then comboScheduler.ItemIndex := comboScheduler.Items.IndexOf('discrete');
end;

procedure TzSDStudioForm.SetPreviewImage(const APath, AMeta: string);
begin
  if (APath <> '') and FileExists(APath) then
    LoadPreviewFromFile(APath);
  lblPreviewMeta.Caption := AMeta;
end;

procedure TzSDStudioForm.LoadPreviewFromFile(const APath: string);
begin
  try
    imgPreview.Picture.LoadFromFile(APath);
  except
    on E: Exception do
      lblPreviewMeta.Caption := '图片预览失败：' + E.Message;
  end;
end;

procedure TzSDStudioForm.btnPreviewEditClick(Sender: TObject);
begin
  if (FCurrentPreview = '') or (not FileExists(FCurrentPreview)) then
    begin
      if FCore.JobCount > 0 then
        begin
          FSelectedJobId := FCore.Job(FCore.JobCount - 1).Id;
          btnJobEditClick(Sender);
          Exit;
        end;
      MessageDlg('还没有可编辑的图片，请先生成一张图片。', mtInformation, [mbOK], 0);
      Exit;
    end;
  EnsureEditorForm;
  FEditForm.LoadImage(FCurrentPreview);
  FEditForm.Show;
  FEditForm.BringToFront;
end;

procedure TzSDStudioForm.btnPreviewFolderClick(Sender: TObject);
begin
  ForceDirectories(editOutDir.Text);
  OpenPathInExplorer(editOutDir.Text);
end;

procedure TzSDStudioForm.OpenPathInExplorer(const APath: string);
begin
  ShellExecute(0, 'open', PChar(APath), nil, nil, SW_SHOWNORMAL);
end;

procedure TzSDStudioForm.comboModelChange(Sender: TObject);
var
  Idx: Integer;
begin
  if FLoading then Exit;
  Idx := comboModel.ItemIndex;
  if (Idx >= 0) and (Idx < Length(FModels.Models)) then
    begin
      FCurrentModel := ModelIdOf(Idx);
      FSelectedModel := Idx;
      ApplyModelDefaults(Idx);
      stbMain.SimpleText := '当前模型：' + FCurrentModel + '（' + FModels.Models[Idx].Name.Text + '）';
    end;
end;

procedure TzSDStudioForm.ApplyModelDefaults(Idx: Integer);
var
  M: TZSDModelInfo;
  S: Integer;
begin
  if (Idx < 0) or (Idx >= Length(FModels.Models)) then Exit;
  M := FModels.Models[Idx];
  if M.DefaultWidth > 0 then editWidth.Text := IntToStr(M.DefaultWidth);
  if M.DefaultHeight > 0 then editHeight.Text := IntToStr(M.DefaultHeight);
  if M.DefaultSteps > 0 then editSteps.Text := IntToStr(M.DefaultSteps);
  if M.DefaultCfg > 0 then editCfg.Text := FormatFloat('0.##', M.DefaultCfg);
  if M.DefaultSampler.Text <> '' then
    begin
      S := comboSampler.Items.IndexOf(M.DefaultSampler.Text);
      if S >= 0 then comboSampler.ItemIndex := S;
    end;
  if M.DefaultScheduler.Text <> '' then
    begin
      S := comboScheduler.Items.IndexOf(M.DefaultScheduler.Text);
      if S >= 0 then comboScheduler.ItemIndex := S;
    end;
end;

procedure TzSDStudioForm.PopulateModelCombos;
var
  I: Integer;
  Target: string;
begin
  FLoading := True;
  try
    comboModel.Items.Clear;
    for I := 0 to Length(FModels.Models) - 1 do
      comboModel.Items.Add(FModels.Models[I].Id.Text);
    Target := FCurrentModel;
    if Target = '' then
      Target := FModels.DefaultModel.Text;
    FSelectedModel := FModels.IndexOf(Target);
    if FSelectedModel < 0 then
      FSelectedModel := FModels.IndexOf(CmdValue('model', 'sd-turbo'));
    if (FSelectedModel < 0) and (Length(FModels.Models) > 0) then
      FSelectedModel := 0;
    if FSelectedModel >= 0 then
      begin
        comboModel.ItemIndex := FSelectedModel;
        FCurrentModel := ModelIdOf(FSelectedModel);
      end;
  finally
    FLoading := False;
  end;
  if FSelectedModel >= 0 then
    begin
      comboModelChange(nil);
      FLoading := True;
      try
        ShowModelDetail(FSelectedModel);
      finally
        FLoading := False;
      end;
    end;
end;

procedure TzSDStudioForm.ShowModelDetail(Idx: Integer);
var
  M: TZSDModelInfo;
  I, Prog, ExitCode: Integer;
  S, DStatus: string;
begin
  FSelectedModel := Idx;
  if (Idx < 0) or (Idx >= Length(FModels.Models)) then
    begin
      memoModelDesc.Text := '请在左侧选择一个模型，或调整上方分类与搜索条件。'#13#10#13#10 + ZSDThirdPartyModelHint;
      Exit;
    end;
  M := FModels.Models[Idx];
  S := '模型 ID：' + M.Id.Text + '　家族：' + M.Family.Text + '　类型：' + ModelKindLabel(M.Kind.Text) + #13#10;
  S := S + '名称：' + M.Name.Text + '　';
  if FCore.DownloadInfoForModel(M.Id.Text, Prog, DStatus, ExitCode) then
    begin
      if DStatus = 'running' then S := S + Format('后台下载中 %d%%', [Prog])
      else if DStatus = 'failed' then S := S + Format('上次下载失败（退出码 %d）', [ExitCode])
      else if ModelPresent(M) then S := S + '已下载就绪'
      else if DStatus = 'done' then S := S + '下载完成，等待刷新列表'
      else S := S + '等待下载';
    end
  else if ModelPresent(M) then S := S + '已下载就绪'
  else S := S + '未下载（选中后点击「加入后台下载」即可从 ModelScope 拉取）';
  if M.Description_.Text <> '' then S := S + #13#10 + M.Description_.Text;
  S := S + #13#10;
  if (M.DefaultWidth > 0) and (M.DefaultHeight > 0) then
    S := S + Format('默认 %d×%d', [M.DefaultWidth, M.DefaultHeight]);
  if M.DefaultSteps > 0 then
    S := S + Format(' ｜ %d 步 ｜ CFG %s', [M.DefaultSteps, FormatFloat('0.##', M.DefaultCfg)]);
  if M.DefaultSampler.Text <> '' then
    S := S + ' ｜ ' + M.DefaultSampler.Text;
  if Length(M.Aliases) > 0 then
    begin
      S := S + #13#10 + '别名：';
      for I := 0 to Length(M.Aliases) - 1 do
        begin
          if I > 0 then S := S + '、';
          S := S + M.Aliases[I].Text;
        end;
    end;
  memoModelDesc.Text := S;
end;

function TzSDStudioForm.ModelPresent(const M: TZSDModelInfo): Boolean;
begin
  // The service evaluates the full catalog "files" list (own weights + shared
  // dependencies) on every list_models call, so this also works for models that
  // were downloaded after the service started.
  Result := M.Installed;
end;

function TzSDStudioForm.ModelMatchesFilter(const M: TZSDModelInfo): Boolean;
var
  Kind, Hay, Needle, Token: string;
  I, P: Integer;
begin
  Result := True;
  Kind := LowerCase(Trim(M.Kind.Text));
  case comboModelCategory.ItemIndex of
    1: Result := Kind = 'image';
    2: Result := Kind = 'video';
    3: Result := Kind = 'upscaler';
    4: Result := Kind = 'lora';
    5: Result := Kind = 'component';
    6: Result := Kind = 'taesd';
  end;
  if not Result then Exit;

  Needle := LowerCase(Trim(editModelSearch.Text));
  if Needle = '' then Exit;
  Hay := LowerCase(M.Id.Text + ' ' + M.Name.Text + ' ' + M.Family.Text + ' ' +
    M.Description_.Text + ' ' + ModelKindLabel(M.Kind.Text) + ' ' + Kind);
  for I := 0 to Length(M.Aliases) - 1 do
    Hay := Hay + ' ' + LowerCase(M.Aliases[I].Text);
  while Needle <> '' do
    begin
      P := Pos(' ', Needle);
      if P > 0 then
        begin
          Token := Trim(Copy(Needle, 1, P - 1));
          Needle := Trim(Copy(Needle, P + 1, Length(Needle)));
        end
      else
        begin
          Token := Needle;
          Needle := '';
        end;
      if (Token <> '') and (Pos(Token, Hay) = 0) then
        begin
          Result := False;
          Exit;
        end;
    end;
end;

procedure TzSDStudioForm.UpdateModelFilterInfo;
begin
  if lblModelFilterInfo = nil then Exit;
  lblModelFilterInfo.Caption := Format('显示 %d / %d 个模型',
    [Length(FModelView), Length(FModels.Models)]);
end;

procedure TzSDStudioForm.UpdateModelsGrid;
var
  I, Row, ViewRow, Prog, ExitCode: Integer;
  M: TZSDModelInfo;
  StatusText, DStatus: string;
  HasDl: Boolean;
begin
  SetLength(FModelView, 0);
  if FModelsLoaded then
    for I := 0 to Length(FModels.Models) - 1 do
      if ModelMatchesFilter(FModels.Models[I]) then
        begin
          SetLength(FModelView, Length(FModelView) + 1);
          FModelView[High(FModelView)] := I;
        end;

  gridModels.RowCount := 1 + Length(FModelView);
  gridModels.Rows[0].Clear;
  gridModels.Cells[0, 0] := '状态';
  gridModels.Cells[1, 0] := '模型 ID';
  gridModels.Cells[2, 0] := '类型';
  gridModels.Cells[3, 0] := '说明';
  if Length(FModelView) = 0 then
    begin
      gridModels.RowCount := 2;
      gridModels.Cells[0, 1] := '';
      gridModels.Cells[1, 1] := '没有匹配的模型';
      gridModels.Cells[2, 1] := '';
      gridModels.Cells[3, 1] := '请调整分类或修改搜索关键词。';
    end
  else
    for Row := 0 to Length(FModelView) - 1 do
      begin
        M := FModels.Models[FModelView[Row]];
        HasDl := FCore.DownloadInfoForModel(M.Id.Text, Prog, DStatus, ExitCode);
        if HasDl and (DStatus = 'running') then
          StatusText := Format('下载中 %d%%', [Prog])
        else if ModelPresent(M) then
          StatusText := '已就绪'
        else if HasDl and (DStatus = 'failed') then
          StatusText := '下载失败'
        else if HasDl and (DStatus = 'done') then
          StatusText := '已完成'
        else
          StatusText := '未下载';
        I := Row + 1;
        gridModels.Cells[0, I] := StatusText;
        gridModels.Cells[1, I] := M.Id.Text;
        gridModels.Cells[2, I] := ModelKindLabel(M.Kind.Text);
        gridModels.Cells[3, I] := M.Description_.Text;
      end;
  UpdateModelFilterInfo;

  ViewRow := -1;
  for Row := 0 to Length(FModelView) - 1 do
    if FModelView[Row] = FSelectedModel then
      begin
        ViewRow := Row;
        Break;
      end;
  if ViewRow >= 0 then
    begin
      try
        gridModels.Row := ViewRow + 1;
      except
      end;
    end
  else if Length(FModelView) > 0 then
    begin
      gridModels.Row := 1;
      ShowModelDetail(FModelView[0]);
    end
  else
    ShowModelDetail(-1);
end;

procedure TzSDStudioForm.gridModelsClick(Sender: TObject);
var
  Row: Integer;
begin
  Row := gridModels.Row - 1;
  if (Row >= 0) and (Row < Length(FModelView)) then
    ShowModelDetail(FModelView[Row]);
end;

procedure TzSDStudioForm.comboModelCategoryChange(Sender: TObject);
begin
  if FLoading or (not FModelsLoaded) then Exit;
  UpdateModelsGrid;
end;

procedure TzSDStudioForm.editModelSearchChange(Sender: TObject);
begin
  if FLoading or (not FModelsLoaded) then Exit;
  UpdateModelsGrid;
end;

procedure TzSDStudioForm.btnModelFilterClearClick(Sender: TObject);
begin
  FLoading := True;
  try
    comboModelCategory.ItemIndex := 0;
    editModelSearch.Text := '';
  finally
    FLoading := False;
  end;
  if FModelsLoaded then UpdateModelsGrid;
end;

procedure TzSDStudioForm.btnSetModelClick(Sender: TObject);
begin
  if (FSelectedModel < 0) or (FSelectedModel >= Length(FModels.Models)) then
    begin
      MessageDlg('请先在列表中选择一个模型。', mtInformation, [mbOK], 0);
      Exit;
    end;
  if not ModelPresent(FModels.Models[FSelectedModel]) then
    begin
      MessageDlg('该模型尚未下载，不能设为当前模型。'#13#10 +
        '请先点击右侧「下载模型」完成下载，再设为当前模型。', mtInformation, [mbOK], 0);
      Exit;
    end;
  if FModels.Models[FSelectedModel].Kind.Text <> 'image' then
    begin
      MessageDlg('该条目是「' + ModelKindLabel(FModels.Models[FSelectedModel].Kind.Text) +
        '」，不能作为文生图当前模型。'#13#10 +
        '可以在模型中心下载它作为共享组件/工具资源，生成请选择「图像生成/编辑」模型。', mtInformation, [mbOK], 0);
      Exit;
    end;
  FCurrentModel := ModelIdOf(FSelectedModel);
  FLoading := True;
  try
    comboModel.ItemIndex := FSelectedModel;
  finally
    FLoading := False;
  end;
  ApplyModelDefaults(FSelectedModel);
  stbMain.SimpleText := '已切换当前模型：' + FCurrentModel;
  ShowPage(0);
end;

procedure TzSDStudioForm.btnDownloadModelClick(Sender: TObject);
var
  Id, Err: string;
begin
  if (FSelectedModel < 0) or (FSelectedModel >= Length(FModels.Models)) then
    begin
      MessageDlg('请先在列表中选择要下载的模型。', mtInformation, [mbOK], 0);
      Exit;
    end;
  Id := ModelIdOf(FSelectedModel);
  if ModelPresent(FModels.Models[FSelectedModel]) then
    begin
      if MessageDlg('模型 ' + Id + ' 已在本机就绪。仍要运行「补全校验」吗？', mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;
    end;
  if not FCore.StartDownload(Id, Err) then
    begin
      MessageDlg(Err, mtWarning, [mbOK], 0);
      Exit;
    end;
  FSelectedDownload := Id;
  FDownloadsSig := '<init>';
  memoDownloadLog.Lines.Clear;
  pbDownload.Position := 0;
  ShowDownloadLogFor(Id, False);
  UpdateDownloadsUI;
  stbMain.SimpleText := '已加入后台下载：' + Id + '（支持同时下载多个模型）';
end;

procedure TzSDStudioForm.ShowDownloadLogFor(const ModelId: string; ClearFirst: Boolean);
var
  Lines: TStringList;
  Txt: string;
begin
  if FCore = nil then Exit;
  if ClearFirst then memoDownloadLog.Lines.Clear;
  if ModelId = '' then Exit;
  Txt := FCore.DrainDownloadLinesFor(ModelId);
  if Txt = '' then Exit;
  Lines := TStringList.Create;
  try
    Lines.Text := Txt;
    AppendLogLines(Lines);
  finally
    Lines.Free;
  end;
end;

procedure TzSDStudioForm.UpdateDownloadsUI;
var
  I, Count, Prog, ExitCode: Integer;
  Id, Status, St, Sig: string;
begin
  if FCore = nil then Exit;
  FCore.PollDownloads;
  Count := FCore.DownloadCount;
  lblDownloadTitle.Caption := Format('后台下载任务（%d 运行 / %d 总计）',
    [FCore.ActiveDownloadCount, Count]);
  Sig := '';
  for I := 0 to Count - 1 do
    if FCore.DownloadModelAt(I, Id, Status, Prog, ExitCode) then
      Sig := Sig + Id + '|' + Status + '|' + IntToStr(Prog) + '|' +
        IntToStr(ExitCode) + #10;
  if Sig = FDownloadsSig then Exit;
  FDownloadsSig := Sig;

  lstDownloads.Items.BeginUpdate;
  try
    lstDownloads.Items.Clear;
    if Count = 0 then
      lstDownloads.Items.Add('暂无后台下载任务')
    else
      for I := 0 to Count - 1 do
        if FCore.DownloadModelAt(I, Id, Status, Prog, ExitCode) then
          begin
            if Status = 'running' then
              St := Format('下载中 %d%%', [Prog])
            else if Status = 'done' then
              St := '已完成'
            else if Status = 'failed' then
              St := Format('失败（退出码 %d）', [ExitCode])
            else
              St := '等待中';
            lstDownloads.Items.Add(Format('%s  ·  %s', [Id, St]));
          end;
  finally
    lstDownloads.Items.EndUpdate;
  end;

  lstDownloads.ItemIndex := -1;
  if FSelectedDownload <> '' then
    for I := 0 to Count - 1 do
      if FCore.DownloadModelAt(I, Id, Status, Prog, ExitCode) and (Id = FSelectedDownload) then
        begin
          lstDownloads.ItemIndex := I;
          Break;
        end;
  if (lstDownloads.ItemIndex < 0) and (Count > 0) then
    begin
      lstDownloads.ItemIndex := 0;
      if FCore.DownloadModelAt(0, Id, Status, Prog, ExitCode) then
        begin
          FSelectedDownload := Id;
          ShowDownloadLogFor(Id, True);
        end;
    end;
  if Count = 0 then
    begin
      FSelectedDownload := '';
      pbDownload.Position := 0;
    end;
end;

procedure TzSDStudioForm.lstDownloadsClick(Sender: TObject);
var
  Id, Status: string;
  Prog, ExitCode: Integer;
begin
  if FCore = nil then Exit;
  if (lstDownloads.ItemIndex >= 0) and
     FCore.DownloadModelAt(lstDownloads.ItemIndex, Id, Status, Prog, ExitCode) then
    begin
      if FSelectedDownload <> Id then
        begin
          FSelectedDownload := Id;
          ShowDownloadLogFor(Id, True);
        end;
      pbDownload.Position := EnsureRange(Prog, 0, 100);
    end;
end;

procedure TzSDStudioForm.btnClearFinishedDownloadsClick(Sender: TObject);
var
  Prog, ExitCode: Integer;
  Status: string;
begin
  if FCore = nil then Exit;
  FCore.ClearFinishedDownloads;
  FDownloadsSig := '<init>';
  if FSelectedDownload <> '' then
    begin
      if not FCore.DownloadInfoForModel(FSelectedDownload, Prog, Status, ExitCode) then
        begin
          FSelectedDownload := '';
          memoDownloadLog.Lines.Clear;
          pbDownload.Position := 0;
        end;
    end;
  UpdateDownloadsUI;
  if FModelsLoaded then UpdateModelsGrid;
  stbMain.SimpleText := '已清理完成的下载任务记录。';
end;

procedure TzSDStudioForm.btnRefreshModelsClick(Sender: TObject);
begin
  if FCore.PoolConnectedCount = 0 then
    begin
      MessageDlg('推理服务尚未就绪，无法读取模型目录。', mtInformation, [mbOK], 0);
      Exit;
    end;
  RefreshModelsNow(False);
end;

procedure TzSDStudioForm.btnOpenModelDirClick(Sender: TObject);
begin
  ForceDirectories(FCore.ModelsRoot);
  OpenPathInExplorer(FCore.ModelsRoot);
end;

function TzSDStudioForm.RefreshModelsNow(Quiet: Boolean): Boolean;
var
  List: TZSDModelList;
  Err: string;
  Keep: string;
begin
  Result := False;
  if FCore = nil then Exit;
  if not FCore.RefreshModels(List, Err) then
    begin
      FModelsError := Err;
      if not Quiet then
        stbMain.SimpleText := '模型列表刷新失败：' + Err;
      Exit;
    end;
  Keep := FCurrentModel;
  FModels := List;
  FModelsLoaded := True;
  FModelsError := '';
  if Keep <> '' then
    FCurrentModel := Keep;
  PopulateModelCombos;
  UpdateModelsGrid;
  if not Quiet then
    stbMain.SimpleText := Format('模型列表已刷新，共 %d 个模型。', [Length(FModels.Models)]);
  Result := True;
end;

procedure TzSDStudioForm.comboWorkersChange(Sender: TObject);
var
  N: Integer;
begin
  if FLoading or (FCore = nil) then Exit;
  N := comboWorkers.ItemIndex + 1;
  if N = FPoolWorkers then Exit;
  if (FCore.CountState(jsRunning) > 0) or (FCore.CountState(jsQueued) > 0) then
    begin
      MessageDlg('当前仍有任务在排队或运行，请等待完成后再调整并行工作进程数。', mtInformation, [mbOK], 0);
      FLoading := True;
      comboWorkers.ItemIndex := FPoolWorkers - 1;
      FLoading := False;
      Exit;
    end;
  FPoolWorkers := N;
  StartPool;
end;

procedure TzSDStudioForm.UpdateHeaderState;
var
  Ready, Conn, Busy: Integer;
  Txt, ApiTxt: string;
begin
  if FCore = nil then Exit;
  ApiTxt := '';
  if FAPI <> nil then
    begin
      if FAPI.Started then
        ApiTxt := Format(' · API %s:%d', [FAPI.BindHost, FAPI.Port])
      else if FAPI.LastError <> '' then
        ApiTxt := ' · API 启动失败：' + Copy(FAPI.LastError, 1, 28);
    end;
  Ready := FCore.PoolReadyCount;
  Conn := FCore.PoolConnectedCount;
  Busy := FCore.SlotBusyCount;
  if Conn > 0 then
    begin
      Txt := Format('● 服务就绪 · %s · 工作进程 %d/%d 在线', [UpperCase(FBackend), Conn, FCore.SlotCount]);
      if Busy > 0 then Txt := Txt + Format(' · 推理中 %d', [Busy]);
      lblSvcState.Caption := Txt + ApiTxt;
      ZSDStyleLabel(lblSvcState, ZClrSuccess, -15, True);
    end
  else if Ready > 0 then
    begin
      lblSvcState.Caption := Format('● 工作进程 %d/%d 已启动，等待连接…', [Ready, FCore.SlotCount]) + ApiTxt;
      ZSDStyleLabel(lblSvcState, ZClrWarning, -15, True);
    end
  else
    begin
      Txt := '● 正在启动工作进程…';
      if (FCore.SlotCount > 0) and (FCore.Slot(0) <> nil) and (FCore.Slot(0).ErrorText <> '') then
        begin
          Txt := '● 工作进程异常：' + Copy(FCore.Slot(0).ErrorText, 1, 34);
          stbMain.SimpleText := '工作进程异常：' + FCore.Slot(0).ErrorText;
        end;
      lblSvcState.Caption := Txt + ApiTxt;
      ZSDStyleLabel(lblSvcState, ZClrWarning, -15, True);
    end;
  if (FAPI <> nil) and (FAPI.LastError <> '') then
    stbMain.SimpleText := 'API 状态：' + FAPI.LastError;
end;

procedure TzSDStudioForm.AppendLogLines(Lines: TStrings);
var
  I: Integer;
  L: string;
begin
  if Lines = nil then Exit;
  for I := 0 to Lines.Count - 1 do
    begin
      L := Lines[I];
      if Trim(L) = '' then Continue;
      if memoDownloadLog.Lines.Count > 0 then
        if memoDownloadLog.Lines[memoDownloadLog.Lines.Count - 1] = L then Continue;
      memoDownloadLog.Lines.Add(L);
    end;
  if memoDownloadLog.Lines.Count > 400 then
    while memoDownloadLog.Lines.Count > 350 do
      memoDownloadLog.Lines.Delete(0);
  memoDownloadLog.SelStart := Length(memoDownloadLog.Text);
  memoDownloadLog.SelLength := 0;
end;

procedure TzSDStudioForm.Timer1Timer(Sender: TObject);
var
  OldSig, Status: string;
  Prog, ExitCode, Serial: Integer;
begin
  if FClosed or (FCore = nil) then Exit;
  if FAPI <> nil then
    begin
      try
        FAPI.Tick;
      except
      end;
      if FAPI.ShutdownRequested and (not FAPIShutdownSeen) then
        begin
          FAPIShutdownSeen := True;
          FClosed := True;
          Timer1.Enabled := False;
          TimerStartup.Enabled := False;
          TimerAuto.Enabled := False;
          // close through the normal FormClose path
          FClosed := False;
          Close;
          Exit;
        end;
    end;
  FCore.Tick;
  UpdateHeaderState;
  UpdateJobsUI;

  OldSig := FDownloadsSig;
  UpdateDownloadsUI;
  if FSelectedDownload <> '' then
    begin
      ShowDownloadLogFor(FSelectedDownload, False);
      if FCore.DownloadInfoForModel(FSelectedDownload, Prog, Status, ExitCode) then
        pbDownload.Position := EnsureRange(Prog, 0, 100);
    end
  else
    pbDownload.Position := 0;
  if (FDownloadsSig <> OldSig) and FModelsLoaded and pgModels.Visible then
    UpdateModelsGrid;

  Serial := FCore.ConsumeDownloadFinishedSerial;
  if Serial <> FDownloadFinishedSerial then
    begin
      FDownloadFinishedSerial := Serial;
      if FCore.PoolConnectedCount > 0 then
        RefreshModelsNow(True);
      if FModelsLoaded then
        UpdateModelsGrid;
      FDownloadsSig := '<init>';
      UpdateDownloadsUI;
      stbMain.SimpleText := '模型下载任务已结束，模型列表与下载状态已刷新。';
    end;
end;

procedure TzSDStudioForm.TimerStartupTimer(Sender: TObject);
begin
  if FClosed or (FCore = nil) then Exit;
  UpdateHeaderState;
  if (not FModelsLoaded) and (FCore.PoolConnectedCount > 0) then
    begin
      if RefreshModelsNow(True) then
        TimerStartup.Enabled := False;
    end;
end;

function TzSDStudioForm.FindJobById(Id: Integer): TZSDJob;
var
  I: Integer;
begin
  Result := nil;
  if FCore = nil then Exit;
  for I := 0 to FCore.JobCount - 1 do
    if FCore.Job(I).Id = Id then
      begin
        Result := FCore.Job(I);
        Exit;
      end;
end;

function TzSDStudioForm.SelectedJob: TZSDJob;
begin
  if FSelectedJobId < 0 then Result := nil else Result := FindJobById(FSelectedJobId);
end;

procedure TzSDStudioForm.UpdateJobsUI;
var
  I, Row, Q, Rn, Dn, Fn, Cn: Integer;
  J: TZSDJob;
  Sig, StateTxt: string;
begin
  if FCore = nil then Exit;
  FCore.LockJobs;
  try
  Q := FCore.CountState(jsQueued);
  Rn := FCore.CountState(jsRunning);
  Dn := FCore.CountState(jsDone);
  Fn := FCore.CountState(jsFailed);
  Cn := FCore.CountState(jsCancelled);
  lblJobsSummary.Caption := Format('共 %d 个任务 ｜ 排队 %d · 运行 %d · 完成 %d · 失败 %d · 取消 %d',
    [FCore.JobCount, Q, Rn, Dn, Fn, Cn]);

  Sig := IntToStr(FCore.JobCount);
  for I := 0 to FCore.JobCount - 1 do
    with FCore.Job(I) do
      Sig := Sig + '|' + IntToStr(Id) + ':' + IntToStr(Ord(State)) + ':' + IntToStr(WorkerIndex);
  if Sig <> FJobsSig then
    begin
      FJobsSig := Sig;
      gridJobs.RowCount := Max(2, 1 + FCore.JobCount);
      for I := 0 to FCore.JobCount - 1 do
        begin
          J := FCore.Job(I);
          Row := I + 1;
          StateTxt := J.StateText;
          if (J.State = jsRunning) and (J.WorkerIndex >= 0) then
            StateTxt := StateTxt + ' w' + IntToStr(J.WorkerIndex + 1);
          gridJobs.Rows[Row].Clear;
          gridJobs.Cells[0, Row] := IntToStr(J.Id);
          gridJobs.Cells[1, Row] := StateTxt;
          gridJobs.Cells[2, Row] := J.Opts.Model.Text;
          gridJobs.Cells[3, Row] := Copy(StringReplace(J.Opts.Prompt.Text, #13#10, ' ', [rfReplaceAll]), 1, 60);
          gridJobs.Cells[4, Row] := Format('%d×%d', [J.Opts.Width, J.Opts.Height]);
          gridJobs.Cells[5, Row] := Format('%.0f ms', [J.ElapsedMs]);
          gridJobs.Cells[6, Row] := ExtractFileName(J.OutputPath);
        end;
      // re-sync selection row
      for I := 0 to FCore.JobCount - 1 do
        if FCore.Job(I).Id = FSelectedJobId then
          begin
            try
              gridJobs.Row := I + 1;
            except
            end;
            Break;
          end;
      if FSelectedJobId >= 0 then
        begin
          J := SelectedJob;
          if J <> nil then ShowJobDetail(J);
        end;
    end
  else
    begin
      // running progress rows still refresh elapsed time lightly
      J := SelectedJob;
      if (J <> nil) and (J.State = jsRunning) then
        ShowJobDetail(J);
    end;
  finally
    FCore.UnlockJobs;
  end;
end;

procedure TzSDStudioForm.ShowJobDetail(J: TZSDJob);
var
  R: TZSDGenResult;
  S, FirstImg: string;
begin
  if J = nil then
    begin
      memoJobDetail.Text := '请选择左侧列表中的任务查看详情。'#13#10#13#10 +
        '任务完成后可在此查看输出并一键进入后期编辑。';
      ZSDLoadArt(imgJobPreview, 'ui_jobs_flow.png');
      Exit;
    end;
  R := J.GenResult;
  S := Format('任务 #%d ｜ %s', [J.Id, J.StateText]) + #13#10;
  S := S + '模型：' + J.Opts.Model.Text + #13#10;
  S := S + Format('参数：%d×%d，%d 步，CFG %s，seed %d', [J.Opts.Width, J.Opts.Height, J.Opts.Steps,
    FormatFloat('0.##', J.Opts.CfgScale), J.Opts.Seed]) + #13#10;
  S := S + '采样：' + J.Opts.Sampler.Text + ' / ' + J.Opts.Scheduler.Text + #13#10;
  S := S + '提示词：' + J.Opts.Prompt.Text + #13#10;
  if J.ElapsedMs > 0 then
    S := S + Format('耗时：%.0f ms', [J.ElapsedMs]) + #13#10;
  if (J.WorkerIndex >= 0) then
    S := S + Format('执行槽：worker %d', [J.WorkerIndex + 1]) + #13#10;
  if J.State = jsFailed then
    S := S + '失败原因：' + J.ErrorMessage + #13#10;
  if J.OutputPath <> '' then
    S := S + '输出：' + J.OutputPath + #13#10;
  if R.Backend.Text <> '' then
    S := S + '后端：' + R.Backend.Text + ' / ' + R.BackendVariant.Text + ' ｜ 设备：' + R.Device.Text + #13#10;
  memoJobDetail.Text := S;
  FirstImg := J.OutputPath;
  if (FirstImg <> '') and FileExists(FirstImg) then
    begin
      try
        imgJobPreview.Picture.LoadFromFile(FirstImg);
      except
      end;
    end
  else
    imgJobPreview.Picture.Clear;
end;

procedure TzSDStudioForm.gridJobsClick(Sender: TObject);
var
  Row: Integer;
  J: TZSDJob;
begin
  Row := gridJobs.Row - 1;
  if (FCore <> nil) and (Row >= 0) and (Row < FCore.JobCount) then
    begin
      J := FCore.Job(Row);
      FSelectedJobId := J.Id;
      ShowJobDetail(J);
    end;
end;

procedure TzSDStudioForm.gridJobsDblClick(Sender: TObject);
begin
  btnJobEditClick(Sender);
end;

procedure TzSDStudioForm.btnJobEditClick(Sender: TObject);
var
  J: TZSDJob;
begin
  J := SelectedJob;
  if J = nil then
    begin
      if FCore.JobCount > 0 then J := FCore.Job(FCore.JobCount - 1);
    end;
  if (J = nil) or (J.OutputPath = '') or (not FileExists(J.OutputPath)) then
    begin
      MessageDlg('所选任务还没有已生成的图片。', mtInformation, [mbOK], 0);
      Exit;
    end;
  EnsureEditorForm;
  FEditForm.LoadImage(J.OutputPath);
  FEditForm.Show;
  FEditForm.BringToFront;
end;

procedure TzSDStudioForm.btnRetryJobClick(Sender: TObject);
var
  J: TZSDJob;
begin
  J := SelectedJob;
  if J = nil then Exit;
  if (J.State <> jsFailed) and (J.State <> jsCancelled) then
    begin
      MessageDlg('只有失败或已取消的任务可以重试。', mtInformation, [mbOK], 0);
      Exit;
    end;
  FCore.RetryJob(J);
  FCore.Tick;
  stbMain.SimpleText := Format('任务 #%d 已重新进入队列。', [J.Id]);
  UpdateJobsUI;
end;

procedure TzSDStudioForm.btnCancelJobClick(Sender: TObject);
var
  J: TZSDJob;
begin
  J := SelectedJob;
  if J = nil then Exit;
  if J.State = jsQueued then
    begin
      FCore.CancelJob(J);
      UpdateJobsUI;
      stbMain.SimpleText := Format('任务 #%d 已取消。', [J.Id]);
    end
  else if J.State = jsRunning then
    MessageDlg('该任务正在推理中，无法中途取消，请等待它完成。', mtInformation, [mbOK], 0)
  else
    MessageDlg('该任务已经结束，无需取消。', mtInformation, [mbOK], 0);
end;

procedure TzSDStudioForm.btnRemoveJobClick(Sender: TObject);
var
  J: TZSDJob;
begin
  J := SelectedJob;
  if J = nil then Exit;
  if J.State = jsRunning then
    begin
      MessageDlg('运行中的任务不能删除。', mtInformation, [mbOK], 0);
      Exit;
    end;
  FCore.RemoveJob(J);
  FSelectedJobId := -1;
  FJobsSig := '';
  UpdateJobsUI;
  memoJobDetail.Text := '请选择左侧列表中的任务查看详情。';
  imgJobPreview.Picture.Clear;
end;

procedure TzSDStudioForm.btnClearDoneClick(Sender: TObject);
begin
  FCore.ClearFinished;
  FSelectedJobId := -1;
  FJobsSig := '';
  UpdateJobsUI;
  memoJobDetail.Text := '请选择左侧列表中的任务查看详情。';
  imgJobPreview.Picture.Clear;
end;

procedure TzSDStudioForm.EnsureEditorForm;
begin
  if FEditForm = nil then
    FEditForm := TzSDEditForm.Create(Application);
end;

procedure TzSDStudioForm.FormClose(Sender: TObject; var CloseAction: TCloseAction);
begin
  if FClosed then Exit;
  FClosed := True;
  Timer1.Enabled := False;
  TimerStartup.Enabled := False;
  TimerAuto.Enabled := False;
  if FAPI <> nil then
    begin
      FAPI.Stop;
      FreeAndNil(FAPI);
    end;
  if FEditForm <> nil then
    begin
      FEditForm.Free;
      FEditForm := nil;
    end;
  if FCore <> nil then
    begin
      FCore.StopAll;
      FreeAndNil(FCore);
    end;
  Application.Terminate;
end;

procedure TzSDStudioForm.StepAuto;
var
  I, DoneCount: Integer;
  J, FirstDone: TZSDJob;
  Idx: Integer;
  Allow: Boolean;
begin
  case FAutoStage of
    0:
      if FModelsLoaded and (FCore.PoolConnectedCount > 0) then
        begin
          FAutoNotes.Add('pool_connected=' + IntToStr(FCore.PoolConnectedCount));
          FAutoNotes.Add('pool_summary=' + FCore.PoolSummary);
          FAutoNotes.Add('model=' + FCurrentModel);
          if FAutoUIOnly then
            begin
              FAutoNotes.Add('ui_shot_only=true');
              FAutoStage := 2;
              TimerAuto.Interval := 400;
              Exit;
            end;
          SetLength(FAutoJobs, 2);
          J := FCore.Submit(BuildOptions(FAutoPrompt, FAutoSeed, 'A'), 'auto-A');
          FAutoJobs[0] := J.Id;
          J := FCore.Submit(BuildOptions(FAutoPrompt, FAutoSeed + 1, 'B'), 'auto-B');
          FAutoJobs[1] := J.Id;
          FAutoNotes.Add('jobs=' + IntToStr(FAutoJobs[0]) + ',' + IntToStr(FAutoJobs[1]));
          FAutoNotes.Add('workers=' + IntToStr(FPoolWorkers));
          FAutoStage := 1;
        end;
    1:
      begin
        DoneCount := 0;
        FirstDone := nil;
        for I := 0 to High(FAutoJobs) do
          begin
            J := FindJobById(FAutoJobs[I]);
            if J = nil then Continue;
            if J.State in [jsDone, jsFailed, jsCancelled] then
              Inc(DoneCount);
            if (J.State = jsDone) and (FirstDone = nil) then
              FirstDone := J;
          end;
        if DoneCount >= Length(FAutoJobs) then
          begin
            for I := 0 to High(FAutoJobs) do
              begin
                J := FindJobById(FAutoJobs[I]);
                if J <> nil then
                  FAutoNotes.Add(Format('job%d_state=%s worker=%d elapsed_ms=%.0f out=%s',
                    [J.Id, J.StateText, J.WorkerIndex + 1, J.ElapsedMs, J.OutputPath]));
              end;
            if FirstDone <> nil then
              begin
                FCurrentPreview := FirstDone.OutputPath;
                FSelectedJobId := FirstDone.Id;
                FJobsSig := '';
                SetPreviewImage(FCurrentPreview,
                  Format('模型：%s ｜ 提示词：%s'#13#10 + '参数：%d × %d · %d 步 · CFG %s · seed %d ｜ 耗时 %.0f ms ｜ 执行槽 worker %d',
                    [FirstDone.Opts.Model.Text, FirstDone.Opts.Prompt.Text, FirstDone.Opts.Width, FirstDone.Opts.Height,
                     FirstDone.Opts.Steps, FormatFloat('0.##', FirstDone.Opts.CfgScale), FirstDone.Opts.Seed,
                     FirstDone.ElapsedMs, FirstDone.WorkerIndex + 1]));
              end;
            FAutoStage := 2;
            TimerAuto.Interval := 400;
          end;
      end;
    2:
      begin
        DoAutoFinish;
      end;
  end;
end;

procedure TzSDStudioForm.DoAutoFinish;
var
  LogFile, ShotMain, ShotJobs, ShotModels, ShotModelsFilter, ShotModelsDownloads,
    ShotEdit, EditOut, JsonFile: string;
  Detail, Json, Err, Id2, St2, Token: string;
  OkCap: Boolean;
  I, J, Prog2, ExitCode2: Integer;
begin
  FAutoStage := 3;
  TimerAuto.Enabled := False;
  try
    LogFile := ZSDSideFile('run.log');
    ShotMain := ZSDSideFile('main.png');
    ShotJobs := ZSDSideFile('jobs.png');
    ShotModels := ZSDSideFile('models.png');
    ShotModelsFilter := ZSDSideFile('models_filter.png');
    ShotModelsDownloads := ZSDSideFile('models_downloads.png');
    ShotEdit := ZSDSideFile('editor.png');
    JsonFile := ZSDSideFile('last.json');

    ShowPage(0);
    Application.ProcessMessages;
    Sleep(250);
    Application.ProcessMessages;
    OkCap := ZSDCaptureForm(Self, ShotMain, Detail);
    FAutoNotes.Add('capture_main=' + BoolWord(OkCap) + ' ' + Detail);

    ShowPage(1);
    if FSelectedJobId >= 0 then
      begin
        FJobsSig := '';
        UpdateJobsUI;
        for I := 0 to FCore.JobCount - 1 do
          if FCore.Job(I).Id = FSelectedJobId then
            begin
              gridJobs.Row := I + 1;
              ShowJobDetail(FCore.Job(I));
            end;
      end;
    Application.ProcessMessages;
    Sleep(250);
    Application.ProcessMessages;
    OkCap := ZSDCaptureForm(Self, ShotJobs, Detail);
    FAutoNotes.Add('capture_jobs=' + BoolWord(OkCap) + ' ' + Detail);

    ShowPage(2);
    UpdateModelsGrid;
    Application.ProcessMessages;
    Sleep(250);
    Application.ProcessMessages;
    OkCap := ZSDCaptureForm(Self, ShotModels, Detail);
    FAutoNotes.Add('capture_models=' + BoolWord(OkCap) + ' ' + Detail);

    // 分类 + 搜索演示截图：视频生成分类 + 关键词 wan
    comboModelCategory.ItemIndex := 2;
    editModelSearch.Text := 'wan';
    Application.ProcessMessages;
    UpdateModelsGrid;
    Application.ProcessMessages;
    Sleep(150);
    OkCap := ZSDCaptureForm(Self, ShotModelsFilter, Detail);
    FAutoNotes.Add('capture_models_filter=' + BoolWord(OkCap) + ' ' + Detail);
    FAutoNotes.Add('filter_video_wan_count=' + IntToStr(Length(FModelView)));
    comboModelCategory.ItemIndex := 0;
    editModelSearch.Text := '';
    Application.ProcessMessages;
    UpdateModelsGrid;

    // 可选：后台并发下载演示，用于验证多任务列表、进度与日志
    if FAutoDownloads <> '' then
      begin
        FSelectedDownload := '';
        Token := FAutoDownloads;
        while Token <> '' do
          begin
            I := Pos(',', Token);
            if I > 0 then
              begin
                Id2 := Trim(Copy(Token, 1, I - 1));
                Token := Trim(Copy(Token, I + 1, Length(Token)));
              end
            else
              begin
                Id2 := Trim(Token);
                Token := '';
              end;
            if Id2 = '' then Continue;
            if FCore.StartDownload(Id2, Err) then
              begin
                FAutoNotes.Add('auto_download_started=' + Id2);
                if FSelectedDownload = '' then FSelectedDownload := Id2;
              end
            else
              FAutoNotes.Add('auto_download_failed=' + Id2 + ' ' + Err);
          end;
        FDownloadsSig := '<init>';
        UpdateDownloadsUI;
        for J := 1 to 24 do
          begin
            Application.ProcessMessages;
            Sleep(250);
            Application.ProcessMessages;
            FCore.PollDownloads;
            UpdateDownloadsUI;
            ShowDownloadLogFor(FSelectedDownload, False);
            if FCore.ActiveDownloadCount = 0 then Break;
          end;
        UpdateModelsGrid;
        Application.ProcessMessages;
        Sleep(150);
        Application.ProcessMessages;
        OkCap := ZSDCaptureForm(Self, ShotModelsDownloads, Detail);
        FAutoNotes.Add('capture_models_downloads=' + BoolWord(OkCap) + ' ' + Detail);
        for I := 0 to FCore.DownloadCount - 1 do
          if FCore.DownloadModelAt(I, Id2, St2, Prog2, ExitCode2) then
            FAutoNotes.Add(Format('auto_download_state=%s status=%s progress=%d%% exit=%d',
              [Id2, St2, Prog2, ExitCode2]));
      end;

    if FCurrentPreview <> '' then
      begin
        EnsureEditorForm;
        if FEditForm.LoadImage(FCurrentPreview) then
          begin
            EditOut := IncludeTrailingPathDelimiter(FCore.OutputDir) + 'zSDStudio_edit_film.png';
            if FEditForm.ApplyPresetAndSave('film', EditOut) then
              FAutoNotes.Add('edit_out=' + EditOut + ' bytes=' + IntToStr(SizeOfFile(EditOut)) + ' edited=' + BoolWord(FEditForm.Edited))
            else
              FAutoNotes.Add('edit_out_failed=' + EditOut);
            FEditForm.Show;
            FEditForm.BringToFront;
            Application.ProcessMessages;
            Sleep(300);
            Application.ProcessMessages;
            OkCap := ZSDCaptureForm(FEditForm, ShotEdit, Detail);
            FAutoNotes.Add('capture_editor=' + BoolWord(OkCap) + ' ' + Detail);
          end;
      end;

    Json := '{' + #13#10;
    Json := Json + '  "suite": "zSDStudio2",' + #13#10;
    Json := Json + '  "backend_requested": "' + JsonEsc(FBackend) + '",' + #13#10;
    Json := Json + '  "workers": ' + IntToStr(FPoolWorkers) + ',' + #13#10;
    Json := Json + '  "models_count": ' + IntToStr(Length(FModels.Models)) + ',' + #13#10;
    Json := Json + '  "current_model": "' + JsonEsc(FCurrentModel) + '",' + #13#10;
    Json := Json + '  "preview": "' + JsonEsc(FCurrentPreview) + '",' + #13#10;
    Json := Json + '  "output_dir": "' + JsonEsc(FCore.OutputDir) + '",' + #13#10;
    Json := Json + '  "pool_summary": "' + JsonEsc(FCore.PoolSummary) + '",' + #13#10;
    Json := Json + '  "notes": [' + #13#10;
    for I := 0 to FAutoNotes.Count - 1 do
      begin
        if I > 0 then Json := Json + ',' + #13#10;
        Json := Json + '    "' + JsonEsc(FAutoNotes[I]) + '"';
      end;
    Json := Json + #13#10 + '  ]' + #13#10 + '}' + #13#10;
    ZSDWriteFileText(JsonFile, Json);
    ZSDWriteFileText(LogFile, FAutoNotes.Text);
    stbMain.SimpleText := '自动自检完成。';
  finally
    Close;
  end;
end;

function SizeOfFile(const AFile: string): Int64;
var
  FS: TFileStream;
begin
  Result := 0;
  if not FileExists(AFile) then Exit;
  try
    FS := TFileStream.Create(AFile, fmOpenRead or fmShareDenyNone);
    try
      Result := FS.Size;
    finally
      FS.Free;
    end;
  except
    Result := 0;
  end;
end;

procedure TzSDStudioForm.btnThemeToggleClick(Sender: TObject);
begin
  ZSDSetTheme(not ZSDThemeLight);
  try
    with TIniFile.Create(FThemeIni) do
    try
      WriteBool('ui', 'light', ZSDThemeLight);
    finally
      Free;
    end;
  except
  end;
  ApplyTheme;
  Invalidate;
end;

procedure TzSDStudioForm.TimerAutoTimer(Sender: TObject);
begin
  if FClosed or (not FAuto) then Exit;
  StepAuto;
end;

end.