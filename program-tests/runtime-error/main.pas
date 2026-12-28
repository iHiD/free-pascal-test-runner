program Main;

{$mode ObjFPC}{$H+}

uses SysUtils, Maze;

type
  EStuck = class(Exception);

procedure Check(Steps: Integer);
begin
  if Steps > 1 then
    raise EStuck.Create('Too many steps: ' + IntToStr(Steps));
end;

procedure Walk(Steps: Integer);
begin
  Move;
  Check(Steps);
end;

begin
  Walk(1);
  Walk(2);
end.
