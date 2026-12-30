unit Maze;

{$mode ObjFPC}{$H+}

interface

procedure Move;
procedure TurnLeft;
function CanMove: Boolean;

implementation

uses Interop;

procedure Move;
begin
  Interop.Exec('move', get_frame, []);
end;

procedure TurnLeft;
begin
  Interop.Exec('turn_left', get_frame, []);
end;

function CanMove: Boolean;
begin
  Result := Interop.Exec('can_move', get_frame, []) = 'true';
end;

end.
