unit zSDCPP.MCP;

{ ============================================================================
  zSDCPP.MCP - native Model Context Protocol (MCP) gateway for the zSDCPP-LF
  Pascal tool family (stable-diffusion.cpp through LingoFuse).

  Exposes the image generation tool as a standard MCP JSON-RPC 2.0 server:
    * initialize / ping / tools/list / tools/call / resources/list / prompts/list
    * stdio transport (one JSON-RPC line per message)
    * Streamable HTTP transport (POST /mcp, GET /health, OPTIONS, Bearer token)
    * six tools: zsd_status, zsd_info, zsd_list_models, zsd_generate,
      zsd_img2img, zsd_download_model

  Tool calls go through TZSDClient over LingoFuse only. Model downloads run
  the bundled download_models.py as a zShell child process (TShellRunner).
  The lightweight JSON tree/parser/serializer and HTTP listener follow the
  MIT-licensed zShell MCP gateway (same author) and are kept ASCII-only.
  ============================================================================ }
{$IFDEF FPC}
  {$MODE DELPHI}{$H+}
{$ENDIF FPC}

interface

uses
  SysUtils, Classes, SyncObjs, Sockets,
  Z.Core, Z.PascalStrings, Z.ShellRunner,
  zSDCPP.Types, zSDCPP.Client;

const
  C_ZSD_MCP_PROTOCOL_DEFAULT = '2025-06-18';
  C_ZSD_MCP_SERVER_DEFAULT = 'zsd-mcp';
  C_ZSD_MCP_VERSION = '1.0.0';
  C_ZSD_MCP_HTTP_PATH = '/mcp';

type
  TZSDMCPJsonKind = (jkNull, jkBool, jkNumber, jkString, jkArray, jkObject);

  TZSDMCPJson = class
  public
    Kind: TZSDMCPJsonKind;
    BoolVal: Boolean;
    NumVal: Double;
    StrVal: string;
    Keys: TStringList;
    Values: TList;
    constructor Create(AKind: TZSDMCPJsonKind);
    destructor Destroy; override;
    function AddArrayItem(AKind: TZSDMCPJsonKind): TZSDMCPJson;
    function AddObjectItem(const AKey: string; AKind: TZSDMCPJsonKind): TZSDMCPJson;
    function Find(const AKey: string): TZSDMCPJson;
    function Has(const AKey: string): Boolean;
    function GetString(const AKey, ADefault: string): string;
    function GetInt(const AKey: string; ADefault: Int64): Int64;
    function GetBool(const AKey: string; ADefault: Boolean): Boolean;
    function AsJson: string;
  end;

function JsonParse(const S: string; out Root: TZSDMCPJson; out Err: string): Boolean;
function JsonQuote(const S: string): string;
function JsonObj: TZSDMCPJson;
function JsonArr: TZSDMCPJson;
function JsonStrVal(const S: string): TZSDMCPJson;
function JsonIntVal(const N: Int64): TZSDMCPJson;
function JsonBoolVal(const B: Boolean): TZSDMCPJson;
function JsonNullVal: TZSDMCPJson;
function JoinUrlPath(const BaseUrl, RelPath: string): string;
function ParseHostPort(const Addr: string; out Host: string; out Port: Integer): Boolean;

type
  // MCP server core: stateless JSON-RPC dispatcher over a LingoFuse client.
  TZSDMCPCore = class
  private
    FClient: TZSDClient;
    FServerName: string;
    FModelsRoot: string;
    FBaseDir: string;
    FPythonExe: string;
    FToolCallCount: Int64;
    FLastError: string;
    FDLocker: TCriticalSection;
    FDownloadLog: TStringList;
    function MakeError(const AIdJson: string; ACode: Integer; const AMsg: string): string;
    function MakeResult(const AIdJson: string; AResult: TZSDMCPJson): string;
    function ResultEnvelope(const AText: string; AIsError: Boolean): string;
    function ToolDefinitions: TZSDMCPJson;
    function ServiceCall(const Api: string; Request: TZSDMCPJson; TimeoutMs: Integer;
      out AText: string; out AIsError: Boolean): Boolean;
    procedure AddArgString(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
    procedure AddArgInt(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
    procedure AddArgNumber(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
    procedure AddArgBool(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
    procedure AddArgRaw(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
    procedure BuildGenArgs(Args, Req: TZSDMCPJson; AAllowImage: Boolean);
    function ParseTimeoutMs(Args: TZSDMCPJson): Integer;
    function ToolStatus(Args: TZSDMCPJson; out AText: string; out AIsError: Boolean): Boolean;
    function ToolInfo(Args: TZSDMCPJson; out AText: string; out AIsError: Boolean): Boolean;
    function ToolListModels(Args: TZSDMCPJson; out AText: string; out AIsError: Boolean): Boolean;
    function ToolGenerate(Args: TZSDMCPJson; out AText: string; out AIsError: Boolean): Boolean;
    function ToolImg2Img(Args: TZSDMCPJson; out AText: string; out AIsError: Boolean): Boolean;
    function ToolDownloadModel(Args: TZSDMCPJson; out AText: string; out AIsError: Boolean): Boolean;
    procedure DoDownloadLine(Sender: TShellRunner; const Line: TPascalString; const IsError: Boolean);
    function ExecuteTool(const AName: string; Args: TZSDMCPJson; out AText: string;
      out AIsError: Boolean): Boolean;
  public
    constructor Create(AClient: TZSDClient; const AServerName, AModelsRoot,
      ABaseDir, APythonExe: string);
    destructor Destroy; override;
    function HandleJson(const AReqText: string; out ARespText: string): Boolean;
    function HandleHttp(const ABody, AAuthHeader: string; out AHttpStatus: Integer;
      out ARespBody: string): Boolean;
    property Client: TZSDClient read FClient;
    property ServerName: string read FServerName;
    property ModelsRoot: string read FModelsRoot;
    property ToolCallCount: Int64 read FToolCallCount;
    property LastError: string read FLastError;
  end;

  // Lightweight Streamable HTTP listener (one request per connection, JSON reply).
  TZSDMCPHttpServer = class
  private
    FCore: TZSDMCPCore;
    FBindHost: string;
    FPort: Integer;
    FPath: string;
    FToken: string;
    FListenSocket: Integer;
    FThread: TObject;
    FStarted: Boolean;
    FStopping: Boolean;
    FLastError: string;
    FRequestCount: Int64;
    procedure HandleClient(ASock: Integer);
  public
    constructor Create(ACore: TZSDMCPCore; const ABindAddr: string;
      const APath: string = C_ZSD_MCP_HTTP_PATH; const AToken: string = '');
    destructor Destroy; override;
    function Start: Boolean;
    procedure Stop;
    property Started: Boolean read FStarted;
    property BindHost: string read FBindHost;
    property Port: Integer read FPort;
    property Path: string read FPath;
    property Token: string read FToken;
    property LastError: string read FLastError;
    property RequestCount: Int64 read FRequestCount;
  end;

implementation

uses
  Math
  {$IFDEF MSWINDOWS}, WinSock2{$ENDIF}
  {$IFDEF UNIX}, BaseUnix, UnixType{$ENDIF};

const
  C_MCP_MAX_BODY = 8 * 1024 * 1024;
  C_MCP_MAX_TEXT = 200000;

// ---------------------------------------------------------------------------
// UTF-8 <-> TPascalString helpers (wire bytes never lose encoding)
// ---------------------------------------------------------------------------

function Utf8StringToPascal(const S: string): TPascalString;
var
  B: TBytes;
begin
  Result := '';
  SetLength(B, Length(S));
  if Length(S) > 0 then
    Move(S[1], B[0], Length(S));
  Result.UTF8 := B;
end;

function PascalToUtf8String(const P: TPascalString): string;
var
  B: TBytes;
begin
  B := P.Bytes;
  SetLength(Result, Length(B));
  if Length(B) > 0 then
    Move(B[0], Result[1], Length(B));
end;

function McpJsonEscape(const S: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
    begin
      C := S[I];
      case C of
        '"': Result := Result + '\"';
        '\': Result := Result + '\\';
        #8: Result := Result + '\b';
        #9: Result := Result + '\t';
        #10: Result := Result + '\n';
        #12: Result := Result + '\f';
        #13: Result := Result + '\r';
      else
        if Ord(C) < 32 then
          Result := Result + '\u' + IntToHex(Ord(C), 4)
        else
          Result := Result + C;
      end;
    end;
end;

function McpSocketReadable(ASock: Integer; ATimeout: Integer): Integer;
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
  if ATimeout >= 0 then
    P := @TV
  else
    P := nil;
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
  if ATimeout >= 0 then
    P := @TV
  else
    P := nil;
  Result := fpSelect(0, @FDSet, nil, nil, P);
end;
{$ENDIF}

// ---------------------------------------------------------------------------
// JSON tree
// ---------------------------------------------------------------------------

constructor TZSDMCPJson.Create(AKind: TZSDMCPJsonKind);
begin
  inherited Create;
  Kind := AKind;
  BoolVal := False;
  NumVal := 0;
  StrVal := '';
  Keys := nil;
  Values := nil;
  if AKind = jkObject then
    begin
      Keys := TStringList.Create;
      Values := TList.Create;
    end
  else if AKind = jkArray then
    Values := TList.Create;
end;

destructor TZSDMCPJson.Destroy;
var
  I: Integer;
begin
  if Values <> nil then
    begin
      for I := 0 to Values.Count - 1 do
        TZSDMCPJson(Values[I]).Free;
      FreeAndNil(Values);
    end;
  FreeAndNil(Keys);
  inherited Destroy;
end;

function TZSDMCPJson.AddArrayItem(AKind: TZSDMCPJsonKind): TZSDMCPJson;
begin
  Result := TZSDMCPJson.Create(AKind);
  Values.Add(Result);
end;

function TZSDMCPJson.AddObjectItem(const AKey: string; AKind: TZSDMCPJsonKind): TZSDMCPJson;
begin
  Result := TZSDMCPJson.Create(AKind);
  Keys.Add(AKey);
  Values.Add(Result);
end;

function TZSDMCPJson.Find(const AKey: string): TZSDMCPJson;
var
  I: Integer;
begin
  Result := nil;
  if (Kind <> jkObject) or (Keys = nil) then
    Exit;
  for I := 0 to Keys.Count - 1 do
    if Keys[I] = AKey then
      Exit(TZSDMCPJson(Values[I]));
end;

function TZSDMCPJson.Has(const AKey: string): Boolean;
begin
  Result := Find(AKey) <> nil;
end;

function TZSDMCPJson.GetString(const AKey, ADefault: string): string;
var
  N: TZSDMCPJson;
begin
  N := Find(AKey);
  if (N <> nil) and (N.Kind = jkString) then
    Result := N.StrVal
  else
    Result := ADefault;
end;

function TZSDMCPJson.GetInt(const AKey: string; ADefault: Int64): Int64;
var
  N: TZSDMCPJson;
begin
  N := Find(AKey);
  if (N <> nil) and (N.Kind = jkNumber) then
    Result := Trunc(N.NumVal)
  else
    Result := ADefault;
end;

function TZSDMCPJson.GetBool(const AKey: string; ADefault: Boolean): Boolean;
var
  N: TZSDMCPJson;
begin
  N := Find(AKey);
  if (N <> nil) and (N.Kind = jkBool) then
    Result := N.BoolVal
  else
    Result := ADefault;
end;

function JsonQuote(const S: string): string;
begin
  Result := '"' + McpJsonEscape(S) + '"';
end;

function FloatToJsonStr(V: Double): string;
var
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  FS.ThousandSeparator := #0;
  if Abs(V - Round(V)) < 1e-9 then
    Result := IntToStr(Round(V))
  else
    Result := FloatToStr(V, FS);
end;

function TZSDMCPJson.AsJson: string;
var
  I: Integer;
begin
  case Kind of
    jkNull: Result := 'null';
    jkBool: if BoolVal then Result := 'true' else Result := 'false';
    jkNumber: Result := FloatToJsonStr(NumVal);
    jkString: Result := JsonQuote(StrVal);
    jkArray:
      begin
        Result := '[';
        for I := 0 to Values.Count - 1 do
          begin
            if I > 0 then Result := Result + ',';
            Result := Result + TZSDMCPJson(Values[I]).AsJson;
          end;
        Result := Result + ']';
      end;
    jkObject:
      begin
        Result := '{';
        for I := 0 to Keys.Count - 1 do
          begin
            if I > 0 then Result := Result + ',';
            Result := Result + JsonQuote(Keys[I]) + ':' + TZSDMCPJson(Values[I]).AsJson;
          end;
        Result := Result + '}';
      end;
  end;
end;

function JsonObj: TZSDMCPJson;
begin
  Result := TZSDMCPJson.Create(jkObject);
end;

function JsonArr: TZSDMCPJson;
begin
  Result := TZSDMCPJson.Create(jkArray);
end;

function JsonStrVal(const S: string): TZSDMCPJson;
begin
  Result := TZSDMCPJson.Create(jkString);
  Result.StrVal := S;
end;

function JsonIntVal(const N: Int64): TZSDMCPJson;
begin
  Result := TZSDMCPJson.Create(jkNumber);
  Result.NumVal := N;
end;

function JsonBoolVal(const B: Boolean): TZSDMCPJson;
begin
  Result := TZSDMCPJson.Create(jkBool);
  Result.BoolVal := B;
end;

function JsonNullVal: TZSDMCPJson;
begin
  Result := TZSDMCPJson.Create(jkNull);
end;

type
  TJsonParser = class
  private
    S: string;
    P: Integer;
    Len: Integer;
    procedure SkipWs;
    function ParseValue(out Node: TZSDMCPJson; out Err: string): Boolean;
    function ParseString(out V: string; out Err: string): Boolean;
    function ParseNumber(out V: Double; out Err: string): Boolean;
    function ParseArray(out Node: TZSDMCPJson; out Err: string): Boolean;
    function ParseObject(out Node: TZSDMCPJson; out Err: string): Boolean;
    function ParseHex4(out Code: Cardinal): Boolean;
    procedure AppendUtf8(var Dst: string; Code: Cardinal);
  public
    function Parse(const Text: string; out Root: TZSDMCPJson; out Err: string): Boolean;
  end;

procedure TJsonParser.SkipWs;
begin
  while (P <= Len) and (S[P] in [' ', #9, #10, #13]) do
    Inc(P);
end;

procedure TJsonParser.AppendUtf8(var Dst: string; Code: Cardinal);
begin
  if Code <= $7F then
    Dst := Dst + Chr(Code)
  else if Code <= $7FF then
    Dst := Dst + Chr($C0 or (Code shr 6)) + Chr($80 or (Code and $3F))
  else if Code <= $FFFF then
    Dst := Dst + Chr($E0 or (Code shr 12)) + Chr($80 or ((Code shr 6) and $3F)) +
      Chr($80 or (Code and $3F))
  else
    Dst := Dst + Chr($F0 or (Code shr 18)) + Chr($80 or ((Code shr 12) and $3F)) +
      Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F));
end;

function TJsonParser.ParseHex4(out Code: Cardinal): Boolean;
var
  I: Integer;
  Ch: Char;
  V: Integer;
begin
  Code := 0;
  Result := False;
  if P + 3 > Len then
    Exit;
  for I := 0 to 3 do
    begin
      Ch := S[P + I];
      case Ch of
        '0'..'9': V := Ord(Ch) - Ord('0');
        'a'..'f': V := Ord(Ch) - Ord('a') + 10;
        'A'..'F': V := Ord(Ch) - Ord('A') + 10;
      else
        Exit;
      end;
      Code := (Code shl 4) or Cardinal(V);
    end;
  Inc(P, 4);
  Result := True;
end;

function TJsonParser.ParseString(out V: string; out Err: string): Boolean;
var
  Ch: Char;
  Code, Low: Cardinal;
begin
  V := '';
  Err := '';
  Result := False;
  if (P > Len) or (S[P] <> '"') then
    begin
      Err := 'expected string';
      Exit;
    end;
  Inc(P);
  while P <= Len do
    begin
      Ch := S[P];
      if Ch = '"' then
        begin
          Inc(P);
          Exit(True);
        end;
      if Ch = '\' then
        begin
          Inc(P);
          if P > Len then
            begin
              Err := 'unterminated escape';
              Exit;
            end;
          Ch := S[P];
          Inc(P);
          case Ch of
            '"': V := V + '"';
            '\': V := V + '\';
            '/': V := V + '/';
            'b': V := V + #8;
            'f': V := V + #12;
            'n': V := V + #10;
            'r': V := V + #13;
            't': V := V + #9;
            'u':
              begin
                if not ParseHex4(Code) then
                  begin
                    Err := 'bad unicode escape';
                    Exit;
                  end;
                if (Code >= $D800) and (Code <= $DBFF) and (P + 1 <= Len) and
                  (S[P] = '\') and (S[P + 1] = 'u') then
                  begin
                    Inc(P, 2);
                    if not ParseHex4(Low) then
                      begin
                        Err := 'bad surrogate escape';
                        Exit;
                      end;
                    Code := $10000 + ((Code - $D800) shl 10) + (Low - $DC00);
                  end;
                AppendUtf8(V, Code);
              end;
          else
            begin
              Err := 'bad escape';
              Exit;
            end;
          end;
        end
      else
        begin
          V := V + Ch;
          Inc(P);
        end;
    end;
  Err := 'unterminated string';
end;

function TJsonParser.ParseNumber(out V: Double; out Err: string): Boolean;
var
  StartP: Integer;
  Txt: string;
  FS: TFormatSettings;
begin
  StartP := P;
  while (P <= Len) and (S[P] in ['-', '+', '0'..'9', '.', 'e', 'E']) do
    Inc(P);
  Txt := Copy(S, StartP, P - StartP);
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  FS.ThousandSeparator := #0;
  Result := TryStrToFloat(Txt, V, FS);
  if not Result then
    Err := 'bad number: ' + Txt
  else
    Err := '';
end;

function TJsonParser.ParseArray(out Node: TZSDMCPJson; out Err: string): Boolean;
var
  Item: TZSDMCPJson;
begin
  Node := nil;
  Result := False;
  Inc(P);
  SkipWs;
  if (P <= Len) and (S[P] = ']') then
    begin
      Inc(P);
      Node := JsonArr;
      Exit(True);
    end;
  while True do
    begin
      SkipWs;
      if not ParseValue(Item, Err) then
        Exit;
      if Node = nil then
        Node := JsonArr;
      Node.Values.Add(Item);
      SkipWs;
      if P > Len then
        begin
          Err := 'unterminated array';
          Exit;
        end;
      if S[P] = ',' then
        Inc(P)
      else if S[P] = ']' then
        begin
          Inc(P);
          Exit(True);
        end
      else
        begin
          Err := 'expected , or ]';
          Exit;
        end;
    end;
end;

function TJsonParser.ParseObject(out Node: TZSDMCPJson; out Err: string): Boolean;
var
  Key: string;
  Item: TZSDMCPJson;
begin
  Node := nil;
  Result := False;
  Inc(P);
  SkipWs;
  if (P <= Len) and (S[P] = '}') then
    begin
      Inc(P);
      Node := JsonObj;
      Exit(True);
    end;
  while True do
    begin
      SkipWs;
      if not ParseString(Key, Err) then
        Exit;
      SkipWs;
      if (P > Len) or (S[P] <> ':') then
        begin
          Err := 'expected :';
          Exit;
        end;
      Inc(P);
      SkipWs;
      if not ParseValue(Item, Err) then
        Exit;
      if Node = nil then
        Node := JsonObj;
      Node.Keys.Add(Key);
      Node.Values.Add(Item);
      SkipWs;
      if P > Len then
        begin
          Err := 'unterminated object';
          Exit;
        end;
      if S[P] = ',' then
        Inc(P)
      else if S[P] = '}' then
        begin
          Inc(P);
          Exit(True);
        end
      else
        begin
          Err := 'expected , or }';
          Exit;
        end;
    end;
end;

function TJsonParser.ParseValue(out Node: TZSDMCPJson; out Err: string): Boolean;
var
  V: Double;
begin
  Node := nil;
  Err := '';
  SkipWs;
  if P > Len then
    begin
      Err := 'unexpected end of JSON';
      Exit(False);
    end;
  case S[P] of
    '{': Result := ParseObject(Node, Err);
    '[': Result := ParseArray(Node, Err);
    '"':
      begin
        Node := TZSDMCPJson.Create(jkString);
        if not ParseString(Node.StrVal, Err) then
          begin
            FreeAndNil(Node);
            Exit(False);
          end;
        Result := True;
      end;
    't':
      begin
        if Copy(S, P, 4) = 'true' then
          begin
            Inc(P, 4);
            Node := TZSDMCPJson.Create(jkBool);
            Node.BoolVal := True;
            Result := True;
          end
        else
          begin
            Err := 'bad literal';
            Result := False;
          end;
      end;
    'f':
      begin
        if Copy(S, P, 5) = 'false' then
          begin
            Inc(P, 5);
            Node := TZSDMCPJson.Create(jkBool);
            Node.BoolVal := False;
            Result := True;
          end
        else
          begin
            Err := 'bad literal';
            Result := False;
          end;
      end;
    'n':
      begin
        if Copy(S, P, 4) = 'null' then
          begin
            Inc(P, 4);
            Node := TZSDMCPJson.Create(jkNull);
            Result := True;
          end
        else
          begin
            Err := 'bad literal';
            Result := False;
          end;
      end;
    '-', '0'..'9':
      begin
        if not ParseNumber(V, Err) then
          Exit(False);
        Node := TZSDMCPJson.Create(jkNumber);
        Node.NumVal := V;
        Result := True;
      end;
  else
    Err := 'unexpected character: ' + S[P];
    Result := False;
  end;
end;

function TJsonParser.Parse(const Text: string; out Root: TZSDMCPJson; out Err: string): Boolean;
begin
  S := Text;
  P := 1;
  Len := Length(S);
  Root := nil;
  Result := ParseValue(Root, Err);
  if not Result then
    begin
      FreeAndNil(Root);
      Exit;
    end;
  SkipWs;
  if P <= Len then
    begin
      Err := 'trailing characters';
      FreeAndNil(Root);
      Exit(False);
    end;
end;

function JsonParse(const S: string; out Root: TZSDMCPJson; out Err: string): Boolean;
var
  Parser: TJsonParser;
begin
  Parser := TJsonParser.Create;
  try
    Result := Parser.Parse(S, Root, Err);
  finally
    Parser.Free;
  end;
end;

// ---------------------------------------------------------------------------
// Small net helpers
// ---------------------------------------------------------------------------

function ParseHostPort(const Addr: string; out Host: string; out Port: Integer): Boolean;
var
  Txt: string;
  Q: Integer;
begin
  Result := False;
  Host := '';
  Port := 0;
  Txt := Trim(Addr);
  Q := LastDelimiter(':', Txt);
  if Q <= 1 then
    Exit;
  Host := Copy(Txt, 1, Q - 1);
  if (Host <> '') and (Host[1] = '[') and (Host[Length(Host)] = ']') then
    Host := Copy(Host, 2, Length(Host) - 2);
  Port := StrToIntDef(Copy(Txt, Q + 1, MaxInt), 0);
  Result := (Host <> '') and (Port > 0) and (Port <= 65535);
end;

function JoinUrlPath(const BaseUrl, RelPath: string): string;
var
  B, R: string;
begin
  B := Trim(BaseUrl);
  R := RelPath;
  while (B <> '') and (B[Length(B)] = '/') do
    Delete(B, Length(B), 1);
  while (R <> '') and (R[1] = '/') do
    Delete(R, 1, 1);
  if R = '' then
    Result := B
  else
    Result := B + '/' + R;
end;

function BaseNameSlash(const P: string): string;
var
  I: Integer;
begin
  Result := P;
  for I := 1 to Length(Result) do
    if Result[I] = '\' then
      Result[I] := '/';
  I := LastDelimiter('/', Result);
  Result := Copy(Result, I + 1, MaxInt);
end;

function TruncateText(const S: string; MaxLen: Integer): string;
begin
  if Length(S) <= MaxLen then
    Result := S
  else
    Result := Copy(S, 1, MaxLen) + '... [truncated ' + IntToStr(Length(S) - MaxLen) + ' chars]';
end;

// ---------------------------------------------------------------------------
// Core MCP handler
// ---------------------------------------------------------------------------

constructor TZSDMCPCore.Create(AClient: TZSDClient; const AServerName, AModelsRoot,
  ABaseDir, APythonExe: string);
begin
  inherited Create;
  FClient := AClient;
  if Trim(AServerName) = '' then
    FServerName := C_ZSD_MCP_SERVER_DEFAULT
  else
    FServerName := Trim(AServerName);
  FModelsRoot := Trim(AModelsRoot);
  FBaseDir := Trim(ABaseDir);
  if FBaseDir = '' then
    FBaseDir := ExtractFilePath(ParamStr(0));
  FPythonExe := Trim(APythonExe);
  if FPythonExe = '' then
    FPythonExe := 'python';
  FToolCallCount := 0;
  FLastError := '';
  FDLocker := TCriticalSection.Create;
  FDownloadLog := TStringList.Create;
end;

destructor TZSDMCPCore.Destroy;
begin
  FreeAndNil(FDownloadLog);
  FreeAndNil(FDLocker);
  inherited Destroy;
end;

function TZSDMCPCore.MakeError(const AIdJson: string; ACode: Integer; const AMsg: string): string;
var
  O, E: TZSDMCPJson;
begin
  O := JsonObj;
  try
    O.AddObjectItem('error', jkObject);
    E := O.Find('error');
    E.AddObjectItem('code', jkNumber).NumVal := ACode;
    E.AddObjectItem('message', jkString).StrVal := AMsg;
    Result := '{"jsonrpc":"2.0","id":' + AIdJson + ',"error":' + E.AsJson + '}';
  finally
    O.Free;
  end;
end;

function TZSDMCPCore.MakeResult(const AIdJson: string; AResult: TZSDMCPJson): string;
begin
  Result := '{"jsonrpc":"2.0","id":' + AIdJson + ',"result":' + AResult.AsJson + '}';
end;

function TZSDMCPCore.ResultEnvelope(const AText: string; AIsError: Boolean): string;
var
  O, R, C, Item: TZSDMCPJson;
begin
  O := JsonObj;
  try
    R := O.AddObjectItem('result', jkObject);
    C := R.AddObjectItem('content', jkArray);
    Item := C.AddArrayItem(jkObject);
    Item.AddObjectItem('type', jkString).StrVal := 'text';
    Item.AddObjectItem('text', jkString).StrVal := AText;
    R.AddObjectItem('isError', jkBool).BoolVal := AIsError;
    Result := R.AsJson;
  finally
    O.Free;
  end;
end;

function TZSDMCPCore.ServiceCall(const Api: string; Request: TZSDMCPJson;
  TimeoutMs: Integer; out AText: string; out AIsError: Boolean): Boolean;
var
  ReqText, RespText, Err, Msg: string;
  ReqPsi, Raw: TPascalString;
  Root, OkNode: TZSDMCPJson;
begin
  AText := '';
  AIsError := True;
  Result := False;
  if Request = nil then
    ReqText := ''
  else
    ReqText := Request.AsJson;
  ReqPsi := Utf8StringToPascal(ReqText);
  Raw := FClient.CallRawText(Api, ReqPsi, TimeoutMs);
  RespText := PascalToUtf8String(Raw);
  if Trim(RespText) = '' then
    begin
      Msg := 'transport error: ' + FClient.LastError.Text;
      AText := '{"ok":false,"error":{"code":"transport_error","message":' +
        JsonQuote(Msg) + '}}';
      FLastError := Msg;
      Exit;
    end;
  Root := nil;
  if (not JsonParse(RespText, Root, Err)) or (Root = nil) or (Root.Kind <> jkObject) then
    begin
      Root.Free;
      AText := '{"ok":false,"error":{"code":"bad_response","message":' +
        JsonQuote(RespText) + '}}';
      Exit;
    end;
  OkNode := Root.Find('ok');
  AIsError := not ((OkNode <> nil) and (OkNode.Kind = jkBool) and OkNode.BoolVal);
  AText := RespText;
  Root.Free;
  Result := not AIsError;
end;

procedure TZSDMCPCore.AddArgString(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
var
  N: TZSDMCPJson;
begin
  if (Args = nil) or (Req = nil) then
    Exit;
  N := Args.Find(SrcName);
  if (N = nil) or (N.Kind <> jkString) or (N.StrVal = '') then
    Exit;
  Req.AddObjectItem(DstName, jkString).StrVal := N.StrVal;
end;

procedure TZSDMCPCore.AddArgInt(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
var
  N: TZSDMCPJson;
  V: Int64;
  Code: Integer;
begin
  if (Args = nil) or (Req = nil) then
    Exit;
  N := Args.Find(SrcName);
  if N = nil then
    Exit;
  if N.Kind = jkNumber then
    Req.AddObjectItem(DstName, jkNumber).NumVal := N.NumVal
  else if N.Kind = jkString then
    begin
      Val(Trim(N.StrVal), V, Code);
      if Code = 0 then
        Req.AddObjectItem(DstName, jkNumber).NumVal := V;
    end;
end;

procedure TZSDMCPCore.AddArgNumber(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
var
  N: TZSDMCPJson;
  V: Double;
  Code: Integer;
begin
  if (Args = nil) or (Req = nil) then
    Exit;
  N := Args.Find(SrcName);
  if N = nil then
    Exit;
  if N.Kind = jkNumber then
    Req.AddObjectItem(DstName, jkNumber).NumVal := N.NumVal
  else if N.Kind = jkString then
    begin
      Val(Trim(N.StrVal), V, Code);
      if Code = 0 then
        Req.AddObjectItem(DstName, jkNumber).NumVal := V;
    end;
end;

procedure TZSDMCPCore.AddArgBool(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
var
  N: TZSDMCPJson;
  S: string;
begin
  if (Args = nil) or (Req = nil) then
    Exit;
  N := Args.Find(SrcName);
  if N = nil then
    Exit;
  if N.Kind = jkBool then
    Req.AddObjectItem(DstName, jkBool).BoolVal := N.BoolVal
  else if N.Kind = jkString then
    begin
      S := LowerCase(Trim(N.StrVal));
      if (S = 'true') or (S = '1') then
        Req.AddObjectItem(DstName, jkBool).BoolVal := True
      else if (S = 'false') or (S = '0') then
        Req.AddObjectItem(DstName, jkBool).BoolVal := False;
    end;
end;

procedure TZSDMCPCore.AddArgRaw(Args, Req: TZSDMCPJson; const SrcName, DstName: string);
var
  N, Copy: TZSDMCPJson;
  Err: string;
begin
  if (Args = nil) or (Req = nil) then
    Exit;
  N := Args.Find(SrcName);
  if N = nil then
    Exit;
  Copy := nil;
  if JsonParse(N.AsJson, Copy, Err) and (Copy <> nil) then
    begin
      Req.Keys.Add(DstName);
      Req.Values.Add(Copy);
    end;
end;

procedure TZSDMCPCore.BuildGenArgs(Args, Req: TZSDMCPJson; AAllowImage: Boolean);
begin
  AddArgString(Args, Req, 'model', 'model');
  AddArgString(Args, Req, 'prompt', 'prompt');
  AddArgString(Args, Req, 'negative_prompt', 'negative_prompt');
  AddArgInt(Args, Req, 'width', 'width');
  AddArgInt(Args, Req, 'height', 'height');
  AddArgInt(Args, Req, 'steps', 'steps');
  AddArgNumber(Args, Req, 'cfg_scale', 'cfg_scale');
  AddArgInt(Args, Req, 'seed', 'seed');
  AddArgString(Args, Req, 'sampler', 'sampler');
  AddArgString(Args, Req, 'scheduler', 'scheduler');
  AddArgInt(Args, Req, 'clip_skip', 'clip_skip');
  AddArgInt(Args, Req, 'batch_count', 'batch_count');
  AddArgNumber(Args, Req, 'strength', 'strength');
  AddArgNumber(Args, Req, 'flow_shift', 'flow_shift');
  AddArgBool(Args, Req, 'vae_tiling', 'vae_tiling');
  if AAllowImage then
    begin
      AddArgString(Args, Req, 'init_image', 'init_image');
      AddArgString(Args, Req, 'mask_image', 'mask_image');
    end;
  AddArgString(Args, Req, 'output_dir', 'output_dir');
  AddArgString(Args, Req, 'filename', 'filename');
  AddArgRaw(Args, Req, 'options', 'options');
end;

function TZSDMCPCore.ParseTimeoutMs(Args: TZSDMCPJson): Integer;
var
  N: TZSDMCPJson;
  V: Int64;
begin
  Result := ZSD_TIMEOUT_GENERATE_MS;
  if Args <> nil then
    begin
      N := Args.Find('timeout_ms');
      if (N <> nil) and (N.Kind = jkNumber) then
        begin
          V := Trunc(N.NumVal);
          if V >= 1000 then
            begin
              if V > 3600000 then
                V := 3600000;
              Result := Integer(V);
            end;
        end;
    end;
end;

function TZSDMCPCore.ToolStatus(Args: TZSDMCPJson; out AText: string;
  out AIsError: Boolean): Boolean;
begin
  Result := ServiceCall(ZSD_API_STATUS, nil, ZSD_TIMEOUT_STATUS_MS, AText, AIsError);
end;

function TZSDMCPCore.ToolInfo(Args: TZSDMCPJson; out AText: string;
  out AIsError: Boolean): Boolean;
begin
  Result := ServiceCall(ZSD_API_INFO, nil, ZSD_TIMEOUT_INFO_MS, AText, AIsError);
end;

function TZSDMCPCore.ToolListModels(Args: TZSDMCPJson; out AText: string;
  out AIsError: Boolean): Boolean;
begin
  Result := ServiceCall(ZSD_API_LIST_MODELS, nil, ZSD_TIMEOUT_INFO_MS, AText, AIsError);
end;

function TZSDMCPCore.ToolGenerate(Args: TZSDMCPJson; out AText: string;
  out AIsError: Boolean): Boolean;
var
  Req: TZSDMCPJson;
  Prompt: string;
  N: TZSDMCPJson;
begin
  Result := False;
  AText := '';
  AIsError := True;
  N := Args.Find('prompt');
  if (N = nil) or (N.Kind <> jkString) or (Trim(N.StrVal) = '') then
    begin
      AText := '{"ok":false,"error":{"code":"bad_request","message":"prompt is required"}}';
      Exit;
    end;
  Prompt := N.StrVal;
  Req := JsonObj;
  try
    BuildGenArgs(Args, Req, True);
    Result := ServiceCall(ZSD_API_GENERATE, Req, ParseTimeoutMs(Args), AText, AIsError);
  finally
    Req.Free;
  end;
end;

function TZSDMCPCore.ToolImg2Img(Args: TZSDMCPJson; out AText: string;
  out AIsError: Boolean): Boolean;
var
  Req: TZSDMCPJson;
  N: TZSDMCPJson;
begin
  Result := False;
  AText := '';
  AIsError := True;
  N := Args.Find('init_image');
  if (N = nil) or (N.Kind <> jkString) or (Trim(N.StrVal) = '') then
    begin
      AText := '{"ok":false,"error":{"code":"bad_request","message":"init_image is required"}}';
      Exit;
    end;
  Req := JsonObj;
  try
    BuildGenArgs(Args, Req, True);
    Result := ServiceCall(ZSD_API_IMG2IMG, Req, ParseTimeoutMs(Args), AText, AIsError);
  finally
    Req.Free;
  end;
end;

procedure TZSDMCPCore.DoDownloadLine(Sender: TShellRunner; const Line: TPascalString;
  const IsError: Boolean);
begin
  if FDLocker = nil then
    Exit;
  FDLocker.Enter;
  try
    if FDownloadLog.Count < 600 then
      FDownloadLog.Add(Line.Text);
  finally
    FDLocker.Leave;
  end;
end;

function TZSDMCPCore.ToolDownloadModel(Args: TZSDMCPJson; out AText: string;
  out AIsError: Boolean): Boolean;
var
  ModelId, Dest, Source, ScriptPath, Cmd, LogText, Bad: string;
  TimeoutSec, TimeoutMs, I: Integer;
  N: TZSDMCPJson;
  Runner: TShellRunner;
  Finished: Boolean;
  ExitCode: Cardinal;
  O, D: TZSDMCPJson;
  J: Integer;
begin
  Result := False;
  AText := '';
  AIsError := True;
  ModelId := '';
  if Args <> nil then
    begin
      N := Args.Find('model');
      if (N <> nil) and (N.Kind = jkString) then
        ModelId := Trim(N.StrVal);
    end;
  if ModelId = '' then
    begin
      AText := '{"ok":false,"error":{"code":"bad_request","message":"model is required"}}';
      Exit;
    end;
  for I := 1 to Length(ModelId) do
    if not (ModelId[I] in ['A'..'Z', 'a'..'z', '0'..'9', '_', '-', '.']) then
      begin
        AText := '{"ok":false,"error":{"code":"bad_request","message":"model id contains unsupported characters"}}';
        Exit;
      end;
  Dest := '';
  if Args <> nil then
    begin
      N := Args.Find('dest');
      if (N <> nil) and (N.Kind = jkString) then
        Dest := Trim(N.StrVal);
    end;
  if Dest = '' then
    Dest := FModelsRoot;
  if Dest = '' then
    begin
      AText := '{"ok":false,"error":{"code":"bad_request","message":"dest is empty and the gateway has no default models root"}}';
      Exit;
    end;
  Source := 'modelscope';
  if Args <> nil then
    begin
      N := Args.Find('source');
      if (N <> nil) and (N.Kind = jkString) and (Trim(N.StrVal) <> '') then
        Source := LowerCase(Trim(N.StrVal));
    end;
  if (Source <> 'modelscope') and (Source <> 'huggingface') then
    begin
      AText := '{"ok":false,"error":{"code":"bad_request","message":"source must be modelscope or huggingface"}}';
      Exit;
    end;
  TimeoutSec := 1800;
  if Args <> nil then
    begin
      N := Args.Find('timeout_s');
      if (N <> nil) and (N.Kind = jkNumber) and (N.NumVal >= 5) then
        begin
          TimeoutSec := Trunc(N.NumVal);
          if TimeoutSec > 7200 then
            TimeoutSec := 7200;
        end;
    end;
  TimeoutMs := TimeoutSec * 1000;
  ScriptPath := IncludeTrailingPathDelimiter(FBaseDir) + 'scripts' + PathDelim + 'download_models.py';
  if not FileExists(ScriptPath) then
    ScriptPath := IncludeTrailingPathDelimiter(FBaseDir) + 'download_models.py';
  if not FileExists(ScriptPath) then
    begin
      Bad := 'download_models.py not found under ' + FBaseDir;
      AText := '{"ok":false,"error":{"code":"script_not_found","message":' + JsonQuote(Bad) + '}}';
      Exit;
    end;
  Cmd := '"' + FPythonExe + '" "' + ScriptPath + '" --dest "' + Dest +
    '" --models ' + ModelId + ' --source ' + Source;
  FDLocker.Enter;
  try
    FDownloadLog.Clear;
  finally
    FDLocker.Leave;
  end;
  ExitCode := 0;
  Runner := TShellRunner.Create(Cmd, FBaseDir);
  try
    Runner.HideWindow := True;
    Runner.AutoShowStdOut := False;
    Runner.AutoShowStdErr := False;
    Runner.OnStdOutLine := DoDownloadLine;
    Runner.OnStdErrLine := DoDownloadLine;
    if not Runner.Start then
      begin
        Bad := 'cannot start download process: ' + Runner.LastError;
        AText := '{"ok":false,"error":{"code":"spawn_error","message":' + JsonQuote(Bad) + '}}';
        Exit;
      end;
    Finished := Runner.WaitForExit(Cardinal(TimeoutMs));
    if not Finished then
      begin
        try
          Runner.Terminate;
        except
        end;
        O := JsonObj;
        try
          O.AddObjectItem('ok', jkBool).BoolVal := False;
          O.AddObjectItem('error', jkObject);
          O.Find('error').AddObjectItem('code', jkString).StrVal := 'timeout';
          O.Find('error').AddObjectItem('message', jkString).StrVal :=
            'download_models.py did not finish within ' + IntToStr(TimeoutSec) + ' s';
          AText := O.AsJson;
        finally
          O.Free;
        end;
        Exit;
      end;
    ExitCode := Runner.ExitCode;
  finally
    try
      Runner.Free;
    except
    end;
  end;

  FDLocker.Enter;
  try
    LogText := '';
    J := FDownloadLog.Count - 120;
    if J < 0 then
      J := 0;
    for I := J to FDownloadLog.Count - 1 do
      LogText := LogText + FDownloadLog[I] + #10;
  finally
    FDLocker.Leave;
  end;
  if Length(LogText) > C_MCP_MAX_TEXT then
    LogText := Copy(LogText, Length(LogText) - C_MCP_MAX_TEXT + 1, C_MCP_MAX_TEXT);

  O := JsonObj;
  try
    O.AddObjectItem('ok', jkBool).BoolVal := (ExitCode = 0);
    if ExitCode = 0 then
      begin
        D := O.AddObjectItem('data', jkObject);
        D.AddObjectItem('model', jkString).StrVal := ModelId;
        D.AddObjectItem('dest', jkString).StrVal := Dest;
        D.AddObjectItem('source', jkString).StrVal := Source;
        D.AddObjectItem('exit_code', jkNumber).NumVal := ExitCode;
        D.AddObjectItem('log', jkString).StrVal := LogText;
      end
    else
      begin
        O.AddObjectItem('error', jkObject);
        O.Find('error').AddObjectItem('code', jkString).StrVal := 'download_failed';
        O.Find('error').AddObjectItem('message', jkString).StrVal :=
          'download_models.py exited with code ' + IntToStr(ExitCode);
        O.Find('error').AddObjectItem('exit_code', jkNumber).NumVal := ExitCode;
        O.Find('error').AddObjectItem('log', jkString).StrVal := LogText;
      end;
    AText := O.AsJson;
    AIsError := ExitCode <> 0;
    Result := ExitCode = 0;
  finally
    O.Free;
  end;
end;

function TZSDMCPCore.ExecuteTool(const AName: string; Args: TZSDMCPJson;
  out AText: string; out AIsError: Boolean): Boolean;
var
  Unknown: string;
begin
  Inc(FToolCallCount);
  AText := '';
  AIsError := False;
  if AName = 'zsd_status' then
    Result := ToolStatus(Args, AText, AIsError)
  else if AName = 'zsd_info' then
    Result := ToolInfo(Args, AText, AIsError)
  else if AName = 'zsd_list_models' then
    Result := ToolListModels(Args, AText, AIsError)
  else if AName = 'zsd_generate' then
    Result := ToolGenerate(Args, AText, AIsError)
  else if AName = 'zsd_img2img' then
    Result := ToolImg2Img(Args, AText, AIsError)
  else if AName = 'zsd_download_model' then
    Result := ToolDownloadModel(Args, AText, AIsError)
  else
    begin
      Unknown := 'unknown tool: ' + AName;
      AText := '{"ok":false,"error":{"code":"unknown_tool","message":' + JsonQuote(Unknown) + '}}';
      AIsError := True;
      Result := False;
    end;
end;

function MakeTool(const AName, ADesc, ASchemaJson: string): TZSDMCPJson;
var
  Schema: TZSDMCPJson;
  Err: string;
begin
  Result := JsonObj;
  Result.AddObjectItem('name', jkString).StrVal := AName;
  Result.AddObjectItem('description', jkString).StrVal := ADesc;
  if JsonParse(ASchemaJson, Schema, Err) and (Schema <> nil) then
    begin
      Result.Keys.Add('inputSchema');
      Result.Values.Add(Schema);
    end
  else
    Result.AddObjectItem('inputSchema', jkObject);
end;

const
  C_SCHEMA_STATUS = '{"type":"object","properties":{}}';
  C_SCHEMA_GENERATE =
    '{"type":"object","properties":{' +
    '"prompt":{"type":"string","description":"Text prompt"},' +
    '"model":{"type":"string","description":"Model id or alias, e.g. sd-turbo"},' +
    '"negative_prompt":{"type":"string"},' +
    '"width":{"type":"integer"},"height":{"type":"integer"},' +
    '"steps":{"type":"integer"},"cfg_scale":{"type":"number"},' +
    '"seed":{"type":"integer"},"sampler":{"type":"string"},"scheduler":{"type":"string"},' +
    '"clip_skip":{"type":"integer"},"batch_count":{"type":"integer"},' +
    '"strength":{"type":"number"},"flow_shift":{"type":"number"},' +
    '"vae_tiling":{"type":"boolean"},' +
    '"output_dir":{"type":"string"},"filename":{"type":"string"},' +
    '"options":{"type":"object","description":"Raw stable-diffusion.cpp options passthrough"},' +
    '"timeout_ms":{"type":"integer","description":"Client timeout in ms (default 600000)"}' +
    '},"required":["prompt"]}';
  C_SCHEMA_IMG2IMG =
    '{"type":"object","properties":{' +
    '"init_image":{"type":"string","description":"Initial image path (PNG/PPM)"},' +
    '"mask_image":{"type":"string","description":"Optional inpainting mask path"},' +
    '"prompt":{"type":"string","description":"Text prompt (optional)"},' +
    '"model":{"type":"string"},"negative_prompt":{"type":"string"},' +
    '"width":{"type":"integer"},"height":{"type":"integer"},' +
    '"steps":{"type":"integer"},"cfg_scale":{"type":"number"},' +
    '"seed":{"type":"integer"},"sampler":{"type":"string"},"scheduler":{"type":"string"},' +
    '"strength":{"type":"number","description":"Denoise strength 0..1"},' +
    '"batch_count":{"type":"integer"},' +
    '"output_dir":{"type":"string"},"filename":{"type":"string"},' +
    '"options":{"type":"object"},' +
    '"timeout_ms":{"type":"integer"}' +
    '},"required":["init_image"]}';
  C_SCHEMA_DOWNLOAD =
    '{"type":"object","properties":{' +
    '"model":{"type":"string","description":"Model package id, e.g. sd-turbo"},' +
    '"dest":{"type":"string","description":"Destination models root"},' +
    '"source":{"type":"string","enum":["modelscope","huggingface"]},' +
    '"timeout_s":{"type":"integer","description":"Download timeout seconds (default 1800)"}' +
    '},"required":["model"]}';

function TZSDMCPCore.ToolDefinitions: TZSDMCPJson;
var
  Tools: TZSDMCPJson;
begin
  Tools := JsonArr;
  Tools.Values.Add(MakeTool('zsd_status',
    'Return the live status of the zSDCPP image generation service (backend, device, busy flag, request counters) over LingoFuse.',
    C_SCHEMA_STATUS));
  Tools.Values.Add(MakeTool('zsd_info',
    'Return full service info: version, backend variant, model catalog summary, output directory and stable-diffusion.cpp revision.',
    C_SCHEMA_STATUS));
  Tools.Values.Add(MakeTool('zsd_list_models',
    'List installed model packages with availability (present/missing files), defaults (size, steps, CFG) and aliases.',
    C_SCHEMA_STATUS));
  Tools.Values.Add(MakeTool('zsd_generate',
    'Generate an image with stable-diffusion.cpp through the zSDCPP service. Uses txt2img by default; when init_image is supplied the run is img2img. Returns output image paths, seed, elapsed time and service metadata.',
    C_SCHEMA_GENERATE));
  Tools.Values.Add(MakeTool('zsd_img2img',
    'Run image-to-image or inpainting from init_image (plus optional mask_image) with the zSDCPP service.',
    C_SCHEMA_IMG2IMG));
  Tools.Values.Add(MakeTool('zsd_download_model',
    'Download or verify a model package into the models root by running the bundled download_models.py as a zShell child process (ModelScope by default).',
    C_SCHEMA_DOWNLOAD));
  Result := Tools;
end;

function TZSDMCPCore.HandleJson(const AReqText: string; out ARespText: string): Boolean;
var
  Root, IdNode, Params, NameNode, ArgsNode, OwnedArgs, Res, ToolsRes: TZSDMCPJson;
  Err, Method, ToolName, ToolText, IdJson, Protocol: string;
  HasId, IsNotification, ToolIsError, ToolOk: Boolean;
begin
  ARespText := '';
  FLastError := '';
  Root := nil;
  if not JsonParse(AReqText, Root, Err) then
    begin
      FLastError := 'parse error: ' + Err;
      ARespText := MakeError('null', -32700, FLastError);
      Exit(False);
    end;
  try
    if (Root.Kind <> jkObject) or (Root.Find('method') = nil) or
      (Root.Find('method').Kind <> jkString) then
      begin
        IdNode := Root.Find('id');
        if IdNode <> nil then IdJson := IdNode.AsJson else IdJson := 'null';
        ARespText := MakeError(IdJson, -32600, 'invalid JSON-RPC request');
        Exit(False);
      end;

    Method := Root.Find('method').StrVal;
    IdNode := Root.Find('id');
    HasId := (IdNode <> nil) and (IdNode.Kind <> jkNull);
    if HasId then
      IdJson := IdNode.AsJson
    else
      IdJson := 'null';
    IsNotification := (not HasId) or (Pos('notifications/', Method) = 1);

    Params := Root.Find('params');
    if (Params = nil) or (Params.Kind <> jkObject) then
      ArgsNode := nil
    else
      ArgsNode := Params;

    if Method = 'notifications/initialized' then
      begin
        ARespText := '';
        Exit(True);
      end;

    if Method = 'initialize' then
      begin
        Protocol := C_ZSD_MCP_PROTOCOL_DEFAULT;
        if ArgsNode <> nil then
          begin
            Err := ArgsNode.GetString('protocolVersion', '');
            if (Err = '2025-06-18') or (Err = '2025-03-26') or (Err = '2024-11-05') then
              Protocol := Err;
          end;
        Res := JsonObj;
        try
          Res.AddObjectItem('protocolVersion', jkString).StrVal := Protocol;
          Res.AddObjectItem('capabilities', jkObject);
          Res.Find('capabilities').AddObjectItem('tools', jkObject);
          Res.Find('capabilities').Find('tools').AddObjectItem('listChanged', jkBool).BoolVal := False;
          Res.AddObjectItem('serverInfo', jkObject);
          Res.Find('serverInfo').AddObjectItem('name', jkString).StrVal := FServerName;
          Res.Find('serverInfo').AddObjectItem('version', jkString).StrVal := C_ZSD_MCP_VERSION;
          Res.AddObjectItem('instructions', jkString).StrVal :=
            'zSDCPP MCP gateway: call zsd_status first, then zsd_list_models, zsd_generate / zsd_img2img to create images with stable-diffusion.cpp over LingoFuse, and zsd_download_model to fetch model packages.';
          ARespText := MakeResult(IdJson, Res);
        finally
          Res.Free;
        end;
        Exit(True);
      end;

    if Method = 'ping' then
      begin
        Res := JsonObj;
        try
          ARespText := MakeResult(IdJson, Res);
        finally
          Res.Free;
        end;
        Exit(True);
      end;

    if Method = 'tools/list' then
      begin
        ToolsRes := JsonObj;
        try
          ToolsRes.Keys.Add('tools');
          ToolsRes.Values.Add(ToolDefinitions);
          ARespText := MakeResult(IdJson, ToolsRes);
        finally
          ToolsRes.Free;
        end;
        Exit(True);
      end;

    if Method = 'tools/call' then
      begin
        if ArgsNode = nil then
          begin
            if IsNotification then Exit(True);
            ARespText := MakeError(IdJson, -32602, 'missing params');
            Exit(False);
          end;
        NameNode := ArgsNode.Find('name');
        if (NameNode = nil) or (NameNode.Kind <> jkString) or (Trim(NameNode.StrVal) = '') then
          begin
            if IsNotification then Exit(True);
            ARespText := MakeError(IdJson, -32602, 'missing tool name');
            Exit(False);
          end;
        ToolName := NameNode.StrVal;
        OwnedArgs := nil;
        ArgsNode := ArgsNode.Find('arguments');
        if (ArgsNode = nil) or (ArgsNode.Kind <> jkObject) then
          begin
            OwnedArgs := JsonObj;
            ArgsNode := OwnedArgs;
          end;
        try
          ToolOk := ExecuteTool(ToolName, ArgsNode, ToolText, ToolIsError);
        finally
          FreeAndNil(OwnedArgs);
        end;
        ARespText := '{"jsonrpc":"2.0","id":' + IdJson + ',"result":' +
          ResultEnvelope(ToolText, ToolIsError) + '}';
        Exit(ToolOk);
      end;

    if Method = 'resources/list' then
      begin
        Res := JsonObj;
        try
          Res.AddObjectItem('resources', jkArray);
          ARespText := MakeResult(IdJson, Res);
        finally
          Res.Free;
        end;
        Exit(True);
      end;

    if Method = 'prompts/list' then
      begin
        Res := JsonObj;
        try
          Res.AddObjectItem('prompts', jkArray);
          ARespText := MakeResult(IdJson, Res);
        finally
          Res.Free;
        end;
        Exit(True);
      end;

    if IsNotification then
      begin
        ARespText := '';
        Exit(True);
      end;
    FLastError := 'method not found: ' + Method;
    ARespText := MakeError(IdJson, -32601, FLastError);
    Result := False;
  finally
    Root.Free;
  end;
end;

function TZSDMCPCore.HandleHttp(const ABody, AAuthHeader: string;
  out AHttpStatus: Integer; out ARespBody: string): Boolean;
var
  Resp: string;
begin
  ARespBody := '';
  if not HandleJson(ABody, Resp) then
    begin
      if Resp <> '' then
        begin
          AHttpStatus := 200;
          ARespBody := Resp;
        end
      else
        begin
          AHttpStatus := 400;
          ARespBody := Resp;
        end;
      Exit(False);
    end;
  if Resp = '' then
    begin
      AHttpStatus := 202;
      ARespBody := '';
      Exit(True);
    end;
  AHttpStatus := 200;
  ARespBody := Resp;
  Result := True;
end;

// ---------------------------------------------------------------------------
// Streamable HTTP listener
// ---------------------------------------------------------------------------

type
  TZSDMCPHttpThread = class(TThread)
  private
    FServer: TZSDMCPHttpServer;
  protected
    procedure Execute; override;
  public
    constructor Create(AServer: TZSDMCPHttpServer);
  end;

constructor TZSDMCPHttpThread.Create(AServer: TZSDMCPHttpServer);
begin
  FServer := AServer;
  FreeOnTerminate := False;
  inherited Create(False);
end;

procedure TZSDMCPHttpThread.Execute;
var
  Sock: Integer;
begin
  while (not FServer.FStopping) and (FServer.FListenSocket >= 0) do
    begin
      if McpSocketReadable(FServer.FListenSocket, 100) <= 0 then
        Continue;
      Sock := fpAccept(FServer.FListenSocket, nil, nil);
      if Sock < 0 then
        Continue;
      try
        FServer.HandleClient(Sock);
      except
      end;
      CloseSocket(Sock);
    end;
end;

constructor TZSDMCPHttpServer.Create(ACore: TZSDMCPCore; const ABindAddr,
  APath: string; const AToken: string);
var
  HostPart, PathPart, Txt: string;
begin
  inherited Create;
  FCore := ACore;
  FBindHost := '127.0.0.1';
  FPort := 19891;
  FPath := C_ZSD_MCP_HTTP_PATH;
  if Trim(APath) <> '' then
    FPath := Trim(APath);
  FToken := AToken;
  Txt := Trim(ABindAddr);
  if Pos('http://', LowerCase(Txt)) = 1 then
    Delete(Txt, 1, 7);
  // Allow either host:port or host:port/mcp
  if Pos('/', Txt) > 0 then
    begin
      PathPart := Copy(Txt, Pos('/', Txt), MaxInt);
      Txt := Copy(Txt, 1, Pos('/', Txt) - 1);
      if PathPart <> '' then
        FPath := PathPart;
    end;
  if ParseHostPort(Txt, HostPart, FPort) then
    FBindHost := HostPart;
  FListenSocket := -1;
  FThread := nil;
  FStarted := False;
  FStopping := False;
  FLastError := '';
  FRequestCount := 0;
end;

destructor TZSDMCPHttpServer.Destroy;
begin
  Stop;
  inherited Destroy;
end;

function TZSDMCPHttpServer.Start: Boolean;
var
  Addr: TInetSockAddr;
  Opt: Integer;
  Sock: Integer;
begin
  Result := False;
  FLastError := '';
  if FStarted then
    Exit(True);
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
    Addr.sin_addr.s_addr := StrToNetAddr(FBindHost).s_addr;
    if fpBind(Sock, @Addr, SizeOf(Addr)) <> 0 then
      begin
        FLastError := Format('bind %s:%d failed', [FBindHost, FPort]);
        CloseSocket(Sock);
        Exit;
      end;
    if fpListen(Sock, 16) <> 0 then
      begin
        FLastError := Format('listen %s:%d failed', [FBindHost, FPort]);
        CloseSocket(Sock);
        Exit;
      end;
    FListenSocket := Sock;
    FStopping := False;
    FThread := TZSDMCPHttpThread.Create(Self);
    FStarted := True;
    Result := True;
  except
    on E: Exception do
      begin
        FLastError := E.Message;
        Result := False;
      end;
  end;
end;

procedure TZSDMCPHttpServer.Stop;
begin
  if not FStarted then
    Exit;
  FStopping := True;
  FStarted := False;
  if FListenSocket >= 0 then
    begin
      try
        CloseSocket(FListenSocket);
      except
      end;
      FListenSocket := -1;
    end;
  if FThread <> nil then
    begin
      try
        TZSDMCPHttpThread(FThread).WaitFor;
      except
      end;
      FreeAndNil(FThread);
    end;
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

procedure SendHttpResponse(ASock: Integer; AStatus: Integer; const AContentType, ABody: string);
var
  Reason, Head, Resp: string;
begin
  case AStatus of
    200: Reason := 'OK';
    202: Reason := 'Accepted';
    204: Reason := 'No Content';
    400: Reason := 'Bad Request';
    401: Reason := 'Unauthorized';
    404: Reason := 'Not Found';
    405: Reason := 'Method Not Allowed';
  else
    Reason := 'Error';
  end;
  Head := 'HTTP/1.1 ' + IntToStr(AStatus) + ' ' + Reason + #13#10 +
    'Content-Type: ' + AContentType + #13#10 +
    'Content-Length: ' + IntToStr(Length(ABody)) + #13#10 +
    'Connection: close' + #13#10 + #13#10;
  Resp := Head + ABody;
  if Length(Resp) > 0 then
    fpSend(ASock, @Resp[1], Length(Resp), 0);
end;

procedure TZSDMCPHttpServer.HandleClient(ASock: Integer);
var
  Data, Header, Body, RespBody, Auth, TokenGot, Line: string;
  Buf: array[0..8191] of Char;
  N, HeaderEnd, ContentLen, I, Status, LineEnd: Integer;
  Method, Target, PathOnly: string;
  Guard: Integer;
  AuthOk: Boolean;
begin
  Inc(FRequestCount);
  Data := '';
  HeaderEnd := 0;
  Guard := 0;
  while (HeaderEnd <= 0) and (Length(Data) < 65536) and (Guard < 200) do
    begin
      if McpSocketReadable(ASock, 3000) <= 0 then
        Break;
      N := fpRecv(ASock, @Buf[0], SizeOf(Buf), 0);
      if N <= 0 then
        Break;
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

  LineEnd := Pos(#13#10, Header);
  if LineEnd > 0 then
    Line := Copy(Header, 1, LineEnd - 1)
  else
    Line := Header;
  I := Pos(' ', Line);
  Method := Copy(Line, 1, I - 1);
  if I > 0 then
    begin
      Target := Copy(Line, I + 1, MaxInt);
      I := Pos(' ', Target);
      if I > 0 then
        Target := Copy(Target, 1, I - 1);
    end
  else
    Target := '';

  // Strip query string
  PathOnly := Target;
  if Pos('?', PathOnly) > 0 then
    PathOnly := Copy(PathOnly, 1, Pos('?', PathOnly) - 1);
  if PathOnly = '' then
    PathOnly := '/';

  ContentLen := StrToIntDef(HeaderValue(Header, 'Content-Length'), 0);
  if ContentLen > C_MCP_MAX_BODY then
    begin
      SendHttpResponse(ASock, 400, 'application/json', '{"ok":false,"error":"body too large"}');
      Exit;
    end;
  Guard := 0;
  while (Length(Body) < ContentLen) and (Guard < 500) do
    begin
      if McpSocketReadable(ASock, 5000) <= 0 then
        Break;
      N := fpRecv(ASock, @Buf[0], SizeOf(Buf), 0);
      if N <= 0 then
        Break;
      SetLength(Line, N);
      Move(Buf[0], Line[1], N);
      Body := Body + Line;
      Inc(Guard);
    end;
  if Length(Body) > ContentLen then
    Body := Copy(Body, 1, ContentLen);

  if (Method = 'GET') and ((PathOnly = '/health') or (PathOnly = '/')) then
    begin
      RespBody := '{"ok":true,"service":"' + McpJsonEscape(FCore.ServerName) +
        '","transport":"streamable-http","mcp_path":"' + McpJsonEscape(FPath) +
        '","auth":' + BoolToStr(FToken <> '', 'true', 'false') +
        ',"tools":6,"version":"' + C_ZSD_MCP_VERSION + '"}';
      SendHttpResponse(ASock, 200, 'application/json', RespBody);
      Exit;
    end;

  if Method = 'OPTIONS' then
    begin
      SendHttpResponse(ASock, 204, 'text/plain', '');
      Exit;
    end;

  if Method <> 'POST' then
    begin
      SendHttpResponse(ASock, 405, 'application/json', '{"ok":false,"error":"use POST /mcp"}');
      Exit;
    end;

  if PathOnly <> FPath then
    begin
      SendHttpResponse(ASock, 404, 'application/json', '{"ok":false,"error":"unknown path"}');
      Exit;
    end;

  if FToken <> '' then
    begin
      Auth := HeaderValue(Header, 'Authorization');
      TokenGot := HeaderValue(Header, 'X-MCP-Token');
      AuthOk := False;
      if (Pos('Bearer ', Auth) = 1) and (Trim(Copy(Auth, 8, MaxInt)) = FToken) then
        AuthOk := True;
      if (TokenGot <> '') and (TokenGot = FToken) then
        AuthOk := True;
      if not AuthOk then
        begin
          RespBody := '{"jsonrpc":"2.0","id":null,"error":{"code":-32001,"message":"unauthorized"}}';
          SendHttpResponse(ASock, 401, 'application/json', RespBody);
          Exit;
        end;
    end;

  if not FCore.HandleHttp(Body, Header, Status, RespBody) then
    begin
      if RespBody = '' then
        begin
          RespBody := '{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}';
          Status := 200;
        end;
      SendHttpResponse(ASock, Status, 'application/json', RespBody);
      Exit;
    end;
  if Status = 202 then
    SendHttpResponse(ASock, 202, 'application/json', '')
  else
    SendHttpResponse(ASock, Status, 'application/json', RespBody);
end;

end.