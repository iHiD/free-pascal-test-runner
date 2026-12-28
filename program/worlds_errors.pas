unit worlds_errors;

{$mode ObjFPC}{$H+}

// bin/build-program.sh loads this unit with -Fa, as if main.pas named it first
// in its uses clause. SysUtils turns every run-time error into an exception,
// and Free Pascal passes any exception that nothing catches to ExceptProc. This
// unit's handler sends @error_raised with the exception's class and message,
// and @error_frame_added for each place in main.pas on its stack. Then the
// usual handler prints the crash report to error output and the program stops
// with exit code 217.

interface

implementation

uses SysUtils, worlds_pipe;

var
  UsualHandler: TExceptProc;

// The address of an error is a return address when the RTL found the error
// (a range check, or input and output), and the address of the instruction
// itself for a raise statement or a signal (an access violation, a division by
// zero). The instruction before a return address is a call.
function FollowsCall(Addr: CodePointer): Boolean;
begin
  {$if defined(CPUX86_64)}
  Result := PByte(Addr - 5)^ = $E8;
  {$else}
  Result := ((PLongWord(Addr - 4)^ and $FC000000) = $94000000)
    or ((PLongWord(Addr - 4)^ and $FFFFFC1F) = $D63F0000);
  {$endif}
end;

function ErrorAddressLine(Addr: CodePointer; out Func: ShortString): LongInt;
begin
  Func := '';
  if PtrUInt(Addr) < 4096 then
    Exit(0);
  if FollowsCall(Addr) then
    Result := MainLineOf(Addr, Func)
  else
    // MainLineOf looks up the byte before the address it is given, and the
    // first byte of an instruction can count as the line before.
    Result := MainLineOf(Addr + 2, Func);
end;

// A failed Assert puts its file and line at the end of its message, as in
// "Expected a wall (main.pas, line 9)".
function AssertionLine(const Message: RawByteString): LongInt;
var
  Start: SizeInt;
begin
  Result := 0;
  Start := Pos('(main.pas, line ', Message);
  if (Start > 0) and (Message[Length(Message)] = ')') then
    Result := StrToIntDef(Copy(Message, Start + 16, Length(Message) - Start - 16), 0);
end;

procedure SendError(Obj: TObject; Addr: CodePointer; FrameCount: LongInt; Frames: PCodePointer);
var
  ClassText, Message, LineText: RawByteString;
  Func: ShortString;
  Addresses: array of CodePointer;
  Line, ErrorLine: LongInt;
  I: Integer;
begin
  if Obj is Exception then
    Message := Exception(Obj).Message
  else
    Message := '';
  if Obj <> nil then
    ClassText := Obj.ClassName
  else
    ClassText := '';

  SetLength(Addresses, FrameCount + 1);
  Addresses[0] := Addr;
  for I := 0 to FrameCount - 1 do
    Addresses[I + 1] := Frames[I];

  // The error's line is the innermost place in main.pas, so an error inside the
  // world's unit or the RTL names the line of main.pas that called into it.
  ErrorLine := ErrorAddressLine(Addr, Func);
  for I := 1 to High(Addresses) do
  begin
    if ErrorLine > 0 then
      Break;
    ErrorLine := MainLineOf(Addresses[I], Func);
  end;
  if ErrorLine = 0 then
    ErrorLine := AssertionLine(Message);
  if ErrorLine > 0 then
    LineText := IntToStr(ErrorLine)
  else
    LineText := '';
  if ErrorLine > 0 then
    SendEvent(['@error_raised', 'runtime', LineText, ClassText, Message, 'file', 'main.pas'])
  else
    SendEvent(['@error_raised', 'runtime', LineText, ClassText, Message]);

  for I := 0 to High(Addresses) do
  begin
    if I = 0 then
      Line := ErrorAddressLine(Addr, Func)
    else
      Line := MainLineOf(Addresses[I], Func);
    if Line > 0 then
      SendEvent(['@error_frame_added', IntToStr(Line), 'main.pas', LowerCase(Func)]);
  end;
end;

procedure Unhandled(Obj: TObject; Addr: CodePointer; FrameCount: LongInt; Frames: PCodePointer);
begin
  // Prints made before the error come first.
  {$I-}
  Flush(Output);
  {$I+}
  if HasPipe then
    SendError(Obj, Addr, FrameCount, Frames);
  WriteErrorsToStdErr := True;
  if UsualHandler <> nil then
    UsualHandler(Obj, Addr, FrameCount, Frames);
end;

initialization
  UsualHandler := ExceptProc;
  ExceptProc := @Unhandled;

end.
