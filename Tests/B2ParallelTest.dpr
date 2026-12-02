program B2ParallelTest;

{ Spec S11.1b: evaluating a population across threads, through the real fitting
  engine on real data.

  ParallelProbe already showed the simulator tolerates concurrent instances. This
  is the different and harder question: does the FIT come out the same?

  Why it might not, even with the simulator behaving. The engine hands each
  worker its own RoadRunner instance, and which worker evaluates which trial
  vector is decided by the thread pool - it is not reproducible from one run to
  the next. So a parallel fit is only deterministic if any two instances answer a
  given parameter vector identically. Same SBML, same compilation and a reset
  before each integration say they should; a cached integrator step size that
  survives reset would say otherwise. That is a property of this DLL, not
  something to assume, so it is measured here.

  PSO and DE are built to make this test meaningful: every random draw and every
  position update happens on the calling thread, and only the objective calls are
  spread out. So for a fixed seed the sequence of trial vectors is identical
  serial or parallel, and the ONLY thing that can differ is what the objective
  answered. A difference here is therefore a real difference in the numbers, not
  a different search path.

  The bar is bit-identity of the final sum of squares and every fitted value.
  Anything less and a user could run the same fit twice and get two answers,
  which for a scientific tool is a defect even when the difference is tiny. }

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
  FitIds : array [0..7] of string =
    ('rmaxPGI', 'rmaxPFK', 'rmaxPK', 'rmaxENO', 'rmaxPTS',
     'KPGIg6p', 'KPKpep', 'KPFKf6ps');

  { Enough generations that the two runs have plenty of chances to diverge; a
    two-generation run could agree by luck. }
  Generations = 15;

type
  TRunOutcome = record
    SSR         : double;
    Fitted      : TArray<double>;
    Evaluations : integer;
    Simulations : Int64;
    Workers     : integer;
    Millis      : Int64;
    PoolMs      : Int64;
    Succeeded   : boolean;
  end;

var
  failures : integer = 0;
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  nominal  : array [0..7] of double;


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


procedure selectFitSubset;
var
  i : integer;
  p : TFitParameter;
begin
  for i := 0 to params.Count - 1 do
      params[i].Fit := false;

  for i := 0 to High (FitIds) do
      begin
      p := params.find (FitIds[i]);
      if p = nil then Continue;
      p.Fit             := true;
      p.LowerBound      := nominal[i] / 10;
      p.UpperBound      := nominal[i] * 10;
      p.InitialGuess    := nominal[i] * 1.5;
      p.GuessOverridden := true;
      end;
end;


function runOne (kind : TOptimizerKind; parallel : boolean) : TRunOutcome;
var
  fit : TFitResult;
  sw  : TStopwatch;
  i   : integer;
  est : TParameterEstimate;
begin
  selectFitSubset;
  engine.Parallel := parallel;

  { Spec S11.1e. The in-process THREAD pool is off by default now - it is a
    measured net loss while libroadrunner's failing integration has to be
    serialised, and "parallel" reaches a user through worker PROCESSES instead
    (S11.1f, WorkerPoolFitTest). This test is about the thread path specifically,
    so it opts back in explicitly. The property exists so a thread-safe DLL can
    make this the right default again without any other change. }
  engine.AllowThreadParallel := parallel;

  engine.resetSimulationCount;

  sw  := TStopwatch.StartNew;
  fit := engine.runFit (kind, Generations, 1E-8);
  sw.Stop;
  try
    result.Succeeded   := fit.Succeeded;
    result.SSR         := fit.SumOfSquares;
    result.Evaluations := fit.Evaluations;
    result.Simulations := engine.SimulationCount;
    result.Workers     := engine.WorkerCount;
    result.Millis      := sw.ElapsedMilliseconds;
    result.PoolMs      := engine.PoolBuildMs;

    SetLength (result.Fitted, Length (FitIds));
    for i := 0 to High (FitIds) do
        begin
        est := fit.findEstimate (FitIds[i]);
        if est <> nil then
           result.Fitted[i] := est.FittedValue
        else
           result.Fitted[i] := NaN;
        end;

    if not fit.Succeeded then
       WriteLn ('        ', fit.StatusMessage);
  finally
    fit.Free;
  end;
end;


{ Reports the comparison and returns whether the two runs are identical in every
  number a user would see. }
function compareRuns (const name : string; const a, b : TRunOutcome) : boolean;
var
  i    : integer;
  rel  : double;
begin
  result := true;

  WriteLn (Format ('    %-24s %-8s SSR %.17g', [name, 'serial', a.SSR]));
  WriteLn (Format ('    %-24s %-8s SSR %.17g', ['', 'parallel', b.SSR]));
  WriteLn (Format ('      evaluations %d vs %d, simulations %d vs %d',
                   [a.Evaluations, b.Evaluations, a.Simulations, b.Simulations]));
  WriteLn (Format ('      %d ms on 1 worker vs %d ms on %d workers',
                   [a.Millis, b.Millis, b.Workers]));
  WriteLn (Format ('      of which %d ms was building the instance pool', [b.PoolMs]));
  if (b.Millis > 0) and (a.Millis > 0) then
     WriteLn (Format ('      speed-up x%.2f end to end, x%.2f on the fitting itself',
                      [a.Millis / b.Millis,
                       (a.Millis - a.PoolMs) / Max (1, b.Millis - b.PoolMs)]));

  if a.SSR <> b.SSR then
     begin
     result := false;
     if a.SSR <> 0 then
        rel := Abs (a.SSR - b.SSR) / Abs (a.SSR)
     else
        rel := Abs (a.SSR - b.SSR);
     WriteLn (Format ('      SSR DIFFERS by %.3e relative', [rel]));
     end;

  for i := 0 to High (a.Fitted) do
      if a.Fitted[i] <> b.Fitted[i] then
         begin
         result := false;
         WriteLn (Format ('      %s differs: %.17g vs %.17g',
                          [FitIds[i], a.Fitted[i], b.Fitted[i]]));
         end;
end;


var
  errMsg   : string;
  baseDir  : string;
  symbols  : TStringList;
  ds       : TFitDataSet;
  i        : integer;
  p        : TFitParameter;
  psoS, psoP, deS, deP : TRunOutcome;
  lmS, lmP : TRunOutcome;

begin
  try
    WriteLn ('=== B2 fitted in parallel (spec S11.1b) ===');
    WriteLn (Format ('    %d logical processors', [TThread.ProcessorCount]));
    WriteLn;

    if not TModelManager.initialiseLibraries (errMsg) then
       begin WriteLn ('FAIL library start-up: ', errMsg); Halt (1); end;

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      WriteLn ('[1] Model and the five datasets');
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

      for i := 0 to High (FitIds) do
          begin
          p := params.find (FitIds[i]);
          if p <> nil then nominal[i] := p.InitialGuess;
          end;
      WriteLn ('    5 datasets, 110 residuals, 8 parameters');

      // --- particle swarm -------------------------------------------------
      WriteLn;
      WriteLn ('[2] Particle swarm, serial then parallel, same seed');
      psoS := runOne (okParticleSwarm, false);
      psoP := runOne (okParticleSwarm, true);
      check ('both runs succeeded', psoS.Succeeded and psoP.Succeeded);
      check ('the serial run really used one worker', psoS.Workers = 1);
      check ('the parallel run really built several', psoP.Workers > 1);
      check ('particle swarm: parallel = serial, to the bit',
             compareRuns ('Particle Swarm', psoS, psoP));

      { The search path must be identical too, not merely the destination. A
        different evaluation count would mean the two runs visited different
        points and agreeing on the answer was luck. }
      check ('the same number of evaluations either way',
             psoS.Evaluations = psoP.Evaluations);
      check ('and the same number of simulations',
             psoS.Simulations = psoP.Simulations);

      // --- differential evolution -----------------------------------------
      WriteLn;
      WriteLn ('[3] Differential evolution, serial then parallel, same seed');
      deS := runOne (okDifferentialEvolution, false);
      deP := runOne (okDifferentialEvolution, true);
      check ('both runs succeeded', deS.Succeeded and deP.Succeeded);
      check ('differential evolution: parallel = serial, to the bit',
             compareRuns ('Differential Evolution', deS, deP));
      check ('the same number of evaluations either way',
             deS.Evaluations = deP.Evaluations);

      // --- the local methods are untouched --------------------------------
      WriteLn;
      WriteLn ('[4] A local method ignores the setting');
      WriteLn ('    (Levenberg-Marquardt advances one point at a time, so there is');
      WriteLn ('     nothing to spread across threads and no pool should be built)');
      lmS := runOne (okLevenbergMarquardt, false);
      lmP := runOne (okLevenbergMarquardt, true);
      check ('both runs succeeded', lmS.Succeeded and lmP.Succeeded);
      check ('no pool was built even with Parallel set', lmP.Workers = 1);
      check ('Levenberg-Marquardt is bit-identical either way',
             compareRuns ('Levenberg-Marquardt', lmS, lmP));

      // --- summary ---------------------------------------------------------
      WriteLn;
      WriteLn ('    Wall clock');
      WriteLn (Format ('      particle swarm           %5d ms -> %5d ms on %d workers',
                       [psoS.Millis, psoP.Millis, psoP.Workers]));
      WriteLn (Format ('      differential evolution   %5d ms -> %5d ms on %d workers',
                       [deS.Millis, deP.Millis, deP.Workers]));
      WriteLn ('      (the parallel figures include building the instance pool,');
      WriteLn ('       which is a fixed cost a real fit amortises over far more work)');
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
