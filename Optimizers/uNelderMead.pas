unit uNelderMead;

{ Vendored from ..\..\EnzymeFitting\uNelderMead.pas and refactored onto the
  vector objective (spec S3.1 / S4 Design B). The EnzymeFitting original is left
  untouched.

  The simplex algorithm itself is the same Nelder-Mead as the original -
  reflection, expansion, contraction, shrink - restructured around
  TArray<double> and the new objective. Behavioural changes:

  - Convergence test. The original ended the loop on `error := y[1]`, i.e. it
    stopped when the chi-square itself fell below the tolerance. That conflates
    goodness of fit with convergence: a good fit to noisy data plateaus at a
    chi-square well above any sensible tolerance and would run to the iteration
    cap, while a model that happens to fit tightly stops early no matter how
    unconverged the simplex is. The test here is the standard relative spread of
    the function values across the simplex, which is what "the simplex has
    collapsed onto a minimum" actually means - plus an absolute fallback,
    because on a near-perfect fit the objective collapses towards zero and the
    relative spread stays O(1) between two equally negligible numbers.

  - Initial step. The original always stepped 0.1 in every direction regardless
    of scale, which is a huge step for a parameter of 1e-3 and a negligible one
    for a parameter of 1e4. The step is now relative to each parameter.

  - Bounds are honoured (FR-10) by clamping trial vertices, and the run reports
    a status rather than just a number.

  - Restarts. Clamping a vertex to a bound can flatten the simplex onto that
    bound: every vertex ends up sharing the clamped coordinate, the simplex
    loses a dimension, and it then "converges" along the dimensions it has
    left. Seen in the M6 dose-response suite, where a search that wandered onto
    Km's lower bound reported convergence at the boundary while the true
    minimum sat in the interior - the sum of squares was that of a straight
    line through the mean of the data.

    The remedy is the standard one (Numerical Recipes gives the same advice for
    the same reason): when the convergence test fires, rebuild the simplex
    around the best vertex and carry on. A restart steps back off the bound and
    so recovers the lost dimension. Convergence is only believed when a restart
    fails to find anything better, which is also a decent guard against
    stopping early on an ordinary flat spot. }

interface

Uses
  System.SysUtils, System.Math,
  uOptimizerBase;

const
  DEFAULT_MAX_ITERATIONS = 1000;
  DEFAULT_TOLERANCE      = 1E-6;

  { Fractional displacement used to build the initial simplex around the guess. }
  DEFAULT_INITIAL_STEP   = 0.05;

  { Absolute step for a parameter whose guess is (near) zero, where a relative
    step would collapse the simplex to a point. }
  ZERO_PARAMETER_STEP    = 0.00025;

  { How many times a converged simplex is rebuilt around its best vertex before
    the convergence is believed. Two is enough to escape a bound the search has
    flattened itself against, without turning every ordinary fit into three. }
  DEFAULT_MAX_RESTARTS   = 2;

type
  TNelderMead = class (TOptimizerBase)
    private
      FAlpha, FBeta, FGamma, FDelta : double;   { reflect, contract, expand, shrink }

      FSimplex : TArray<TArray<double>>;   { ParameterCount + 1 vertices }
      FValues  : TArray<double>;           { objective at each vertex }

      procedure buildSimplex (const initialGuess : TArray<double>);
      procedure orderSimplex;
      function  centroidOfBest : TArray<double>;
      function  combine (const a, b : TArray<double>; factor : double) : TArray<double>;
      procedure replaceWorst (const vertex : TArray<double>; value : double);
      procedure shrinkTowardsBest;
      function  relativeSpread : double;
    public
      constructor Create (residualCount, parameterCount : integer); override;

      function execute (const initialGuess : TArray<double>) : double; override;
  end;

implementation

constructor TNelderMead.Create (residualCount, parameterCount : integer);
begin
  inherited Create (residualCount, parameterCount);

  FAlpha := 1.0;    { reflection }
  FBeta  := 0.5;    { contraction }
  FGamma := 2.0;    { expansion }
  FDelta := 0.5;    { shrink }

  setTuningParameter ('maxIterations', DEFAULT_MAX_ITERATIONS);
  setTuningParameter ('tolerance', DEFAULT_TOLERANCE);
  setTuningParameter ('initialStep', DEFAULT_INITIAL_STEP);
  setTuningParameter ('maxRestarts', DEFAULT_MAX_RESTARTS);
end;


{ Vertex 0 is the initial guess; the rest displace one coordinate each. }
procedure TNelderMead.buildSimplex (const initialGuess : TArray<double>);
var
  i, j : integer;
  step : double;
  frac : double;
begin
  frac := getTuningParameterDouble ('initialStep', DEFAULT_INITIAL_STEP);

  SetLength (FSimplex, FParameterCount + 1);
  SetLength (FValues, FParameterCount + 1);

  for i := 0 to FParameterCount do
      begin
      SetLength (FSimplex[i], FParameterCount);
      for j := 0 to FParameterCount - 1 do
          FSimplex[i][j] := initialGuess[j];
      end;

  for i := 1 to FParameterCount do
      begin
      step := Abs (initialGuess[i - 1]) * frac;
      if step < ZERO_PARAMETER_STEP then
         step := ZERO_PARAMETER_STEP;

      { Step away from whichever bound is closer, so the extra vertex is not
        immediately clamped back on top of vertex 0. }
      if FSimplex[i][i - 1] + step > FUpperBounds[i - 1] then
         FSimplex[i][i - 1] := FSimplex[i][i - 1] - step
      else
         FSimplex[i][i - 1] := FSimplex[i][i - 1] + step;
      end;

  for i := 0 to FParameterCount do
      begin
      FSimplex[i] := clampToBounds (FSimplex[i]);
      FValues[i]  := evaluate (FSimplex[i]);
      end;
end;


{ Insertion sort: the simplex is tiny and nearly ordered between iterations. }
procedure TNelderMead.orderSimplex;
var
  i, j     : integer;
  keyValue : double;
  keyRow   : TArray<double>;
begin
  for i := 1 to High (FValues) do
      begin
      keyValue := FValues[i];
      keyRow   := FSimplex[i];
      j := i - 1;
      while (j >= 0) and (FValues[j] > keyValue) do
            begin
            FValues[j + 1]  := FValues[j];
            FSimplex[j + 1] := FSimplex[j];
            Dec (j);
            end;
      FValues[j + 1]  := keyValue;
      FSimplex[j + 1] := keyRow;
      end;
end;


{ Centroid of every vertex except the worst. }
function TNelderMead.centroidOfBest : TArray<double>;
var
  i, j : integer;
begin
  SetLength (result, FParameterCount);
  for j := 0 to FParameterCount - 1 do
      begin
      result[j] := 0;
      for i := 0 to FParameterCount - 1 do
          result[j] := result[j] + FSimplex[i][j];
      result[j] := result[j] / FParameterCount;
      end;
end;


{ a + factor * (a - b) }
function TNelderMead.combine (const a, b : TArray<double>; factor : double) : TArray<double>;
var
  j : integer;
begin
  SetLength (result, FParameterCount);
  for j := 0 to FParameterCount - 1 do
      result[j] := a[j] + factor * (a[j] - b[j]);
end;


procedure TNelderMead.replaceWorst (const vertex : TArray<double>; value : double);
begin
  FSimplex[FParameterCount] := clampToBounds (vertex);
  FValues[FParameterCount]  := value;
end;


procedure TNelderMead.shrinkTowardsBest;
var
  i, j : integer;
begin
  for i := 1 to FParameterCount do
      begin
      for j := 0 to FParameterCount - 1 do
          FSimplex[i][j] := FSimplex[0][j] + FDelta * (FSimplex[i][j] - FSimplex[0][j]);
      FSimplex[i] := clampToBounds (FSimplex[i]);
      FValues[i]  := evaluate (FSimplex[i]);
      end;
end;


{ Relative spread of the objective across the simplex - the standard
  Nelder-Mead convergence measure. }
function TNelderMead.relativeSpread : double;
var
  best, worst : double;
begin
  best  := FValues[0];
  worst := FValues[FParameterCount];

  if IsInfinite (worst) then
     exit (Infinity);

  result := 2.0 * Abs (worst - best) / (Abs (worst) + Abs (best) + 1e-300);
end;


function TNelderMead.execute (const initialGuess : TArray<double>) : double;
var
  maxIterations : integer;
  tolerance     : double;
  centroid      : TArray<double>;
  reflected     : TArray<double>;
  expanded      : TArray<double>;
  contracted    : TArray<double>;
  yReflected    : double;
  yExpanded     : double;
  yContracted   : double;
  maxRestarts   : integer;
  restarts      : integer;
  beforeRestart : double;
begin
  if Length (initialGuess) <> FParameterCount then
     raise EOptimizerException.CreateFmt (
       'The initial guess has %d value(s) but %d parameter(s) are being fitted.',
       [Length (initialGuess), FParameterCount]);

  maxIterations := getTuningParameterInteger ('maxIterations', DEFAULT_MAX_ITERATIONS);
  tolerance     := getTuningParameterDouble ('tolerance', DEFAULT_TOLERANCE);
  maxRestarts   := getTuningParameterInteger ('maxRestarts', DEFAULT_MAX_RESTARTS);
  restarts      := 0;

  FStop        := false;
  FIterations  := 0;
  FEvaluations := 0;
  FStatus      := osNotRun;

  buildSimplex (initialGuess);
  orderSimplex;

  FParameters := Copy (FSimplex[0]);
  FBestValue  := FValues[0];

  if IsInfinite (FValues[0]) then
     begin
     FStatus        := osFailed;
     FStatusMessage := 'The model could not be simulated at the initial guess.';
     exit (FBestValue);
     end;

  FStatus := osMaxIterations;

  while FIterations < maxIterations do
        begin
        { Relative spread alone never fires on a near-perfect fit: as the
          objective collapses towards zero the *relative* difference between
          the best and worst vertices stays O(1) even though both are
          negligible. The absolute test catches that case. }
        if (relativeSpread <= tolerance) or
           (Abs (FValues[FParameterCount] - FValues[0]) <= tolerance) then
           begin
           if restarts >= maxRestarts then
              begin
              FStatus := osConverged;
              break;
              end;

           { Rebuild around the best vertex. If the simplex had flattened onto
             a bound, the fresh vertices step back off it (buildSimplex only
             steps inwards when the *upper* bound is in the way) and the lost
             dimension comes back. }
           Inc (restarts);
           beforeRestart := FValues[0];
           buildSimplex (Copy (FSimplex[0]));
           orderSimplex;

           FParameters := Copy (FSimplex[0]);
           FBestValue  := FValues[0];

           { Nothing better within tolerance of where it stopped: the
             convergence was real after all. }
           if FValues[0] >= beforeRestart - (tolerance * (Abs (beforeRestart) + tolerance)) then
              begin
              FStatus := osConverged;
              break;
              end;

           { Counted as an iteration so a restart that keeps finding scraps of
             improvement still runs into the iteration limit. }
           Inc (FIterations);
           continue;
           end;

        centroid  := centroidOfBest;
        reflected := clampToBounds (combine (centroid, FSimplex[FParameterCount], FAlpha));
        yReflected := evaluate (reflected);

        if yReflected < FValues[0] then
           begin
           { Better than the best so far - try going further in that direction. }
           expanded  := clampToBounds (combine (centroid, FSimplex[FParameterCount], FGamma));
           yExpanded := evaluate (expanded);
           if yExpanded < yReflected then
              replaceWorst (expanded, yExpanded)
           else
              replaceWorst (reflected, yReflected);
           end
        else if yReflected < FValues[FParameterCount - 1] then
           { Better than the second worst - accept the reflection. }
           replaceWorst (reflected, yReflected)
        else
           begin
           { Reflection did not help; pull in towards the centroid. }
           if yReflected < FValues[FParameterCount] then
              { Outside contraction: part way out towards the reflection. }
              contracted := combine (centroid, reflected, -FBeta)
           else
              { Inside contraction: part way in towards the worst vertex. }
              contracted := combine (centroid, FSimplex[FParameterCount], -FBeta);

           contracted  := clampToBounds (contracted);
           yContracted := evaluate (contracted);

           if yContracted < Min (yReflected, FValues[FParameterCount]) then
              replaceWorst (contracted, yContracted)
           else
              shrinkTowardsBest;
           end;

        orderSimplex;
        Inc (FIterations);

        FParameters := Copy (FSimplex[0]);
        FBestValue  := FValues[0];

        if not keepGoing (FIterations, FBestValue, FParameters) then
           begin
           FStatus := osCancelled;
           break;
           end;
        end;

  FParameters := Copy (FSimplex[0]);
  FBestValue  := FValues[0];

  case FStatus of
    osConverged :
      FStatusMessage := Format ('Converged after %d iterations.', [FIterations]);
    osCancelled :
      FStatusMessage := Format ('Cancelled after %d iterations.', [FIterations]);
    osMaxIterations :
      FStatusMessage := Format ('Reached the iteration limit (%d) without converging.',
                                [maxIterations]);
  end;

  result := FBestValue;
end;

end.
