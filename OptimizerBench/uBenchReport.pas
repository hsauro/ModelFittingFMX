unit uBenchReport;

{ Runs an optimizer over a benchmark suite and prints a results table.

  Global optimizers are stochastic, so a single run proves nothing: each function
  is run over many independent seeds and the DISTRIBUTION of outcomes is reported
  - success rate, best/median/mean/worst final cost, mean cost-evaluations, and
  mean wall-clock time. "Success" is reaching within SuccessEps of the known
  optimum. A fixed evaluation budget (set on the options) keeps optimizers
  comparable.

  MeanMs (mean wall-clock per trial) is here mainly as the serial baseline for
  judging the parallel speed-up later: on these trivial analytic functions the
  time is dominated by optimizer bookkeeping, but the column format is what the
  parallel run will be compared against once the objective is a real simulation.

  Two runners, one for each optimizer contract: RunSuite drives an
  IGlobalOptimizer (scalar cost), RunSuiteLS drives an IResidualOptimizer (LM,
  via each function's residual form). Both share the header/row formatting. }

interface

uses
  uGlobalOptimizerTypes, uTestFunctions, uLogScaleFunctions;

{ Scalar-cost optimizers (PSO, DE, random search). }
procedure RunSuite (const opt : IGlobalOptimizer; const suite : array of TTestFunction;
                    const options : TGlobalOptimizerOptions;
                    trials : Integer; successEps : double);

{ Least-squares optimizers (Levenberg-Marquardt), using each function's residual form. }
procedure RunSuiteLS (const opt : IResidualOptimizer; const suite : array of TTestFunction;
                      const options : TGlobalOptimizerOptions;
                      trials : Integer; successEps : double);

{ Serial-vs-parallel timing for a scalar-cost optimizer. Each evaluation is
  loaded with `workUnits` of synthetic busy-work (uSyntheticLoad) to stand in for
  a real simulation. Runs each function serially then in parallel with identical
  seeds - the results are bit-identical, so CostDiff confirms correctness while
  Speedup shows the parallel gain. Early stopping is disabled so both modes do
  the same amount of work. }
procedure RunSpeedup (const opt : IGlobalOptimizer; const suite : array of TTestFunction;
                      const options : TGlobalOptimizerOptions;
                      trials, workUnits : Integer);

{ Runs each function twice - once with the parameters searched in linear space,
  once in log10 space - and prints the two side by side. Everything else is held
  identical: same optimizer, same seeds, same evaluation budget, same objective
  in model units. The only difference is the space the optimizer searches, so
  the gap between the columns is what the transform is worth (spec S14.6).

  A large gap is expected on these functions. No gap means the transform is not
  wired in where it is believed to be - which is the other thing this test is
  for. }
procedure RunScaleComparison (const opt : IGlobalOptimizer;
                              const suite : array of TScaledTestFunction;
                              const options : TGlobalOptimizerOptions;
                              trials : Integer; successEps : double);

implementation

uses
  System.SysUtils, System.Math, System.Diagnostics, System.Classes,
  System.Generics.Collections, System.Generics.Defaults,
  uSyntheticLoad, uParameterScale;

function median (values : TArray<double>) : double;
var
  n : Integer;
begin
  n := Length (values);
  if n = 0 then Exit (NaN);
  TArray.Sort<double> (values);
  if Odd (n) then
     Result := values[n div 2]
  else
     Result := 0.5 * (values[n div 2 - 1] + values[n div 2]);
end;


{ Per-trial seed: distinct and reproducible from the base seed. }
function trialSeed (base : Cardinal; t : Integer) : Cardinal;
begin
  Result := base + Cardinal (t) * 2654435761;
end;


procedure printHeader (const optName : string; trials, budget : Integer; successEps : double);
begin
  Writeln;
  Writeln (Format ('Optimizer: %s    trials/function: %d    eval budget: %d    success eps: %g',
                   [optName, trials, budget, successEps]));
  Writeln (Format ('%-12s %4s %8s %12s %12s %12s %12s %10s %10s',
                   ['Function', 'Dim', 'Success', 'Best', 'Median', 'Mean', 'Worst',
                    'MeanEvals', 'MeanMs']));
  Writeln (StringOfChar ('-', 100));
end;


procedure printRow (const fnName : string; dim : Integer; knownOpt, successEps : double;
                    const costs, times : TArray<double>; evalSum : Int64);
var
  t, trials, successes : Integer;
  best, worst, meanCost, meanMs : double;
begin
  trials    := Length (costs);
  successes := 0;
  best      := Infinity;
  worst     := -Infinity;
  meanCost  := 0;
  meanMs    := 0;

  for t := 0 to trials - 1 do
      begin
      meanCost := meanCost + costs[t];
      meanMs   := meanMs + times[t];
      if costs[t] < best  then best  := costs[t];
      if costs[t] > worst then worst := costs[t];
      if (costs[t] - knownOpt) <= successEps then
         Inc (successes);
      end;

  meanCost := meanCost / trials;
  meanMs   := meanMs / trials;

  Writeln (Format ('%-12s %4d %7.0f%% %12.4g %12.4g %12.4g %12.4g %10.0f %10.2f',
                   [fnName, dim,
                    100.0 * successes / trials,
                    best, median (costs), meanCost, worst,
                    evalSum / trials, meanMs]));
end;


procedure RunSuite (const opt : IGlobalOptimizer; const suite : array of TTestFunction;
                    const options : TGlobalOptimizerOptions;
                    trials : Integer; successEps : double);
var
  f, t    : Integer;
  fn      : TTestFunction;
  runOpts : TGlobalOptimizerOptions;
  res     : TOptimizerResult;
  costs   : TArray<double>;
  times   : TArray<double>;
  evalSum : Int64;
  sw      : TStopwatch;
begin
  printHeader (opt.Name, trials, options.MaxEvaluations, successEps);

  for f := 0 to High (suite) do
      begin
      fn := suite[f];
      SetLength (costs, trials);
      SetLength (times, trials);
      evalSum := 0;

      for t := 0 to trials - 1 do
          begin
          runOpts            := options;
          runOpts.Seed       := trialSeed (options.Seed, t);
          runOpts.TargetCost := fn.KnownOptimum;
          runOpts.TargetTol  := successEps;

          sw  := TStopwatch.StartNew;
          res := opt.Minimize (fn.Cost, fn.Bounds, runOpts);
          sw.Stop;

          costs[t] := res.BestCost;
          times[t] := sw.Elapsed.TotalMilliseconds;
          evalSum  := evalSum + res.Evaluations;
          end;

      printRow (fn.Name, fn.Dim, fn.KnownOptimum, successEps, costs, times, evalSum);
      end;
end;


procedure RunSuiteLS (const opt : IResidualOptimizer; const suite : array of TTestFunction;
                      const options : TGlobalOptimizerOptions;
                      trials : Integer; successEps : double);
var
  f, t    : Integer;
  fn      : TTestFunction;
  runOpts : TGlobalOptimizerOptions;
  res     : TOptimizerResult;
  costs   : TArray<double>;
  times   : TArray<double>;
  evalSum : Int64;
  sw      : TStopwatch;
begin
  printHeader (opt.Name, trials, options.MaxEvaluations, successEps);

  for f := 0 to High (suite) do
      begin
      fn := suite[f];
      SetLength (costs, trials);
      SetLength (times, trials);
      evalSum := 0;

      for t := 0 to trials - 1 do
          begin
          runOpts            := options;
          runOpts.Seed       := trialSeed (options.Seed, t);
          runOpts.TargetCost := fn.KnownOptimum;
          runOpts.TargetTol  := successEps;

          sw  := TStopwatch.StartNew;
          res := opt.Minimize (fn.Residuals, 0, fn.Bounds, runOpts);
          sw.Stop;

          costs[t] := res.BestCost;
          times[t] := sw.Elapsed.TotalMilliseconds;
          evalSum  := evalSum + res.Evaluations;
          end;

      printRow (fn.Name, fn.Dim, fn.KnownOptimum, successEps, costs, times, evalSum);
      end;
end;


procedure RunSpeedup (const opt : IGlobalOptimizer; const suite : array of TTestFunction;
                      const options : TGlobalOptimizerOptions;
                      trials, workUnits : Integer);
var
  f, t     : Integer;
  fn       : TTestFunction;
  wrapped  : TCostFunction;
  runOpts  : TGlobalOptimizerOptions;
  res      : TOptimizerResult;
  sw       : TStopwatch;
  serialMs, parMs, maxDiff : double;
  costS, costP : double;

  function timeRun (parallel : Boolean; seed : Cardinal; out best : double) : double;
  begin
    runOpts                := options;
    runOpts.Seed           := seed;
    runOpts.Parallel       := parallel;
    { Disable early stopping so both modes run the full budget - a fair timing. }
    runOpts.TargetCost     := NegInfinity;
    runOpts.TargetTol      := 0;
    runOpts.StallGenerations := 0;

    sw   := TStopwatch.StartNew;
    res  := opt.Minimize (wrapped, fn.Bounds, runOpts);
    sw.Stop;
    best := res.BestCost;
    Result := sw.Elapsed.TotalMilliseconds;
  end;

begin
  Writeln;
  Writeln (Format ('Parallel speed-up: %s    work units/eval: %d    logical cores: %d',
                   [opt.Name, workUnits, TThread.ProcessorCount]));
  Writeln (Format ('trials/function: %d    eval budget: %d', [trials, options.MaxEvaluations]));
  Writeln (Format ('%-12s %4s %12s %12s %10s %12s',
                   ['Function', 'Dim', 'SerialMs', 'ParallelMs', 'Speedup', 'CostDiff']));
  Writeln (StringOfChar ('-', 72));

  for f := 0 to High (suite) do
      begin
      fn      := suite[f];
      wrapped := WithWork (fn.Cost, workUnits);
      serialMs := 0;
      parMs    := 0;
      maxDiff  := 0;

      for t := 0 to trials - 1 do
          begin
          serialMs := serialMs + timeRun (false, trialSeed (options.Seed, t), costS);
          parMs    := parMs    + timeRun (true,  trialSeed (options.Seed, t), costP);
          maxDiff  := Max (maxDiff, Abs (costS - costP));
          end;

      serialMs := serialMs / trials;
      parMs    := parMs / trials;

      Writeln (Format ('%-12s %4d %12.2f %12.2f %9.2fx %12.3g',
                       [fn.Name, fn.Dim, serialMs, parMs,
                        IfThen (parMs > 0, serialMs / parMs, 0), maxDiff]));
      end;
end;


procedure RunScaleComparison (const opt : IGlobalOptimizer;
                              const suite : array of TScaledTestFunction;
                              const options : TGlobalOptimizerOptions;
                              trials : Integer; successEps : double);
var
  f, t     : Integer;
  fn       : TScaledTestFunction;
  map      : TScaleMap;
  linCosts : TArray<double>;
  logCosts : TArray<double>;
  linEvals : Int64;
  logEvals : Int64;
  logged   : Integer;

  { One set of trials against a given objective/bounds pair. }
  procedure runTrials (const cost : TCostFunction; const bounds : TBounds;
                       var costs : TArray<double>; out evalSum : Int64);
  var
    tt      : Integer;
    runOpts : TGlobalOptimizerOptions;
    res     : TOptimizerResult;
  begin
    SetLength (costs, trials);
    evalSum := 0;
    for tt := 0 to trials - 1 do
        begin
        runOpts            := options;
        runOpts.Seed       := trialSeed (options.Seed, tt);
        runOpts.TargetCost := fn.KnownOptimum;
        runOpts.TargetTol  := successEps;

        res := opt.Minimize (cost, bounds, runOpts);

        costs[tt] := res.BestCost;
        evalSum   := evalSum + res.Evaluations;
        end;
  end;

  function successRate (const costs : TArray<double>) : double;
  var
    tt, n : Integer;
  begin
    n := 0;
    for tt := 0 to High (costs) do
        if (costs[tt] - fn.KnownOptimum) <= successEps then
           Inc (n);
    Result := 100.0 * n / Length (costs);
  end;

begin
  Writeln;
  Writeln (Format ('=== Linear vs log10 parameter scale: %s ===', [opt.Name]));
  Writeln (Format ('trials/function: %d    eval budget: %d    success eps: %g',
                   [trials, options.MaxEvaluations, successEps]));
  Writeln (Format ('%-16s %4s %8s %12s %8s %12s %6s',
                   ['Function', 'Dim', 'LinSucc', 'LinMedian',
                    'LogSucc', 'LogMedian', 'Logged']));
  Writeln (StringOfChar ('-', 78));

  for f := 0 to High (suite) do
      begin
      fn  := suite[f];

      { The automatic rule from spec S14.3 decides which dimensions qualify.
        On this suite every dimension is bounded at 100x, so all of them should
        - and 'Logged' below reports that rather than assuming it. }
      map    := TScaleMap.FromBounds (fn.Bounds);
      logged := 0;
      for t := 0 to map.Dim - 1 do
          if map.Scales[t] = psLog10 then
             Inc (logged);

      { Linear: the objective and bounds exactly as given. }
      runTrials (fn.Cost, fn.Bounds, linCosts, linEvals);

      { log10: the same objective, wrapped so the optimizer searches log space.
        This is precisely what the fitting engine's adapter will do. }
      runTrials (map.WrapCost (fn.Cost), map.TransformBounds (fn.Bounds),
                 logCosts, logEvals);

      Writeln (Format ('%-16s %4d %7.0f%% %12.4g %7.0f%% %12.4g %4d/%d',
                       [fn.Name, fn.Dim,
                        successRate (linCosts), median (linCosts),
                        successRate (logCosts), median (logCosts),
                        logged, map.Dim]));
      end;
end;

end.
