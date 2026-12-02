program OptimizerBench;

{ Command-line harness for the v2 global optimizers.

  Validates each optimizer against standard benchmark functions with known optima
  (uTestFunctions), reporting success rate and cost statistics over many seeds
  (uBenchReport). Optimizers are dependency-free and compile unchanged into the
  main application, so what passes here is what the fitting engine runs.

  Scaffolding stage: only the random-search BASELINE is wired, to prove the
  interface and the reporting end to end. The self-adaptive DE (jDE) and PSO
  optimizers slot in next by implementing IGlobalOptimizer and being registered
  in the list below. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Diagnostics,
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
  uDifferentialEvolution in '..\Optimizers\Global\uDifferentialEvolution.pas',
  uParticleSwarm in '..\Optimizers\Global\uParticleSwarm.pas',
  uTestFunctions in 'uTestFunctions.pas',
  uLogScaleFunctions in 'uLogScaleFunctions.pas',
  uRandomSearchBaseline in 'uRandomSearchBaseline.pas',
  uLevenbergBaseline in 'uLevenbergBaseline.pas',
  uSyntheticLoad in 'uSyntheticLoad.pas',
  uBenchReport in 'uBenchReport.pas';

const
  Trials     = 30;      { independent seeds per function }
  SuccessEps = 1E-2;    { within this of the known optimum counts as a success }
  Budget     = 20000;   { cost evaluations per run - shared across optimizers }

  { Speed-up test: fewer/heavier runs, each evaluation loaded with synthetic work
    to stand in for a real simulation. }
  SpeedTrials = 3;
  SpeedBudget = 6000;
  WorkUnits   = 4000;   { busy-work iterations per evaluation }

{ Spec S14.6 regression guard: with every parameter linear the transform must be
  the identity, so an existing all-linear problem behaves exactly as it does
  today. Checked directly rather than assumed, because "no change when switched
  off" is the property that makes this safe to add. }
procedure VerifyLinearIsIdentity;
var
  suite  : TArray<TScaledTestFunction>;
  fn     : TScaledTestFunction;
  map    : TScaleMap;
  b      : TBounds;
  probe  : TDoubleArray;
  round  : TDoubleArray;
  i      : Integer;
  ok     : Boolean;
begin
  suite := ScaledSuite (5);
  fn    := suite[0];
  map   := TScaleMap.Uniform (fn.Dim, psLinear);
  b     := map.TransformBounds (fn.Bounds);
  ok    := not map.HasLog;

  for i := 0 to fn.Dim - 1 do
      if (b.Lower[i] <> fn.Bounds.Lower[i]) or (b.Upper[i] <> fn.Bounds.Upper[i]) then
         ok := False;

  { A point somewhere inside the box, carried out and back. }
  SetLength (probe, fn.Dim);
  for i := 0 to fn.Dim - 1 do
      probe[i] := fn.Bounds.Lower[i] * 3;

  round := map.ToModel (map.ToOptimizer (probe));
  for i := 0 to fn.Dim - 1 do
      if round[i] <> probe[i] then
         ok := False;

  if map.WrapCost (fn.Cost) (probe) <> fn.Cost (probe) then
     ok := False;

  { And the log10 round trip must return the same value to within rounding. }
  map   := TScaleMap.Uniform (fn.Dim, psLog10);
  round := map.ToModel (map.ToOptimizer (probe));
  for i := 0 to fn.Dim - 1 do
      if Abs (round[i] - probe[i]) > 1E-9 * Abs (probe[i]) then
         ok := False;

  Writeln;
  if ok then
     Writeln ('Scale transform self-check: PASS '
              + '(linear is the identity; log10 round-trips)')
  else
     Writeln ('Scale transform self-check: *** FAIL ***');
end;

var
  optimizers : TArray<IGlobalOptimizer>;
  opt        : IGlobalOptimizer;
  lm         : IResidualOptimizer;
  options    : TGlobalOptimizerOptions;
  speedOpts  : TGlobalOptimizerOptions;
  s30        : TArray<TTestFunction>;
  sw         : TStopwatch;

begin
  try
    { The list every registered optimizer joins - baseline first, then the real
      global optimizers so their tables read against the floor. }
    optimizers := [TRandomSearch.Create,
                   TDifferentialEvolution.Create,
                   TParticleSwarm.Create];

    options := TGlobalOptimizerOptions.Default;
    options.MaxEvaluations := Budget;
    options.Seed           := 12345;

    Writeln ('=== OptimizerBench ===');
    Writeln ('Benchmark functions with known optima; lower cost is better.');

    sw := TStopwatch.StartNew;

    for opt in optimizers do
        begin
        Writeln;
        Writeln (StringOfChar ('=', 100));
        RunSuite (opt, StandardSuite (2),  options, Trials, SuccessEps);
        RunSuite (opt, StandardSuite (10), options, Trials, SuccessEps);
        RunSuite (opt, StandardSuite (30), options, Trials, SuccessEps);
        RunSuite (opt, FixedSuite,         options, Trials, SuccessEps);
        end;

    { Levenberg-Marquardt baseline (least-squares, multi-start) - a different
      contract, so run through its own suite runner. This is the "how do the
      globals compare to a good local method?" reference. }
    lm := TLevenbergMarquardt.Create;
    Writeln;
    Writeln (StringOfChar ('=', 100));
    RunSuiteLS (lm, StandardSuite (2),  options, Trials, SuccessEps);
    RunSuiteLS (lm, StandardSuite (10), options, Trials, SuccessEps);
    RunSuiteLS (lm, StandardSuite (30), options, Trials, SuccessEps);
    RunSuiteLS (lm, FixedSuite,         options, Trials, SuccessEps);

    { Linear vs log10 parameter scale, on functions shaped like a real
      estimation problem: every dimension bounded at 100x as 108 of B2's 116 fit
      items are, decades apart from each other, optimum in the lower decade,
      cost driven by the ratio p/p*. The standard suite above cannot show this -
      its domains are symmetric and linear, so the transform has nothing to do.
      Run before finalising PSO/DE tuning (spec S14.2). }
    Writeln;
    Writeln (StringOfChar ('=', 100));
    Writeln ('=== Parameter scale: does searching in log10 space help? ===');
    VerifyLinearIsIdentity;
    for opt in optimizers do
        begin
        RunScaleComparison (opt, ScaledSuite (5),  options, Trials, SuccessEps);
        RunScaleComparison (opt, ScaledSuite (10), options, Trials, SuccessEps);
        end;

    { Parallel speed-up, with a synthetic per-evaluation load standing in for a
      real simulation. Serial and parallel produce identical results (CostDiff
      ≈ 0) - only the time differs. Two 30-D functions where the full budget is
      spent, so the population evaluation dominates. }
    Writeln;
    Writeln (StringOfChar ('=', 100));
    Writeln ('=== Parallel speed-up (synthetic load per evaluation) ===');
    speedOpts := options;
    speedOpts.MaxEvaluations := SpeedBudget;
    s30 := StandardSuite (30);
    RunSpeedup (TDifferentialEvolution.Create, [s30[0], s30[2]], speedOpts, SpeedTrials, WorkUnits);
    RunSpeedup (TParticleSwarm.Create,         [s30[0], s30[2]], speedOpts, SpeedTrials, WorkUnits);

    sw.Stop;
    Writeln;
    Writeln (Format ('Completed in %.2f s.', [sw.Elapsed.TotalSeconds]));
  except
    on E: Exception do
       Writeln (ErrOutput, 'FATAL: ', E.ClassName, ': ', E.Message);
  end;
end.
