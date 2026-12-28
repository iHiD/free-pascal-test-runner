unit worlds_stdout;

{$mode ObjFPC}{$H+}

// bin/build-program.sh loads this unit with -Fa, as if main.pas named it first
// in its uses clause. It puts its own driver on Output and StdOut, so every
// Write or WriteLn statement in the program sends @stdout_written on the calls
// pipe with the line of main.pas that printed, in place of writing to stdout.
//
// Free Pascal calls a text file's FlushFunc at the end of every Write and
// WriteLn statement, and its InOutFunc whenever the buffer fills, so a long
// print is kept until its statement ends and sent as one event. The driver
// walks up the saved frame pointers until it reaches a return address in
// main.pas, so a print inside a helper in main.pas names the helper's line, and
// a print from another unit names the line of main.pas that called into it.

interface

implementation

uses SysUtils, worlds_pipe;

{$if not (defined(CPUX86_64) or defined(CPUAARCH64))}
  {$fatal worlds_stdout reads return addresses from frames, and knows only x86-64 and AArch64.}
{$endif}

const
  MaxFrames = 64;
  SlotsPerFrame = {$ifdef CPUX86_64} 4 {$else} 1 {$endif};

var
  // The text of a print whose statement hasn't ended yet.
  Pending: RawByteString = '';

// The line of main.pas that the program is running, found from the frames
// above this function, or 0 if no frame is in main.pas.
function PrintingLine: LongInt;
var
  Frame, Next: Pointer;
  Func: ShortString;
  Line: LongInt;
  Depth, Slot: Integer;
begin
  Result := 0;
  Frame := get_frame;
  for Depth := 1 to MaxFrames do
  begin
    if Frame = nil then
      Exit;
    // On both processors the return address sits next to the saved frame
    // pointer. On x86-64 the RTL's fpc_Write_End and fpc_Writeln_End set up no
    // frame of their own, so the return address into main.pas sits a few
    // slots further up, after the registers they save.
    for Slot := 1 to SlotsPerFrame do
    begin
      Line := MainLineOf(PCodePointer(Frame + Slot * SizeOf(Pointer))^, Func);
      if Line > 0 then
        Exit(Line);
    end;
    Next := PPointer(Frame)^;
    // Frames sit higher on the stack the further out they are.
    if PtrUInt(Next) <= PtrUInt(Frame) then
      Exit;
    Frame := Next;
  end;
end;

procedure TakeBuffer(var T: TextRec);
var
  Start: SizeInt;
begin
  if T.BufPos = 0 then
    Exit;
  Start := Length(Pending);
  SetLength(Pending, Start + T.BufPos);
  Move(T.BufPtr^[0], Pending[Start + 1], T.BufPos);
  T.BufPos := 0;
end;

procedure SendPending(Handle: THandle);
var
  Line: LongInt;
begin
  if Pending = '' then
    Exit;
  if HasPipe then
  begin
    Line := PrintingLine;
    if Line > 0 then
      SendEvent(['@stdout_written', IntToStr(Line), Pending])
    else
      SendEvent(['@stdout_written', '', Pending]);
  end
  else
    WriteAll(Handle, Pending);
  Pending := '';
end;

procedure BufferFull(var T: TextRec);
begin
  TakeBuffer(T);
end;

procedure StatementEnded(var T: TextRec);
begin
  TakeBuffer(T);
  SendPending(T.Handle);
end;

procedure Hook(var F: Text);
begin
  if TextRec(F).Mode <> fmOutput then
    Exit;
  TextRec(F).InOutFunc := @BufferFull;
  TextRec(F).FlushFunc := @StatementEnded;
end;

initialization
  Hook(Output);
  Hook(StdOut);

// An explicit Flush calls InOutFunc, and only finds text here if a print
// raised an exception part way through.
finalization
  SendPending(StdOutputHandle);

end.
