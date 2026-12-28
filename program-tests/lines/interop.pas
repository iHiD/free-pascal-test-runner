unit Interop;

{$mode ObjFPC}{$H+}

interface

// Sends a call with the line of the student's code that made it, and returns the reply's value.
// Frame is get_frame in the world's function that the student's code called.
function Exec(const Name: string; Frame: Pointer; const Args: array of string): string;

// Turn a number or a boolean into the text that a call sends.
function ToText(Value: Int64): string; overload;
function ToText(Value: Boolean): string; overload;

// Reads the number in a reply.
function Number(const Value: string): Integer;

implementation

uses BaseUnix, SysUtils, lnfodwrf;

var
  Calls, Replies: Text;

// No finally block, finalization section or exit procedure in the student's code runs after FpExit.
procedure Stop(Code: Integer);
begin
  {$I-}
  Flush(Output);
  Flush(ErrOutput);
  {$I+}
  FpExit(Code);
end;

{$if not (defined(CPUX86_64) or defined(CPUAARCH64))}
  {$fatal The interop layer reads the return address from the frame, and knows only x86-64 and AArch64.}
{$endif}

function LineOf(Frame: Pointer): Integer;
var
  Caller: CodePointer;
  Func, Source: ShortString;
  Line: LongInt;
begin
  Result := 0;
  Line := 0;
  // On both processors the return address sits next to the saved frame pointer.
  // get_caller_addr gives the caller's caller on AArch64 in Free Pascal 3.2.2.
  Caller := PCodePointer(Frame + SizeOf(Pointer))^;
  // The return address is the instruction after the call, which can belong to the next line.
  if GetLineInfo(PtrUInt(Caller) - 1, Func, Source, Line) then
    Result := Line;
end;

function Send(const Name: string; Line: Integer; const Args: array of string): string;
var
  Reply, Status: string;
  I, Tab: Integer;
begin
  {$I-}
  Write(Calls, Name, #9, Line);
  for I := Low(Args) to High(Args) do
    Write(Calls, #9, Args[I]);
  WriteLn(Calls);
  Flush(Calls);
  if IOResult <> 0 then
    Stop(1);
  if EOF(Replies) then
    Stop(1);
  ReadLn(Replies, Reply);
  if IOResult <> 0 then
    Stop(1);
  {$I+}

  Tab := Pos(#9, Reply);
  if Tab = 0 then
  begin
    Status := Reply;
    Result := '';
  end
  else
  begin
    Status := Copy(Reply, 1, Tab - 1);
    Result := Copy(Reply, Tab + 1, Length(Reply));
  end;
  if Status = 'done' then
    Stop(0);
  if Status <> 'ok' then
    Stop(1);
end;

function Exec(const Name: string; Frame: Pointer; const Args: array of string): string;
begin
  Result := Send(Name, LineOf(Frame), Args);
end;

function ToText(Value: Int64): string;
begin
  Result := IntToStr(Value);
end;

function ToText(Value: Boolean): string;
begin
  if Value then
    Result := 'true'
  else
    Result := 'false';
end;

function Number(const Value: string): Integer;
begin
  Result := StrToIntDef(Value, 0);
end;

function OpenPipes: Boolean;
var
  CallsPath, RepliesPath: string;
begin
  Result := False;
  CallsPath := GetEnvironmentVariable('INTEROP_CALLS');
  RepliesPath := GetEnvironmentVariable('INTEROP_REPLIES');
  if (CallsPath = '') or (RepliesPath = '') then
    Exit;
  {$I-}
  Assign(Calls, CallsPath);
  Rewrite(Calls);
  if IOResult <> 0 then
    Exit;
  Assign(Replies, RepliesPath);
  Reset(Replies);
  Result := IOResult = 0;
  {$I+}
end;

// The program reports that it started before its first line runs, even if it never makes a call.
initialization
  if not OpenPipes then
  begin
    WriteLn(ErrOutput, 'INTEROP_CALLS and INTEROP_REPLIES must name the two pipes.');
    FpExit(1);
  end;
  Send('program_started', 0, []);

end.
