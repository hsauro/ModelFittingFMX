unit uOptimizerBase;

{ Vendored from ..\..\EnzymeFitting\uOptimizerBase.pas and refactored to the
  vector objective of spec S4, Design B. The EnzymeFitting original is left
  untouched (spec S3.1).

  What changed and why:

  - The objective is now a *parameter vector* -> scalar, not (x, params) ->
    scalar. The original called the objective once per data point, which for a
    simulation-based fit would mean one integration per point. One call here is
    one simulation for the whole dataset (NFR-6).
  - Residuals come back alongside the scalar, so the same contract serves
    Nelder-Mead (needs the scalar only) and M5's Levenberg-Marquardt (needs the
    residual vector for its Jacobian).
  - The objective is a method pointer rather than a plain function pointer, so
    the residual adapter can live on TFittingEngine and carry its own state.
  - TVector / TMatrix are gone in favour of TArray<double>. EnzymeFitting's
    uMatrix collides by unit name with CommonCode's uMatrix, which this project
    already links for RoadRunner, so they could not both be used; and the
    optimizers need very little of either.
  - Bounds (FR-10), a progress/cancel callback (FR-13) and a status code are
    new. The original had a bare stopOptimizer flag and no way to report why a
    run ended.

  setTuningParameter is kept as-is because FR-12 names it. }

interface

Uses
  System.SysUtils, System.Math, System.Generics.Collections, System.SyncObjs;

type
  EOptimizerException = class (Exception);

  { Design B (spec S4). Given a trial parameter vector, run the model once and
    return the weighted sum of squared residuals, filling `residuals` with the
    individual weighted terms.

    An implementation must not raise for an unusable parameter vector - a stiff
    or non-integrable trial point is normal during a search. Return a large
    finite value instead so the optimizer simply moves away from it. }
  TResidualFunction = function (const parameters : TArray<double>;
                                var residuals : TArray<double>) : double of object;

  { Called once per iteration. Set cancel to True to stop the run. }
  TOptimizerProgress = procedure (iteration : integer; currentValue : double;
                                  const parameters : TArray<double>;
                                  var cancel : boolean) of object;

  TOptimizerStatus = (osNotRun, osConverged, osMaxIterations, osCancelled, osFailed);

  TTuningValue = record
     iValue : integer;
     dValue : double;
     constructor Create (ivalue : integer); overload;
     constructor Create (dValue : double); overload;
  end;

  TOptimizerBase = class (TObject)
    protected
      FResidualFunction : TResidualFunction;
      FProgress         : TOptimizerProgress;

      FParameterCount   : integer;
      FResidualCount    : integer;

      FParameters       : TArray<double>;   { best found so far }
      FStandardErrors   : TArray<double>;   { LM only; zero elsewhere }

      { Parameter correlation matrix (FR-18b), n x n, LM only. Empty when
        FHasStandardErrors is False. Normalised from the covariance, so the
        diagonal is 1 and every entry lies in [-1, 1]. }
      FCorrelation      : TArray<TArray<double>>;

      FLowerBounds      : TArray<double>;
      FUpperBounds      : TArray<double>;

      FStop             : boolean;
      FIterations       : integer;
      FEvaluations      : integer;
      FBestValue        : double;
      FStatus           : TOptimizerStatus;
      FStatusMessage    : string;

      { Set by an optimizer that produces covariance-based standard errors
        (Levenberg-Marquardt). Nelder-Mead leaves it False. }
      FHasStandardErrors : boolean;

      FTuning : TDictionary<string, TTuningValue>;

      { Clamps into the bounds, then evaluates, discarding the residual vector.
        Nelder-Mead needs only the scalar. }
      function  evaluate (const trial : TArray<double>) : double;

      { As evaluate, but also returns the individual weighted residuals -
        Levenberg-Marquardt differentiates these to build its Jacobian. Every
        objective call in a derived class goes through here (evaluate delegates
        to it) so bounds and the evaluation count are honoured in one place. }
      function  evaluateResiduals (const trial : TArray<double>;
                                   var residuals : TArray<double>) : double;

      { Returns a copy of trial with every element pulled inside its bounds. }
      function  clampToBounds (const trial : TArray<double>) : TArray<double>;

      { Fires OnProgress and folds in the stop flag. False means "stop now". }
      function  keepGoing (iteration : integer; value : double;
                           const parameters : TArray<double>) : boolean;

      function  getParameter (index : integer) : double;
      function  getStandardError (index : integer) : double;
      function  getConverged : boolean;
    public
      constructor Create (residualCount, parameterCount : integer); virtual;
      destructor  Destroy; override;

      { Runs the search from initialGuess and returns the final objective
        value. Never raises for a bad trial point; check Status afterwards. }
      function execute (const initialGuess : TArray<double>) : double; virtual; abstract;

      { FR-13. Safe to call from another thread; the run stops at the next
        iteration boundary. }
      procedure stopOptimizer;

      { FR-10. Either array may be empty for "unbounded", and individual
        entries may be +/-Inf. }
      procedure setBounds (const lower, upper : TArray<double>);

      procedure setResidualFunction (const fn : TResidualFunction);
      procedure setProgressCallback (const fn : TOptimizerProgress);

      { FR-12 }
      procedure setTuningParameter (const name : string; value : integer); overload;
      procedure setTuningParameter (const name : string; value : double); overload;
      function  getTuningParameterInteger (const name : string; defaultValue : integer) : integer;
      function  getTuningParameterDouble (const name : string; defaultValue : double) : double;

      property ParameterCount : integer read FParameterCount;
      property ResidualCount  : integer read FResidualCount;
      property Parameters     : TArray<double> read FParameters;
      property StandardErrors : TArray<double> read FStandardErrors;
      property Correlation    : TArray<TArray<double>> read FCorrelation;
      property Parameter[index : integer] : double read getParameter;
      property StandardError[index : integer] : double read getStandardError;
      property Iterations     : integer read FIterations;
      property Evaluations    : integer read FEvaluations;
      property BestValue      : double read FBestValue;
      property Status         : TOptimizerStatus read FStatus;
      property StatusMessage  : string read FStatusMessage;
      property Converged      : boolean read getConverged;
      property HasStandardErrors : boolean read FHasStandardErrors;
  end;

function optimizerStatusToString (status : TOptimizerStatus) : string;

implementation

constructor TTuningValue.Create (ivalue : integer);
begin
  self.iValue := ivalue;
  self.dValue := ivalue;
end;


constructor TTuningValue.Create (dValue : double);
begin
  self.dValue := dValue;
  self.iValue := 0;
end;


function optimizerStatusToString (status : TOptimizerStatus) : string;
begin
  case status of
    osConverged     : result := 'converged';
    osMaxIterations : result := 'stopped at the iteration limit';
    osCancelled     : result := 'cancelled';
    osFailed        : result := 'failed';
  else
    result := 'not run';
  end;
end;

// ---------------------------------------------------------------------------

constructor TOptimizerBase.Create (residualCount, parameterCount : integer);
var
  i : integer;
begin
  inherited Create;

  if parameterCount < 1 then
     raise EOptimizerException.Create ('At least one parameter must be selected for fitting.');

  { Needing at least as many observations as parameters is a LEAST-SQUARES
    requirement, not a general one, so it is enforced by TMarquardt rather than
    here. Levenberg-Marquardt solves the normal equations, and with N < K that
    system is rank-deficient - the damping still returns an answer, but it is
    arbitrary along the directions the data says nothing about.

    Every method that minimises a scalar objective is entitled to run on an
    under-determined problem, and refusing would block exactly the case the
    global optimizers exist for: BioPreDyn-Bench B2 estimates 116 parameters
    against 110 observations, and finding a good objective value in that space
    IS the benchmark. TFittingEngine.readyToFit has always said so; this
    constructor contradicted it, so an under-determined Nelder-Mead run passed
    the readiness check and then raised here. }

  FResidualCount  := residualCount;
  FParameterCount := parameterCount;

  SetLength (FParameters, parameterCount);
  SetLength (FStandardErrors, parameterCount);
  SetLength (FLowerBounds, parameterCount);
  SetLength (FUpperBounds, parameterCount);
  for i := 0 to parameterCount - 1 do
      begin
      FLowerBounds[i] := NegInfinity;
      FUpperBounds[i] := Infinity;
      end;

  FStop      := false;
  FStatus    := osNotRun;
  FBestValue := Infinity;
  FHasStandardErrors := false;
  FTuning    := TDictionary<string, TTuningValue>.Create;
end;


destructor TOptimizerBase.Destroy;
begin
  FTuning.Free;
  inherited;
end;


procedure TOptimizerBase.stopOptimizer;
begin
  FStop := true;
end;


procedure TOptimizerBase.setBounds (const lower, upper : TArray<double>);
var
  i : integer;
begin
  for i := 0 to FParameterCount - 1 do
      begin
      if i < Length (lower) then
         FLowerBounds[i] := lower[i];
      if i < Length (upper) then
         FUpperBounds[i] := upper[i];

      if FLowerBounds[i] > FUpperBounds[i] then
         raise EOptimizerException.CreateFmt (
           'Parameter %d has a lower bound (%g) above its upper bound (%g).',
           [i + 1, FLowerBounds[i], FUpperBounds[i]]);
      end;
end;


procedure TOptimizerBase.setResidualFunction (const fn : TResidualFunction);
begin
  FResidualFunction := fn;
end;


procedure TOptimizerBase.setProgressCallback (const fn : TOptimizerProgress);
begin
  FProgress := fn;
end;


function TOptimizerBase.clampToBounds (const trial : TArray<double>) : TArray<double>;
var
  i : integer;
begin
  SetLength (result, Length (trial));
  for i := 0 to High (trial) do
      begin
      result[i] := trial[i];
      if result[i] < FLowerBounds[i] then
         result[i] := FLowerBounds[i];
      if result[i] > FUpperBounds[i] then
         result[i] := FUpperBounds[i];
      end;
end;


function TOptimizerBase.evaluate (const trial : TArray<double>) : double;
var
  residuals : TArray<double>;
begin
  SetLength (residuals, FResidualCount);
  result := evaluateResiduals (trial, residuals);
end;


function TOptimizerBase.evaluateResiduals (const trial : TArray<double>;
                                           var residuals : TArray<double>) : double;
var
  bounded : TArray<double>;
begin
  if not Assigned (FResidualFunction) then
     raise EOptimizerException.Create (
       'No residual function was supplied (use setResidualFunction).');

  bounded := clampToBounds (trial);
  if Length (residuals) <> FResidualCount then
     SetLength (residuals, FResidualCount);

  result := FResidualFunction (bounded, residuals);

  { Interlocked, because a population method may call this from several worker
    threads at once (TGlobalOptimizerAdapter with Parallel on). A plain Inc is a
    read-modify-write and loses updates under concurrency - B2ParallelTest caught
    exactly that, reporting 1280 evaluations against the serial run's 1281 while
    the separately-interlocked simulation count matched. An evaluation count that
    quietly drifts low would undermine every cost comparison that uses it. }
  TInterlocked.Increment (FEvaluations);

  { A NaN would poison every comparison in the search and silently derail it. }
  if IsNan (result) then
     result := Infinity;
end;


function TOptimizerBase.keepGoing (iteration : integer; value : double;
                                   const parameters : TArray<double>) : boolean;
var
  cancel : boolean;
begin
  if FStop then
     exit (false);

  if Assigned (FProgress) then
     begin
     cancel := false;
     FProgress (iteration, value, parameters, cancel);
     if cancel then
        FStop := true;
     end;

  result := not FStop;
end;


function TOptimizerBase.getParameter (index : integer) : double;
begin
  if (index < 0) or (index >= FParameterCount) then
     raise EOptimizerException.CreateFmt ('No such fitting parameter <%d>', [index]);
  result := FParameters[index];
end;


function TOptimizerBase.getStandardError (index : integer) : double;
begin
  if (index < 0) or (index >= FParameterCount) then
     raise EOptimizerException.CreateFmt ('No such fitting parameter <%d>', [index]);
  result := FStandardErrors[index];
end;


function TOptimizerBase.getConverged : boolean;
begin
  result := FStatus = osConverged;
end;


procedure TOptimizerBase.setTuningParameter (const name : string; value : integer);
begin
  FTuning.AddOrSetValue (name, TTuningValue.Create (value));
end;


procedure TOptimizerBase.setTuningParameter (const name : string; value : double);
begin
  FTuning.AddOrSetValue (name, TTuningValue.Create (value));
end;


function TOptimizerBase.getTuningParameterInteger (const name : string;
                                                   defaultValue : integer) : integer;
var
  v : TTuningValue;
begin
  { The original returned an undefined result for an unknown key. }
  if FTuning.TryGetValue (name, v) then
     result := v.iValue
  else
     result := defaultValue;
end;


function TOptimizerBase.getTuningParameterDouble (const name : string;
                                                  defaultValue : double) : double;
var
  v : TTuningValue;
begin
  if FTuning.TryGetValue (name, v) then
     result := v.dValue
  else
     result := defaultValue;
end;

end.
