program worlds_rewrite;

{$mode ObjFPC}{$H+}

// Writes a copy of a program with calls to the line tracer in
// program/worlds_trace.pas added, keeping every line of the original in place.
//
// Usage: worlds_rewrite [--no-variables] <main.pas> <copy>
//
// It reads the program with fcl-passrc, Free Pascal's own parser, which gives
// the row and column where each statement starts. It finds the keywords around
// the statements (each routine's begin and end, a while loop's do, a repeat
// loop's until) in its own list of the file's tokens. Each addition is text put
// in at one of those places, so every statement keeps its line.
//
// - Before a statement in a list: "WorldsLine(12); ".
// - Before the only statement of an if, else, for, with, case label or except
//   handler: "with WorldsAt(12)^ do ". The record behind WorldsAt has no
//   fields, so the with hides no names, and an else still belongs to its if.
// - A while condition becomes "WorldsCheck(12) and (condition)", and an
//   until gets "; WorldsLine(14) " before it, so the line of the check runs
//   each time round.
// - After each routine's begin: WorldsEnter with the routine's line, a
//   WorldsWatch for each parameter and local variable, and "try". Before its
//   end: "finally WorldsLeave end". The program's begin block also adds a
//   WorldsGlobal for each global variable.
// - A statement that assigns to a variable passes its name, so the tracer
//   reports it after the statement even if the value didn't change.
//
// With --no-variables it adds lines only, for a program where a watch doesn't
// compile. It exits with 1 if the program can't be read, or uses a mode
// without exceptions or Result.

uses Classes, SysUtils, Generics.Collections, PasTree, PParser, PScanner;

type
  TPosition = record
    Row, Column: Integer;
  end;

  TEngine = class(TPasTreeContainer)
  public
    Positions: specialize TDictionary<TPasElement, TPosition>;
    TypeDecls: specialize TDictionary<String, TPasType>;
    constructor Create;
    destructor Destroy; override;
    function CreateElement(AClass: TPTreeElement; const AName: String;
      AParent: TPasElement; AVisibility: TPasMemberVisibility;
      const ASourceFilename: String; ASourceLinenumber: Integer): TPasElement; overload; override;
    function CreateElement(AClass: TPTreeElement; const AName: String;
      AParent: TPasElement; AVisibility: TPasMemberVisibility;
      const ASrcPos: TPasSourcePos; TypeParams: TFPList = nil): TPasElement; overload; override;
    function FindElement(const AName: String): TPasElement; override;
  end;

  TToken = record
    Text: String; // lower case for words, the character for symbols
    Row, Column: Integer;
    Offset: Integer; // of the first character, from 1
    EndOffset: Integer; // just after the last character
  end;

  TInsertion = record
    Offset, Order: Integer;
    Text: String;
  end;

var
  Engine: TEngine;
  Source: String;
  LineStarts: array of Integer;
  Tokens: array of TToken;
  Insertions: array of TInsertion;
  WatchVariables: Boolean = True;

constructor TEngine.Create;
begin
  inherited Create;
  Positions := specialize TDictionary<TPasElement, TPosition>.Create;
  TypeDecls := specialize TDictionary<String, TPasType>.Create;
end;

destructor TEngine.Destroy;
begin
  Positions.Free;
  TypeDecls.Free;
  inherited Destroy;
end;

function TEngine.CreateElement(AClass: TPTreeElement; const AName: String;
  AParent: TPasElement; AVisibility: TPasMemberVisibility;
  const ASourceFilename: String; ASourceLinenumber: Integer): TPasElement;
begin
  Result := AClass.Create(AName, AParent);
  Result.Visibility := AVisibility;
  Result.SourceFilename := ASourceFilename;
  Result.SourceLinenumber := ASourceLinenumber;
end;

function TEngine.CreateElement(AClass: TPTreeElement; const AName: String;
  AParent: TPasElement; AVisibility: TPasMemberVisibility;
  const ASrcPos: TPasSourcePos; TypeParams: TFPList): TPasElement;
var
  Position: TPosition;
begin
  Result := inherited CreateElement(AClass, AName, AParent, AVisibility, ASrcPos, TypeParams);
  Position.Row := ASrcPos.Row;
  Position.Column := ASrcPos.Column;
  Positions.AddOrSetValue(Result, Position);
  if ((Result is TPasRecordType) or (Result is TPasArrayType)) and (AName <> '') then
    TypeDecls.AddOrSetValue(LowerCase(AName), TPasType(Result));
end;

function TEngine.FindElement(const AName: String): TPasElement;
begin
  Result := nil;
end;

{ Tokens }

procedure ReadTokens;
var
  I, Row, LineStart, Start: Integer;
  C: Char;

  procedure Add(StartAt, EndAt: Integer; const Text: String);
  var
    Token: TToken;
  begin
    Token.Text := Text;
    Token.Offset := StartAt;
    Token.EndOffset := EndAt;
    Token.Row := Row;
    Token.Column := StartAt - LineStart + 1;
    SetLength(Tokens, Length(Tokens) + 1);
    Tokens[High(Tokens)] := Token;
  end;

  procedure NewLine;
  begin
    Inc(Row);
    LineStart := I + 1;
    SetLength(LineStarts, Row + 1);
    LineStarts[Row] := LineStart;
  end;

  // Skips to just after Closing, counting the lines on the way.
  procedure SkipPast(const Closing: String);
  begin
    while I <= Length(Source) do
    begin
      if Copy(Source, I, Length(Closing)) = Closing then
      begin
        Inc(I, Length(Closing));
        Exit;
      end;
      if Source[I] = #10 then
        NewLine;
      Inc(I);
    end;
  end;

begin
  Row := 1;
  LineStart := 1;
  SetLength(LineStarts, 2);
  LineStarts[1] := 1;
  I := 1;
  while I <= Length(Source) do
  begin
    C := Source[I];
    if C = #10 then
    begin
      NewLine;
      Inc(I);
    end
    else if C in [' ', #9, #13] then
      Inc(I)
    else if C = '{' then
      SkipPast('}')
    else if (C = '(') and (Copy(Source, I, 2) = '(*') then
      SkipPast('*)')
    else if (C = '/') and (Copy(Source, I, 2) = '//') then
    begin
      while (I <= Length(Source)) and (Source[I] <> #10) do
        Inc(I);
    end
    else if C = '''' then
    begin
      Start := I;
      Inc(I);
      while I <= Length(Source) do
      begin
        if Source[I] = '''' then
        begin
          if (I < Length(Source)) and (Source[I + 1] = '''') then
            Inc(I, 2)
          else
            Break;
        end
        else if Source[I] = #10 then
          Break
        else
          Inc(I);
      end;
      Inc(I);
      Add(Start, I, '''');
    end
    else if C in ['A'..'Z', 'a'..'z', '_', '&'] then
    begin
      Start := I;
      // &begin is an identifier named begin, not the keyword.
      if C = '&' then
        Inc(I);
      while (I <= Length(Source)) and (Source[I] in ['A'..'Z', 'a'..'z', '0'..'9', '_']) do
        Inc(I);
      if C = '&' then
        Add(Start, I, '&')
      else
        Add(Start, I, LowerCase(Copy(Source, Start, I - Start)));
    end
    else if C in ['0'..'9', '$', '%', '#'] then
    begin
      Start := I;
      Inc(I);
      while (I <= Length(Source)) and (Source[I] in ['0'..'9', 'A'..'F', 'a'..'f', '_']) do
        Inc(I);
      Add(Start, I, '0');
    end
    else
    begin
      Add(I, I + 1, C);
      Inc(I);
    end;
  end;
end;

function OffsetOf(Row, Column: Integer): Integer;
begin
  Result := LineStarts[Row] + Column - 1;
end;

// The index of the first token at or after an offset.
function TokenAt(Offset: Integer): Integer;
begin
  Result := 0;
  while (Result <= High(Tokens)) and (Tokens[Result].Offset < Offset) do
    Inc(Result);
end;

// The index of the last token named Word that starts at or before an offset.
function LastWordBefore(const Word: String; Offset: Integer): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(Tokens) do
  begin
    if Tokens[I].Offset > Offset then
      Break;
    if Tokens[I].Text = Word then
      Result := I;
  end;
end;

// The index of the end that closes the block opened by the token at Index.
function MatchingEnd(Index: Integer): Integer;
var
  Depth: Integer;
begin
  Depth := 0;
  for Result := Index to High(Tokens) do
  begin
    case Tokens[Result].Text of
      'begin', 'case', 'try', 'asm', 'record', 'object':
        Inc(Depth);
      'end':
        begin
          Dec(Depth);
          if Depth = 0 then
            Exit;
        end;
    end;
  end;
  Result := -1;
end;

// The index of the first Word after Index outside brackets, stopping at the
// end of a statement.
function NextWordOutsideBrackets(const Word: String; Index: Integer): Integer;
var
  Depth, I: Integer;
begin
  Depth := 0;
  for I := Index + 1 to High(Tokens) do
  begin
    case Tokens[I].Text of
      '(', '[': Inc(Depth);
      ')', ']': Dec(Depth);
      ';': if Depth <= 0 then Exit(-1);
    else
      if (Depth <= 0) and (Tokens[I].Text = Word) then
        Exit(I);
    end;
  end;
  Result := -1;
end;

// The index of the until that closes the repeat at Index.
function MatchingUntil(Index: Integer): Integer;
var
  Depth: Integer;
begin
  Depth := 0;
  for Result := Index to High(Tokens) do
  begin
    if Tokens[Result].Text = 'repeat' then
      Inc(Depth)
    else if Tokens[Result].Text = 'until' then
    begin
      Dec(Depth);
      if Depth = 0 then
        Exit;
    end;
  end;
  Result := -1;
end;

{ Insertions }

procedure Insert(Offset: Integer; const Text: String);
var
  Insertion: TInsertion;
begin
  Insertion.Offset := Offset;
  Insertion.Order := Length(Insertions);
  Insertion.Text := Text;
  SetLength(Insertions, Length(Insertions) + 1);
  Insertions[High(Insertions)] := Insertion;
end;

function PositionOf(El: TPasElement; out Position: TPosition): Boolean;
begin
  Result := (El <> nil) and Engine.Positions.TryGetValue(El, Position)
    and (Position.Row >= 1) and (Position.Row < Length(LineStarts));
end;

function Quoted(const Text: String): String;
begin
  Result := '''' + StringReplace(Text, '''', '''''', [rfReplaceAll]) + '''';
end;

{ Statements }

// The variable that a statement sets, such as Steps in "Steps := 3", Cells in
// "Cells[2] := 1" and Result in "Exit(5)", or '' if there is none.
function AssignedName(El: TPasImplElement): String;
var
  Expr: TPasExpr;
begin
  Result := '';
  // Exit(5) sets Result.
  if (El is TPasImplSimple) and (TPasImplSimple(El).Expr is TParamsExpr) then
  begin
    Expr := TParamsExpr(TPasImplSimple(El).Expr).Value;
    if (Expr is TPrimitiveExpr) and (LowerCase(TPrimitiveExpr(Expr).Value) = 'exit')
      and (Length(TParamsExpr(TPasImplSimple(El).Expr).Params) = 1) then
      Result := 'Result';
    Exit;
  end;
  if not (El is TPasImplAssign) then
    Exit;
  Expr := TPasImplAssign(El).Left;
  while Expr <> nil do
  begin
    if Expr is TParamsExpr then
      Expr := TParamsExpr(Expr).Value
    else if (Expr is TBinaryExpr) and (TBinaryExpr(Expr).OpCode = eopSubIdent) then
      Expr := TBinaryExpr(Expr).Left
    else
      Break;
  end;
  if (Expr is TPrimitiveExpr) and (TPrimitiveExpr(Expr).Kind = pekIdent) then
    Result := TPrimitiveExpr(Expr).Value
  else if Expr is TSelfExpr then
    Result := '';
end;

function LineCall(const Name: String; Row: Integer; El: TPasImplElement): String;
var
  Assigned: String;
begin
  Assigned := AssignedName(El);
  if Assigned <> '' then
    Result := Name + '(' + IntToStr(Row) + ', ' + Quoted(Assigned) + ')'
  else
    Result := Name + '(' + IntToStr(Row) + ')';
end;

procedure TraceStatement(El: TPasImplElement; InList: Boolean); forward;

procedure TraceList(Block: TPasImplBlock);
var
  I: Integer;
begin
  for I := 0 to Block.Elements.Count - 1 do
    TraceStatement(TPasImplElement(Block.Elements[I]), True);
end;

procedure TraceWhile(El: TPasImplWhileDo; const Position: TPosition);
var
  WhileIndex, DoIndex: Integer;
begin
  WhileIndex := TokenAt(OffsetOf(Position.Row, Position.Column));
  if (WhileIndex > High(Tokens)) or (Tokens[WhileIndex].Text <> 'while') then
    Exit;
  DoIndex := NextWordOutsideBrackets('do', WhileIndex);
  if DoIndex < 0 then
    Exit;
  Insert(Tokens[WhileIndex].EndOffset, ' WorldsCheck(' + IntToStr(Position.Row) + ') and (');
  Insert(Tokens[DoIndex].Offset, ') ');
end;

procedure TraceUntil(El: TPasImplRepeatUntil; const Position: TPosition);
var
  RepeatIndex, UntilIndex: Integer;
begin
  RepeatIndex := TokenAt(OffsetOf(Position.Row, Position.Column));
  if (RepeatIndex > High(Tokens)) or (Tokens[RepeatIndex].Text <> 'repeat') then
    Exit;
  UntilIndex := MatchingUntil(RepeatIndex);
  if UntilIndex < 0 then
    Exit;
  Insert(Tokens[UntilIndex].Offset, '; WorldsLine(' + IntToStr(Tokens[UntilIndex].Row) + ') ');
end;

procedure TraceStatement(El: TPasImplElement; InList: Boolean);
var
  Position: TPosition;
  Try_: TPasImplTry;
  I: Integer;
begin
  if (El = nil) or (El is TPasImplCommand) or (El is TPasImplLabelMark)
    or (El is TPasImplAsmStatement) then
    Exit;
  if El is TPasImplBeginBlock then
  begin
    TraceList(TPasImplBlock(El));
    Exit;
  end;
  if not PositionOf(El, Position) then
    Exit;

  // A while loop's check, and a repeat loop's statements, send its lines.
  if not ((El is TPasImplWhileDo) or (El is TPasImplRepeatUntil)) then
  begin
    if InList then
      Insert(OffsetOf(Position.Row, Position.Column), LineCall('WorldsLine', Position.Row, El) + '; ')
    else
      Insert(OffsetOf(Position.Row, Position.Column), 'with ' + LineCall('WorldsAt', Position.Row, El) + '^ do ');
  end;

  if El is TPasImplIfElse then
  begin
    TraceStatement(TPasImplIfElse(El).IfBranch, False);
    TraceStatement(TPasImplIfElse(El).ElseBranch, False);
  end
  else if El is TPasImplWhileDo then
  begin
    TraceWhile(TPasImplWhileDo(El), Position);
    TraceStatement(TPasImplWhileDo(El).Body, False);
  end
  else if El is TPasImplForLoop then
    TraceStatement(TPasImplForLoop(El).Body, False)
  else if El is TPasImplWithDo then
    TraceStatement(TPasImplWithDo(El).Body, False)
  else if El is TPasImplRepeatUntil then
  begin
    TraceList(TPasImplBlock(El));
    TraceUntil(TPasImplRepeatUntil(El), Position);
  end
  else if El is TPasImplCaseOf then
  begin
    for I := 0 to TPasImplCaseOf(El).Elements.Count - 1 do
      if TObject(TPasImplCaseOf(El).Elements[I]) is TPasImplCaseStatement then
        TraceStatement(TPasImplCaseStatement(TPasImplCaseOf(El).Elements[I]).Body, False)
      else if TObject(TPasImplCaseOf(El).Elements[I]) is TPasImplCaseElse then
        TraceList(TPasImplBlock(TPasImplCaseOf(El).Elements[I]));
  end
  else if El is TPasImplTry then
  begin
    Try_ := TPasImplTry(El);
    TraceList(Try_);
    if Try_.FinallyExcept <> nil then
      for I := 0 to Try_.FinallyExcept.Elements.Count - 1 do
        if TObject(Try_.FinallyExcept.Elements[I]) is TPasImplExceptOn then
          TraceStatement(TPasImplExceptOn(Try_.FinallyExcept.Elements[I]).Body, False)
        else
          TraceStatement(TPasImplElement(Try_.FinallyExcept.Elements[I]), True);
    if Try_.ElseBranch <> nil then
      TraceList(Try_.ElseBranch);
  end;
end;

{ Routines }

// A parameter's type is never an unnamed array except for an open array
// ("array of Integer"), which has no type information.
function IsOpenArray(T: TPasType): Boolean;
begin
  Result := (T is TPasArrayType) and (T.Name = '');
end;

// The record or array type declared in main.pas that a type names, or the
// type itself if it is written out in the declaration.
function Declared(T: TPasType): TPasType;
begin
  Result := nil;
  if (T is TPasRecordType) or (T is TPasArrayType) then
    Result := T
  else if (T <> nil) and (T.Name <> '') then
    Engine.TypeDecls.TryGetValue(LowerCase(T.Name), Result);
end;

// The names of a record's fields, joined with commas, for the tracer to show
// beside their values. Free Pascal 3.2.2 keeps no field names at run time.
function FieldNames(Rec: TPasRecordType): String;
var
  I: Integer;
begin
  Result := '';
  if Rec.VariantEl <> nil then
    Exit;
  for I := 0 to Rec.Members.Count - 1 do
    if (TObject(Rec.Members[I]) is TPasVariable) and not (TObject(Rec.Members[I]) is TPasConst)
      and not (TObject(Rec.Members[I]) is TPasProperty) then
    begin
      if Result <> '' then
        Result := Result + ',';
      Result := Result + TPasVariable(Rec.Members[I]).Name;
    end;
end;

// The length of each dimension of an array with several, as "#2,3", for the
// tracer to show it as rows. Free Pascal 3.2.2 keeps only the total length at
// run time. Only ranges of two numbers, such as 1..3, can be measured here.
function ArrayLengths(Arr: TPasArrayType): String;
var
  Lengths: String;
  Ranges: TStringArray;
  Count, I, Dots: Integer;
  Low_, High_: Int64;
begin
  Result := '';
  Lengths := '';
  Count := 0;
  while Arr <> nil do
  begin
    // The parser keeps each range as text, such as "1..2,1..3".
    if Arr.IndexRange = '' then
      Exit;
    Ranges := Arr.IndexRange.Split(',');
    for I := 0 to High(Ranges) do
    begin
      Dots := Pos('..', Ranges[I]);
      if (Dots = 0) or not TryStrToInt64(Copy(Ranges[I], 1, Dots - 1), Low_)
        or not TryStrToInt64(Copy(Ranges[I], Dots + 2, Length(Ranges[I])), High_) then
        Exit;
      if Lengths <> '' then
        Lengths := Lengths + ',';
      Lengths := Lengths + IntToStr(High_ - Low_ + 1);
      Inc(Count);
    end;
    if Declared(Arr.ElType) is TPasArrayType then
      Arr := TPasArrayType(Declared(Arr.ElType))
    else
      Arr := nil;
  end;
  if Count > 1 then
    Result := '#' + Lengths;
end;

// What the tracer needs to show a value that its type information leaves out.
function Shape(T: TPasType): String;
begin
  T := Declared(T);
  if T is TPasRecordType then
    Result := FieldNames(TPasRecordType(T))
  else if T is TPasArrayType then
    Result := ArrayLengths(TPasArrayType(T))
  else
    Result := '';
end;

// Whether the tracer can take TypeInfo of a variable of this type, and show it.
function CanWatch(T: TPasType): Boolean;
var
  Name: String;
begin
  Result := False;
  if (T = nil) or (T is TPasFileType) or (T is TPasProcedureType) then
    Exit;
  Name := LowerCase(T.Name);
  if (Name = 'text') or (Name = 'textfile') or (Name = 'file') then
    Exit;
  Result := True;
end;

function WatchCall(const Call, Name: String; T: TPasType; const Extra: String): String;
begin
  Result := Call + '(' + Quoted(Name) + ', @' + Name + ', TypeInfo(' + Name + '), '
    + Quoted(Shape(T)) + Extra + '); ';
end;

function VariableWatches(Decls: TPasDeclarations; const Call, Extra: String): String;
var
  I: Integer;
  D: TObject;
begin
  Result := '';
  for I := 0 to Decls.Declarations.Count - 1 do
  begin
    D := TObject(Decls.Declarations[I]);
    if (D is TPasVariable) and not (D is TPasConst) and not (D is TPasProperty)
      and not (D is TPasExportSymbol)
      and CanWatch(TPasVariable(D).VarType)
      and not (vmExternal in TPasVariable(D).VarModifiers) then
      Result := Result + WatchCall(Call, TPasVariable(D).Name, TPasVariable(D).VarType, Extra);
  end;
end;

// Puts WorldsEnter and the watches after the block's begin, and wraps its
// statements in try and finally.
procedure TraceBody(Block: TPasImplBlock; Line: Integer; const Watches: String);
var
  Position: TPosition;
  BeginIndex, EndIndex: Integer;
begin
  if not PositionOf(Block, Position) then
    Exit;
  BeginIndex := LastWordBefore('begin', OffsetOf(Position.Row, Position.Column));
  if BeginIndex < 0 then
    Exit;
  EndIndex := MatchingEnd(BeginIndex);
  if EndIndex < 0 then
    Exit;
  Insert(Tokens[BeginIndex].EndOffset, ' WorldsEnter(' + IntToStr(Line) + '); ' + Watches + 'try ');
  TraceList(Block);
  Insert(Tokens[EndIndex].Offset, '; finally WorldsLeave end ');
end;

procedure TraceDeclarations(Decls: TPasDeclarations); forward;

procedure TraceRoutine(Proc: TPasProcedure);
var
  Position: TPosition;
  Watches: String;
  Arg: TPasArgument;
  I: Integer;
begin
  if (Proc.Body = nil) or (Proc.Body.Body = nil) or Proc.IsAssembler
    or not (Proc.Body.Body is TPasImplBeginBlock) then
    Exit;
  // Nested routines come first, so their insertions are made in order of the text.
  TraceDeclarations(Proc.Body);
  if not PositionOf(Proc, Position) then
    Exit;
  Watches := '';
  if WatchVariables then
  begin
    for I := 0 to Proc.ProcType.Args.Count - 1 do
    begin
      Arg := TPasArgument(Proc.ProcType.Args[I]);
      if CanWatch(Arg.ArgType) and not IsOpenArray(Arg.ArgType) then
        Watches := Watches + WatchCall('WorldsWatch', Arg.Name, Arg.ArgType, ', True');
    end;
    if (Proc.ProcType is TPasFunctionType) and (TPasFunctionType(Proc.ProcType).ResultEl <> nil)
      and CanWatch(TPasFunctionType(Proc.ProcType).ResultEl.ResultType) then
      Watches := Watches + WatchCall('WorldsWatch', 'Result', TPasFunctionType(Proc.ProcType).ResultEl.ResultType, ', False');
    Watches := Watches + VariableWatches(Proc.Body, 'WorldsWatch', ', False');
  end;
  TraceBody(Proc.Body.Body, Position.Row, Watches);
end;

procedure TraceDeclarations(Decls: TPasDeclarations);
var
  I: Integer;
begin
  for I := 0 to Decls.Declarations.Count - 1 do
    if TObject(Decls.Declarations[I]) is TPasProcedure then
      TraceRoutine(TPasProcedure(Decls.Declarations[I]));
end;

{ The program }

// Programs in a mode without exceptions can't use try, and the build falls
// back to the plain program.
function ModeAllowsTracing: Boolean;
var
  Lower: String;
  Start: Integer;
  Mode: String;
begin
  Lower := LowerCase(Source);
  Start := Pos('{$mode ', Lower);
  if Start = 0 then
    Exit(True);
  Mode := Copy(Lower, Start + 7, 20);
  Mode := Copy(Mode, 1, Pos('}', Mode) - 1);
  Mode := Trim(Mode);
  Result := (Mode = 'objfpc') or (Mode = 'delphi') or (Mode = 'delphiunicode');
end;

// Reads the program as the build compiles it: Free Pascal's configuration in
// the image turns on C-style operators such as += and goto (-Sgic), and the
// build gives -Mobjfpc.
function Parse(const InputPath: String): TPasModule;
var
  Resolver: TFileResolver;
  Scanner: TPascalScanner;
  Parser: TPasParser;
  Define: String;
begin
  Result := nil;
  Resolver := TFileResolver.Create;
  Scanner := TPascalScanner.Create(Resolver);
  Parser := TPasParser.Create(Scanner, Resolver, Engine);
  try
    for Define in ['FPK', 'FPC', 'LINUX', 'UNIX', 'CPUX86_64', 'CPU64'] do
      Scanner.AddDefine(Define);
    Scanner.SetCompilerMode('OBJFPC');
    Scanner.Options := Scanner.Options + [po_cassignments];
    Scanner.CurrentBoolSwitches := Scanner.CurrentBoolSwitches + [bsGoto];
    Scanner.ReadOnlyBoolSwitches := Scanner.ReadOnlyBoolSwitches + [bsGoto];
    Resolver.AddIncludePath(ExtractFilePath(InputPath));
    Scanner.OpenFile(InputPath);
    Parser.ParseMain(Result);
  finally
    Parser.Free;
    Scanner.Free;
    Resolver.Free;
  end;
end;

function Before(const A, B: TInsertion): Boolean;
begin
  if A.Offset <> B.Offset then
    Result := A.Offset < B.Offset
  else
    Result := A.Order < B.Order;
end;

function Rewrite(const InputPath: String): String;
var
  Module: TPasModule;
  Prog: TPasProgram;
  Watches: String;
  Position: TPosition;
  I, J, Last: Integer;
  Insertion: TInsertion;
begin
  Module := Parse(InputPath);
  if not (Module is TPasProgram) then
    raise Exception.Create('main.pas is not a program');
  Prog := TPasProgram(Module);
  TraceDeclarations(Prog.ProgramSection);
  if Prog.InitializationSection = nil then
    raise Exception.Create('The program has no begin block');
  if not PositionOf(Prog.InitializationSection, Position) then
    raise Exception.Create('The program''s begin block has no position');
  Watches := '';
  if WatchVariables then
    Watches := VariableWatches(Prog.ProgramSection, 'WorldsGlobal', '');
  TraceBody(Prog.InitializationSection, Position.Row, Watches);

  for I := 1 to High(Insertions) do
  begin
    Insertion := Insertions[I];
    J := I - 1;
    while (J >= 0) and Before(Insertion, Insertions[J]) do
    begin
      Insertions[J + 1] := Insertions[J];
      Dec(J);
    end;
    Insertions[J + 1] := Insertion;
  end;

  Result := '';
  Last := 1;
  for I := 0 to High(Insertions) do
  begin
    Result := Result + Copy(Source, Last, Insertions[I].Offset - Last) + Insertions[I].Text;
    Last := Insertions[I].Offset;
  end;
  Result := Result + Copy(Source, Last, Length(Source));
end;

var
  InputPath, OutputPath, Traced: String;
  Stream: TStringStream;
  ArgIndex: Integer;
begin
  ArgIndex := 1;
  if ParamStr(1) = '--no-variables' then
  begin
    WatchVariables := False;
    ArgIndex := 2;
  end;
  InputPath := ParamStr(ArgIndex);
  OutputPath := ParamStr(ArgIndex + 1);
  if (InputPath = '') or (OutputPath = '') then
  begin
    WriteLn(StdErr, 'usage: worlds_rewrite [--no-variables] <main.pas> <copy>');
    Halt(2);
  end;
  Engine := TEngine.Create;
  try
    Stream := TStringStream.Create('');
    try
      Stream.LoadFromFile(InputPath);
      Source := Stream.DataString;
    finally
      Stream.Free;
    end;
    if not ModeAllowsTracing then
      raise Exception.Create('The program''s mode has no exceptions');
    ReadTokens;
    Traced := Rewrite(InputPath);
    Stream := TStringStream.Create(Traced);
    try
      Stream.SaveToFile(OutputPath);
    finally
      Stream.Free;
    end;
  except
    on E: Exception do
    begin
      WriteLn(StdErr, E.ClassName, ': ', E.Message);
      Halt(1);
    end;
  end;
end.
