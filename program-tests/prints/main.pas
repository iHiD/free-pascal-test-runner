program Main;

{$mode ObjFPC}{$H+}

uses Maze;

function Greet(Name: string): string;
begin
  WriteLn('greeting ', Name);
  Result := 'Hello, ' + Name;
end;

begin
  Write('Steps: ', 2);
  WriteLn;
  WriteLn(Greet('maze'));
  Move;
  WriteLn('a'#9'tab and a \ backslash');
  WriteLn(StringOfChar('x', 300));
end.
