{ zSD Studio asynchronous HTTP generation API.

  Endpoints (default http://127.0.0.1:8795):
    GET  /v1/health
    POST /v1/jobs  (alias POST /v1/images/generations)
         -> 202 Accepted with job id immediately, or long-poll when wait=true
    GET  /v1/jobs/{id}[?include_data=1]
    GET  /v1/jobs/{id}/wait?timeout_seconds=N
    GET  /v1/jobs/{id}/images/{index}
    POST /v1/jobs/{id}/cancel
    POST /v1/shutdown  (only when allowed by the host app)

  Completed jobs with callback_url are POSTed by a background notifier with
  the image bytes embedded as base64/data_url payloads. }
{$mode objfpc}{$H+}{$CODEPAGE UTF8}

unit zsd2.api;

interface

uses
  Classes, SysUtils, SyncObjs, Sockets
  {$IFDEF MSWINDOWS}, WinSock2{$ENDIF},
  zsd2.core, Z.PascalStrings, zSDCPP.Types, zSDCPP.MCP;

const
  C_ZSD_API_VERSION = '1.0.0';
  C_ZSD_API_DEFAULT_PORT = 8795;
  C_ZSD_API_MAX_BODY = 4 * 1024 * 1024;
  C_ZSD_API_MAX_BATCH = 8;

type
  TZSDJobApiRequestKind = (arkSubmit, arkCancel);

  TZSDJobApiRequest = class
  public
    Kind: TZSDJobApiRequestKind;
    Opts: TZSDGenOptions;
    Title: string;
    CallbackUrl: string;
    CallbackToken: string;
    JobTimeoutMs: UInt64;
    CancelJobId: Integer;
    AssignedJobId: Integer;
    CancelFound: Boolean;
    CancelCancelled: Boolean;
    ReqError: string;
    DoneEvent: TEvent;
    constructor Create(AKind: TZSDJobApiRequestKind);
    destructor Destroy; override;
  end;

  TZSDJobApiMeta = class
  public
    JobId: Integer;
    CallbackUrl: string;
    CallbackToken: string;
    CallbackStatus: string;
    CallbackAttempts: Integer;
    CallbackError: string;
    CallbackHttpStatus: Integer;
    CallbackDone: Boolean;
    CallbackNextTry: QWord;
    constructor Create(AJobId: Integer; const AUrl, AToken: string);
  end;

  TZSDJobApiMetaView = record
    Found: Boolean;
    CallbackUrl: string;
    CallbackStatus: string;
    CallbackAttempts: Integer;
    CallbackError: string;
    CallbackHttpStatus: Integer;
    CallbackDone: Boolean;
  end;

  TZSDJobApiServer = class
  private
    FCore: TZSDCore;
    FHost: string;
    FPort: Integer;
    FToken: string;
    FAllowShutdown: Boolean;
    FListenSocket: Integer;
    FStopping: Boolean;
    FStarted: Boolean;
    FAacceptThread: TObject;
    FNotifierThread: TObject;
    FPendingLock: TCriticalSection;
    FPending: TList;
    FMetaLock: TCriticalSection;
    FMeta: TList;
    FClientLock: TCriticalSection;
    FClientCount: Integer;
    FClientZero: TEvent;
    FLastError: string;
    FRequestCount: Int64;
    FShutdownRequested: Boolean;
    FShutdownReplyPending: Boolean;
    FPendingShutdown: Boolean;
    procedure HandleClient(ASock: Integer);
    function HandleRequest(const Method, Target, Header, Body: string;
      out Status: Integer; out ContentType: string; out RespBody: string): Boolean;
    function HandleCreateJob(const Body, Header: string; out Status: Integer;
      out RespBody: string): Boolean;
    procedure HandleGetWait(AJobId: Integer; TimeoutSeconds: Integer;
      out Status: Integer; out RespBody: string);
    procedure ClientDone;
    function EnqueueAndWait(AReq: TZSDJobApiRequest; TimeoutMs: Integer): Boolean;
    procedure NotifyLoop;
    procedure AddMeta(AReq: TZSDJobApiRequest; AJobId: Integer);
    function MetaView(AJobId: Integer): TZSDJobApiMetaView;
    procedure SetMetaResult(AJobId: Integer; ASuccess: Boolean;
      AHttpStatus: Integer; const AError: string);
  public
    constructor Create(ACore: TZSDCore; const AHost: string; APort: Integer;
      const AToken: string; AAllowShutdown: Boolean = False);
    destructor Destroy; override;
    function Start: Boolean;
    procedure Stop;
    procedure Tick;
    function Address: string;
    function HealthJson: string;
    property Started: Boolean read FStarted;
    property BindHost: string read FHost;
    property Port: Integer read FPort;
    property Token: string read FToken;
    property LastError: string read FLastError write FLastError;
    property RequestCount: Int64 read FRequestCount;
    property ShutdownRequested: Boolean read FShutdownRequested;
  end;

implementation

uses
  Math, DateUtils,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  fphttpclient;

type
  TZSDJobApiClientThread = class(TThread)
  private
    FServer: TZSDJobApiServer;
    FSock: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create(AServer: TZSDJobApiServer; ASock: Integer);
  end;

  TZSDJobApiAcceptThread = class(TThread)
  private
    FServer: TZSDJobApiServer;
  protected
    procedure Execute; override;
  public
    constructor Create(AServer: TZSDJobApiServer);
  end;

  TZSDJobApiNotifierThread = class(TThread)
  private
    FServer: TZSDJobApiServer;
  protected
    procedure Execute; override;
  public
    constructor Create(AServer: TZSDJobApiServer);
  end;

  TStrBuf = class
  private
    FStream: TMemoryStream;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Add(const S: string);
    function ToStr: string;
  end;

{ ---------------------------------------------------------------- utilities }

function SocketReadable(ASock: Integer; ATimeout: Integer): Integer;
{$IFDEF MSWINDOWS}
var
  FDSet: WinSock2.TFDSet;
  TV: WinSock2.TTimeVal;
  P: WinSock2.PTimeVal;
begin
  WinSock2.FD_ZERO(FDSet);
  WinSock2.FD_SET(WinSock2.TSocket(ASock), FDSet);
  TV.tv_sec := ATimeout div 1000;
  TV.tv_usec := (ATimeout mod 1000) * 1000;
  if ATimeout >= 0 then P := @TV else P := nil;
  Result := WinSock2.select(0, @FDSet, nil, nil, P);
end;
{$ELSE}
var
  FDSet: TFDSet;
  TV: TTimeVal;
  P: PTimeVal;
begin
  fpFD_ZERO(FDSet);
  fpFD_SET(ASock, FDSet);
  TV.tv_sec := ATimeout div 1000;
  TV.tv_usec := (ATimeout mod 1000) * 1000;
  if ATimeout >= 0 then P := @TV else P := nil;
  Result := fpSelect(ASock + 1, @FDSet, nil, nil, P);
end;
{$ENDIF}

procedure StrBufAdd(S: TStrBuf; const Text: string); inline;
begin
  if Text <> '' then S.Add(Text);
end;

function JsonStr(const S: string): string; inline;
begin
  Result := JsonQuote(S);
end;

function JsonFloat(V: Double): string;
var
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  FS.ThousandSeparator := #0;
  Result := FloatToStr(V, FS);
end;

function Base64Encode(const Data: string): string;
const
  Tbl = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
var
  I, N, O: Integer;
  B0, B1, B2: Byte;
begin
  N := Length(Data);
  SetLength(Result, ((N + 2) div 3) * 4);
  I := 1;
  O := 1;
  while I <= N do
    begin
      B0 := Ord(Data[I]);
      if I + 1 <= N then B1 := Ord(Data[I + 1]) else B1 := 0;
      if I + 2 <= N then B2 := Ord(Data[I + 2]) else B2 := 0;
      Result[O] := Tbl[((B0 shr 2) and $3F) + 1];
      Result[O + 1] := Tbl[(((B0 and $03) shl 4) or (B1 shr 4)) + 1];
      if I + 1 <= N then
        Result[O + 2] := Tbl[(((B1 and $0F) shl 2) or (B2 shr 6)) + 1]
      else
        Result[O + 2] := '=';
      if I + 2 <= N then
        Result[O + 3] := Tbl[(B2 and $3F) + 1]
      else
        Result[O + 3] := '=';
      Inc(I, 3);
      Inc(O, 4);
    end;
end;

function ReadFileBytes(const APath: string; out AData: string): Boolean;
var
  FS: TFileStream;
  Sz: Int64;
begin
  Result := False;
  AData := '';
  if (APath = '') or (not FileExists(APath)) then Exit;
  try
    FS := TFileStream.Create(APath, fmOpenRead or fmShareDenyNone);
    try
      Sz := FS.Size;
      if (Sz < 0) or (Sz > 128 * 1024 * 1024) then Exit;
      SetLength(AData, Sz);
      if Sz > 0 then
        FS.ReadBuffer(AData[1], Sz);
      Result := True;
    finally
      FS.Free;
    end;
  except
    Result := False;
    AData := '';
  end;
end;

function MimeOfImage(const APath: string): string;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(APath));
  if (Ext = '.jpg') or (Ext = '.jpeg') then Result := 'image/jpeg'
  else if Ext = '.webp' then Result := 'image/webp'
  else if Ext = '.bmp' then Result := 'image/bmp'
  else Result := 'image/png';
end;

function HeaderValue(const Headers, AName: string): string;
var
  Lines: TStringList;
  I, C: Integer;
  L: string;
begin
  Result := '';
  Lines := TStringList.Create;
  try
    Lines.Text := Headers;
    for I := 0 to Lines.Count - 1 do
      begin
        L := Lines[I];
        C := Pos(':', L);
        if C > 0 then
          if LowerCase(Trim(Copy(L, 1, C - 1))) = LowerCase(AName) then
            Exit(Trim(Copy(L, C + 1, MaxInt)));
      end;
  finally
    Lines.Free;
  end;
end;

function QueryParam(const Query, AName, ADefault: string): string;
var
  Parts: TStringList;
  I, P: Integer;
  S, K, V: string;
begin
  Result := ADefault;
  if Query = '' then Exit;
  Parts := TStringList.Create;
  try
    Parts.Delimiter := '&';
    Parts.StrictDelimiter := True;
    Parts.DelimitedText := Query;
    for I := 0 to Parts.Count - 1 do
      begin
        S := Parts[I];
        P := Pos('=', S);
        if P > 0 then
          begin
            K := Copy(S, 1, P - 1);
            V := Copy(S, P + 1, MaxInt);
          end
        else
          begin
            K := S;
            V := '';
          end;
        if SameText(K, AName) then
          Exit(V);
      end;
  finally
    Parts.Free;
  end;
end;

function ParseJobId(const S: string; out AId: Integer): Boolean;
var
  T: string;
begin
  T := Trim(S);
  if LowerCase(Copy(T, 1, 4)) = 'zsd-' then
    Delete(T, 1, 4);
  Result := TryStrToInt(T, AId) and (AId > 0);
end;

function StateToApi(S: TZSDJobState): string;
begin
  case S of
    jsQueued: Result := 'queued';
    jsRunning: Result := 'running';
    jsDone: Result := 'completed';
    jsFailed: Result := 'failed';
    jsCancelled: Result := 'cancelled';
  else
    Result := 'unknown';
  end;
end;

function IsTerminal(S: TZSDJobState): Boolean;
begin
  Result := S in [jsDone, jsFailed, jsCancelled];
end;

function OpenSockReadable(ASock: Integer; ATimeout: Integer): Integer;
begin
  Result := SocketReadable(ASock, ATimeout);
end;

procedure SendAll(ASock: Integer; const Data: string);
var
  Off, Left, N: Integer;
  P: PChar;
begin
  Off := 1;
  Left := Length(Data);
  while Left > 0 do
    begin
      P := @Data[Off];
      N := fpSend(ASock, P, Left, 0);
      if N <= 0 then Exit;
      Inc(Off, N);
      Dec(Left, N);
    end;
end;

procedure SendHttpResponse(ASock, AStatus: Integer; const AContentType, ABody: string);
var
  Reason, Head: string;
begin
  case AStatus of
    200: Reason := 'OK';
    202: Reason := 'Accepted';
    204: Reason := 'No Content';
    400: Reason := 'Bad Request';
    401: Reason := 'Unauthorized';
    403: Reason := 'Forbidden';
    404: Reason := 'Not Found';
    405: Reason := 'Method Not Allowed';
    409: Reason := 'Conflict';
    413: Reason := 'Payload Too Large';
    500: Reason := 'Internal Server Error';
    503: Reason := 'Service Unavailable';
  else
    Reason := 'Error';
  end;
  Head := 'HTTP/1.1 ' + IntToStr(AStatus) + ' ' + Reason + #13#10 +
    'Content-Type: ' + AContentType + #13#10 +
    'Content-Length: ' + IntToStr(Length(ABody)) + #13#10 +
    'Access-Control-Allow-Origin: *' + #13#10 +
    'Access-Control-Allow-Headers: Content-Type, Authorization, X-API-Key' + #13#10 +
    'Access-Control-Allow-Methods: GET, POST, OPTIONS' + #13#10 +
    'Connection: close' + #13#10 + #13#10;
  SendAll(ASock, Head);
  if Length(ABody) > 0 then SendAll(ASock, ABody);
end;

{ ---------------------------------------------------------------- TStrBuf }

constructor TStrBuf.Create;
begin
  inherited Create;
  FStream := TMemoryStream.Create;
end;

destructor TStrBuf.Destroy;
begin
  FStream.Free;
  inherited Destroy;
end;

procedure TStrBuf.Add(const S: string);
begin
  if Length(S) > 0 then
    FStream.WriteBuffer(S[1], Length(S));
end;

function TStrBuf.ToStr: string;
begin
  SetLength(Result, FStream.Size);
  if FStream.Size > 0 then
    begin
      FStream.Position := 0;
      FStream.ReadBuffer(Result[1], FStream.Size);
    end;
end;

{ ---------------------------------------------------------------- JSON builders }

function JobApiId(AJobId: Integer): string;
begin
  Result := 'zsd-' + IntToStr(AJobId);
end;

function JobSnapshotToJson(const Snap: TZSDJobSnapshot; IncludeData: Boolean;
  const View: TZSDJobApiMetaView; IncludeOk: Boolean): string;
var
  B: TStrBuf;
  I: Integer;
  Data, B64, Mime, FileName, Url: string;
  Bytes: Int64;
  HasData: Boolean;
begin
  B := TStrBuf.Create;
  try
    B.Add('{');
    if IncludeOk then B.Add('"ok":true,');
    B.Add('"id":' + JsonStr(JobApiId(Snap.Id)) + ',"job_id":' + IntToStr(Snap.Id));
    B.Add(',"source":' + JsonStr(Snap.Source));
    B.Add(',"status":' + JsonStr(StateToApi(Snap.State)));
    B.Add(',"state_text":' + JsonStr(Snap.StateText));
    B.Add(',"prompt":' + JsonStr(Snap.Prompt));
    B.Add(',"negative_prompt":' + JsonStr(Snap.NegativePrompt));
    B.Add(',"model":' + JsonStr(Snap.Model));
    B.Add(',"width":' + IntToStr(Snap.Width));
    B.Add(',"height":' + IntToStr(Snap.Height));
    B.Add(',"steps":' + IntToStr(Snap.Steps));
    if Snap.CfgScale > 0 then B.Add(',"cfg_scale":' + JsonFloat(Snap.CfgScale))
    else B.Add(',"cfg_scale":0');
    B.Add(',"seed":' + IntToStr(Snap.Seed));
    B.Add(',"batch_count":' + IntToStr(Snap.BatchCount));
    B.Add(',"sampler":' + JsonStr(Snap.Sampler));
    B.Add(',"scheduler":' + JsonStr(Snap.Scheduler));
    if Snap.WorkerIndex >= 0 then
      B.Add(',"worker":' + IntToStr(Snap.WorkerIndex + 1))
    else
      B.Add(',"worker":null');
    if Snap.ElapsedMs > 0 then
      B.Add(',"elapsed_ms":' + JsonFloat(Snap.ElapsedMs))
    else
      B.Add(',"elapsed_ms":0');
    B.Add(',"created_at":' + JsonStr(Snap.CreatedAt));
    B.Add(',"started_at":' + JsonStr(Snap.StartedAt));
    B.Add(',"finished_at":' + JsonStr(Snap.FinishedAt));
    B.Add(',"error":' + JsonStr(Snap.ErrorMessage));
    B.Add(',"backend":' + JsonStr(Snap.Backend));
    B.Add(',"device":' + JsonStr(Snap.Device));
    B.Add(',"image_count":' + IntToStr(Length(Snap.Images)));
    B.Add(',"images":[');
    for I := 0 to High(Snap.Images) do
      begin
        if I > 0 then B.Add(',');
        FileName := ExtractFileName(Snap.Images[I].Path_);
        Mime := MimeOfImage(Snap.Images[I].Path_);
        Bytes := Snap.Images[I].Bytes;
        if Bytes <= 0 then
          begin
            try
              if FileExists(Snap.Images[I].Path_) then
                with TFileStream.Create(Snap.Images[I].Path_, fmOpenRead or fmShareDenyNone) do
                try
                  Bytes := Size;
                finally
                  Free;
                end;
            except
            end;
          end;
        Url := '/v1/jobs/' + JobApiId(Snap.Id) + '/images/' + IntToStr(I);
        B.Add('{"index":' + IntToStr(I));
        B.Add(',"filename":' + JsonStr(FileName));
        B.Add(',"path":' + JsonStr(Snap.Images[I].Path_));
        B.Add(',"mime":' + JsonStr(Mime));
        B.Add(',"width":' + IntToStr(Snap.Images[I].Width));
        B.Add(',"height":' + IntToStr(Snap.Images[I].Height));
        B.Add(',"bytes":' + IntToStr(Bytes));
        B.Add(',"download_url":' + JsonStr(Url));
        if IncludeData then
          begin
            HasData := ReadFileBytes(Snap.Images[I].Path_, Data);
            if HasData then
              begin
                B64 := Base64Encode(Data);
                B.Add(',"base64":' + JsonQuote(B64));
                B.Add(',"data_url":' + JsonQuote('data:' + Mime + ';base64,' + B64));
              end
            else
              begin
                B.Add(',"base64":null,"data_url":null');
              end;
          end;
        B.Add('}');
      end;
    B.Add(']');
    B.Add(',"callback":{"configured":' + BoolToStr(View.CallbackUrl <> '', 'true', 'false'));
    B.Add(',"status":' + JsonStr(View.CallbackStatus));
    B.Add(',"attempts":' + IntToStr(View.CallbackAttempts));
    B.Add(',"http_status":' + IntToStr(View.CallbackHttpStatus));
    B.Add(',"error":' + JsonStr(View.CallbackError));
    B.Add(',"done":' + BoolToStr(View.CallbackDone, 'true', 'false') + '}');
    B.Add('}');
    Result := B.ToStr;
  finally
    B.Free;
  end;
end;

function PostJsonCallback(const Url, Token, EventName, Payload: string;
  out HttpStatus: Integer; out ErrMsg: string): Boolean;
var
  Client: TFPHTTPClient;
  MS: TMemoryStream;
  Resp: string;
begin
  Result := False;
  HttpStatus := 0;
  ErrMsg := '';
  Client := TFPHTTPClient.Create(nil);
  MS := TMemoryStream.Create;
  try
    try
      Client.ConnectTimeout := 5000;
      Client.IOTimeout := 15000;
      Client.AddHeader('Content-Type', 'application/json');
      Client.AddHeader('X-ZSD-Event', EventName);
      Client.AddHeader('User-Agent', 'zSDStudio-AsyncAPI/1.0');
      if Token <> '' then
        Client.AddHeader('Authorization', 'Bearer ' + Token);
      if Length(Payload) > 0 then
        MS.WriteBuffer(Payload[1], Length(Payload));
      MS.Position := 0;
      Client.RequestBody := MS;
      Resp := Client.Post(Url);
      HttpStatus := Client.ResponseStatusCode;
      Result := (HttpStatus >= 200) and (HttpStatus < 300);
      if not Result then
        ErrMsg := 'HTTP ' + IntToStr(HttpStatus) + ': ' + Copy(Resp, 1, 180);
    except
      on E: Exception do
        begin
          Result := False;
          ErrMsg := E.ClassName + ': ' + E.Message;
        end;
    end;
  finally
    MS.Free;
    Client.Free;
  end;
end;

{ ---------------------------------------------------------------- request/meta }

constructor TZSDJobApiRequest.Create(AKind: TZSDJobApiRequestKind);
begin
  inherited Create;
  Kind := AKind;
  AssignedJobId := 0;
  CancelJobId := 0;
  CancelFound := False;
  CancelCancelled := False;
  DoneEvent := TEvent.Create(nil, True, False, '');
end;

destructor TZSDJobApiRequest.Destroy;
begin
  DoneEvent.Free;
  inherited Destroy;
end;

constructor TZSDJobApiMeta.Create(AJobId: Integer; const AUrl, AToken: string);
begin
  inherited Create;
  JobId := AJobId;
  CallbackUrl := AUrl;
  CallbackToken := AToken;
  if AUrl <> '' then CallbackStatus := 'pending' else CallbackStatus := 'none';
  CallbackAttempts := 0;
  CallbackError := '';
  CallbackHttpStatus := 0;
  CallbackDone := False;
  CallbackNextTry := 0;
end;

{ ---------------------------------------------------------------- client/accept/notifier threads }

constructor TZSDJobApiClientThread.Create(AServer: TZSDJobApiServer; ASock: Integer);
begin
  FServer := AServer;
  FSock := ASock;
  FreeOnTerminate := True;
  inherited Create(False);
end;

procedure TZSDJobApiClientThread.Execute;
begin
  try
    FServer.HandleClient(FSock);
  except
  end;
  try
    CloseSocket(FSock);
  except
  end;
  FServer.ClientDone;
end;

constructor TZSDJobApiAcceptThread.Create(AServer: TZSDJobApiServer);
begin
  FServer := AServer;
  FreeOnTerminate := False;
  inherited Create(False);
end;

procedure TZSDJobApiAcceptThread.Execute;
var
  Sock: Integer;
begin
  while (not FServer.FStopping) and (FServer.FListenSocket >= 0) do
    begin
      if SocketReadable(FServer.FListenSocket, 100) <= 0 then Continue;
      Sock := fpAccept(FServer.FListenSocket, nil, nil);
      if Sock < 0 then Continue;
      try
        FServer.FClientLock.Acquire;
        Inc(FServer.FClientCount);
        FServer.FClientZero.ResetEvent;
        FServer.FClientLock.Release;
        TZSDJobApiClientThread.Create(FServer, Sock);
      except
        try CloseSocket(Sock); except end;
        FServer.ClientDone;
      end;
    end;
end;

constructor TZSDJobApiNotifierThread.Create(AServer: TZSDJobApiServer);
begin
  FServer := AServer;
  FreeOnTerminate := False;
  inherited Create(False);
end;

procedure TZSDJobApiNotifierThread.Execute;
begin
  FServer.NotifyLoop;
end;

{ ---------------------------------------------------------------- server }

constructor TZSDJobApiServer.Create(ACore: TZSDCore; const AHost: string;
  APort: Integer; const AToken: string; AAllowShutdown: Boolean);
begin
  inherited Create;
  FCore := ACore;
  FHost := Trim(AHost);
  if FHost = '' then FHost := '127.0.0.1';
  FPort := APort;
  if FPort <= 0 then FPort := C_ZSD_API_DEFAULT_PORT;
  FToken := AToken;
  FAllowShutdown := AAllowShutdown;
  FListenSocket := -1;
  FStopping := False;
  FStarted := False;
  FAacceptThread := nil;
  FNotifierThread := nil;
  FPendingLock := SyncObjs.TCriticalSection.Create;
  FPending := TList.Create;
  FMetaLock := SyncObjs.TCriticalSection.Create;
  FMeta := TList.Create;
  FClientLock := SyncObjs.TCriticalSection.Create;
  FClientCount := 0;
  FClientZero := SyncObjs.TEvent.Create(nil, True, True, '');
  FLastError := '';
  FRequestCount := 0;
  FShutdownRequested := False;
  FShutdownReplyPending := False;
  FPendingShutdown := False;
end;

destructor TZSDJobApiServer.Destroy;
var
  I: Integer;
begin
  Stop;
  FPendingLock.Acquire;
  try
    for I := 0 to FPending.Count - 1 do
      TZSDJobApiRequest(FPending[I]).Free;
    FPending.Clear;
  finally
    FPendingLock.Release;
  end;
  FMetaLock.Acquire;
  try
    for I := 0 to FMeta.Count - 1 do
      TZSDJobApiMeta(FMeta[I]).Free;
    FMeta.Clear;
  finally
    FMetaLock.Release;
  end;
  FPending.Free;
  FMeta.Free;
  FPendingLock.Free;
  FMetaLock.Free;
  FClientLock.Free;
  FClientZero.Free;
  inherited Destroy;
end;

function TZSDJobApiServer.Address: string;
begin
  if (FHost = '0.0.0.0') or (FHost = '::') then
    Result := 'http://127.0.0.1:' + IntToStr(FPort)
  else
    Result := 'http://' + FHost + ':' + IntToStr(FPort);
end;

function TZSDJobApiServer.Start: Boolean;
var
  Addr: TInetSockAddr;
  Opt, Sock: Integer;
begin
  Result := False;
  FLastError := '';
  if FStarted then Exit(True);
  try
    Sock := fpSocket(AF_INET, SOCK_STREAM, 0);
    if Sock < 0 then
      begin
        FLastError := 'socket() failed';
        Exit;
      end;
    Opt := 1;
    fpSetSockOpt(Sock, SOL_SOCKET, SO_REUSEADDR, @Opt, SizeOf(Opt));
    FillChar(Addr, SizeOf(Addr), 0);
    Addr.sin_family := AF_INET;
    Addr.sin_port := htons(FPort);
    Addr.sin_addr.s_addr := StrToNetAddr(FHost).s_addr;
    if fpBind(Sock, @Addr, SizeOf(Addr)) <> 0 then
      begin
        FLastError := Format('bind %s:%d failed', [FHost, FPort]);
        CloseSocket(Sock);
        Exit;
      end;
    if fpListen(Sock, 32) <> 0 then
      begin
        FLastError := Format('listen %s:%d failed', [FHost, FPort]);
        CloseSocket(Sock);
        Exit;
      end;
    FListenSocket := Sock;
    FStopping := False;
    FStarted := True;
    FAacceptThread := TZSDJobApiAcceptThread.Create(Self);
    FNotifierThread := TZSDJobApiNotifierThread.Create(Self);
    Result := True;
  except
    on E: Exception do
      begin
        FLastError := E.Message;
        FStarted := False;
        Result := False;
      end;
  end;
end;

procedure TZSDJobApiServer.Stop;
begin
  if (not FStarted) and (FListenSocket < 0) then Exit;
  FStopping := True;
  FStarted := False;
  if FListenSocket >= 0 then
    begin
      try CloseSocket(FListenSocket); except end;
      FListenSocket := -1;
    end;
  if FAacceptThread <> nil then
    begin
      try TZSDJobApiAcceptThread(FAacceptThread).WaitFor; except end;
      FreeAndNil(FAacceptThread);
    end;
  // Let in-flight request handlers leave promptly (wait loops check FStopping).
  if FClientCount > 0 then
    FClientZero.WaitFor(8000);
  if FNotifierThread <> nil then
    begin
      try TZSDJobApiNotifierThread(FNotifierThread).WaitFor; except end;
      FreeAndNil(FNotifierThread);
    end;
end;

procedure TZSDJobApiServer.ClientDone;
begin
  FClientLock.Acquire;
  try
    Dec(FClientCount);
    if FClientCount <= 0 then
      begin
        FClientCount := 0;
        FClientZero.SetEvent;
      end;
  finally
    FClientLock.Release;
  end;
end;

function TZSDJobApiServer.EnqueueAndWait(AReq: TZSDJobApiRequest; TimeoutMs: Integer): Boolean;
begin
  FPendingLock.Acquire;
  try
    FPending.Add(AReq);
  finally
    FPendingLock.Release;
  end;
  Result := AReq.DoneEvent.WaitFor(TimeoutMs) = wrSignaled;
end;

procedure TZSDJobApiServer.AddMeta(AReq: TZSDJobApiRequest; AJobId: Integer);
var
  M: TZSDJobApiMeta;
begin
  if AReq.CallbackUrl = '' then Exit;
  M := TZSDJobApiMeta.Create(AJobId, AReq.CallbackUrl, AReq.CallbackToken);
  FMetaLock.Acquire;
  try
    FMeta.Add(M);
  finally
    FMetaLock.Release;
  end;
end;

function TZSDJobApiServer.MetaView(AJobId: Integer): TZSDJobApiMetaView;
var
  I: Integer;
  M: TZSDJobApiMeta;
begin
  Result := Default(TZSDJobApiMetaView);
  FMetaLock.Acquire;
  try
    for I := 0 to FMeta.Count - 1 do
      begin
        M := TZSDJobApiMeta(FMeta[I]);
        if M.JobId <> AJobId then Continue;
        Result.Found := True;
        Result.CallbackUrl := M.CallbackUrl;
        Result.CallbackStatus := M.CallbackStatus;
        Result.CallbackAttempts := M.CallbackAttempts;
        Result.CallbackError := M.CallbackError;
        Result.CallbackHttpStatus := M.CallbackHttpStatus;
        Result.CallbackDone := M.CallbackDone;
        Exit;
      end;
  finally
    FMetaLock.Release;
  end;
end;

procedure TZSDJobApiServer.SetMetaResult(AJobId: Integer; ASuccess: Boolean;
  AHttpStatus: Integer; const AError: string);
var
  I: Integer;
  M: TZSDJobApiMeta;
  NextTry: QWord;
begin
  FMetaLock.Acquire;
  try
    for I := 0 to FMeta.Count - 1 do
      begin
        M := TZSDJobApiMeta(FMeta[I]);
        if M.JobId <> AJobId then Continue;
        Inc(M.CallbackAttempts);
        M.CallbackHttpStatus := AHttpStatus;
        if ASuccess then
          begin
            M.CallbackStatus := 'sent';
            M.CallbackError := '';
            M.CallbackDone := True;
          end
        else
          begin
            M.CallbackError := Copy(AError, 1, 300);
            if M.CallbackAttempts >= 3 then
              begin
                M.CallbackStatus := 'failed';
                M.CallbackDone := True;
              end
            else
              begin
                M.CallbackStatus := 'pending';
                NextTry := GetTickCount64 + QWord(1500 * M.CallbackAttempts);
                M.CallbackNextTry := NextTry;
              end;
          end;
        Exit;
      end;
  finally
    FMetaLock.Release;
  end;
end;

procedure TZSDJobApiServer.Tick;
var
  Reqs: TList;
  I: Integer;
  Req: TZSDJobApiRequest;
  J: TZSDJob;
  Found, Cancelled: Boolean;
begin
  Reqs := TList.Create;
  try
    FPendingLock.Acquire;
    try
      for I := 0 to FPending.Count - 1 do Reqs.Add(FPending[I]);
      FPending.Clear;
    finally
      FPendingLock.Release;
    end;
    for I := 0 to Reqs.Count - 1 do
      begin
        Req := TZSDJobApiRequest(Reqs[I]);
        try
          if Req.Kind = arkSubmit then
            begin
              try
                J := FCore.Submit(Req.Opts, Req.Title, 'api', Req.JobTimeoutMs);
                Req.AssignedJobId := J.Id;
                AddMeta(Req, J.Id);
              except
                on E: Exception do Req.ReqError := E.ClassName + ': ' + E.Message;
              end;
            end
          else if Req.Kind = arkCancel then
            begin
              FCore.CancelJobById(Req.CancelJobId, Found, Cancelled);
              Req.CancelFound := Found;
              Req.CancelCancelled := Cancelled;
            end;
        finally
          Req.DoneEvent.SetEvent;
        end;
      end;
  finally
    Reqs.Free;
  end;
  if FPendingShutdown then
    begin
      FPendingShutdown := False;
      FShutdownRequested := True;
    end;
end;

procedure TZSDJobApiServer.NotifyLoop;
var
  Ids: array of Integer;
  I, K, HttpStatus: Integer;
  M: TZSDJobApiMeta;
  NowTick: QWord;
  Snap: TZSDJobSnapshot;
  Url, CbToken, Payload, ErrMsg, EventName: string;
  Ok: Boolean;
  View: TZSDJobApiMetaView;
begin
  while not FStopping do
    begin
      Sleep(250);
      if FStopping then Exit;
      SetLength(Ids, 0);
      NowTick := GetTickCount64;
      FMetaLock.Acquire;
      try
        for I := 0 to FMeta.Count - 1 do
          begin
            M := TZSDJobApiMeta(FMeta[I]);
            if (M.CallbackUrl = '') or M.CallbackDone then Continue;
            if M.CallbackNextTry > NowTick then Continue;
            SetLength(Ids, Length(Ids) + 1);
            Ids[High(Ids)] := M.JobId;
          end;
      finally
        FMetaLock.Release;
      end;
      for K := 0 to High(Ids) do
        begin
          if FStopping then Exit;
          if not FCore.SnapshotJob(Ids[K], Snap) then Continue;
          if not IsTerminal(Snap.State) then Continue;
          View := MetaView(Ids[K]);
          if (not View.Found) or (View.CallbackUrl = '') or View.CallbackDone then Continue;
          if Snap.State = jsDone then EventName := 'job.completed'
          else if Snap.State = jsFailed then EventName := 'job.failed'
          else EventName := 'job.cancelled';
          Payload := '{"event":' + JsonStr(EventName) +
            ',"delivered_at":' + JsonStr(FormatDateTime('yyyy-mm-dd hh:nn:ss', Now)) +
            ',"job":' + JobSnapshotToJson(Snap, True, View, True) + '}';
          Url := View.CallbackUrl;
          FMetaLock.Acquire;
          try
            CbToken := '';
            for I := 0 to FMeta.Count - 1 do
              if TZSDJobApiMeta(FMeta[I]).JobId = Ids[K] then
                begin
                  CbToken := TZSDJobApiMeta(FMeta[I]).CallbackToken;
                  Break;
                end;
          finally
            FMetaLock.Release;
          end;
          Ok := False;
          HttpStatus := 0;
          ErrMsg := '';
          try
            Ok := PostJsonCallback(Url, CbToken, EventName, Payload, HttpStatus, ErrMsg);
          except
            on E: Exception do
              begin
                Ok := False;
                ErrMsg := E.ClassName + ': ' + E.Message;
              end;
          end;
          SetMetaResult(Ids[K], Ok, HttpStatus, ErrMsg);
        end;
    end;
  end;

function TZSDJobApiServer.HealthJson: string;
var
  Q, R, D, F, C: Integer;
begin
  Q := FCore.CountState(jsQueued);
  R := FCore.CountState(jsRunning);
  D := FCore.CountState(jsDone);
  F := FCore.CountState(jsFailed);
  C := FCore.CountState(jsCancelled);
  Result := '{"ok":true,"service":"zSDStudio","version":"2.1.0","api_version":' +
    JsonStr(C_ZSD_API_VERSION) + ',"address":' + JsonStr(Address) +
    ',"auth":' + BoolToStr(FToken <> '', 'true', 'false') +
    ',"queue":{"total":' + IntToStr(Q + R + D + F + C) +
    ',"queued":' + IntToStr(Q) + ',"running":' + IntToStr(R) +
    ',"done":' + IntToStr(D) + ',"failed":' + IntToStr(F) +
    ',"cancelled":' + IntToStr(C) + '}' +
    ',"workers":{"total":' + IntToStr(FCore.SlotCount()) +
    ',"ready":' + IntToStr(FCore.PoolReadyCount()) +
    ',"connected":' + IntToStr(FCore.PoolConnectedCount()) +
    ',"busy":' + IntToStr(FCore.SlotBusyCount()) + '}' +
    ',"backend":' + JsonStr(FCore.Backend) +
    ',"requests":' + IntToStr(FRequestCount) + '}';
end;

procedure TZSDJobApiServer.HandleGetWait(AJobId: Integer; TimeoutSeconds: Integer;
  out Status: Integer; out RespBody: string);
var
  Snap: TZSDJobSnapshot;
  T0: QWord;
  Elapsed: UInt64;
  View: TZSDJobApiMetaView;
begin
  T0 := GetTickCount64;
  while True do
    begin
      if FCore.SnapshotJob(AJobId, Snap) then
        begin
          View := MetaView(AJobId);
          if IsTerminal(Snap.State) then
            begin
              Status := 200;
              RespBody := JobSnapshotToJson(Snap, True, View, True);
              Exit;
            end;
          if FStopping then
            begin
              Status := 503;
              RespBody := '{"ok":false,"error":"server stopping","id":' + JsonStr(JobApiId(AJobId)) + '}';
              Exit;
            end;
          if TimeoutSeconds > 0 then
            begin
              Elapsed := GetTickCount64 - T0;
              if Elapsed >= UInt64(TimeoutSeconds) * 1000 then
                begin
                  Status := 202;
                  RespBody := JobSnapshotToJson(Snap, False, View, True);
                  Exit;
                end;
            end;
        end
      else
        begin
          Status := 404;
          RespBody := '{"ok":false,"error":"job not found","id":' + JsonStr(JobApiId(AJobId)) + '}';
          Exit;
        end;
      Sleep(150);
    end;
end;

function TZSDJobApiServer.HandleCreateJob(const Body, Header: string; out Status: Integer;
  out RespBody: string): Boolean;
var
  Root, N, OptNode: TZSDMCPJson;
  Err, Prompt, Model, CbUrl, CbToken: string;
  Count, TimeoutSeconds, JobTimeoutSeconds, I: Integer;
  WaitMode, IncludeData: Boolean;
  Opts: TZSDGenOptions;
  Req: TZSDJobApiRequest;
  Snap: TZSDJobSnapshot;
  View: TZSDJobApiMetaView;
  JobId: Integer;
  K: Integer;
begin
  Result := False;
  Status := 400;
  RespBody := '';
  if not JsonParse(Body, Root, Err) then
    begin
      RespBody := '{"ok":false,"error":"invalid json: ' + JsonQuote(Err) + '"}';
      Exit;
    end;
  try
    if Root.Kind <> jkObject then
      begin
        RespBody := '{"ok":false,"error":"request body must be a JSON object"}';
        Exit;
      end;
    Prompt := Root.GetString('prompt', '');
    if Trim(Prompt) = '' then Prompt := Root.GetString('text', '');
    if Trim(Prompt) = '' then
      begin
        RespBody := '{"ok":false,"error":"prompt is required"}';
        Exit;
      end;
    Model := Root.GetString('model', 'auto');
    if Trim(Model) = '' then Model := 'auto';
    Opts := ZSDDefaultGenOptions(Prompt, Model);
    if Root.Has('negative_prompt') then Opts.NegativePrompt := TPascalString(Root.GetString('negative_prompt', ''));
    if Root.Has('negative') then Opts.NegativePrompt := TPascalString(Root.GetString('negative', ''));
    if Root.Has('width') then
      begin Opts.HasWidth := True; Opts.Width := Root.GetInt('width', 512); end;
    if Root.Has('height') then
      begin Opts.HasHeight := True; Opts.Height := Root.GetInt('height', 512); end;
    if Root.Has('steps') then
      begin Opts.HasSteps := True; Opts.Steps := Root.GetInt('steps', 2); end;
    if Root.Has('seed') then
      begin Opts.HasSeed := True; Opts.Seed := Root.GetInt('seed', -1); end;
    if Root.Has('cfg_scale') then
      begin
        OptNode := Root.Find('cfg_scale');
        if (OptNode <> nil) and (OptNode.Kind = jkNumber) then
          begin Opts.HasCfg := True; Opts.CfgScale := OptNode.NumVal; end;
      end;
    if Root.Has('cfg') then
      begin
        OptNode := Root.Find('cfg');
        if (OptNode <> nil) and (OptNode.Kind = jkNumber) then
          begin Opts.HasCfg := True; Opts.CfgScale := OptNode.NumVal; end;
      end;
    if Root.Has('sampler') then
      begin Opts.HasSampler := True; Opts.Sampler := TPascalString(Root.GetString('sampler', '')); end;
    if Root.Has('scheduler') then
      begin Opts.HasScheduler := True; Opts.Scheduler := TPascalString(Root.GetString('scheduler', '')); end;
    if Root.Has('clip_skip') then
      begin Opts.HasClipSkip := True; Opts.ClipSkip := Root.GetInt('clip_skip', 0); end;
    if Root.Has('strength') then
      begin
        OptNode := Root.Find('strength');
        if (OptNode <> nil) and (OptNode.Kind = jkNumber) then
          begin Opts.HasStrength := True; Opts.Strength := OptNode.NumVal; end;
      end;
    if Root.Has('flow_shift') then
      begin
        OptNode := Root.Find('flow_shift');
        if (OptNode <> nil) and (OptNode.Kind = jkNumber) then
          begin Opts.HasFlowShift := True; Opts.FlowShift := OptNode.NumVal; end;
      end;
    if Root.Has('vae_tiling') then
      begin Opts.HasVaeTiling := True; Opts.VaeTiling := Root.GetBool('vae_tiling', False); end;
    if Root.Has('init_image') then Opts.InitImage := TPascalString(Root.GetString('init_image', ''));
    if Root.Has('mask_image') then Opts.MaskImage := TPascalString(Root.GetString('mask_image', ''));
    if Root.Has('output_dir') then Opts.OutputDir := TPascalString(Root.GetString('output_dir', ''));
    if Root.Has('filename') then Opts.Filename := TPascalString(Root.GetString('filename', ''));
    OptNode := Root.Find('options');
    if (OptNode <> nil) and (OptNode.Kind = jkObject) then
      Opts.RawOptionsJSON := TPascalString(OptNode.AsJson);
    Count := 1;
    if Root.Has('n') then Count := Root.GetInt('n', 1)
    else if Root.Has('count') then Count := Root.GetInt('count', 1)
    else if Root.Has('batch_count') then Count := Root.GetInt('batch_count', 1);
    if (Count < 1) or (Count > C_ZSD_API_MAX_BATCH) then
      begin
        RespBody := '{"ok":false,"error":"n/count/batch_count must be 1..' + IntToStr(C_ZSD_API_MAX_BATCH) + '"}';
        Exit;
      end;
    if Root.Has('n') or Root.Has('count') or Root.Has('batch_count') then
      begin
        Opts.HasBatchCount := True;
        Opts.BatchCount := Count;
      end;
    CbUrl := Trim(Root.GetString('callback_url', ''));
    if CbUrl = '' then CbUrl := Trim(Root.GetString('webhook_url', ''));
    CbToken := Root.GetString('callback_token', '');
    if Root.Has('callback') then
      begin
        OptNode := Root.Find('callback');
        if (OptNode <> nil) and (OptNode.Kind = jkObject) then
          begin
            if CbUrl = '' then CbUrl := Trim(OptNode.GetString('url', ''));
            if CbToken = '' then CbToken := OptNode.GetString('token', '');
          end;
      end;
    if CbUrl <> '' then
      begin
        if (LowerCase(Copy(CbUrl, 1, 7)) <> 'http://') and (LowerCase(Copy(CbUrl, 1, 8)) <> 'https://') then
          begin
            RespBody := '{"ok":false,"error":"callback_url must start with http:// or https://"}';
            Exit;
          end;
      end;
    WaitMode := Root.GetBool('wait', False);
    if Root.Has('mode') then
      WaitMode := SameText(Root.GetString('mode', 'async'), 'wait');
    TimeoutSeconds := Root.GetInt('timeout_seconds', 0);
    if Root.Has('timeout') then TimeoutSeconds := Root.GetInt('timeout', TimeoutSeconds);
    if TimeoutSeconds < 0 then TimeoutSeconds := 0;
    JobTimeoutSeconds := Root.GetInt('job_timeout_seconds', 0);
    if JobTimeoutSeconds < 0 then JobTimeoutSeconds := 0;
    IncludeData := Root.GetBool('include_data', True);
    Req := TZSDJobApiRequest.Create(arkSubmit);
    try
      Req.Opts := Opts;
      Req.Title := Copy(StringReplace(Prompt, #13#10, ' ', [rfReplaceAll]), 1, 48);
      Req.CallbackUrl := CbUrl;
      Req.CallbackToken := CbToken;
      Req.JobTimeoutMs := UInt64(JobTimeoutSeconds) * 1000; // 0 => worker unlimited sentinel
      if not EnqueueAndWait(Req, 8000) then
        begin
          Status := 503;
          RespBody := '{"ok":false,"error":"main scheduler did not accept job in time"}';
          Exit;
        end;
      if (Req.ReqError <> '') or (Req.AssignedJobId <= 0) then
        begin
          Status := 500;
          RespBody := '{"ok":false,"error":' + JsonStr(Req.ReqError) + '}';
          Exit;
        end;
      JobId := Req.AssignedJobId;
      if WaitMode then
        begin
          HandleGetWait(JobId, TimeoutSeconds, Status, RespBody);
          Exit;
        end;
      if not FCore.SnapshotJob(JobId, Snap) then
        begin
          Status := 500;
          RespBody := '{"ok":false,"error":"job disappeared after submit"}';
          Exit;
        end;
      View := MetaView(JobId);
      Status := 202;
      RespBody := '{"ok":true,"accepted":true,"id":' + JsonStr(JobApiId(JobId)) +
        ',"job_id":' + IntToStr(JobId) +
        ',"status":' + JsonStr(StateToApi(Snap.State)) +
        ',"status_url":' + JsonStr('/v1/jobs/' + JobApiId(JobId)) +
        ',"poll_interval_ms":500' +
        ',"callback_registered":' + BoolToStr(CbUrl <> '', 'true', 'false') + '}';
      Result := True;
    finally
      Req.Free;
    end;
  finally
    Root.Free;
  end;
end;

function TZSDJobApiServer.HandleRequest(const Method, Target, Header, Body: string;
  out Status: Integer; out ContentType: string; out RespBody: string): Boolean;
var
  PathOnly, Query, Auth, TokenGot, Rest, IdPart: string;
  P, I: Integer;
  AuthOk: Boolean;
  JobId: Integer;
  Snap: TZSDJobSnapshot;
  View: TZSDJobApiMetaView;
  IncludeData: Boolean;
  Parts: TStringList;
  Req: TZSDJobApiRequest;
  TimeoutSeconds: Integer;
begin
  Result := True;
  Status := 200;
  ContentType := 'application/json';
  RespBody := '';
  PathOnly := Target;
  P := Pos('?', PathOnly);
  if P > 0 then
    begin
      Query := Copy(PathOnly, P + 1, MaxInt);
      PathOnly := Copy(PathOnly, 1, P - 1);
    end
  else
    Query := '';
  if PathOnly = '' then PathOnly := '/';
  while (Length(PathOnly) > 1) and (PathOnly[Length(PathOnly)] = '/') do
    Delete(PathOnly, Length(PathOnly), 1);

  if Method = 'OPTIONS' then
    begin
      Status := 204;
      ContentType := 'text/plain';
      Exit;
    end;

  if (Method = 'GET') and ((PathOnly = '/health') or (PathOnly = '/v1/health')) then
    begin
      RespBody := HealthJson;
      Exit;
    end;

  if (PathOnly = '/v1/shutdown') and (Method = 'POST') then
    begin
      if not FAllowShutdown then
        begin
          Status := 403;
          RespBody := '{"ok":false,"error":"shutdown is disabled; start with --api-only or --api-allow-shutdown"}';
          Exit;
        end;
      if FPendingShutdown then
        begin
          FPendingShutdown := False;
          FShutdownRequested := True;
        end;
      FShutdownReplyPending := True;
      Status := 202;
      RespBody := '{"ok":true,"shutting_down":true}';
      Exit;
    end;

  if Pos('/v1/', PathOnly) = 1 then
    begin
      if FToken <> '' then
        begin
          Auth := HeaderValue(Header, 'Authorization');
          TokenGot := HeaderValue(Header, 'X-API-Key');
          AuthOk := False;
          if (Length(Auth) > 7) and (LowerCase(Copy(Auth, 1, 7)) = 'bearer ') and
             (Trim(Copy(Auth, 8, MaxInt)) = FToken) then AuthOk := True;
          if TokenGot = FToken then AuthOk := True;
          if not AuthOk then
            begin
              Status := 401;
              RespBody := '{"ok":false,"error":"unauthorized"}';
              Exit;
            end;
        end;
    end;

  if (Method = 'POST') and ((PathOnly = '/v1/jobs') or (PathOnly = '/v1/images/generations')) then
    begin
      HandleCreateJob(Body, Header, Status, RespBody);
      Exit;
    end;

  if (Method = 'GET') and ((PathOnly = '/v1/jobs') or (PathOnly = '/v1/jobs/list')) then
    begin
      // Lightweight recent job listing (no base64 data).
      Parts := TStringList.Create;
      try
        for I := 0 to FCore.JobCount - 1 do
          begin
            if FCore.SnapshotJob(FCore.Job(I).Id, Snap) then
              Parts.Add(JobSnapshotToJson(Snap, False, MetaView(Snap.Id), True));
          end;
        RespBody := '{"ok":true,"count":' + IntToStr(Parts.Count) + ',"jobs":[' +
          StringReplace(Trim(Parts.Text), #13#10, ',', [rfReplaceAll]) + ']}';
        // TStringList.Text ends with newline; trim above avoids a trailing comma.
      finally
        Parts.Free;
      end;
      Exit;
    end;

  if Pos('/v1/jobs/', PathOnly) = 1 then
    begin
      Rest := Copy(PathOnly, Length('/v1/jobs/') + 1, MaxInt);
      // rest forms: {id} | {id}/wait | {id}/cancel | {id}/images/{idx}
      P := Pos('/', Rest);
      if P > 0 then
        begin
          IdPart := Copy(Rest, 1, P - 1);
          Delete(Rest, 1, P);
        end
      else
        begin
          IdPart := Rest;
          Rest := '';
        end;
      if not ParseJobId(IdPart, JobId) then
        begin
          Status := 400;
          RespBody := '{"ok":false,"error":"invalid job id"}';
          Exit;
        end;
      if (Method = 'GET') and (Rest = '') then
        begin
          if not FCore.SnapshotJob(JobId, Snap) then
            begin
              Status := 404;
              RespBody := '{"ok":false,"error":"job not found","id":' + JsonStr(JobApiId(JobId)) + '}';
              Exit;
            end;
          IncludeData := QueryParam(Query, 'include_data', '0') = '1';
          RespBody := JobSnapshotToJson(Snap, IncludeData, MetaView(JobId), True);
          Exit;
        end;
      if (Method = 'GET') and (Rest = 'wait') then
        begin
          TimeoutSeconds := StrToIntDef(QueryParam(Query, 'timeout_seconds', '0'), 0);
          if TimeoutSeconds < 0 then TimeoutSeconds := 0;
          HandleGetWait(JobId, TimeoutSeconds, Status, RespBody);
          Exit;
        end;
      if (Method = 'POST') and (Rest = 'cancel') then
        begin
          Req := TZSDJobApiRequest.Create(arkCancel);
          try
            Req.CancelJobId := JobId;
            if not EnqueueAndWait(Req, 5000) then
              begin
                Status := 503;
                RespBody := '{"ok":false,"error":"cancel request timed out"}';
                Exit;
              end;
            if not Req.CancelFound then
              begin
                Status := 404;
                RespBody := '{"ok":false,"error":"job not found"}';
                Exit;
              end;
            if not Req.CancelCancelled then
              begin
                Status := 409;
                RespBody := '{"ok":false,"error":"job is already running or finished"}';
                Exit;
              end;
            FCore.SnapshotJob(JobId, Snap);
            RespBody := '{"ok":true,"cancelled":true,"job":' +
              JobSnapshotToJson(Snap, False, MetaView(JobId), False) + '}';
            Status := 200;
            Exit;
          finally
            Req.Free;
          end;
        end;
      if (Method = 'GET') and (Pos('images/', Rest) = 1) then
        begin
          I := StrToIntDef(Copy(Rest, Length('images/') + 1, MaxInt), -1);
          if not FCore.SnapshotJob(JobId, Snap) then
            begin
              Status := 404;
              RespBody := '{"ok":false,"error":"job not found"}';
              Exit;
            end;
          if (I < 0) or (I >= Length(Snap.Images)) then
            begin
              Status := 404;
              RespBody := '{"ok":false,"error":"image index out of range"}';
              Exit;
            end;
          if not ReadFileBytes(Snap.Images[I].Path_, RespBody) then
            begin
              Status := 404;
              RespBody := '{"ok":false,"error":"image file missing"}';
              Exit;
            end;
          ContentType := MimeOfImage(Snap.Images[I].Path_);
          Status := 200;
          Exit;
        end;
    end;

  Status := 404;
  RespBody := '{"ok":false,"error":"unknown path","path":' + JsonStr(PathOnly) + '}';
end;

procedure TZSDJobApiServer.HandleClient(ASock: Integer);
var
  Data, Header, Body, RespBody, Line, LineEndS: string;
  Buf: array[0..8191] of Char;
  N, HeaderEnd, ContentLen, I, Status, Guard: Integer;
  Method, Target, ContentType: string;
begin
  Inc(FRequestCount);
  Data := '';
  HeaderEnd := 0;
  Guard := 0;
  while (HeaderEnd <= 0) and (Length(Data) < 65536) and (Guard < 200) do
    begin
      if SocketReadable(ASock, 5000) <= 0 then Break;
      N := fpRecv(ASock, @Buf[0], SizeOf(Buf), 0);
      if N <= 0 then Break;
      SetLength(Line, N);
      Move(Buf[0], Line[1], N);
      Data := Data + Line;
      HeaderEnd := Pos(#13#10#13#10, Data);
      Inc(Guard);
    end;
  if HeaderEnd <= 0 then
    begin
      SendHttpResponse(ASock, 400, 'application/json', '{"ok":false,"error":"bad request"}');
      Exit;
    end;
  Header := Copy(Data, 1, HeaderEnd - 1);
  Body := Copy(Data, HeaderEnd + 4, MaxInt);
  LineEndS := Header;
  I := Pos(#13#10, LineEndS);
  if I > 0 then LineEndS := Copy(LineEndS, 1, I - 1);
  I := Pos(' ', LineEndS);
  Method := Copy(LineEndS, 1, I - 1);
  if I > 0 then
    begin
      Target := Copy(LineEndS, I + 1, MaxInt);
      I := Pos(' ', Target);
      if I > 0 then Target := Copy(Target, 1, I - 1);
    end
  else Target := '';
  ContentLen := StrToIntDef(HeaderValue(Header, 'Content-Length'), 0);
  if ContentLen > C_ZSD_API_MAX_BODY then
    begin
      SendHttpResponse(ASock, 413, 'application/json', '{"ok":false,"error":"request body too large"}');
      Exit;
    end;
  Guard := 0;
  while (Length(Body) < ContentLen) and (Guard < 600) do
    begin
      if SocketReadable(ASock, 5000) <= 0 then Break;
      N := fpRecv(ASock, @Buf[0], SizeOf(Buf), 0);
      if N <= 0 then Break;
      SetLength(Line, N);
      Move(Buf[0], Line[1], N);
      Body := Body + Line;
      Inc(Guard);
    end;
  if Length(Body) > ContentLen then Body := Copy(Body, 1, ContentLen);
  try
    HandleRequest(Method, Target, Header, Body, Status, ContentType, RespBody);
  except
    on E: Exception do
      begin
        Status := 500;
        ContentType := 'application/json';
        RespBody := '{"ok":false,"error":' + JsonQuote(E.ClassName + ': ' + E.Message) + '}';
      end;
  end;
  SendHttpResponse(ASock, Status, ContentType, RespBody);
  if FShutdownReplyPending then
    begin
      FShutdownReplyPending := False;
      FPendingShutdown := True;
    end;
end;

end.