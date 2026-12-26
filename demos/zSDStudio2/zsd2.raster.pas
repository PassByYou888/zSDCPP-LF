unit zsd2.raster;

{ zSD Studio 2.0 - post editor imaging core built on the Z raster core (Z.MemoryRaster).
  Load / non-destructive look adjustments / rotate / flip / save + LCL preview. }

{$mode objfpc}{$H+}{$CODEPAGE UTF8}

interface

uses
  Classes, SysUtils, Graphics, Math,
  Z.Core, Z.PascalStrings, Z.UPascalStrings, Z.MemoryRaster;

type
  TZSDRasterLook = record
    Brightness: Integer;   // -100..100
    Contrast: Integer;     // -100..100
    Saturation: Integer;   // -100..100
    BlurRadius: Integer;   // 0..6
    Vignette: Integer;     // 0..100
    Gray: Boolean;
  end;

const
  ZLookDefault: TZSDRasterLook = (Brightness: 0; Contrast: 0; Saturation: 0;
    BlurRadius: 0; Vignette: 0; Gray: False);

function ZRLoadRaster(const AFile: string): TMRaster;
procedure ZRFreeRaster(var R: TMRaster);
function ZRCloneRaster(Src: TMRaster): TMRaster;
procedure ZRApplyLook(Src: TMRaster; Dst: TMRaster; const Look: TZSDRasterLook);
function ZRRotateRaster(Src: TMRaster; Clockwise: Boolean): TMRaster;
function ZRFlipRaster(Src: TMRaster; Horizontal: Boolean): TMRaster;
procedure ZRRasterToBitmap(R: TMRaster; ABitmap: TBitmap);
function ZRPresetLook(const AName: string): TZSDRasterLook;

implementation

function ZRLoadRaster(const AFile: string): TMRaster;
begin
  if not FileExists(AFile) then
    raise Exception.Create('图片不存在：' + AFile);
  Result := TMRaster.Create;
  try
    Result.LoadFromFile(AFile);
  except
    DisposeObject(Result);
    raise;
  end;
end;

procedure ZRFreeRaster(var R: TMRaster);
begin
  if R <> nil then
    begin
      DisposeObject(R);
      R := nil;
    end;
end;

function ZRCloneRaster(Src: TMRaster): TMRaster;
begin
  Result := TMRaster.Create;
  Result.Assign(Src);
end;

procedure ZRApplyLook(Src: TMRaster; Dst: TMRaster; const Look: TZSDRasterLook);
var
  W, H, X, Y, R, G, B, I, J, I2, Cnt, Radius, Halo: Integer;
  DX, DY, Cx, Cy, MaxD, Dist2, VF: Double;
  Luma, SatF, Bright, ContF, V: Double;
  RArr, GArr, BArr: array of Byte;
  Nx, Ny: Integer;
  SumR, SumG, SumB: Int64;
begin
  if (Src = nil) or (Dst = nil) then Exit;
  W := Src.Width;
  H := Src.Height;
  if (W <= 0) or (H <= 0) then Exit;
  Dst.SetSize(W, H);
  SetLength(RArr, W * H);
  SetLength(GArr, W * H);
  SetLength(BArr, W * H);

  Bright := Look.Brightness * 2.55;
  SatF := 1.0 + Look.Saturation / 100.0;
  V := Look.Contrast * 2.55;
  if V >= 255 then V := 254;
  ContF := (259.0 * (V + 255.0)) / (255.0 * (259.0 - V));

  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      begin
        R := Src.PixelRed[X, Y];
        G := Src.PixelGreen[X, Y];
        B := Src.PixelBlue[X, Y];
        if Look.Gray then
          begin
            I := Round(0.299 * R + 0.587 * G + 0.114 * B);
            R := I; G := I; B := I;
          end;
        if Look.Saturation <> 0 then
          begin
            Luma := 0.299 * R + 0.587 * G + 0.114 * B;
            R := EnsureRange(Round(Luma + (R - Luma) * SatF), 0, 255);
            G := EnsureRange(Round(Luma + (G - Luma) * SatF), 0, 255);
            B := EnsureRange(Round(Luma + (B - Luma) * SatF), 0, 255);
          end;
        if Look.Contrast <> 0 then
          begin
            R := EnsureRange(Round((R - 128) * ContF + 128), 0, 255);
            G := EnsureRange(Round((G - 128) * ContF + 128), 0, 255);
            B := EnsureRange(Round((B - 128) * ContF + 128), 0, 255);
          end;
        if Look.Brightness <> 0 then
          begin
            R := EnsureRange(Round(R + Bright), 0, 255);
            G := EnsureRange(Round(G + Bright), 0, 255);
            B := EnsureRange(Round(B + Bright), 0, 255);
          end;
        I := Y * W + X;
        RArr[I] := R; GArr[I] := G; BArr[I] := B;
      end;

  Radius := EnsureRange(Look.BlurRadius, 0, 6);
  if Radius > 0 then
    begin
      Halo := 2 * Radius + 1;
      Cnt := Halo * Halo;
      for Y := 0 to H - 1 do
        for X := 0 to W - 1 do
          begin
            SumR := 0; SumG := 0; SumB := 0;
            for J := -Radius to Radius do
              begin
                Ny := EnsureRange(Y + J, 0, H - 1);
                for I2 := -Radius to Radius do
                  begin
                    Nx := EnsureRange(X + I2, 0, W - 1);
                    I := Ny * W + Nx;
                    SumR := SumR + RArr[I];
                    SumG := SumG + GArr[I];
                    SumB := SumB + BArr[I];
                  end;
              end;
            I := Y * W + X;
            RArr[I] := SumR div Cnt;
            GArr[I] := SumG div Cnt;
            BArr[I] := SumB div Cnt;
          end;
    end;

  Cx := (W - 1) / 2.0;
  Cy := (H - 1) / 2.0;
  MaxD := Sqrt(Cx * Cx + Cy * Cy);
  if MaxD <= 0 then MaxD := 1;

  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      begin
        I := Y * W + X;
        R := RArr[I]; G := GArr[I]; B := BArr[I];
        if Look.Vignette > 0 then
          begin
            DX := (X - Cx) / MaxD;
            DY := (Y - Cy) / MaxD;
            Dist2 := DX * DX + DY * DY;
            VF := 1.0 - (Look.Vignette / 100.0) * Dist2 * 1.35;
            if VF < 0.05 then VF := 0.05;
            R := EnsureRange(Round(R * VF), 0, 255);
            G := EnsureRange(Round(G * VF), 0, 255);
            B := EnsureRange(Round(B * VF), 0, 255);
          end;
        Dst.Pixel[X, Y] := RColor(R, G, B, 255);
      end;
end;

function ZRRotateRaster(Src: TMRaster; Clockwise: Boolean): TMRaster;
var
  W, H, X, Y, NX, NY, R, G, B: Integer;
begin
  Result := nil;
  if Src = nil then Exit;
  W := Src.Width; H := Src.Height;
  Result := TMRaster.Create;
  Result.SetSize(H, W);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      begin
        if Clockwise then
          begin
            NX := H - 1 - Y;
            NY := X;
          end
        else
          begin
            NX := Y;
            NY := W - 1 - X;
          end;
        R := Src.PixelRed[X, Y];
        G := Src.PixelGreen[X, Y];
        B := Src.PixelBlue[X, Y];
        Result.Pixel[NX, NY] := RColor(R, G, B, 255);
      end;
end;

function ZRFlipRaster(Src: TMRaster; Horizontal: Boolean): TMRaster;
var
  W, H, X, Y, NX, NY, R, G, B: Integer;
begin
  Result := nil;
  if Src = nil then Exit;
  W := Src.Width; H := Src.Height;
  Result := TMRaster.Create;
  Result.SetSize(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      begin
        if Horizontal then
          begin
            NX := W - 1 - X;
            NY := Y;
          end
        else
          begin
            NX := X;
            NY := H - 1 - Y;
          end;
        R := Src.PixelRed[X, Y];
        G := Src.PixelGreen[X, Y];
        B := Src.PixelBlue[X, Y];
        Result.Pixel[NX, NY] := RColor(R, G, B, 255);
      end;
end;

procedure ZRRasterToBitmap(R: TMRaster; ABitmap: TBitmap);
var
  W, H, X, Y: Integer;
  Row: PByte;
  Rd, Gr, Bl: Byte;
begin
  if (R = nil) or (ABitmap = nil) then Exit;
  W := R.Width; H := R.Height;
  ABitmap.PixelFormat := pf24bit;
  ABitmap.SetSize(W, H);
  for Y := 0 to H - 1 do
    begin
      Row := ABitmap.ScanLine[Y];
      for X := 0 to W - 1 do
        begin
          Rd := R.PixelRed[X, Y];
          Gr := R.PixelGreen[X, Y];
          Bl := R.PixelBlue[X, Y];
          Row[X * 3 + 0] := Bl;
          Row[X * 3 + 1] := Gr;
          Row[X * 3 + 2] := Rd;
        end;
    end;
end;

function ZRPresetLook(const AName: string): TZSDRasterLook;
begin
  Result := ZLookDefault;
  if AName = 'natural' then
    begin
      Result.Brightness := 8; Result.Contrast := 6; Result.Saturation := 8;
    end
  else if AName = 'film' then
    begin
      Result.Contrast := 18; Result.Saturation := -12; Result.Vignette := 28;
    end
  else if AName = 'warm' then
    begin
      Result.Brightness := 6; Result.Saturation := 14; Result.BlurRadius := 1;
    end
  else if AName = 'cool' then
    begin
      Result.Contrast := 10; Result.Saturation := 6; Result.Brightness := 4;
    end;
end;

end.