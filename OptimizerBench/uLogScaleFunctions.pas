unit uLogScaleFunctions;

{ Benchmark functions shaped like a real parameter-estimation problem, for
  measuring what log10 parameter scaling is worth (spec S14.6).

  The standard suite in uTestFunctions cannot show this. Every one of its
  functions uses a symmetric linear domain such as [-5.12, 5.12], where uniform
  sampling is already uniform over the interesting values, so the transform has
  nothing to do. Tuning PSO and DE against those alone would pick settings for
  a search space the real problems do not have.

  What real bounds look like, measured from BioPreDyn-Bench B2's 116 fit items
  (B2\COPASI\b2.cps): 108 of them are bounded at exactly 100x, the rest at 12x,
  and across all of them the values span 13.7 orders of magnitude (1.04e-06 to
  5.63e+07). The functions here reproduce that shape:

    - Each dimension is bounded [x, 100x], as 108 of B2's 116 are.
    - The x differ by orders of magnitude between dimensions - here 1e-6 up to
      1e+6, so the suite spans 14 orders, close to B2's 13.7.
    - The optimum is placed in the LOWER decade of each range. That is the case
      linear sampling handles badly, and for a rate constant it is exactly as
      likely as the upper decade.
    - The cost depends on the RATIO p/p*, not the difference p - p*. This is the
      honest shape for kinetic parameters, where being out by a factor of two
      matters equally whether the constant is 1e-6 or 1e+6. It also means no
      single dimension dominates the cost merely by being large.

  With log10 scaling the optimizer searches uniformly in log10(p), so it samples
  the ratio uniformly and the problem is well conditioned. Without it, 90.9% of
  its draws land in the top decade while the optimum sits in the bottom one. The
  gap between those two runs is the measurement. }

interface

uses
  uGlobalOptimizerTypes;

type
  { Deliberately NOT TTestFunction: the comparison runner needs the objective
    and its bounds in MODEL units, then applies the scaling itself, exactly as
    the fitting engine's optimizer adapter will. }
  TScaledTestFunction = record
    Name         : string;
    Cost         : TCostFunction;   { in model units }
    Bounds       : TBounds;         { in model units }
    KnownOptimum : double;
    Dim          : Integer;
  end;

{ Three shapes at the requested dimension: unimodal, a curved valley, and
  multimodal - so the comparison cannot be dismissed as an artefact of one
  easy surface. }
function ScaledSuite (dim : Integer) : TArray<TScaledTestFunction>;

{ The lower bounds and the true optimum used at a given dimension, for
  reporting and for sanity checks. }
procedure ScaledProblemShape (dim : Integer; out lower, upper, optimum : TDoubleArray);

implementation

uses
  System.SysUtils, System.Math;

{ Lower bound of dimension i: decades spread evenly from 1e-6 to 1e+6. }
function lowerBoundOf (i, dim : Integer) : double;
var
  a : double;
begin
  if dim <= 1 then
     a := -3
  else
     a := -6 + 12 * (i / (dim - 1));
  Result := Power (10, a);
end;


{ Where the true value sits inside dimension i's range, as a multiplier of the
  lower bound. The exponents stay below 1, so every optimum is inside the lower
  decade - the part a linear sampler barely visits. They vary between
  dimensions so the optimum is not at the same relative position everywhere. }
function optimumExponentOf (i : Integer) : double;
begin
  Result := 0.15 + 0.7 * ((i mod 4) / 4);
end;


procedure ScaledProblemShape (dim : Integer; out lower, upper, optimum : TDoubleArray);
var
  i  : Integer;
  lo : double;
begin
  SetLength (lower,   dim);
  SetLength (upper,   dim);
  SetLength (optimum, dim);
  for i := 0 to dim - 1 do
      begin
      lo         := lowerBoundOf (i, dim);
      lower[i]   := lo;
      upper[i]   := lo * 100;                              { the 100x range B2 uses }
      optimum[i] := lo * Power (10, optimumExponentOf (i));
      end;
end;


{ log10 of the ratio between the trial value and the true value, per dimension.
  Zero at the optimum, and the natural error measure for a rate constant. }
function logRatios (const p, optimum : TDoubleArray) : TDoubleArray;
var
  i : Integer;
begin
  SetLength (Result, Length (p));
  for i := 0 to High (p) do
      if p[i] > 0 then
         Result[i] := Log10 (p[i] / optimum[i])
      else
         { Off the end of the world. Bounds are positive so this should not
           happen, but a cost function must never raise. }
         Result[i] := -30;
end;


function makeSphere (const optimum : TDoubleArray) : TCostFunction;
begin
  Result := function (const p : TDoubleArray) : double
            var
              i : Integer;
              r : TDoubleArray;
            begin
              r := logRatios (p, optimum);
              Result := 0;
              for i := 0 to High (r) do
                  Result := Result + Sqr (r[i]);
            end;
end;


function makeRosenbrock (const optimum : TDoubleArray) : TCostFunction;
begin
  Result := function (const p : TDoubleArray) : double
            var
              i : Integer;
              r : TDoubleArray;
            begin
              r := logRatios (p, optimum);
              { Shifted by 1 so Rosenbrock's optimum at all-ones coincides with
                r = 0, i.e. with p = optimum. }
              for i := 0 to High (r) do
                  r[i] := r[i] + 1;
              Result := 0;
              for i := 0 to High (r) - 1 do
                  Result := Result + 100 * Sqr (r[i + 1] - Sqr (r[i])) + Sqr (1 - r[i]);
            end;
end;


function makeRastrigin (const optimum : TDoubleArray) : TCostFunction;
begin
  Result := function (const p : TDoubleArray) : double
            var
              i : Integer;
              r : TDoubleArray;
            begin
              r := logRatios (p, optimum);
              Result := 10 * Length (r);
              for i := 0 to High (r) do
                  Result := Result + (Sqr (r[i]) - 10 * Cos (2 * Pi * r[i]));
            end;
end;


function ScaledSuite (dim : Integer) : TArray<TScaledTestFunction>;
var
  lower, upper, optimum : TDoubleArray;
  bounds : TBounds;

  function make (const name : string; const cost : TCostFunction) : TScaledTestFunction;
  begin
    Result.Name         := name;
    Result.Cost         := cost;
    Result.Bounds       := bounds;
    Result.KnownOptimum := 0;
    Result.Dim          := dim;
  end;

begin
  ScaledProblemShape (dim, lower, upper, optimum);
  bounds := TBounds.Create (lower, upper);

  Result := [
    make ('RatioSphere',     makeSphere     (optimum)),
    make ('RatioRosenbrock', makeRosenbrock (optimum)),
    make ('RatioRastrigin',  makeRastrigin  (optimum))
  ];
end;

end.
