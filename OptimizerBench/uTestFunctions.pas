unit uTestFunctions;

{ Standard optimization benchmark functions with known global optima, for
  validating the global optimizers (formulas and optima per the widely used
  Surjanovic & Bingham "Virtual Library of Simulation Experiments", sfu.ca, and
  the CEC suites).

  The suite is deliberately mixed:
    - Sphere      - unimodal; a sanity check every method must ace.
    - Rosenbrock  - a curved narrow valley; tests convergence, not exploration.
    - Rastrigin   - highly multimodal (a lattice of minima); the real test of a
                    GLOBAL optimizer, since escaping local minima is the entire
                    reason to add PSO/DE over Levenberg-Marquardt/Nelder-Mead.
    - Ackley      - multimodal with a single global funnel.
    - Griewank    - multimodal; product term couples the dimensions.
    - Schwefel    - deceptive: the global optimum sits far from the next-best
                    basin, so greedy methods are led away from it.
    - Himmelblau, Beale - classic 2-D functions with known optima for quick checks.

  Every global optimum here has cost 0 (Schwefel to within a small constant), so
  a run's error is simply its final best cost. Each function reports its standard
  search domain as TBounds.

  Each function also carries a RESIDUAL form (cost = Sum r_i^2), for the
  Levenberg-Marquardt baseline. Where the function is naturally a sum of squares
  (Sphere, Rosenbrock, Rastrigin via per-term square roots, Himmelblau, Beale)
  the residual vector is exact and gives LM a fair chance. Ackley, Griewank and
  Schwefel are not sums of squares, so they fall back to a single residual
  sqrt(f) - LM still runs, but on a rank-deficient system, which is itself an
  honest illustration of least-squares methods outside their comfort zone. }

interface

uses
  uGlobalOptimizerTypes;

type
  TTestFunction = record
    Name         : string;
    Cost         : TCostFunction;
    Residuals    : TResidualFunction;   { cost = Sum(r_i^2) }
    Bounds       : TBounds;
    KnownOptimum : double;              { cost at the global optimum (≈0 for all here) }
    Dim          : Integer;
  end;

{ The scalable functions, instantiated at the requested dimension. }
function StandardSuite (dim : Integer) : TArray<TTestFunction>;

{ The fixed-dimension (2-D) classics. }
function FixedSuite : TArray<TTestFunction>;

implementation

uses
  System.SysUtils, System.Math;

function make (const name : string; const cost : TCostFunction;
               const res : TResidualFunction; const bounds : TBounds;
               dim : Integer) : TTestFunction;
begin
  Result.Name         := name;
  Result.Cost         := cost;
  Result.Residuals    := res;
  Result.Bounds       := bounds;
  Result.KnownOptimum := 0;
  Result.Dim          := dim;
end;

// ---------------------------------------------------------------------------
// Cost functions. Each reads its dimension from Length(x), so one closure works
// at any size.
// ---------------------------------------------------------------------------

function sphere (const x : TDoubleArray) : double;
var i : Integer;
begin
  Result := 0;
  for i := 0 to High (x) do
      Result := Result + Sqr (x[i]);
end;


function rosenbrock (const x : TDoubleArray) : double;
var i : Integer;
begin
  Result := 0;
  for i := 0 to High (x) - 1 do
      Result := Result + 100 * Sqr (x[i + 1] - Sqr (x[i])) + Sqr (1 - x[i]);
end;


function rastrigin (const x : TDoubleArray) : double;
var i : Integer;
begin
  Result := 10 * Length (x);
  for i := 0 to High (x) do
      Result := Result + (Sqr (x[i]) - 10 * Cos (2 * Pi * x[i]));
end;


function ackley (const x : TDoubleArray) : double;
var
  i        : Integer;
  sumSq    : double;
  sumCos   : double;
  n        : Integer;
begin
  n := Length (x);
  if n = 0 then Exit (0);
  sumSq  := 0;
  sumCos := 0;
  for i := 0 to n - 1 do
      begin
      sumSq  := sumSq + Sqr (x[i]);
      sumCos := sumCos + Cos (2 * Pi * x[i]);
      end;
  Result := -20 * Exp (-0.2 * Sqrt (sumSq / n))
            - Exp (sumCos / n) + 20 + Exp (1);
end;


function griewank (const x : TDoubleArray) : double;
var
  i    : Integer;
  sum  : double;
  prod : double;
begin
  sum  := 0;
  prod := 1;
  for i := 0 to High (x) do
      begin
      sum  := sum + Sqr (x[i]) / 4000;
      prod := prod * Cos (x[i] / Sqrt (i + 1));
      end;
  Result := sum - prod + 1;
end;


function schwefel (const x : TDoubleArray) : double;
var i : Integer;
begin
  Result := 418.9829 * Length (x);
  for i := 0 to High (x) do
      Result := Result - x[i] * Sin (Sqrt (Abs (x[i])));
end;


function himmelblau (const x : TDoubleArray) : double;
begin
  Result := Sqr (Sqr (x[0]) + x[1] - 11) + Sqr (x[0] + Sqr (x[1]) - 7);
end;


function beale (const x : TDoubleArray) : double;
begin
  Result := Sqr (1.5   - x[0] + x[0] * x[1])
          + Sqr (2.25  - x[0] + x[0] * Sqr (x[1]))
          + Sqr (2.625 - x[0] + x[0] * x[1] * Sqr (x[1]));
end;

// ---------------------------------------------------------------------------
// Residual forms (cost = Sum r_i^2), for the LM baseline.
// ---------------------------------------------------------------------------

procedure resSphere (const x : TDoubleArray; var r : TDoubleArray);
var i : Integer;
begin
  SetLength (r, Length (x));
  for i := 0 to High (x) do
      r[i] := x[i];
end;


procedure resRosenbrock (const x : TDoubleArray; var r : TDoubleArray);
var i, k, n : Integer;
begin
  n := Length (x);
  SetLength (r, 2 * (n - 1));
  k := 0;
  for i := 0 to n - 2 do
      begin
      r[k] := 10 * (x[i + 1] - Sqr (x[i]));   Inc (k);
      r[k] := 1 - x[i];                        Inc (k);
      end;
end;


procedure resRastrigin (const x : TDoubleArray; var r : TDoubleArray);
var
  i : Integer;
  t : double;
begin
  SetLength (r, Length (x));
  for i := 0 to High (x) do
      begin
      { Each term 10 + x^2 - 10cos(2πx) is >= 0, so its square root is a valid
        residual and Sum(r^2) reproduces Rastrigin exactly. }
      t := Sqr (x[i]) - 10 * Cos (2 * Pi * x[i]) + 10;
      if t < 0 then t := 0;
      r[i] := Sqrt (t);
      end;
end;


procedure resHimmelblau (const x : TDoubleArray; var r : TDoubleArray);
begin
  SetLength (r, 2);
  r[0] := Sqr (x[0]) + x[1] - 11;
  r[1] := x[0] + Sqr (x[1]) - 7;
end;


procedure resBeale (const x : TDoubleArray; var r : TDoubleArray);
begin
  SetLength (r, 3);
  r[0] := 1.5   - x[0] + x[0] * x[1];
  r[1] := 2.25  - x[0] + x[0] * Sqr (x[1]);
  r[2] := 2.625 - x[0] + x[0] * x[1] * Sqr (x[1]);
end;


{ Fallback for functions that are not sums of squares: a single residual
  sqrt(f). LM then works a rank-deficient system - honest, if unflattering. }
procedure resAckley (const x : TDoubleArray; var r : TDoubleArray);
begin
  SetLength (r, 1);
  r[0] := Sqrt (Max (0, ackley (x)));
end;


procedure resGriewank (const x : TDoubleArray; var r : TDoubleArray);
begin
  SetLength (r, 1);
  r[0] := Sqrt (Max (0, griewank (x)));
end;


procedure resSchwefel (const x : TDoubleArray; var r : TDoubleArray);
begin
  SetLength (r, 1);
  r[0] := Sqrt (Max (0, schwefel (x)));
end;

// ---------------------------------------------------------------------------

function StandardSuite (dim : Integer) : TArray<TTestFunction>;
begin
  Result := [
    make ('Sphere',     sphere,     resSphere,     TBounds.Uniform (dim,  -5.12,   5.12),   dim),
    make ('Rosenbrock', rosenbrock, resRosenbrock, TBounds.Uniform (dim,  -5.0,   10.0),    dim),
    make ('Rastrigin',  rastrigin,  resRastrigin,  TBounds.Uniform (dim,  -5.12,   5.12),   dim),
    make ('Ackley',     ackley,     resAckley,     TBounds.Uniform (dim, -32.768, 32.768),  dim),
    make ('Griewank',   griewank,   resGriewank,   TBounds.Uniform (dim, -600.0, 600.0),    dim),
    make ('Schwefel',   schwefel,   resSchwefel,   TBounds.Uniform (dim, -500.0, 500.0),    dim)
  ];
end;


function FixedSuite : TArray<TTestFunction>;
begin
  Result := [
    make ('Himmelblau', himmelblau, resHimmelblau, TBounds.Uniform (2, -5.0,  5.0),  2),
    make ('Beale',      beale,      resBeale,      TBounds.Uniform (2, -4.5,  4.5),  2)
  ];
end;

end.
