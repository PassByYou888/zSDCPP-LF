unit zSDCPP.Json;
{ ============================================================================
  zSDCPP.Json - the only place in the zSDCPP Pascal bridge that touches JSON
  internals (Z.Json, shared with the rest of the Z family).

  Rules kept here so the client and protocol units never repeat them:
    * lookups are non-mutating: Exists() first, then descend;
    * parsing always creates a fresh root;
    * wire bytes never pass through a native `string` - TZ_JsonString.Bytes is
      UTF-8, TZ_JsonString.Text is only for a Delphi VCL/FMX control.
  ============================================================================ }
{$IFDEF FPC}
  {$MODE DELPHI}
{$ENDIF FPC}

interface

uses
  SysUtils, Classes,
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.Json, Z.UnicodeMixedLib, Z.ListEngine,
  zSDCPP.Types;

{ Parse UTF-8 bytes into a fresh root object. nil on any failure. Caller owns. }
function ZSDParseBytes(const buff: TBytes): TZ_JsonObject;
function ZSDParseText(const s: TPascalString): TZ_JsonObject;

{ Serialize a root object to compact UTF-8 bytes (no trailing NUL). }
function ZSDJsonBytes(root: TZ_JsonObject): TBytes;

{ Non-mutating typed readers: the default when the key is absent/wrong type. }
function ZSDGetS(root: TZ_JsonObject; const Name: string): TPascalString; overload;
function ZSDGetS(root: TZ_JsonObject; const Name: string; const Def: TPascalString): TPascalString; overload;
function ZSDGetF(root: TZ_JsonObject; const Name: string; Def: Double = 0): Double;
function ZSDGetI(root: TZ_JsonObject; const Name: string; Def: Integer = 0): Integer;
function ZSDGetI64(root: TZ_JsonObject; const Name: string; Def: Int64 = 0): Int64;
function ZSDGetB(root: TZ_JsonObject; const Name: string; Def: Boolean = False): Boolean;

{ Non-mutating child lookup: nil when the key is missing or not the right type. }
function ZSDHas(root: TZ_JsonObject; const Name: string): Boolean;
function ZSDObj(root: TZ_JsonObject; const Name: string): TZ_JsonObject;
function ZSDArr(root: TZ_JsonObject; const Name: string): TZ_JsonArray;

{ Fill a list with the string elements of an array key. Missing key => empty. }
procedure ZSDStrList(root: TZ_JsonObject; const Name: string; List: TListPascalString);
{ Dynamic-array flavour used by the typed records. }
function ZSDGetStrArray(root: TZ_JsonObject; const Name: string): TZSDStringArray;

{ Request builders. }
function ZSDNewObject: TZ_JsonObject;
procedure ZSDSetS(root: TZ_JsonObject; const Name: string; const Value: TPascalString); overload;
procedure ZSDSetS(root: TZ_JsonObject; const Name: string; const Value: string); overload;
procedure ZSDSetF(root: TZ_JsonObject; const Name: string; Value: Double);
procedure ZSDSetI(root: TZ_JsonObject; const Name: string; Value: Integer);
procedure ZSDSetI64(root: TZ_JsonObject; const Name: string; Value: Int64);
procedure ZSDSetB(root: TZ_JsonObject; const Name: string; Value: Boolean);

implementation

function ZSDParseBytes(const buff: TBytes): TZ_JsonObject;
begin
  Result := nil;
  if Length(buff) = 0 then
    Exit;
  Result := TZ_JsonObject.Create;
  try
    // Parae is root-only; this object is a fresh root.
    Result.Parae(buff);
    if Result.Count < 0 then
      FreeAndNil(Result);
  except
    FreeAndNil(Result);
  end;
end;

function ZSDParseText(const s: TPascalString): TZ_JsonObject;
begin
  Result := ZSDParseBytes(s.Bytes);
end;

function ZSDJsonBytes(root: TZ_JsonObject): TBytes;
var
  js: TZ_JsonString;
begin
  Result := nil;
  if root = nil then
    Exit;
  js := root.ToJSONString(False);   // compact form
  Result := js.Bytes;               // lossless UTF-8, no NUL terminator
end;

function ZSDGetS(root: TZ_JsonObject; const Name: string): TPascalString;
begin
  Result := ZSDGetS(root, Name, '');
end;

function ZSDGetS(root: TZ_JsonObject; const Name: string; const Def: TPascalString): TPascalString;
begin
  if (root <> nil) and root.Exists(Name) then
    Result := root.S[Name]
  else
    Result := Def;
end;

function ZSDGetF(root: TZ_JsonObject; const Name: string; Def: Double): Double;
begin
  if (root <> nil) and root.Exists(Name) then
    Result := root.F[Name]
  else
    Result := Def;
end;

function ZSDGetI(root: TZ_JsonObject; const Name: string; Def: Integer): Integer;
begin
  if (root <> nil) and root.Exists(Name) then
    Result := root.I[Name]
  else
    Result := Def;
end;

function ZSDGetI64(root: TZ_JsonObject; const Name: string; Def: Int64): Int64;
begin
  if (root <> nil) and root.Exists(Name) then
    Result := root.L[Name]
  else
    Result := Def;
end;

function ZSDGetB(root: TZ_JsonObject; const Name: string; Def: Boolean): Boolean;
begin
  if (root <> nil) and root.Exists(Name) then
    Result := root.B[Name]
  else
    Result := Def;
end;

function ZSDHas(root: TZ_JsonObject; const Name: string): Boolean;
begin
  Result := (root <> nil) and root.Exists(Name);
end;

function ZSDObj(root: TZ_JsonObject; const Name: string): TZ_JsonObject;
begin
  Result := nil;
  if (root = nil) or (not root.Exists(Name)) then
    Exit;
  // O[] auto-creates, so only touch it after Exists() and guard wrong types.
  try
    Result := root.O[Name];
  except
    Result := nil;
  end;
end;

function ZSDArr(root: TZ_JsonObject; const Name: string): TZ_JsonArray;
begin
  Result := nil;
  if (root = nil) or (not root.Exists(Name)) then
    Exit;
  try
    Result := root.A[Name];
  except
    Result := nil;
  end;
end;

procedure ZSDStrList(root: TZ_JsonObject; const Name: string; List: TListPascalString);
var
  arr: TZ_JsonArray;
  i: Integer;
begin
  if List = nil then
    Exit;
  List.Clear;
  arr := ZSDArr(root, Name);
  if arr = nil then
    Exit;
  for i := 0 to arr.Count - 1 do
    List.Add(TPascalString(arr.S[i]));
end;

function ZSDGetStrArray(root: TZ_JsonObject; const Name: string): TZSDStringArray;
var
  arr: TZ_JsonArray;
  i: Integer;
begin
  Result := nil;
  arr := ZSDArr(root, Name);
  if arr = nil then
    Exit;
  SetLength(Result, arr.Count);
  for i := 0 to arr.Count - 1 do
    Result[i] := TPascalString(arr.S[i]);
end;

function ZSDNewObject: TZ_JsonObject;
begin
  Result := TZ_JsonObject.Create;
end;

procedure ZSDSetS(root: TZ_JsonObject; const Name: string; const Value: TPascalString);
begin
  if root <> nil then
    root.S[Name] := Value.Text;
end;

procedure ZSDSetS(root: TZ_JsonObject; const Name: string; const Value: string);
begin
  if root <> nil then
    root.S[Name] := Value;
end;

procedure ZSDSetF(root: TZ_JsonObject; const Name: string; Value: Double);
begin
  if root <> nil then
    root.F[Name] := Value;
end;

procedure ZSDSetI(root: TZ_JsonObject; const Name: string; Value: Integer);
begin
  if root <> nil then
    root.I[Name] := Value;
end;

procedure ZSDSetI64(root: TZ_JsonObject; const Name: string; Value: Int64);
begin
  if root <> nil then
    root.L[Name] := Value;
end;

procedure ZSDSetB(root: TZ_JsonObject; const Name: string; Value: Boolean);
begin
  if root <> nil then
    root.B[Name] := Value;
end;

end.