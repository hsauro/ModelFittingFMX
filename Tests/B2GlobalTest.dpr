program B2GlobalTest;

{ Spec S11.1: the global optimizers (particle swarm, self-adaptive differential
  evolution) driving a real fit through the application's own engine.

  Why this test exists separately from OptimizerBench. The bench already proves
  the optimizers find the minima of known test functions. What it cannot prove is
  that they are correctly WIRED: that TGlobalOptimizerAdapter presents
  IGlobalOptimizer's scalar cost through the residual-vector contract runFit
  drives, that the parameter-scale transform is applied on the way in and undone
  on the way out, that bounds reach the swarm, that Cancel gets through, and that
  the existing optimizers were not disturbed on the way past. Those are
  integration facts, and only the engine can show them.

  It fits the same five B2 CSVs and the same eight parameters as B2MultiSetTest,
  from the same perturbed start, so the numbers are directly comparable to the
  Levenberg-Marquardt run recorded there.

  What is and is not a criterion. Beating Levenberg-Marquardt is NOT required: LM
  starts at 1.5x nominal, which is a good guess on a smooth problem, and it is
  entitled to win from there. What IS required is that a global run never comes
  back worse than its own starting point, that its answer is reproducible for a
  fixed seed, and that it respects its budget and its bounds. B2's known
  non-identifiability is not a criterion here either. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.Diagnostics,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uModelManager in '..\uModelManager.pas',
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
  uParticleSwarm in '..\Optimizers\Global\uParticleSwarm.pas',
  uDifferentialEvolution in '..\Optimizers\Global\uDifferentialEvolution.pas',
  uFitParameter in '..\uFitParameter.pas',
  uFitDataSet in '..\uFitDataSet.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
  uFitResult in '..\uFitResult.pas',
  uLinearAlgebra in '..\Optimizers\uLinearAlgebra.pas',
  uOptimizerBase in '..\Optimizers\uOptimizerBase.pas',
  uNelderMead in '..\Optimizers\uNelderMead.pas',
  uMarquardt in '..\Optimizers\uMarquardt.pas',
  uGlobalAdapter in '..\Optimizers\Global\uGlobalAdapter.pas',
  uFittingEngine in '..\uFittingEngine.pas',
  uComplex in '..\..\..\CommonCode\libRoadRunner\uComplex.pas',
  uEigenvalues in '..\..\..\CommonCode\libRoadRunner\uEigenvalues.pas',
  uIMSLLib in '..\..\..\CommonCode\libRoadRunner\uIMSLLib.pas',
  uJVector in '..\..\..\CommonCode\libRoadRunner\uJVector.pas',
  uMatrix in '..\..\..\CommonCode\libRoadRunner\uMatrix.pas',
  uRoadRunner.API in '..\..\..\CommonCode\libRoadRunner\uRoadRunner.API.pas',
  uRoadRunner in '..\..\..\CommonCode\libRoadRunner\uRoadRunner.pas',
  uRR2DSimpleMatrix in '..\..\..\CommonCode\libRoadRunner\uRR2DSimpleMatrix.pas',
  uRRList in '..\..\..\CommonCode\libRoadRunner\uRRList.pas',
  uRRTypes in '..\..\..\CommonCode\libRoadRunner\uRRTypes.pas';

const
  ExpectedResiduals = 110;   { 56 + 11 + 8 + 15 + 20 }

  { The same eight as B2MultiSetTest and B2SmokeTest, so all three compare. }
  FitIds : array [0..7] of string =
    ('rmaxPGI', 'rmaxPFK', 'rmaxPK', 'rmaxENO', 'rmaxPTS',
     'KPGIg6p', 'KPKpep', 'KPFKf6ps');

  { A generation costs a population of objective evaluations, and on B2 each
    evaluation is five simulations, so this is kept small enough that the test
    finishes in a reasonable time. It is a wiring test, not a tuning run. }
  Generations = 12;

var
  failures : integer = 0;
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  nominal  : array [0..7] of double;
  startSSR : double;


procedure check (const description : string; condition : boolean);
begin
  if condition then
     WriteLn ('  PASS  ', description)
  else
     begin
     WriteLn ('  FAIL  ', description);
     Inc (failures);
     end;
end;


{ Ticks the eight parameters, bounds them at a decade either side of nominal and
  starts them at 1.5x nominal - identical to B2MultiSetTest. Called before every
  run so each optimizer starts from exactly the same place. }
procedure selectFitSubset (withBounds : boolean = true);
var
  i : integer;
  p : TFitParameter;
begin
  for i := 0 to params.Count - 1 do
      params[i].Fit := false;

  for i := 0 to High (FitIds) do
      begin
      p := params.find (FitIds[i]);
      if p = nil then
         begin WriteLn ('  FAIL  parameter not found: ', FitIds[i]); Continue; end;

      p.Fit := true;
      if withBounds then
         begin
         p.LowerBound := nominal[i] / 10;
         p.UpperBound := nominal[i] * 10;
         end
      else
         begin
         p.LowerBound := NoLowerBound;
         p.UpperBound := NoUpperBound;
         end;
      p.InitialGuess    := nominal[i] * 1.5;
      p.GuessOverridden := true;
      end;
end;


{ One run, reported. maxIterations means generations for a population method and
  iterations for the other two; the engine passes it through as 'maxIterations'
  either way. }
function runOne (kind : TOptimizerKind; maxIterations : integer;
                 out ssr : double; out evaluations : integer) : boolean;
var
  fit : TFitResult;
  sw  : TStopwatch;
begin
  selectFitSubset;

  engine.resetSimulationCount;
  sw  := TStopwatch.StartNew;
  fit := engine.runFit (kind, maxIterations, 1E-8);
  sw.Stop;
  try
    result      := fit.Succeeded;
    ssr         := fit.SumOfSquares;
    evaluations := fit.Evaluations;

    WriteLn (Format ('    %-28s SSR %14.6g   %5d evals   %5d sims   %6.1f s',
                     [optimizerKindToString (kind), ssr, fit.Evaluations,
                      engine.SimulationCount, sw.Elapsed.TotalSeconds]));

    { Spec S13 step 3 reaching the optimizer path, not just the objective a test
      calls directly. Five simulations per evaluation is what this cost before
      condition grouping, and it is what the population methods could not
      afford. }
    check ('  ... at about one simulation per evaluation, not five',
           engine.SimulationCount < fit.Evaluations * 2);
    if not result then
       WriteLn ('        ', fit.StatusMessage);

    { A global optimizer produces no covariance, so it must not claim standard
      errors. Reporting a swarm's spread as a standard error would be an
      invented number, and this is where that would show up. }
    if kind in GlobalOptimizerKinds then
       check ('  ... and reports no standard errors',
              (fit.EstimateCount > 0) and not fit[0].HasStandardError);
  finally
    fit.Free;
  end;
end;


var
  errMsg    : string;
  baseDir   : string;
  symbols   : TStringList;
  ds        : TFitDataSet;
  fit       : TFitResult;
  i, c      : integer;
  psoSSR, deSSR, lmSSR, repeatSSR : double;
  psoEvals, deEvals, lmEvals, repeatEvals : integer;
  est       : TParameterEstimate;
  inBounds  : boolean;
  p         : TFitParameter;

begin
  try
    WriteLn ('=== B2 with the global optimizers (spec S11.1) ===');
    WriteLn;

    if not TModelManager.initialiseLibraries (errMsg) then
       begin WriteLn ('FAIL library start-up: ', errMsg); Halt (1); end;

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      WriteLn ('[1] Model and data');
      if not model.loadFromFile (baseDir + 'SBML\b2.xml') then
         begin WriteLn ('FAIL model load: ', model.LastError); Halt (1); end;
      params.syncFromModel (model);

      symbols := model.getTimeCourseSymbols;
      try
        for i := 1 to 5 do
            begin
            ds := TFitDataSet.Create;
            dataSets.Add (ds);
            ds.Name := Format ('chass_exp_%d', [i]);
            if not ds.loadFromCSVFile (baseDir + Format ('COPASI\chass_exp_%d.csv', [i]),
                                       errMsg) then
               begin WriteLn ('FAIL data load: ', errMsg); Halt (1); end;
            ds.Kind      := dsTimeCourse;
            ds.Weighting := wmUniform;
            ds.autoMapColumns (symbols);
            end;
      finally
        symbols.Free;
      end;

      { Nominal values are what the model was loaded with, before any guess is
        overridden. }
      for i := 0 to High (FitIds) do
          begin
          p := params.find (FitIds[i]);
          if p <> nil then nominal[i] := p.InitialGuess;
          end;

      WriteLn (Format ('    %d global parameters, %d datasets, %d residuals',
                       [params.Count, dataSets.Count, ExpectedResiduals]));
      WriteLn (Format ('    fitting %d of them, bounded at nominal/10 .. nominal*10, ' +
                       'started at 1.5x nominal', [Length (FitIds)]));

      // --- readiness -------------------------------------------------------
      WriteLn;
      WriteLn ('[2] Readiness');
      selectFitSubset (true);
      check ('particle swarm is ready when the bounds are finite',
             engine.readyToFit (okParticleSwarm, errMsg));
      check ('differential evolution is ready too',
             engine.readyToFit (okDifferentialEvolution, errMsg));

      { The requirement that mirrors LM's "enough observations": a population is
        drawn from inside the box, so the box has to exist. }
      selectFitSubset (false);
      check ('and is refused when a parameter has no bounds',
             not engine.readyToFit (okParticleSwarm, errMsg));
      WriteLn ('        ', errMsg);
      check ('the message names the unbounded parameters',
             Pos ('rmaxPGI', errMsg) > 0);
      check ('while Levenberg-Marquardt is unaffected by that',
             engine.readyToFit (okLevenbergMarquardt, errMsg));

      // --- the starting point ----------------------------------------------
      WriteLn;
      WriteLn ('[3] The sum of squares at the starting point');
      selectFitSubset (true);
      engine.applyInitialGuesses;
      fit := engine.runFit (okLevenbergMarquardt, 1, 1E-8);
      try
        { One LM iteration from the perturbed start is a cheap way to get a
          number of the right order for the start; the real reference is the
          per-optimizer comparison below. }
        WriteLn (Format ('    after a single LM iteration: SSR %.6g', [fit.SumOfSquares]));
        startSSR := fit.SumOfSquares;
      finally
        fit.Free;
      end;

      // --- the four optimizers ---------------------------------------------
      WriteLn;
      WriteLn ('[4] All four optimizers, same problem, same start');
      check ('Levenberg-Marquardt runs', runOne (okLevenbergMarquardt, 60, lmSSR, lmEvals));
      check ('particle swarm runs', runOne (okParticleSwarm, Generations, psoSSR, psoEvals));
      check ('differential evolution runs',
             runOne (okDifferentialEvolution, Generations, deSSR, deEvals));

      { The guarantee the adapter provides by evaluating the initial guess: a
        population method scatters at random and would otherwise be free to
        return something worse than the point the user started from. }
      WriteLn;
      WriteLn ('[5] A global run never returns worse than its starting point');
      check (Format ('particle swarm: %.6g <= %.6g', [psoSSR, startSSR]),
             psoSSR <= startSSR * (1 + 1E-9));
      check (Format ('differential evolution: %.6g <= %.6g', [deSSR, startSSR]),
             deSSR <= startSSR * (1 + 1E-9));

      { Both must have spent a real budget - a population per generation plus the
        one evaluation of the initial guess. Catches the adapter silently doing
        nothing, which would otherwise look like a very fast, very poor fit. }
      check ('particle swarm used a population per generation',
             psoEvals >= Generations * 2);
      check ('differential evolution did too', deEvals >= Generations * 2);

      // --- reproducibility --------------------------------------------------
      WriteLn;
      WriteLn ('[6] A fixed seed makes a stochastic method reproducible');
      check ('particle swarm repeats exactly',
             runOne (okParticleSwarm, Generations, repeatSSR, repeatEvals));
      check (Format ('same SSR to the bit (%.17g vs %.17g)', [psoSSR, repeatSSR]),
             psoSSR = repeatSSR);
      check ('and the same number of evaluations', psoEvals = repeatEvals);

      // --- bounds are respected --------------------------------------------
      WriteLn;
      WriteLn ('[7] The fitted values lie inside the bounds');
      selectFitSubset (true);
      fit := engine.runFit (okDifferentialEvolution, Generations, 1E-8);
      try
        inBounds := true;
        for i := 0 to High (FitIds) do
            begin
            est := fit.findEstimate (FitIds[i]);
            if est = nil then Continue;
            if (est.FittedValue < nominal[i] / 10 * (1 - 1E-9)) or
               (est.FittedValue > nominal[i] * 10 * (1 + 1E-9)) then
               begin
               inBounds := false;
               WriteLn (Format ('        %s = %.6g is outside [%.6g, %.6g]',
                                [FitIds[i], est.FittedValue,
                                 nominal[i] / 10, nominal[i] * 10]));
               end;
            end;
        check ('every fitted value is within its bounds', inBounds);

        { The scale transform round-trips. A log-scaled parameter is searched as
          log10 of its value, so a missing inverse would show up as a value many
          orders of magnitude out - which the bounds check above would also
          catch, but this states the reason. }
        c := 0;
        for i := 0 to params.Count - 1 do
            if params[i].Fit and (params[i].effectiveScale = psLog10) then
               Inc (c);
        WriteLn (Format ('    %d of the %d fitted parameters were searched in log10 space',
                         [c, Length (FitIds)]));
      finally
        fit.Free;
      end;

      // --- the existing optimizers are undisturbed --------------------------
      WriteLn;
      WriteLn ('[8] Nelder-Mead still runs (the base-class rank check moved to TMarquardt)');
      check ('Nelder-Mead runs', runOne (okNelderMead, 60, repeatSSR, repeatEvals));

      WriteLn;
      WriteLn ('    Summary');
      WriteLn (Format ('      start                    %14.6g', [startSSR]));
      WriteLn (Format ('      Levenberg-Marquardt      %14.6g  (%d evals)', [lmSSR, lmEvals]));
      WriteLn (Format ('      particle swarm           %14.6g  (%d evals)', [psoSSR, psoEvals]));
      WriteLn (Format ('      differential evolution   %14.6g  (%d evals)', [deSSR, deEvals]));
      WriteLn ('      A local method starting 1.5x from nominal is expected to win here;');
      WriteLn ('      what matters is that the global runs are wired, bounded and honest.');
    finally
      engine.Free;
      dataSets.Free;
      params.Free;
      model.Free;
    end;

    WriteLn;
    if failures = 0 then
       WriteLn ('All checks passed.')
    else
       WriteLn (Format ('%d CHECK(S) FAILED.', [failures]));
  except
    on E: Exception do
       begin
       WriteLn (ErrOutput, 'FATAL: ', E.ClassName, ': ', E.Message);
       Inc (failures);
       end;
  end;

  if failures > 0 then
     ExitCode := 1;
end.
