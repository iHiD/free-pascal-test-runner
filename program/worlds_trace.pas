unit worlds_trace;

{$mode ObjFPC}{$H+}

// The line tracer for the copy of main.pas written by program/worlds_rewrite.pas.
// bin/build-program.sh loads this unit with -Fa, as if the copy named it first
// in its uses clause.
//
// The rewriter puts a call to WorldsLine before each statement, or wraps a
// statement as "with WorldsAt(12)^ do" where it is the only statement of an
// if, a loop or a case label. Each routine starts with WorldsEnter and a
// WorldsWatch for each parameter and local variable, and ends with WorldsLeave
// in a finally block. The program's begin block also watches the global
// variables, with WorldsGlobal.
//
// At each line, the tracer formats every watched variable of the current
// routine and every global, and sends @variable_changed for each one that is
// different from last time, naming the routine's previous line. Then it sends
// @line_started. A statement that assigns to a variable names it, so the next
// line reports it even when the value is the same as before.

interface

type
  TWorldsNothing = record
  end;
  PWorldsNothing = ^TWorldsNothing;

procedure WorldsEnter(Line: LongInt);
procedure WorldsWatch(const Name: ShortString; Address: Pointer; Info: Pointer;
  const Fields: ShortString; IsParameter: Boolean);
procedure WorldsGlobal(const Name: ShortString; Address: Pointer; Info: Pointer;
  const Fields: ShortString);
procedure WorldsLeave;

procedure WorldsLine(Line: LongInt); overload;
procedure WorldsLine(Line: LongInt; const Assigned: ShortString); overload;
function WorldsAt(Line: LongInt): PWorldsNothing; overload;
function WorldsAt(Line: LongInt; const Assigned: ShortString): PWorldsNothing; overload;
function WorldsCheck(Line: LongInt): Boolean;

implementation

uses SysUtils, TypInfo, worlds_pipe;

const
  LineLimit = 10000;
  MaxValueLength = 200;
  MaxElements = 100;
  MaxDepth = 4;
  // No formatted value can be this, so a parameter is reported on the routine's first line.
  NotYetSeen = #0;

type
  TWatch = record
    Name, LowerName, Fields: ShortString;
    Address: Pointer;
    Info: PTypeInfo;
    Last: RawByteString;
    // The routine whose last statement assigned the variable, counted from 1, or 0.
    ForcedBy: Integer;
  end;

  TFrame = record
    LastLine: LongInt;
    FirstWatch: Integer;
    // The number of lines sent by any routine when this one last sent its own.
    LastCount: Int64;
  end;

var
  Watches: array of TWatch;
  WatchCount: Integer = 0;
  Globals: array of TWatch;
  GlobalCount: Integer = 0;
  Frames: array of TFrame;
  FrameCount: Integer = 0;
  LinesSent: Int64 = 0;
  Stopped: Boolean = False;
  Nothing: TWorldsNothing;
  Settings: TFormatSettings;

function FormatValue(Address: Pointer; Info: PTypeInfo; const Fields: ShortString; Depth: Integer): RawByteString; forward;

function Quote(const Text: RawByteString): RawByteString;
begin
  Result := '''' + StringReplace(Text, '''', '''''', [rfReplaceAll]) + '''';
end;

function ReadOrdinal(Address: Pointer; OrdType: TOrdType): Int64;
begin
  case OrdType of
    otSByte: Result := PShortInt(Address)^;
    otUByte: Result := PByte(Address)^;
    otSWord: Result := PSmallInt(Address)^;
    otUWord: Result := PWord(Address)^;
    otSLong: Result := PLongInt(Address)^;
    otULong: Result := PLongWord(Address)^;
    otSQWord: Result := PInt64(Address)^;
    otUQWord: Result := Int64(PQWord(Address)^);
  else
    Result := 0;
  end;
end;

function OrdinalSize(OrdType: TOrdType): Integer;
begin
  case OrdType of
    otSByte, otUByte: Result := 1;
    otSWord, otUWord: Result := 2;
    otSLong, otULong: Result := 4;
  else
    Result := 8;
  end;
end;

function FormatOrdinal(Value: Int64; Info: PTypeInfo): RawByteString;
var
  Data: PTypeData;
begin
  Data := GetTypeData(Info);
  case Info^.Kind of
    tkBool:
      if Value <> 0 then
        Result := 'true'
      else
        Result := 'false';
    tkChar, tkWChar:
      if (Value >= 32) and (Value < 127) then
        Result := Quote(Chr(Value))
      else
        Result := '#' + IntToStr(Value);
    tkEnumeration:
      if (Value >= Data^.MinValue) and (Value <= Data^.MaxValue) then
        Result := GetEnumName(Info, Value)
      else
        Result := IntToStr(Value);
  else
    Result := IntToStr(Value);
  end;
end;

function FormatFloat(Address: Pointer; FloatType: TFloatType): RawByteString;
begin
  case FloatType of
    ftSingle: Result := FloatToStr(PSingle(Address)^, Settings);
    ftDouble: Result := FloatToStr(PDouble(Address)^, Settings);
    ftExtended: Result := FloatToStr(PExtended(Address)^, Settings);
    ftComp: Result := FloatToStr(PComp(Address)^, Settings);
    ftCurr: Result := FloatToStr(PCurrency(Address)^, Settings);
  else
    Result := '?';
  end;
end;

function FormatSet(Address: Pointer; Info: PTypeInfo): RawByteString;
var
  Data, ElementData: PTypeData;
  Element: PTypeInfo;
  Value, First: Int64;
begin
  Data := GetTypeData(Info);
  Element := Data^.CompType;
  ElementData := GetTypeData(Element);
  // A set stores its elements as bits, from a whole byte at or below the lowest element.
  First := ElementData^.MinValue and not 7;
  Result := '';
  for Value := ElementData^.MinValue to ElementData^.MaxValue do
  begin
    if (Value - First) div 8 >= Data^.SetSize then
      Break;
    if (PByte(Address)[(Value - First) div 8] and (1 shl ((Value - First) mod 8))) <> 0 then
    begin
      if Result <> '' then
        Result := Result + ', ';
      Result := Result + FormatOrdinal(Value, Element);
    end;
  end;
  Result := '[' + Result + ']';
end;

function FormatElements(Address: Pointer; Count, Size: SizeInt; Element: PTypeInfo; Depth: Integer): RawByteString;
var
  I: SizeInt;
begin
  Result := '';
  for I := 0 to Count - 1 do
  begin
    if I > 0 then
      Result := Result + ', ';
    if (I >= MaxElements) or (Length(Result) > MaxValueLength) then
    begin
      Result := Result + '...';
      Break;
    end;
    Result := Result + FormatValue(Address + I * Size, Element, '', Depth + 1);
  end;
  Result := '[' + Result + ']';
end;

// Free Pascal keeps an array with several dimensions as one list of elements,
// and its type information doesn't give the length of each dimension. The
// rewriter passes the lengths it read from the declaration, as "#2,3", so each
// dimension is shown as a list of the dimensions inside it. Without them, the
// elements are shown as one list.
function FormatStaticArray(Address: Pointer; Data: PTypeData; const Fields: ShortString; Depth: Integer): RawByteString;
var
  Lengths: TStringArray;
  Counts: array of SizeInt;
  ElementSize, Total: SizeInt;
  I: Integer;

  function Dimension(At: Pointer; Index: Integer): RawByteString;
  var
    Inner, J: SizeInt;
    K: Integer;
  begin
    if Index = High(Counts) then
      Exit(FormatElements(At, Counts[Index], ElementSize, Data^.ArrayData.ElType, Depth + Index));
    Inner := 1;
    for K := Index + 1 to High(Counts) do
      Inner := Inner * Counts[K];
    Result := '';
    for J := 0 to Counts[Index] - 1 do
    begin
      if J > 0 then
        Result := Result + ', ';
      if Length(Result) > MaxValueLength then
      begin
        Result := Result + '...';
        Break;
      end;
      Result := Result + Dimension(At + J * Inner * ElementSize, Index + 1);
    end;
    Result := '[' + Result + ']';
  end;

begin
  ElementSize := Data^.ArrayData.Size div Data^.ArrayData.ElCount;
  SetLength(Counts, 0);
  if (Data^.ArrayData.DimCount > 1) and (Copy(Fields, 1, 1) = '#') then
  begin
    Lengths := String(Copy(Fields, 2, Length(Fields))).Split(',');
    SetLength(Counts, Length(Lengths));
    Total := 1;
    for I := 0 to High(Lengths) do
    begin
      Counts[I] := StrToIntDef(Lengths[I], 0);
      Total := Total * Counts[I];
    end;
    if (Total <> Data^.ArrayData.ElCount) or (Length(Counts) <> Data^.ArrayData.DimCount) then
      SetLength(Counts, 0);
  end;
  if Length(Counts) = 0 then
    Exit(FormatElements(Address, Data^.ArrayData.ElCount, ElementSize, Data^.ArrayData.ElType, Depth));
  Result := Dimension(Address, 0);
end;

function FormatRecord(Address: Pointer; Info: PTypeInfo; const Fields: ShortString; Depth: Integer): RawByteString;
var
  Data: PTypeData;
  Field: PManagedField;
  Names: TStringArray;
  I: Integer;
begin
  Data := GetTypeData(Info);
  Field := PManagedField(AlignTypeData(Pointer(@Data^.TotalFieldCount) + SizeOf(Data^.TotalFieldCount)));
  Names := String(Fields).Split(',');
  if Length(Names) <> Data^.TotalFieldCount then
    SetLength(Names, 0);
  Result := '';
  for I := 0 to Data^.TotalFieldCount - 1 do
  begin
    if I > 0 then
      Result := Result + '; ';
    if Length(Names) > 0 then
      Result := Result + Names[I] + ': ';
    Result := Result + FormatValue(Address + Field^.FldOffset, Field^.TypeRef, '', Depth + 1);
    Inc(Field);
  end;
  Result := '(' + Result + ')';
end;

function FormatValue(Address: Pointer; Info: PTypeInfo; const Fields: ShortString; Depth: Integer): RawByteString;
var
  Data: PTypeData;
  Elements: Pointer;
  Short: PShortString;
begin
  if (Info = nil) or (Depth > MaxDepth) then
    Exit('...');
  Data := GetTypeData(Info);
  case Info^.Kind of
    tkInteger, tkChar, tkEnumeration, tkBool, tkWChar:
      Result := FormatOrdinal(ReadOrdinal(Address, Data^.OrdType), Info);
    tkInt64:
      Result := IntToStr(PInt64(Address)^);
    tkQWord:
      Result := IntToStr(PQWord(Address)^);
    tkFloat:
      Result := FormatFloat(Address, Data^.FloatType);
    tkSString:
      begin
        Short := PShortString(Address);
        // A short string's length byte is garbage until the string is set.
        if Length(Short^) > Data^.MaxLength then
          Result := Quote(Copy(Short^, 1, Data^.MaxLength))
        else
          Result := Quote(Short^);
      end;
    tkAString, tkLString:
      Result := Quote(PAnsiString(Address)^);
    tkUString:
      Result := Quote(UTF8Encode(PUnicodeString(Address)^));
    tkWString:
      Result := Quote(UTF8Encode(PWideString(Address)^));
    tkSet:
      Result := FormatSet(Address, Info);
    tkArray:
      Result := FormatStaticArray(Address, Data, Fields, Depth);
    tkDynArray:
      begin
        Elements := PPointer(Address)^;
        if Elements = nil then
          Result := '[]'
        else
          Result := FormatElements(Elements, DynArraySize(Elements), Data^.elSize, Data^.ElType2, Depth);
      end;
    tkRecord, tkObject:
      Result := FormatRecord(Address, Info, Fields, Depth);
    tkClass, tkInterface, tkClassRef:
      if PPointer(Address)^ = nil then
        Result := 'nil'
      else
        Result := Info^.Name;
    tkPointer:
      if PPointer(Address)^ = nil then
        Result := 'nil'
      else
        Result := '$' + HexStr(PPointer(Address)^);
    tkProcVar, tkMethod:
      Result := Info^.Name;
  else
    Result := '?';
  end;
end;

function FormatWatch(const Watch: TWatch): RawByteString;
begin
  try
    Result := FormatValue(Watch.Address, Watch.Info, Watch.Fields, 0);
  except
    Result := '?';
  end;
  if Length(Result) > MaxValueLength then
    Result := Copy(Result, 1, MaxValueLength) + '...';
end;

procedure AddWatch(var List: array of TWatch; Index: Integer; const Name: ShortString;
  Address: Pointer; Info: Pointer; const Fields: ShortString);
begin
  List[Index].Name := Name;
  List[Index].LowerName := LowerCase(Name);
  List[Index].Fields := Fields;
  List[Index].Address := Address;
  List[Index].Info := PTypeInfo(Info);
  List[Index].ForcedBy := 0;
end;

// Sends a change for each watched variable in the routine that is running, and
// each global, that has changed since the routine's last line.
function SendChanges: Boolean;
var
  LineText, Value: RawByteString;
  I: Integer;

  procedure Check(var Watch: TWatch);
  begin
    Value := FormatWatch(Watch);
    if (Value <> Watch.Last) or (Watch.ForcedBy = FrameCount) then
    begin
      SendEvent(['@variable_changed', LineText, Watch.Name, Value]);
      Watch.Last := Value;
      Result := True;
    end;
    if Watch.ForcedBy = FrameCount then
      Watch.ForcedBy := 0;
  end;

begin
  Result := False;
  if FrameCount = 0 then
    Exit;
  LineText := IntToStr(Frames[FrameCount - 1].LastLine);
  for I := Frames[FrameCount - 1].FirstWatch to WatchCount - 1 do
    Check(Watches[I]);
  for I := 0 to GlobalCount - 1 do
    Check(Globals[I]);
end;

procedure MarkAssigned(const Assigned: ShortString);
var
  Name: ShortString;
  I: Integer;
begin
  if (Assigned = '') or (FrameCount = 0) then
    Exit;
  Name := LowerCase(Assigned);
  for I := WatchCount - 1 downto Frames[FrameCount - 1].FirstWatch do
    if Watches[I].LowerName = Name then
    begin
      Watches[I].ForcedBy := FrameCount;
      Exit;
    end;
  for I := 0 to GlobalCount - 1 do
    if Globals[I].LowerName = Name then
    begin
      Globals[I].ForcedBy := FrameCount;
      Exit;
    end;
end;

procedure ClearAssigned;
var
  I: Integer;
begin
  for I := Frames[FrameCount - 1].FirstWatch to WatchCount - 1 do
    if Watches[I].ForcedBy = FrameCount then
      Watches[I].ForcedBy := 0;
  for I := 0 to GlobalCount - 1 do
    if Globals[I].ForcedBy = FrameCount then
      Globals[I].ForcedBy := 0;
end;

procedure WorldsEnter(Line: LongInt);
begin
  if Stopped or not HasPipe then
    Exit;
  if FrameCount = Length(Frames) then
    SetLength(Frames, FrameCount * 2 + 16);
  Frames[FrameCount].LastLine := Line;
  Frames[FrameCount].FirstWatch := WatchCount;
  Frames[FrameCount].LastCount := -1;
  Inc(FrameCount);
end;

procedure WorldsWatch(const Name: ShortString; Address: Pointer; Info: Pointer;
  const Fields: ShortString; IsParameter: Boolean);
begin
  if Stopped or not HasPipe then
    Exit;
  if WatchCount = Length(Watches) then
    SetLength(Watches, WatchCount * 2 + 64);
  AddWatch(Watches, WatchCount, Name, Address, Info, Fields);
  if IsParameter then
    Watches[WatchCount].Last := NotYetSeen
  else
    Watches[WatchCount].Last := FormatWatch(Watches[WatchCount]);
  Inc(WatchCount);
end;

procedure WorldsGlobal(const Name: ShortString; Address: Pointer; Info: Pointer;
  const Fields: ShortString);
begin
  if Stopped or not HasPipe then
    Exit;
  if GlobalCount = Length(Globals) then
    SetLength(Globals, GlobalCount * 2 + 16);
  AddWatch(Globals, GlobalCount, Name, Address, Info, Fields);
  Globals[GlobalCount].Last := FormatWatch(Globals[GlobalCount]);
  Inc(GlobalCount);
end;

// The routine's last line has run, so its changes are sent before it returns.
procedure WorldsLeave;
var
  I: Integer;
begin
  if Stopped or not HasPipe or (FrameCount = 0) then
    Exit;
  // If the last statement raised an exception, a variable it assigns to
  // hasn't been set, so it is reported only if it changed.
  if ExceptObject <> nil then
    ClearAssigned;
  SendChanges;
  // A watched string or dynamic array keeps its text until the watch is reused.
  for I := Frames[FrameCount - 1].FirstWatch to WatchCount - 1 do
    Watches[I].Last := '';
  WatchCount := Frames[FrameCount - 1].FirstWatch;
  Dec(FrameCount);
end;

procedure WorldsLine(Line: LongInt; const Assigned: ShortString);
var
  Changed: Boolean;
begin
  if Stopped or not HasPipe or (FrameCount = 0) then
    Exit;
  Changed := SendChanges;
  with Frames[FrameCount - 1] do
  begin
    // A line with several statements, or a loop or an if with its body on
    // one line, is one step until something else happens.
    if Changed or (Line <> LastLine) or (LastCount <> LinesSent) then
    begin
      if LinesSent >= LineLimit then
      begin
        SendEvent(['@lines_stopped', IntToStr(Line)]);
        Stopped := True;
        Exit;
      end;
      SendEvent(['@line_started', IntToStr(Line)]);
      Inc(LinesSent);
      LastLine := Line;
      LastCount := LinesSent;
    end;
  end;
  MarkAssigned(Assigned);
end;

procedure WorldsLine(Line: LongInt);
begin
  WorldsLine(Line, '');
end;

function WorldsAt(Line: LongInt): PWorldsNothing;
begin
  WorldsLine(Line, '');
  Result := @Nothing;
end;

function WorldsAt(Line: LongInt; const Assigned: ShortString): PWorldsNothing;
begin
  WorldsLine(Line, Assigned);
  Result := @Nothing;
end;

function WorldsCheck(Line: LongInt): Boolean;
begin
  WorldsLine(Line, '');
  Result := True;
end;

initialization
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  Settings.ThousandSeparator := ',';

end.
