unit worlds_pipe;

{$mode ObjFPC}{$H+}

// Sends events on the calls pipe for the runner's other units in program/.
// The world's interop unit writes its calls on its own handle to the same pipe,
// and flushes each one, so each event here goes out with one write to keep the
// order.

interface

// True when the program runs with the calls pipe open, from bin/run-program.sh.
function HasPipe: Boolean;

// Sends one event, given as its fields, with a tab between them and the
// pipe's escapes in each field.
procedure SendEvent(const Fields: array of RawByteString);

// Writes text to a file descriptor, all of it.
procedure WriteAll(Fd: LongInt; const Text: RawByteString);

// Puts the pipe's escapes into a field: \t, \n, \r and \\.
function Escape(const Text: RawByteString): RawByteString;

// The line of a return address in main.pas, or 0 if it is in another file.
// Func is set to the name of the function that holds the address.
function MainLineOf(Address: CodePointer; out Func: ShortString): LongInt;

implementation

uses BaseUnix, SysUtils, lnfodwrf;

// bin/run-program.sh opens the calls pipe on this file descriptor.
const
  CallsFd = 9;

var
  PipeOpen: Boolean = False;

function HasPipe: Boolean;
begin
  Result := PipeOpen;
end;

procedure WriteAll(Fd: LongInt; const Text: RawByteString);
var
  Done, Count: TSsize;
begin
  Done := 0;
  while Done < Length(Text) do
  begin
    Count := FpWrite(Fd, Text[Done + 1], Length(Text) - Done);
    if Count <= 0 then
      Exit;
    Inc(Done, Count);
  end;
end;

function Escape(const Text: RawByteString): RawByteString;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(Text) do
    case Text[I] of
      #9: Result := Result + '\t';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
      '\': Result := Result + '\\';
    else
      Result := Result + Text[I];
    end;
end;

procedure SendEvent(const Fields: array of RawByteString);
var
  Event: RawByteString;
  I: Integer;
begin
  if not PipeOpen then
    Exit;
  Event := '';
  for I := Low(Fields) to High(Fields) do
  begin
    if I > Low(Fields) then
      Event := Event + #9;
    Event := Event + Escape(Fields[I]);
  end;
  WriteAll(CallsFd, Event + #10);
end;

function MainLineOf(Address: CodePointer; out Func: ShortString): LongInt;
var
  Source: ShortString;
  Line: LongInt;
begin
  Result := 0;
  Func := '';
  Line := 0;
  if Address = nil then
    Exit;
  // A return address is the instruction after the call, which can belong to the next line.
  if GetLineInfo(PtrUInt(Address) - 1, Func, Source, Line)
    and (Line > 0) and (LowerCase(ExtractFileName(Source)) = 'main.pas') then
    Result := Line;
end;

initialization
  PipeOpen := (GetEnvironmentVariable('INTEROP_CALLS') <> '') and (FpFcntl(CallsFd, F_GETFD) <> -1);

end.
