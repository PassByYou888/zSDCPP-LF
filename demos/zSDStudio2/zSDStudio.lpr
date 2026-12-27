program zSDStudio;

{ zSDStudio 2.1 - LCL desktop workbench for the stable-diffusion.cpp Pascal toolset.

  Main process (this GUI):
    - job queue and scheduler (TZSDCore)
    - N inference worker subprocesses (zsd_lf_service.exe gpu\ or cpu\) over
      LingoFuse IPC endpoints ipc:zsd, ipc:zsd.1, ipc:zsd.2 ...
    - model catalog (list_models) + download subprocess (python download_models.py)
    - post editor (Z-Raster raster core: tone / blur / vignette / rotate / flip)

  Command line (--auto drives an end-to-end self check and exits):
    --auto  --backend=cpu|gpu|auto  --workers=1..4  --model=ID
    --prompt=TEXT  --width=N --height=N --steps=N --cfg=F --seed=N --outdir=DIR }
{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

{$R zSDStudio_manifest.res}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  zsd2.studio;
{$R *.res}

var
  Path, Msg, Arg: string;
  ApiOnly: Boolean;
  I: Integer;
begin
  ApiOnly := False;
  for I := 1 to ParamCount do
    begin
      Arg := LowerCase(ParamStr(I));
      if (Arg = '--api-only') or (Arg = '--api-only=1') or (Arg = '--api-only=true') then
        ApiOnly := True;
    end;
  Path := ExtractFilePath(ParamStr(0)) + 'zSDStudio_boot_error.txt';
  if FileExists(Path) then
    try
      DeleteFile(Path);
    except
    end;

  RequireDerivedFormResource := True;
  Application.Scaled := True;
  if ApiOnly then
    Application.ShowMainForm := False;
  Application.Initialize;
  Application.Title := 'zSD Studio 2.1 — Stable Diffusion Pascal 工作台';
  try
    Application.CreateForm(TzSDStudioForm, StudioForm);
    Application.Run;
  except
    on e: Exception do
      begin
        try
          with TFileStream.Create(Path, fmCreate) do
            try
              Msg := e.ClassName + ': ' + e.Message + #13#10;
              WriteBuffer(Msg[1], Length(Msg));
            finally
              Free;
            end;
        except
        end;
      end;
  end;
end.