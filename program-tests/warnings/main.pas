program Main;

{$mode ObjFPC}{$H+}

uses Maze;

function Walk(Count: Integer): Integer;
var
  I, Unused: Integer;
begin
  for I := 1 to Count do
    Move;
  Count := Unused + 1;
end;

var
  Steps: Integer;
begin
  Steps := Walk(2);
  Move;
end.
