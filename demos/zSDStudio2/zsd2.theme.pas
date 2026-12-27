unit zsd2.theme;

{ zSD Studio 2.0 - modern light theme tokens (shared by every LCL form).
  All visible controls live in the .lfm files; this unit only supplies the
  palette, fonts and small styling helpers applied at runtime. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Graphics, Controls, Forms, StdCtrls, ExtCtrls, ComCtrls, Grids, Buttons;

const
  { Light palette (BGR TColor literals). }
  ZClrBg          = TColor($00FBF7F5); // #F5F7FB  app background
  ZClrSurface     = TColor($00FFFFFF); // #FFFFFF  cards / inputs
  ZClrSurfaceAlt  = TColor($00F7F2EE); // #EEF2F7  sidebar / preview canvas
  ZClrHeader      = TColor($00FFFFFF);
  ZClrBorder      = TColor($00ECE3DD); // #DDE3EC
  ZClrBorderStrong= TColor($00D6C8BD); // #BDC8D6
  ZClrText        = TColor($0037291F); // #1F2937
  ZClrMuted       = TColor($008B7464); // #64748B
  ZClrAccent      = TColor($00EB6325); // #2563EB
  ZClrAccentHover = TColor($00E0A040); // #40A0E0
  ZClrAccentSoft  = TColor($00FEF0E8); // #E8F0FE
  ZClrSuccess     = TColor($004AA316); // #16A34A
  ZClrWarning     = TColor($000677D9); // #D97706
  ZClrDanger      = TColor($002626DC); // #DC2626
  ZClrRowAlt      = TColor($00FCFAF8); // #F8FAFC
  ZClrInput       = TColor($00F9F6F3); // #F3F6F9 input fill

  ZClrDivider     = TColor($00F0E7DF);
  ZClrAccentText  = TColor($00C24812);
  ZUIFontName = 'Microsoft YaHei UI';

type
  TZSDSideButton = record
    Idle, Active: TColor;
  end;

procedure ZSDApplyFormChrome(AForm: TForm);
procedure ZSDStyleLabel(ALabel: TLabel; AColor: TColor; AHeight: Integer = -16; ABold: Boolean = False);
procedure ZSDStyleMemo(AMemo: TMemo; AReadOnly: Boolean = False);
procedure ZSDStyleEdit(AEdit: TCustomEdit);
procedure ZSDStyleGrid(AGrid: TStringGrid; ARowHeight: Integer = 38);
procedure ZSDStyleCard(APanel: TPanel; ABorder: Boolean = True);
procedure ZSDStylePrimary(ABtn: TButton);
procedure ZSDStyleSecondary(ABtn: TButton);
procedure ZSDStyleSide(ABtn: TButton; AActive: Boolean);
procedure ZSDStyleCombo(ACombo: TCustomComboBox);
function ZSDLoadArt(AImage: TImage; const AFileName: string): Boolean;

implementation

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
  ABtn.Font.Color := clWhite;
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

end.
