program zSDStudio;

{ zSDStudio - LCL GUI of the ZSD-LF (stable-diffusion.cpp) Pascal toolset.

  Sits beside the service and the LingoFuse DLLs in deploy\ :
    zSDStudio.exe
    LingoFuse64.dll, z_ipc_64.dll, mimalloc64.dll, mimalloc-redirect.dll
    gpu\zsd_lf_service.exe   (CUDA build, auto picks cuda:0 or falls back)
    cpu\zsd_lf_service.exe   (CPU-only build)
    model_packages\, scripts\download_models.py

  Command line:
    --auto                       connect/launch service, refresh models,
                                 generate once, capture the window, exit
    --backend=cpu|gpu|auto       preselect backend (default auto)
    --model=ID --prompt=TEXT --width=N --height=N --steps=N --cfg=F --seed=N }
{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  zSDStudioForm;
{$R *.res}

var
  Path, Msg: string;
begin
  Path := ExtractFilePath(ParamStr(0)) + 'zSDStudio_boot_error.txt';
  if FileExists(Path) then
    try
      DeleteFile(Path);
    except
    end;

  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'zSDCPP × LingoFuse 文生图工作台';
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