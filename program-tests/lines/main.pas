program Main;

{$mode ObjFPC}{$H+}

uses Maze;

type
  TSpot = record
    Row, Col: Integer;
  end;

var
  Steps: Integer;
  Spot: TSpot;
  Names: array of string;

function Walk(Count: Integer): Integer;
var
  I: Integer;
begin
  for I := 1 to Count do
    Move;
  Result := Count;
end;

begin
  Steps := 0;
  Steps := Walk(2);
  TurnLeft; Move;
  if CanMove then Move else TurnLeft;
  Spot.Col := 3;
  SetLength(Names, 1);
  Names[0] := 'it''s';
end.
