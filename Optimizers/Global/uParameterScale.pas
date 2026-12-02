unit uParameterScale;

{ Estimating a parameter in log10 space instead of linear space (spec S14).

  Why this exists. Biological rate constants are bounded as a MULTIPLE of a
  published value - "between a tenth and ten times" - not as a range. For a
  parameter bounded at [x, 100x] the lower decade [x, 10x] is only 9.1% of the
  interval, so 90.9% of uniformly-drawn linear samples land in the top decade.
  If the true value sits in the lower decade - for a rate constant, exactly as
  likely - a linear sampler spends over nine tenths of its budget in the wrong
  place. Reading the 116 fit items in BioPreDyn-Bench B2 (B2\COPASI\b2.cps), 108
  of them are bounded at exactly 100x, and the values across all of them span
  13.7 orders of magnitude.

  This hits PSO and differential evolution far harder than Levenberg-Marquardt,
  because they scatter across the bounds rather than stepping from a starting
  point.

  Where the transform belongs. Here - between the caller and the optimizer, NOT
  inside any optimizer. The optimizer works entirely in transformed space and
  knows nothing about it; WrapCost converts back before the objective is
  evaluated. One implementation, and PSO, DE, Levenberg-Marquardt and
  Nelder-Mead all benefit without being touched. In the application this unit
  sits in the fitting engine's optimizer adapter; in OptimizerBench it wraps the
  benchmark functions the same way, so what is validated is what ships.

  Dependency-free (no RoadRunner, no FMX), for the same reason as
  uGlobalOptimizerTypes: these units compile unchanged into both projects. }

interface

uses
  uGlobalOptimizerTypes;

type
  TParameterScale = (psLinear, psLog10);
  TScaleArray     = TArray<TParameterScale>;

  { One scale per dimension, plus the conversions between the space the
    optimizer searches and the space the model understands. }
  TScaleMap = record
    Scales : TScaleArray;

    class function Uniform (dim : Integer; scale : TParameterScale) : TScaleMap; static;

    { The automatic rule (spec S14.3): log10 where the bounds are positive and
      span at least spanRatio, linear everywhere else. Automatic because this is
      a numerical decision a novice should not have to make; the application
      shows the chosen scale in the parameter grid so it stays visible and can
      be overridden. }
    class function FromBounds (const b : TBounds;
                               spanRatio : double = 100) : TScaleMap; static;

    function Dim : Integer;

    { False when dimension i cannot be log-scaled: a lower bound of zero or
      below has no logarithm. Note NoLowerBound is NegInfinity in
      uFitParameter, so "no bound given" also lands here and stays linear. }
    function CanLog (const b : TBounds; i : Integer) : Boolean;

    { True if any dimension is actually log-scaled. When False every conversion
      below is the identity, which is what keeps existing behaviour exact. }
    function HasLog : Boolean;

    { Model units -> the space the optimizer searches. }
    function ToOptimizer (const modelValues : TDoubleArray) : TDoubleArray;
    { The space the optimizer searches -> model units. }
    function ToModel (const searchValues : TDoubleArray) : TDoubleArray;

    { Bounds expressed in the search space, for handing to the optimizer. }
    function TransformBounds (const b : TBounds) : TBounds;

    { Wrap an objective written in model units so an optimizer can drive it in
      search space. This is the whole mechanism. }
    function WrapCost (const cost : TCostFunction) : TCostFunction;
    function WrapResiduals (const res : TResidualFunction) : TResidualFunction;
  end;

{ Convert a standard error computed in log10 space back to model units, by the
  delta method: sigma_linear ~= value * ln(10) * sigma_log10.

  Levenberg-Marquardt forms its covariance in whatever space it was working in,
  so for a log-scaled parameter the raw standard error is in log10 units, which
  is not what the results table means. The true interval is multiplicative and
  therefore asymmetric; a single symmetric error keeps the table readable and
  comparable across parameters, and the report says so. }
function StdErrorToLinear (modelValue, stdErrorLog10 : double) : double;

implementation

uses
  System.Math;

const
  Ln10 = 2.30258509299404568402;

// ---------------------------------------------------------------------------
// TScaleMap
// ---------------------------------------------------------------------------

class function TScaleMap.Uniform (dim : Integer; scale : TParameterScale) : TScaleMap;
var
  i : Integer;
begin
  SetLength (Result.Scales, dim);
  for i := 0 to dim - 1 do
      Result.Scales[i] := scale;
end;


class function TScaleMap.FromBounds (const b : TBounds; spanRatio : double) : TScaleMap;
var
  i : Integer;
begin
  SetLength (Result.Scales, b.Dim);
  for i := 0 to b.Dim - 1 do
      if Result.CanLog (b, i) and (b.Upper[i] / b.Lower[i] >= spanRatio) then
         Result.Scales[i] := psLog10
      else
         Result.Scales[i] := psLinear;
end;


function TScaleMap.Dim : Integer;
begin
  Result := Length (Scales);
end;


function TScaleMap.CanLog (const b : TBounds; i : Integer) : Boolean;
begin
  Result := (i >= 0) and (i < b.Dim)
            and (b.Lower[i] > 0) and (b.Upper[i] > b.Lower[i])
            and not IsInfinite (b.Lower[i]) and not IsInfinite (b.Upper[i]);
end;


function TScaleMap.HasLog : Boolean;
var
  i : Integer;
begin
  for i := 0 to High (Scales) do
      if Scales[i] = psLog10 then
         Exit (True);
  Result := False;
end;


function TScaleMap.ToOptimizer (const modelValues : TDoubleArray) : TDoubleArray;
var
  i : Integer;
begin
  SetLength (Result, Length (modelValues));
  for i := 0 to High (modelValues) do
      if (i <= High (Scales)) and (Scales[i] = psLog10) and (modelValues[i] > 0) then
         Result[i] := Log10 (modelValues[i])
      else
         Result[i] := modelValues[i];
end;


function TScaleMap.ToModel (const searchValues : TDoubleArray) : TDoubleArray;
var
  i : Integer;
begin
  SetLength (Result, Length (searchValues));
  for i := 0 to High (searchValues) do
      if (i <= High (Scales)) and (Scales[i] = psLog10) then
         Result[i] := Power (10, searchValues[i])
      else
         Result[i] := searchValues[i];
end;


function TScaleMap.TransformBounds (const b : TBounds) : TBounds;
var
  i : Integer;
begin
  SetLength (Result.Lower, b.Dim);
  SetLength (Result.Upper, b.Dim);
  for i := 0 to b.Dim - 1 do
      if (i <= High (Scales)) and (Scales[i] = psLog10) then
         begin
         Result.Lower[i] := Log10 (b.Lower[i]);
         Result.Upper[i] := Log10 (b.Upper[i]);
         end
      else
         begin
         Result.Lower[i] := b.Lower[i];
         Result.Upper[i] := b.Upper[i];
         end;
end;


function TScaleMap.WrapCost (const cost : TCostFunction) : TCostFunction;
var
  sc : TScaleArray;
begin
  { Copy the scales into a local before the closure captures them. An anonymous
    method must not capture Self of a record - the record may be a temporary -
    and cannot capture const/var parameters at all. }
  sc := Copy (Scales);

  Result := function (const x : TDoubleArray) : double
            var
              i : Integer;
              p : TDoubleArray;
            begin
              SetLength (p, Length (x));
              for i := 0 to High (x) do
                  if (i <= High (sc)) and (sc[i] = psLog10) then
                     p[i] := Power (10, x[i])
                  else
                     p[i] := x[i];
              Result := cost (p);
            end;
end;


function TScaleMap.WrapResiduals (const res : TResidualFunction) : TResidualFunction;
var
  sc : TScaleArray;
begin
  sc := Copy (Scales);

  Result := procedure (const x : TDoubleArray; var r : TDoubleArray)
            var
              i : Integer;
              p : TDoubleArray;
            begin
              SetLength (p, Length (x));
              for i := 0 to High (x) do
                  if (i <= High (sc)) and (sc[i] = psLog10) then
                     p[i] := Power (10, x[i])
                  else
                     p[i] := x[i];
              res (p, r);
            end;
end;

// ---------------------------------------------------------------------------

function StdErrorToLinear (modelValue, stdErrorLog10 : double) : double;
begin
  Result := Abs (modelValue) * Ln10 * stdErrorLog10;
end;

end.
