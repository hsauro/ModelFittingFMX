program WorkerPoolTest;

{ Spec S11.1f. Does a pool of worker PROCESSES actually beat a serial fit, and by
  how much?

  Everything before this measured a proxy: concurrent integration scaled 11x, a
  single round trip cost 26 ms, batching amortised it. This measures the thing
  itself - a full generation of BioPreDyn B2 evaluated across N worker processes,
  against the same generation evaluated in-process serially.

  It also checks the answers agree. A faster wrong number is worthless, and the
  workers rebuild their objective independently from a project file, so "same
  costs to the last bit" is the assertion that says they rebuilt it correctly. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.IOUtils,
  System.Diagnostics,
  uWorkerProtocol in '..\uWorkerProtocol.pas',
  uWorkerPool in '..\uWorkerPool.pas',
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uCSVWriter in '..\uCSVWriter.pas',
  uModelManager in '..\uModelManager.pas',
  uFitParameter in '..\uFitParameter.pas',
  uFitDataSet in '..\uFitDataSet.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
  uFitResult in '..\uFitResult.pas',
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
  uParticleSwarm in '..\Optimizers\Global\uParticleSwarm.pas',
  uDifferentialEvolution in '..\Optimizers\Global\uDifferentialEvolution.pas',
  uGlobalAdapter in '..\Optimizers\Global\uGlobalAdapter.pas',
  uLinearAlgebra in '..\Optimizers\uLinearAlgebra.pas',
  uOptimizerBase in '..\Optimizers\uOptimizerBase.pas',
  uNelderMead in '..\Optimizers\uNelderMead.pas',
  uMarquardt in '..\Optimizers\uMarquardt.pas',
  uProfileLikelihood in '..\Optimizers\uProfileLikelihood.pas',
  uBootstrap in '..\Optimizers\uBootstrap.pas',
  uFittingEngine in '..\uFittingEngine.pas',
  uFitProject in '..\uFitProject.pas',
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

var
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  failures : integer = 0;


procedure say (const text : string);
begin
  WriteLn (text);
  Flush (Output);
end;


procedure check (const description : string; condition : boolean);
begin
  if condition then
     say ('  PASS  ' + description)
  else
     begin
     say ('  FAIL  ' + description);
     Inc (failures);
     end;
end;


function buildB2 (out fitted : integer) : boolean;
var
  errMsg  : string;
  baseDir : string;
  symbols : TStringList;
  ds      : TFitDataSet;
  i       : integer;
  p       : TFitParameter;
begin
  result := false;
  fitted := 0;

  if not TModelManager.initialiseLibraries (errMsg) then
     begin say ('library start-up: ' + errMsg); exit; end;

  baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

  model    := TModelManager.Create;
  params   := TFitParameterList.Create;
  dataSets := TFitDataSetList.Create;
  engine   := TFittingEngine.Create (model, dataSets, params);

  if not model.loadFromFile (baseDir + 'SBML\b2.xml') then
     begin say ('model load: ' + model.LastError); exit; end;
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
           begin say ('data load: ' + errMsg); exit; end;
        ds.Kind      := dsTimeCourse;
        ds.Weighting := wmMeanSquare;
        ds.autoMapColumns (symbols);
        end;
  finally
    symbols.Free;
  end;

  for i := 0 to params.Count - 1 do
      begin
      p := params[i];
      if (p.InitialGuess <= 0) or IsNan (p.InitialGuess) then
         begin p.Fit := false; continue; end;
      p.Fit        := true;
      p.LowerBound := p.InitialGuess / 10;
      p.UpperBound := p.InitialGuess * 10;
      Inc (fitted);
      end;

  engine.Parallel   := false;
  engine.MaxWorkers := 1;
  result := engine.prepareObjective (errMsg);
  if not result then
     say ('prepareObjective: ' + errMsg);
end;


{ The project file the workers load. Written from the same live objects the parent
  is using, so both sides build the objective from identical input. }
function writeProjectFile (out fileName : string) : boolean;
var
  proj      : TFitProject;
  optimizer : TProjectOptimizer;
  errMsg    : string;
begin
  fileName := TPath.Combine (TPath.GetTempPath, 'mfit-workers' + ProjectFileExtension);

  optimizer := TProjectOptimizer.Default;
  proj := TFitProject.Create;
  try
    proj.captureFrom (model, dataSets, params, optimizer, nil);
    result := proj.saveToFile (fileName, errMsg);
    if not result then
       say ('could not write the worker project: ' + errMsg);
  finally
    proj.Free;
  end;
end;


var
  fitted    : integer;
  projFile  : string;
  workerExe : string;
  pool      : TWorkerPool;
  n, dim    : integer;
  i, j      : integer;
  flat      : TArray<double>;
  guess     : TArray<double>;
  poolCosts : TArray<double>;
  serialCosts : TArray<double>;
  rng       : TRandom;
  watch     : TStopwatch;
  serialMs  : double;
  poolMs    : double;
  workers   : integer;
  worst     : double;
  one       : TArray<double>;
  probe     : TArray<double>;
  probeCosts : TArray<double>;
begin
  say ('=== worker process pool against a serial generation (spec S11.1f) ===');
  say ('');

  if not buildB2 (fitted) then
     Halt (1);
  say (Format ('B2: %d parameters fitted, %d residuals',
               [fitted, engine.measurementCount]));

  if not writeProjectFile (projFile) then
     Halt (1);
  say ('worker project: ' + projFile);

  workerExe := ExtractFilePath (ParamStr (0)) + 'MFitWorker.exe';
  if not TryStrToInt (ParamStr (1), workers) then
     workers := 8;
  if not TryStrToInt (ParamStr (2), n) then
     n := 200;                { a DE generation on this problem }

  dim := Length (engine.PreparedGuess);
  guess := engine.PreparedGuess;

  { A realistic generation: the initial guess jittered, so the vectors are the
    kind a search actually proposes rather than uniformly absurd ones. }
  rng.Seed (20260728);
  SetLength (flat, n * dim);
  for i := 0 to n - 1 do
      for j := 0 to dim - 1 do
          flat[i * dim + j] := guess[j] + rng.NextInRange (-0.15, 0.15);

  say (Format ('generation of %d vectors, %d parameters each', [n, dim]));
  for i := 0 to Min (4, dim - 1) do
      say (Format ('  parent guess[%d] = %.17g', [i, guess[i]]));
  say ('');

  { --- serial, in-process --------------------------------------------------- }
  SetLength (serialCosts, n);
  SetLength (one, dim);
  watch := TStopwatch.StartNew;
  for i := 0 to n - 1 do
      begin
      Move (flat[i * dim], one[0], dim * SizeOf (double));
      serialCosts[i] := engine.evaluateObjectiveAt (one);
      end;
  watch.Stop;
  serialMs := watch.Elapsed.TotalMilliseconds;
  say (Format ('serial, in-process : %9.1f ms  (%.2f ms per evaluation)',
               [serialMs, serialMs / n]));

  { --- the pool ------------------------------------------------------------- }
  pool := nil;
  try
    try
      watch := TStopwatch.StartNew;
      pool := TWorkerPool.Create (workers, workerExe, projFile,
                                  engine.fittedParameterIds,
                                  engine.fittedParameterScales,
                                  TPath.GetTempPath);
      watch.Stop;
      say (Format ('pool of %d started in %.1f s', [pool.WorkerCount,
                                                    watch.ElapsedMilliseconds / 1000]));
      if pool.LastError <> '' then
         say ('  (note: ' + pool.LastError + ')');

      check ('the workers agree on the residual count',
             pool.ResidualCount = engine.measurementCount);

      { THE decisive check before any timing. Send the parent's own prepared guess
        and nothing else. Both sides evaluate their OWN guess to 12.72776792, so
        that agreement proves nothing - each may be using a different scale map,
        in which case a vector from one means something else to the other. If the
        worker returns the parent's guess cost, the two spaces agree. }
      SetLength (probe, dim);
      Move (guess[0], probe[0], dim * SizeOf (double));
      if pool.evaluateBatch (probe, probeCosts, 1) then
         begin
         say (Format ('parent guess evaluated in-process : %.10g',
                      [engine.evaluateObjectiveAt (guess)]));
         say (Format ('parent guess evaluated by a worker: %.10g', [probeCosts[0]]));
         check ('the worker agrees on the parent''s own guess',
                probeCosts[0] = engine.evaluateObjectiveAt (guess));
         end;

      { Once to warm up - the first batch pays for pipe and page setup - then
        timed. }
      pool.evaluateBatch (flat, poolCosts, n);

      watch := TStopwatch.StartNew;
      if not pool.evaluateBatch (flat, poolCosts, n) then
         begin
         say ('the pool failed: ' + pool.LastError);
         Halt (1);
         end;
      watch.Stop;
      poolMs := watch.Elapsed.TotalMilliseconds;

      say (Format ('pool of %d workers : %9.1f ms  (%.2f ms per evaluation)',
                   [pool.WorkerCount, poolMs, poolMs / n]));
      say ('');
      say (Format ('SPEED-UP: %.2fx', [serialMs / Max (poolMs, 1E-9)]));
      say ('');

      { The answers must match. Exactly: same code, same project, same vectors,
        and floating point is deterministic for a fixed sequence of operations.
        Anything else means a worker rebuilt a different problem. }
      worst := 0;
      for i := 0 to n - 1 do
          worst := Max (worst, Abs (poolCosts[i] - serialCosts[i]));
      say (Format ('largest difference between pool and serial costs: %.17g', [worst]));
      check ('the pool and the serial run agree exactly', worst = 0);
    except
      on E: Exception do
         begin
         say ('EXCEPTION ' + E.ClassName + ': ' + E.Message);
         Inc (failures);
         end;
    end;
  finally
    pool.Free;
  end;

  say ('');
  if failures = 0 then
     say ('All checks passed.')
  else
     begin
     say (Format ('%d CHECK(S) FAILED.', [failures]));
     ExitCode := 1;
     end;
end.
