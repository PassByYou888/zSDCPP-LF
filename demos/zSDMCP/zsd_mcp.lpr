program zsd_mcp;

// zSDCPP MCP gateway over LingoFuse.
// Exposes the zSDCPP-LF image generation tool as a standard MCP server:
//   * --stdio: one JSON-RPC message per line on stdin/stdout (stdout is pure JSON)
//   * --http <host:port>: Streamable HTTP endpoint POST /mcp + GET /health
// Tools: zsd_status, zsd_info, zsd_list_models, zsd_generate, zsd_img2img,
//        zsd_download_model

{$IFDEF FPC}
{$mode delphi}{$H+}
{$ENDIF}

uses
  {$IFDEF UNIX}{$IFDEF FPC}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Z.Core, lingofuse_import, zSDCPP.Types, zSDCPP.Client, zSDCPP.MCP;

procedure Usage;
begin
  WriteLn('zSDCPP MCP gateway over LingoFuse');
  WriteLn('  zsd_mcp [--endpoint ipc:zsd] [--app ZSD] [--server-name zsd-mcp]');
  WriteLn('          [--models-root <dir>] [--base-dir <dir>] [--python <python.exe>]');
  WriteLn('          [--stdio]  OR  [--http 127.0.0.1:19933]');
  WriteLn('          [--http-path /mcp] [--token <bearer-token>] [--run-ms 0]');
  WriteLn('  --stdio : MCP JSON-RPC per line on stdin/stdout (diagnostics on stderr)');
  WriteLn('  --http  : Streamable HTTP POST /mcp and GET /health');
  WriteLn('  Tools   : zsd_status, zsd_info, zsd_list_models, zsd_generate,');
  WriteLn('            zsd_img2img, zsd_download_model');
end;

var
  ParamIndex: Integer;

function NextArg: string;
begin
  Inc(ParamIndex);
  if ParamIndex <= ParamCount then
    Result := ParamStr(ParamIndex)
  else
    Result := '';
end;

var
  I: Integer;
  Arg, AppName, Endpoint, ServerName, ModelsRoot, BaseDir, PythonExe,
  Transport, HttpListen, HttpPath, Token: string;
  RunMS: Int64;
  Client: TZSDClient;
  Core: TZSDMCPCore;
  HttpServer: TZSDMCPHttpServer;
  Line, Resp: string;
  StartTick: TTimeTick;
  Ready: Boolean;
begin
  ParamIndex := 0;
  AppName := ZSD_SERVICE_APP_NAME;
  Endpoint := ZSD_DEFAULT_ENDPOINT;
  ServerName := C_ZSD_MCP_SERVER_DEFAULT;
  ModelsRoot := GetEnvironmentVariable('ZSDCPP_MODELS');
  BaseDir := '';
  PythonExe := GetEnvironmentVariable('ZSDCPP_PYTHON');
  Transport := 'stdio';
  HttpListen := '127.0.0.1:19933';
  HttpPath := C_ZSD_MCP_HTTP_PATH;
  Token := '';
  RunMS := 0;

  I := 1;
  while I <= ParamCount do
    begin
      ParamIndex := I;
      Arg := ParamStr(I);
      if Arg = '--app' then AppName := NextArg
      else if Arg = '--endpoint' then Endpoint := NextArg
      else if Arg = '--server-name' then ServerName := NextArg
      else if Arg = '--models-root' then ModelsRoot := NextArg
      else if Arg = '--base-dir' then BaseDir := NextArg
      else if Arg = '--python' then PythonExe := NextArg
      else if Arg = '--transport' then Transport := LowerCase(NextArg)
      else if Arg = '--http' then begin Transport := 'http'; HttpListen := NextArg; end
      else if Arg = '--http-listen' then begin Transport := 'http'; HttpListen := NextArg; end
      else if Arg = '--http-path' then HttpPath := NextArg
      else if Arg = '--token' then Token := NextArg
      else if Arg = '--run-ms' then RunMS := StrToInt64Def(NextArg, 0)
      else if Arg = '--stdio' then Transport := 'stdio'
      else if (Arg = '-h') or (Arg = '--help') or (Arg = '/?') then begin Usage; Exit; end
      else
        begin
          WriteLn(StdErr, 'unknown argument: ' + Arg);
          Usage;
          ExitCode := 2;
          Exit;
        end;
      I := ParamIndex + 1;
    end;

  if Transport = '' then Transport := 'stdio';
  if (Transport <> 'stdio') and (Transport <> 'http') then
    begin
      WriteLn(StdErr, 'unsupported transport: ' + Transport);
      ExitCode := 2;
      Exit;
    end;
  if Trim(BaseDir) = '' then
    BaseDir := ExtractFilePath(ParamStr(0));

  // stdout must carry JSON-RPC only: keep LingoFuse quiet
  LF_Set_Opt_ConsoleOutput(False);
  LF_Set_Opt_Quiet(True);

  Client := TZSDClient.Create(Endpoint, AppName);
  Core := nil;
  HttpServer := nil;
  try
    if not Client.Connect then
      begin
        WriteLn(StdErr, '[error] LingoFuse connect failed: ' + Client.LastError.Text);
        ExitCode := 1;
        Exit;
      end;
    Ready := Client.WaitForApi(ZSD_API_INFO, 5000);
    if Ready then
      WriteLn(StdErr, '[node] zSDCPP service ready on ' + Endpoint + ' app=' + AppName)
    else
      WriteLn(StdErr, '[warn] zSDCPP service not answering yet on ' + Endpoint +
        ' app=' + AppName + '; tool calls will report transport errors until it starts');

    Core := TZSDMCPCore.Create(Client, ServerName, ModelsRoot, BaseDir, PythonExe);

    if Transport = 'stdio' then
      begin
        WriteLn(StdErr, '[ready] zSDCPP MCP stdio server="' + ServerName +
          '" endpoint="' + Endpoint + '" tools=6');
        {$IFDEF FPC}Flush(StdErr);{$ENDIF}
        while not EOF(Input) do
          begin
            ReadLn(Line);
            if (Length(Line) >= 3) and (Line[1] = #$EF) and (Line[2] = #$BB) and (Line[3] = #$BF) then
              Delete(Line, 1, 3);
            Line := Trim(Line);
            if Line = '' then
              Continue;
            Core.HandleJson(Line, Resp);
            if Resp <> '' then
              begin
                WriteLn(Output, Resp);
                {$IFDEF FPC}Flush(Output);{$ENDIF}
              end;
          end;
        Client.Disconnect;
      end
    else
      begin
        HttpServer := TZSDMCPHttpServer.Create(Core, HttpListen, HttpPath, Token);
        if not HttpServer.Start then
          begin
            WriteLn(StdErr, '[error] MCP HTTP start failed: ' + HttpServer.LastError);
            Client.Disconnect;
            ExitCode := 1;
            Exit;
          end;
        WriteLn(StdErr, '[ready] zSDCPP MCP http="http://' + HttpServer.BindHost + ':' +
          IntToStr(HttpServer.Port) + HttpServer.Path + '" tools=6 token=' +
          BoolToStr(Trim(Token) <> '', 'True', 'False'));
        {$IFDEF FPC}Flush(StdErr);{$ENDIF}
        StartTick := GetTimeTick;
        while True do
          begin
            Sleep(150);
            if (RunMS > 0) and ((GetTimeTick - StartTick) >= TTimeTick(RunMS)) then
              Break;
          end;
        HttpServer.Stop;
        WriteLn(StdErr, '[stopped] requests=' + IntToStr(HttpServer.RequestCount) +
          ' tool_calls=' + IntToStr(Core.ToolCallCount));
        HttpServer.Free;
        HttpServer := nil;
        Client.Disconnect;
      end;
  finally
    HttpServer.Free;
    Core.Free;
    Client.Free;
  end;
end.