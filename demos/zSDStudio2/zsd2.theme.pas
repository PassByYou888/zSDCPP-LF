unit zsd2.theme;

{ zSD Studio 2.1 - Flux Workbench light/dark semantic theme tokens (shared by every LCL form).
  All visible controls live in the .lfm files; this unit only supplies the
  palette, fonts and small styling helpers applied at runtime. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Graphics, Controls, Forms, StdCtrls, ExtCtrls, ComCtrls, Grids, Buttons;

const
  ZUIFontName = 'Microsoft YaHei UI';

var
  { Active semantic palette. Start light; call ZSDSetTheme to switch dark. }
  ZSDThemeLight: Boolean = True;
  ZClrBg, ZClrSurface, ZClrSurfaceAlt, ZClrHeader, ZClrBorder, ZClrBorderStrong: TColor;
  ZClrText, ZClrMuted, ZClrAccent, ZClrAccentHover, ZClrAccentSoft: TColor;
  ZClrAccentInk, ZClrSuccess, ZClrWarning, ZClrDanger: TColor;
  ZClrRowAlt, ZClrInput, ZClrDivider, ZClrAccentText: TColor;

type
  TZSDSideButton = record
    Idle, Active: TColor;
  end;

procedure ZSDSetTheme(ALight: Boolean);
procedure ZSDApplyFormChrome(AForm: TForm);
procedure ZSDStyleLabel(ALabel: TLabel; AColor: TColor; AHeight: Integer = -16; ABold: Boolean = False);
procedure ZSDStyleMemo(AMemo: TMemo; AReadOnly: Boolean = False);
procedure ZSDStyleEdit(AEdit: TCustomEdit);
procedure ZSDStyleListBox(AList: TListBox);
procedure ZSDStyleGrid(AGrid: TStringGrid; ARowHeight: Integer = 38);
procedure ZSDStyleCard(APanel: TPanel; ABorder: Boolean = True);
procedure ZSDStylePrimary(ABtn: TButton);
procedure ZSDStyleSecondary(ABtn: TButton);
procedure ZSDStyleSide(ABtn: TButton; AActive: Boolean);
procedure ZSDStyleCombo(ACombo: TCustomComboBox);
function ZSDLoadArt(AImage: TImage; const AFileName: string): Boolean;

implementation

procedure ZSDSetTheme(ALight: Boolean);
begin
  ZSDThemeLight := ALight;
  if ALight then
  begin
    { Flux Workbench light tokens. }
    ZClrBg := RGBToColor(243, 245, 251);
    ZClrSurface := RGBToColor(255, 255, 255);
    ZClrSurfaceAlt := RGBToColor(241, 244, 250);
    ZClrHeader := RGBToColor(255, 255, 255);
    ZClrBorder := RGBToColor(220, 227, 239);
    ZClrBorderStrong := RGBToColor(180, 192, 208);
    ZClrText := RGBToColor(15, 23, 42);
    ZClrMuted := RGBToColor(92, 107, 130);
    ZClrAccent := RGBToColor(67, 56, 202);
    ZClrAccentHover := RGBToColor(55, 48, 163);
    ZClrAccentSoft := RGBToColor(238, 242, 255);
    ZClrAccentInk := RGBToColor(255, 255, 255);
    ZClrSuccess := RGBToColor(21, 128, 61);
    ZClrWarning := RGBToColor(180, 83, 9);
    ZClrDanger := RGBToColor(190, 18, 60);
    ZClrRowAlt := RGBToColor(244, 246, 251);
    ZClrInput := RGBToColor(255, 255, 255);
    ZClrDivider := RGBToColor(234, 239, 247);
    ZClrAccentText := RGBToColor(55, 48, 163);
  end
  else
  begin
    { Flux Workbench dark tokens: midnight blue surfaces + indigo accent. }
    ZClrBg := RGBToColor(11, 17, 32);
    ZClrSurface := RGBToColor(17, 26, 46);
    ZClrSurfaceAlt := RGBToColor(23, 35, 60);
    ZClrHeader := RGBToColor(14, 23, 42);
    ZClrBorder := RGBToColor(42, 58, 85);
    ZClrBorderStrong := RGBToColor(71, 85, 105);
    ZClrText := RGBToColor(230, 238, 249);
    ZClrMuted := RGBToColor(148, 163, 184);
    ZClrAccent := RGBToColor(129, 140, 248);
    ZClrAccentHover := RGBToColor(165, 180, 252);
    ZClrAccentSoft := RGBToColor(30, 42, 79);
    ZClrAccentInk := RGBToColor(11, 17, 32);
    ZClrSuccess := RGBToColor(52, 211, 153);
    ZClrWarning := RGBToColor(251, 191, 36);
    ZClrDanger := RGBToColor(251, 113, 133);
    ZClrRowAlt := RGBToColor(21, 30, 51);
    ZClrInput := RGBToColor(14, 23, 42);
    ZClrDivider := RGBToColor(31, 44, 69);
    ZClrAccentText := RGBToColor(199, 210, 254);
  end;
end;

procedure ZSDApplyFormChrome(AForm: TForm);
begin
  if AForm = nil then Exit;
  AForm.Color := ZClrBg;
  AForm.Font.Name := ZUIFontName;
  AForm.Font.Size := 12;
  AForm.Font.Color := ZClrText;
end;

procedure ZSDStyleLabel(ALabel: TLabel; AColor: TColor; AHeight: Integer; ABold: Boolean);
begin
  if ALabel = nil then Exit;
  ALabel.Font.Name := ZUIFontName;
  ALabel.Font.Height := AHeight;
  if ABold then ALabel.Font.Style := [fsBold] else ALabel.Font.Style := [];
  ALabel.Font.Color := AColor;
end;

procedure ZSDStyleMemo(AMemo: TMemo; AReadOnly: Boolean);
begin
  if AMemo = nil then Exit;
  AMemo.Font.Name := ZUIFontName;
  AMemo.Font.Size := 12;
  AMemo.Font.Color := ZClrText;
  AMemo.Color := ZClrInput;
  AMemo.BorderStyle := bsNone;
  if AReadOnly then AMemo.Color := ZClrRowAlt;
end;

procedure ZSDStyleEdit(AEdit: TCustomEdit);
begin
  if AEdit = nil then Exit;
  AEdit.Font.Name := ZUIFontName;
  AEdit.Font.Size := 12;
  AEdit.Font.Color := ZClrText;
  AEdit.Color := ZClrInput;
  AEdit.BorderStyle := bsNone;
end;

procedure ZSDStyleListBox(AList: TListBox);
begin
  if AList = nil then Exit;
  AList.Font.Name := ZUIFontName;
  AList.Font.Size := 10;
  AList.Font.Color := ZClrText;
  AList.Color := ZClrInput;
  AList.BorderStyle := bsNone;
  AList.ItemHeight := 24;
end;

procedure ZSDStyleGrid(AGrid: TStringGrid; ARowHeight: Integer);
begin
  if AGrid = nil then Exit;
  AGrid.Font.Name := ZUIFontName;
  AGrid.Font.Size := 12;
  AGrid.Font.Color := ZClrText;
  AGrid.Color := ZClrSurface;
  AGrid.FixedColor := ZClrRowAlt;
  AGrid.DefaultRowHeight := ARowHeight;
  AGrid.FixedRows := 1;
  AGrid.RowCount := 2;
  AGrid.Options := AGrid.Options + [goRowSelect, goColSizing] - [goEditing, goVertLine];
  AGrid.GridLineColor := ZClrBorder;
  AGrid.BorderStyle := bsNone;
end;

procedure ZSDStyleCard(APanel: TPanel; ABorder: Boolean);
begin
  if APanel = nil then Exit;
  APanel.BevelOuter := bvNone;
  APanel.Color := ZClrSurface;
  APanel.BorderStyle := bsNone;
end;

procedure ZSDStylePrimary(ABtn: TButton);
begin
  if ABtn = nil then Exit;
  ABtn.Font.Name := ZUIFontName;
  ABtn.Font.Size := 12;
  ABtn.Font.Style := [fsBold];
  ABtn.Font.Color := ZClrAccentInk;
  ABtn.Color := ZClrAccent;
end;

procedure ZSDStyleSecondary(ABtn: TButton);
begin
  if ABtn = nil then Exit;
  ABtn.Font.Name := ZUIFontName;
  ABtn.Font.Size := 12;
  ABtn.Font.Style := [];
  ABtn.Font.Color := ZClrText;
  ABtn.Color := ZClrSurfaceAlt;
end;

procedure ZSDStyleSide(ABtn: TButton; AActive: Boolean);
begin
  if ABtn = nil then Exit;
  ABtn.Font.Name := ZUIFontName;
  ABtn.Font.Size := 12;
  if AActive then
    begin
      ABtn.Font.Style := [fsBold];
      ABtn.Font.Color := ZClrAccentText;
      ABtn.Color := ZClrAccentSoft;
    end
  else
    begin
      ABtn.Font.Style := [];
      ABtn.Font.Color := ZClrText;
      ABtn.Color := ZClrSurfaceAlt;
    end;
end;

procedure ZSDStyleCombo(ACombo: TCustomComboBox);
begin
  if ACombo = nil then Exit;
  ACombo.Font.Name := ZUIFontName;
  ACombo.Font.Size := 12;
  ACombo.Font.Color := ZClrText;
  ACombo.Color := ZClrInput;
end;

function ZSDLoadArt(AImage: TImage; const AFileName: string): Boolean;
var
  ExeDir, Cand: string;
  D: array[0..3] of string;
  I: Integer;
begin
  Result := False;
  if (AImage = nil) or (AFileName = '') then Exit;
  ExeDir := ExtractFileDir(ParamStr(0));
  D[0] := IncludeTrailingPathDelimiter(ExeDir) + 'assets\ui_art\' + AFileName;
  D[1] := IncludeTrailingPathDelimiter(ExtractFileDir(ExeDir)) + 'assets\ui_art\' + AFileName;
  D[2] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'assets\ui_art\' + AFileName;
  D[3] := '';
  for I := 0 to High(D) do
    begin
      Cand := D[I];
      if (Cand <> '') and FileExists(Cand) then
        try
          AImage.Picture.LoadFromFile(Cand);
          AImage.Stretch := True;
          AImage.Proportional := True;
          AImage.Center := True;
          Result := True;
          Exit;
        except
          Result := False;
        end;
    end;
end;

initialization
  ZSDSetTheme(True);

end.
