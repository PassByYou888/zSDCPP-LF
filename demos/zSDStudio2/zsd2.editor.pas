unit zsd2.editor;

{ zSD Studio 2.1 - post editor form (LCL + Z-Raster raster core).
  Design file: zsd2.editor.lfm (paired). Image-rich light theme. }

{$mode objfpc}{$H+}{$CODEPAGE UTF8}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, ExtCtrls, StdCtrls, ComCtrls,
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.MemoryRaster,
  zsd2.theme, zsd2.raster;

type
  TzSDEditForm = class(TForm)
    pnlEditHeader: TPanel;
    imgEditBrandIcon: TImage;
    lblEditBrand: TLabel;
    lblEditFile: TLabel;
    btnEditOpen: TButton;
    btnEditReset: TButton;
    btnEditSave: TButton;
    btnEditSaveAs: TButton;
    btnEditClose: TButton;
    pnlEditSide: TPanel;
    lblEDAdjustTitle: TLabel;
    lblEDBright: TLabel;
    tbBright: TTrackBar;
    lblEDContrast: TLabel;
    tbContrast: TTrackBar;
    lblEDSat: TLabel;
    tbSat: TTrackBar;
    lblEDBlur: TLabel;
    tbBlur: TTrackBar;
    lblEDVignette: TLabel;
    tbVignette: TTrackBar;
    chkGray: TCheckBox;
    lblEDTransformTitle: TLabel;
    btnRotL: TButton;
    btnRotR: TButton;
    btnFlipH: TButton;
    btnFlipV: TButton;
    lblEDPresetTitle: TLabel;
    btnPresetNatural: TButton;
    btnPresetFilm: TButton;
    btnPresetWarm: TButton;
    btnPresetCool: TButton;
    lblEDTip: TLabel;
    lblEditInfo: TLabel;
    pnlEditCenter: TPanel;
    lblEditHeroKicker: TLabel;
    lblEditHeroTitle: TLabel;
    lblEditHeroDesc: TLabel;
    imgEditCanvas: TImage;
    OpenDialog1: TOpenDialog;
    SaveDialog1: TSaveDialog;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure LookChanged(Sender: TObject);
    procedure btnEditOpenClick(Sender: TObject);
    procedure btnEditResetClick(Sender: TObject);
    procedure btnEditSaveClick(Sender: TObject);
    procedure btnEditSaveAsClick(Sender: TObject);
    procedure btnEditCloseClick(Sender: TObject);
    procedure btnRotLClick(Sender: TObject);
    procedure btnRotRClick(Sender: TObject);
    procedure btnFlipHClick(Sender: TObject);
    procedure btnFlipVClick(Sender: TObject);
    procedure btnPresetClick(Sender: TObject);
  private
    FSource: TMRaster;
    FPreview: TMRaster;
    FBitmap: TBitmap;
    FCurrentFile: string;
    FLoading: Boolean;
    FEdited: Boolean;
    function CurrentLook: TZSDRasterLook;
    procedure ResetControls;
    procedure ApplyPreview;
    procedure UpdateInfo;
  public
    function LoadImage(const AFile: string): Boolean;
    function SaveEditTo(const AFile: string): Boolean;
    function ApplyPresetAndSave(const AName, AOutFile: string): Boolean;
    function SaveCopy: Boolean;
    property CurrentFile: string read FCurrentFile;
    property Edited: Boolean read FEdited;
  end;

var
  EditForm: TzSDEditForm;

implementation

{$R *.lfm}

procedure TzSDEditForm.FormCreate(Sender: TObject);
begin
  ZSDApplyFormChrome(Self);
  pnlEditHeader.Color := ZClrSurface;
  pnlEditSide.Color := ZClrSurfaceAlt;
  pnlEditSide.BorderStyle := bsNone;
  pnlEditCenter.Color := ZClrBg;
  ZSDStyleLabel(lblEditBrand, ZClrText, -24, True);
  ZSDStyleLabel(lblEditFile, ZClrMuted, -15);
  ZSDStyleLabel(lblEDAdjustTitle, ZClrText, -18, True);
  ZSDStyleLabel(lblEDTransformTitle, ZClrText, -18, True);
  ZSDStyleLabel(lblEDPresetTitle, ZClrText, -18, True);
  ZSDStyleLabel(lblEDBright, ZClrText, -16);
  ZSDStyleLabel(lblEDContrast, ZClrText, -16);
  ZSDStyleLabel(lblEDSat, ZClrText, -16);
  ZSDStyleLabel(lblEDBlur, ZClrText, -16);
  ZSDStyleLabel(lblEDVignette, ZClrText, -16);
  ZSDStyleLabel(lblEDTip, ZClrMuted, -15);
  ZSDStyleLabel(lblEditInfo, ZClrMuted, -15);
  ZSDStyleLabel(lblEditHeroKicker, ZClrAccentText, -14, True);
  ZSDStyleLabel(lblEditHeroTitle, ZClrText, -22, True);
  ZSDStyleLabel(lblEditHeroDesc, ZClrMuted, -15);
  chkGray.Font.Name := ZUIFontName;
  chkGray.Font.Size := 12;
  chkGray.Font.Color := ZClrText;
  chkGray.ParentFont := False;
  imgEditCanvas.Color := ZClrSurfaceAlt;
  ZSDLoadArt(imgEditBrandIcon, 'ui_brand_icon.png');
  ZSDLoadArt(imgEditCanvas, 'ui_editor_canvas.png');
  ZSDStyleSecondary(btnEditOpen);
  ZSDStyleSecondary(btnEditReset);
  ZSDStylePrimary(btnEditSave);
  ZSDStyleSecondary(btnEditSaveAs);
  ZSDStyleSecondary(btnEditClose);
  ZSDStyleSecondary(btnRotL);
  ZSDStyleSecondary(btnRotR);
  ZSDStyleSecondary(btnFlipH);
  ZSDStyleSecondary(btnFlipV);
  ZSDStyleSecondary(btnPresetNatural);
  ZSDStyleSecondary(btnPresetFilm);
  ZSDStyleSecondary(btnPresetWarm);
  ZSDStyleSecondary(btnPresetCool);
  FBitmap := TBitmap.Create;
  FSource := nil;
  FPreview := nil;
  FLoading := False;
  FEdited := False;
end;

procedure TzSDEditForm.FormClose(Sender: TObject; var CloseAction: TCloseAction);
begin
  if CloseAction = caFree then
    CloseAction := caHide;
end;

function TzSDEditForm.CurrentLook: TZSDRasterLook;
begin
  Result.Brightness := tbBright.Position;
  Result.Contrast := tbContrast.Position;
  Result.Saturation := tbSat.Position;
  Result.BlurRadius := tbBlur.Position;
  Result.Vignette := tbVignette.Position;
  Result.Gray := chkGray.Checked;
end;

procedure TzSDEditForm.ResetControls;
begin
  FLoading := True;
  try
    tbBright.Position := 0;
    tbContrast.Position := 0;
    tbSat.Position := 0;
    tbBlur.Position := 0;
    tbVignette.Position := 0;
    chkGray.Checked := False;
  finally
    FLoading := False;
  end;
end;

procedure TzSDEditForm.UpdateInfo;
var
  S: string;
begin
  if FSource = nil then
    begin
      lblEditInfo.Caption := '未打开图片';
      Exit;
    end;
  if FEdited then S := ' · 已调整' else S := ' · 原图';
  lblEditInfo.Caption := Format('%d × %d · RGB%s', [FSource.Width, FSource.Height, S]);
end;

procedure TzSDEditForm.ApplyPreview;
var
  L: TZSDRasterLook;
begin
  if FSource = nil then Exit;
  if FPreview = nil then FPreview := TMRaster.Create;
  L := CurrentLook;
  ZRApplyLook(FSource, FPreview, L);
  ZRRasterToBitmap(FPreview, FBitmap);
  imgEditCanvas.Picture.Assign(FBitmap);
  FEdited := not ((L.Brightness = 0) and (L.Contrast = 0) and (L.Saturation = 0) and
    (L.BlurRadius = 0) and (L.Vignette = 0) and (not L.Gray));
  UpdateInfo;
end;

procedure TzSDEditForm.LookChanged(Sender: TObject);
begin
  if FLoading then Exit;
  ApplyPreview;
end;

function TzSDEditForm.LoadImage(const AFile: string): Boolean;
var
  NewSrc: TMRaster;
begin
  Result := False;
  if (AFile = '') or (not FileExists(AFile)) then
    begin
      lblEditFile.Caption := '无法打开：' + AFile;
      Exit;
    end;
  try
    NewSrc := ZRLoadRaster(AFile);
  except
    on E: Exception do
      begin
        lblEditFile.Caption := '打开失败：' + E.Message;
        Exit;
      end;
  end;
  ZRFreeRaster(FSource);
  FSource := NewSrc;
  FCurrentFile := AFile;
  ResetControls;
  ApplyPreview;
  lblEditFile.Caption := AFile;
  Result := True;
end;

function TzSDEditForm.SaveEditTo(const AFile: string): Boolean;
begin
  Result := False;
  if (FPreview = nil) or (FSource = nil) then Exit;
  try
    ApplyPreview;
    ForceDirectories(ExtractFileDir(AFile));
    FPreview.SaveToFile(AFile);
    Result := FileExists(AFile);
  except
    on E: Exception do
      lblEditFile.Caption := '保存失败：' + E.Message;
  end;
end;

function TzSDEditForm.ApplyPresetAndSave(const AName, AOutFile: string): Boolean;
var
  L: TZSDRasterLook;
begin
  Result := False;
  if FSource = nil then Exit;
  L := ZRPresetLook(AName);
  FLoading := True;
  try
    tbBright.Position := L.Brightness;
    tbContrast.Position := L.Contrast;
    tbSat.Position := L.Saturation;
    tbBlur.Position := L.BlurRadius;
    tbVignette.Position := L.Vignette;
    chkGray.Checked := L.Gray;
  finally
    FLoading := False;
  end;
  Result := SaveEditTo(AOutFile);
end;

function TzSDEditForm.SaveCopy: Boolean;
var
  Dir, Base: string;
begin
  Result := False;
  if (FCurrentFile = '') or (FSource = nil) then Exit;
  Dir := ExtractFileDir(FCurrentFile);
  Base := ChangeFileExt(ExtractFileName(FCurrentFile), '');
  Result := SaveEditTo(IncludeTrailingPathDelimiter(Dir) + Base + '_edit.png');
end;

procedure TzSDEditForm.btnEditOpenClick(Sender: TObject);
begin
  if OpenDialog1.Execute then
    LoadImage(OpenDialog1.FileName);
end;

procedure TzSDEditForm.btnEditResetClick(Sender: TObject);
begin
  if FCurrentFile <> '' then
    LoadImage(FCurrentFile);
end;

procedure TzSDEditForm.btnEditSaveClick(Sender: TObject);
begin
  if FSource = nil then Exit;
  SaveCopy;
end;

procedure TzSDEditForm.btnEditSaveAsClick(Sender: TObject);
var
  Dir, Base: string;
begin
  if (FSource = nil) or (FCurrentFile = '') then Exit;
  Dir := ExtractFileDir(FCurrentFile);
  Base := ChangeFileExt(ExtractFileName(FCurrentFile), '');
  SaveDialog1.InitialDir := Dir;
  SaveDialog1.FileName := Base + '_edit.png';
  if SaveDialog1.Execute then
    if SaveEditTo(SaveDialog1.FileName) then
      lblEditFile.Caption := SaveDialog1.FileName;
end;

procedure TzSDEditForm.btnEditCloseClick(Sender: TObject);
begin
  Hide;
end;

procedure TzSDEditForm.btnRotLClick(Sender: TObject);
var
  Tmp: TMRaster;
begin
  if FSource = nil then Exit;
  Tmp := ZRRotateRaster(FSource, False);
  ZRFreeRaster(FSource);
  FSource := Tmp;
  ApplyPreview;
end;

procedure TzSDEditForm.btnRotRClick(Sender: TObject);
var
  Tmp: TMRaster;
begin
  if FSource = nil then Exit;
  Tmp := ZRRotateRaster(FSource, True);
  ZRFreeRaster(FSource);
  FSource := Tmp;
  ApplyPreview;
end;

procedure TzSDEditForm.btnFlipHClick(Sender: TObject);
var
  Tmp: TMRaster;
begin
  if FSource = nil then Exit;
  Tmp := ZRFlipRaster(FSource, True);
  ZRFreeRaster(FSource);
  FSource := Tmp;
  ApplyPreview;
end;

procedure TzSDEditForm.btnFlipVClick(Sender: TObject);
var
  Tmp: TMRaster;
begin
  if FSource = nil then Exit;
  Tmp := ZRFlipRaster(FSource, False);
  ZRFreeRaster(FSource);
  FSource := Tmp;
  ApplyPreview;
end;

procedure TzSDEditForm.btnPresetClick(Sender: TObject);
var
  L: TZSDRasterLook;
  N: Integer;
begin
  if FSource = nil then Exit;
  N := (Sender as TButton).Tag;
  case N of
    1: L := ZRPresetLook('film');
    2: L := ZRPresetLook('warm');
    3: L := ZRPresetLook('cool');
  else
    L := ZRPresetLook('natural');
  end;
  FLoading := True;
  try
    tbBright.Position := L.Brightness;
    tbContrast.Position := L.Contrast;
    tbSat.Position := L.Saturation;
    tbBlur.Position := L.BlurRadius;
    tbVignette.Position := L.Vignette;
    chkGray.Checked := L.Gray;
  finally
    FLoading := False;
  end;
  ApplyPreview;
end;

end.