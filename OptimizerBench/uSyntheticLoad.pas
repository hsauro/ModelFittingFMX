unit uSyntheticLoad;

{ Wraps a cost function so each evaluation also burns a fixed, configurable
  amount of busy-work. The benchmark functions are analytic and take nanoseconds,
  so parallelising their evaluation shows no speed-up - the thread-scheduling
  overhead dwarfs the work. In the real application each evaluation is a
  RoadRunner simulation costing milliseconds, where parallelism pays off. This
  wrapper stands in for that expense so the serial-vs-parallel speed-up can be
  measured in the fast, isolated harness before touching the app.

  The busy loop is data-dependent (seeded from x) and its result is folded back
  into the returned value at a negligible scale, so the optimiser cannot elide
  it. It writes no shared state, so the wrapped function stays thread-safe. }

interface

uses
  uGlobalOptimizerTypes;

{ Returns a cost function that computes `cost` and then does `units` iterations
  of busy-work. units <= 0 returns cost unchanged. }
function WithWork (const cost : TCostFunction; units : Integer) : TCostFunction;

implementation

uses
  System.Math;

function WithWork (const cost : TCostFunction; units : Integer) : TCostFunction;
begin
  if units <= 0 then
     begin Result := cost; Exit; end;

  Result :=
    function (const x : TDoubleArray) : double
    var
      i : Integer;
      s : double;
    begin
      Result := cost (x);
      s := 1 + Abs (x[0]);
      for i := 1 to units do
          s := s + Sqrt (s + i);
      { Fold s in at a scale that cannot change the result but cannot be
        optimised away either. }
      Result := Result + s * 1E-300;
    end;
end;

end.
