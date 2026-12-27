program Main;

{$mode ObjFPC}{$H+}

uses Maze;

begin
  Move;
  TurnLeft;
  if CanMove then
    Move;
  WriteLn('Finished');
end.
