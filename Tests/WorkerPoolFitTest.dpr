program WorkerPoolFitTest;

{ Spec S11.1f. A WHOLE FIT through the worker-process pool, driven the way the
  application drives one.

  WorkerPoolTest already measures the pool: hand it a generation of vectors,
  compare the costs and the clock against evaluating the same generation
  serially. What it does not touch is the wiring - that differential evolution
  routes its generation through TGlobalOptimizerAdapter.BatchCost, that the
  engine decides to build a pool at all, that the costs come back through the
  same clamping and counting the in-process path applies, and that the pool is
  torn down afterwards. Those are integration facts and only runFit shows them.

  THE ASSERTION THAT MATTERS is the same one that caught both of S11.1f's bugs:
  the pooled fit must equal the serial fit BIT FOR BIT - the sum of squares and
  every fitted value. Not "close", not "within tolerance". Both of those bugs -
  a permuted parameter order, and a per-parameter disagreement about log10 scale -
  left the residual count correct, the parameter count correct, and the fit
  running happily against a different problem. A tolerance would have hidden
  neither, but only because they were catastrophic; the next one may not be, and
  bit-identity is the only bar that does not need to guess how bad a bug will be.

  It is legitimate to demand exactness here. DE keeps every random draw and every
  trial-vector construction on the calling thread and parallelises only the
  evaluation, so the sequence of vectors proposed is identical either way. The
  only thing that can differ is what the objective answered. }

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

const
  { The same eight parameters as B2GlobalTest and B2MultiSetTest, from the same
    perturbed start, so this run is directly comparable to those. Eight rather
    than all 144 because this is a wiring test: it has to run twice, and the
    second run must be an honest repeat of the first, not a tuning exercise. }
  FitIds : array [0..7] of string =
    ('rmaxPGI', 'rmaxPFK', 'rmaxPK', 'rmaxENO', 'rmaxPTS',
     'KPGIg6p', 'KPKpep', 'KPFKf6ps');

  DefaultGenerations = 8;

type
  TRunOutcome = record
    Succeeded   : boolean;
    SSR         : double;
    Weighted    : double;
    Evaluations : integer;
    Generations : integer;
    Fitted      : TArray<double>;
    Ids         : TArray<string>;
    ElapsedMs   : Int64;
    Processes   : integer;
    PoolMs      : Int64;
    Note        : string;
  end;

var
  failures : integer = 0;
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  nominal  : array [0..7] of double;
  projFile : string;

  { Command line: WorkerPoolFitTest [generations] [all]

    The defaults make this a WIRING test - eight parameters, eight generations,
    about half a minute - because that is what has to pass every time and nobody
    runs a five-minute check every time.

    `all` ticks every fittable parameter (144 on B2) and is how the end-to-end
    speed-up is measured, since the pool only pays for itself on a fit big enough
    to need it. The assertions are identical either way; only the size changes. }
  generationLimit : integer = DefaultGenerations;
  fitEverything   : boolean = false;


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


function buildB2 : boolean;
var
  errMsg  : string;
  baseDir : string;
  symbols : TStringList;
  ds      : TFitDataSet;
  i       : integer;
begin
  result := false;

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

  result := true;
end;


{ Ticks the eight, bounds them a decade either side of nominal, starts them at
  1.5x nominal. Called before EVERY run, so the second run starts from exactly
  where the first did - without this the comparison would be meaningless. }
procedure selectFitSubset;
var
  i : integer;
  p : TFitParameter;
begin
  for i := 0 to params.Count - 1 do
      params[i].Fit := false;

  { Every fittable parameter, bounded a decade either side of its own nominal
    value - B2's published bounds for 108 of its 116. A parameter with a
    non-positive or missing nominal has no decade to sit either side of, so it is
    held fixed rather than given an invented range. }
  if fitEverything then
     begin
     for i := 0 to params.Count - 1 do
         begin
         p := params[i];
         if (p.InitialGuess <= 0) or IsNan (p.InitialGuess) then
            begin p.Fit := false; Continue; end;
         p.Fit        := true;
         p.LowerBound := p.InitialGuess / 10;
         p.UpperBound := p.InitialGuess * 10;
         end;
     exit;
     end;

  for i := 0 to High (FitIds) do
      begin
      p := params.find (FitIds[i]);
      if p = nil then
         begin say ('  FAIL  parameter not found: ' + FitIds[i]); Inc (failures); Continue; end;

      p.Fit        := true;
      p.LowerBound := nominal[i] / 10;
      p.UpperBound := nominal[i] * 10;
      p.InitialGuess := nominal[i] * 1.5;
      end;
end;


{ The project file the workers load, written from the same live objects the
  parent is fitting - which is exactly what the application does, and for the
  same reason: uFitProject uses uFittingEngine, so the engine cannot write this
  itself. }
function writeProjectFile (out fileName : string) : boolean;
var
  proj      : TFitProject;
  optimizer : TProjectOptimizer;
  errMsg    : string;
begin
  fileName := TPath.Combine (TPath.GetTempPath,
                             'mfit-poolfit' + ProjectFileExtension);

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


{ One differential-evolution fit. `useProcesses` decides whether the engine is
  given a project file to hand workers; everything else is identical between the
  two runs, deliberately. }
function runOne (useProcesses : boolean; minSeconds : double) : TRunOutcome;
var
  fit : TFitResult;
  i   : integer;
begin
  selectFitSubset;

  engine.Parallel := true;

  { Spec S11.1e. The in-process thread pool stays off in BOTH runs. It is a
    measured net loss, and leaving it on would make the serial baseline something
    other than serial. }
  engine.AllowThreadParallel := false;

  if useProcesses then
     engine.WorkerProjectFile := projFile
  else
     engine.WorkerProjectFile := '';

  engine.WorkerPoolMinSeconds := minSeconds;

  fit := engine.runFit (okDifferentialEvolution, generationLimit, 1E-8);
  try
    result.Succeeded   := fit.Succeeded;
    result.SSR         := fit.SumOfSquares;
    result.Weighted    := fit.WeightedSumOfSquares;
    result.Evaluations := fit.Evaluations;
    result.Generations := fit.Iterations;
    result.ElapsedMs   := fit.ElapsedMs;
    result.Processes   := engine.ProcessesUsed;
    result.PoolMs      := engine.ProcessPoolMs;
    result.Note        := engine.ProcessPoolNote;

    SetLength (result.Fitted, fit.EstimateCount);
    SetLength (result.Ids,    fit.EstimateCount);
    for i := 0 to fit.EstimateCount - 1 do
        begin
        result.Fitted[i] := fit[i].FittedValue;
        result.Ids[i]    := fit[i].Id;
        end;
  finally
    fit.Free;
  end;
end;


{ Bit-identity, reported per parameter so a failure names the culprit rather than
  just asserting that something moved. A permuted parameter order would show up
  here as several parameters differing at once; a scale disagreement as one. }
procedure compareRuns (const serial, pooled : TRunOutcome);
var
  i     : integer;
  worst : double;
  same  : boolean;
begin
  check ('both runs succeeded', serial.Succeeded and pooled.Succeeded);

  check ('the same number of parameters came back',
         Length (serial.Fitted) = Length (pooled.Fitted));
  if Length (serial.Fitted) <> Length (pooled.Fitted) then
     exit;

  say (Format ('  serial : SSR %.17g, %d evaluations, %d generations, %.2f s',
               [serial.SSR, serial.Evaluations, serial.Generations,
                serial.ElapsedMs / 1000]));
  say (Format ('  pooled : SSR %.17g, %d evaluations, %d generations, %.2f s',
               [pooled.SSR, pooled.Evaluations, pooled.Generations,
                pooled.ElapsedMs / 1000]));

  { Reported, never asserted. Whether the pool WINS depends on the size of the
    fit and on what else the machine is doing, and a test that fails because
    another program was busy teaches people to ignore it. The end-to-end figure
    includes the ten-second pool start-up, which is why a small fit shows a
    LOSS here and the engine's own size rule declines it. }
  if pooled.ElapsedMs > 0 then
     say (Format ('  end to end: %.2fx (pool start-up %.1f s is included)',
                  [serial.ElapsedMs / Max (pooled.ElapsedMs, 1),
                   pooled.PoolMs / 1000]));

  check ('the sum of squares is bit-identical', serial.SSR = pooled.SSR);
  check ('the weighted sum of squares is bit-identical',
         serial.Weighted = pooled.Weighted);

  { The evaluation count is the check that the batch path counts what the scalar
    path counts. It came apart once before under threads - 1280 against 1281,
    from a non-interlocked increment - and a count that quietly drifts undermines
    every cost comparison made from it. }
  check ('the same number of evaluations was made',
         serial.Evaluations = pooled.Evaluations);
  check ('the same number of generations ran',
         serial.Generations = pooled.Generations);

  same  := true;
  worst := 0;
  for i := 0 to High (serial.Fitted) do
      begin
      if serial.Ids[i] <> pooled.Ids[i] then
         begin
         say (Format ('  FAIL  parameter %d is %s serial but %s pooled',
                      [i, serial.Ids[i], pooled.Ids[i]]));
         Inc (failures);
         same := false;
         end;

      if serial.Fitted[i] <> pooled.Fitted[i] then
         begin
         say (Format ('  differs: %-12s serial %.17g   pooled %.17g',
                      [serial.Ids[i], serial.Fitted[i], pooled.Fitted[i]]));
         same := false;
         end;
      worst := Max (worst, Abs (serial.Fitted[i] - pooled.Fitted[i]));
      end;

  say (Format ('  largest difference in any fitted value: %.17g', [worst]));
  check ('every fitted value is bit-identical', same and (worst = 0));
end;


var
  i, n     : integer;
  p        : TFitParameter;
  serial   : TRunOutcome;
  pooled   : TRunOutcome;
  skipped  : TRunOutcome;
begin
  say ('=== a whole fit through the worker process pool (spec S11.1f) ===');
  say ('');

  if not TryStrToInt (ParamStr (1), generationLimit) or (generationLimit < 1) then
     generationLimit := DefaultGenerations;
  fitEverything := SameText (ParamStr (2), 'all');

  if not buildB2 then
     Halt (1);

  for i := 0 to High (FitIds) do
      begin
      p := params.find (FitIds[i]);
      if p = nil then
         begin say ('parameter not found: ' + FitIds[i]); Halt (1); end;
      nominal[i] := p.InitialGuess;
      end;

  selectFitSubset;

  { Written AFTER the parameters are ticked and bounded, because the worker's
    idea of which parameters are fitted, and in what space, comes from this file.
    Written before the first run and reused for both, which is also what the
    application does. }
  if not writeProjectFile (projFile) then
     Halt (1);

  n := 0;
  for i := 0 to params.Count - 1 do
      if params[i].Fit then
         Inc (n);
  say (Format ('fitting %d parameters over at most %d generations',
               [n, generationLimit]));
  say ('worker project: ' + projFile);
  say (Format ('worker program: %s', [engine.WorkerProgram]));
  if not FileExists (engine.WorkerProgram) then
     begin
     say ('MFitWorker.exe is not built - build it before running this test.');
     Halt (1);
     end;
  say ('');

  try
    { --- the baseline: one process ----------------------------------------- }
    say ('--- differential evolution, single process ---');
    serial := runOne (false, 0);
    check ('no worker processes were used without a project file',
           serial.Processes = 0);
    say ('');

    { --- the same fit, through the pool ------------------------------------ }
    say ('--- differential evolution, worker processes ---');

    { MinSeconds 0 forces the pool. This fit is deliberately small enough that
      the engine would otherwise decline it, which is correct behaviour and is
      asserted separately below - but here the point is to compare the answers,
      so the size judgement is taken out of the way. }
    pooled := runOne (true, 0);
    say ('  ' + pooled.Note);
    check ('worker processes were actually used', pooled.Processes > 0);
    say ('');

    say ('--- the two fits compared ---');
    compareRuns (serial, pooled);
    say ('');

    { --- the small-fit rule -------------------------------------------------

      Starting sixteen workers costs five to eleven seconds, fixed, whatever the
      fit. On a run that would take four minutes that is noise; on one that would
      take eight seconds it is the whole run. So the engine estimates the serial
      cost from a single timed evaluation and declines the pool below a
      threshold. A threshold of an hour makes any real fit "small". }
    say ('--- a fit too small to be worth a pool ---');
    skipped := runOne (true, 3600);
    say ('  ' + skipped.Note);
    check ('the pool was declined for a fit below the threshold',
           skipped.Processes = 0);
    check ('and the reason was reported', skipped.Note <> '');
    check ('the answer was the same anyway', skipped.SSR = serial.SSR);
    say ('');

    { --- a local method never gets a pool -----------------------------------

      Levenberg-Marquardt advances one point at a time: there is no generation to
      hand over, so a pool would be sixteen model loads bought for nothing. }
    say ('--- Levenberg-Marquardt with a project file present ---');
    selectFitSubset;
    engine.WorkerProjectFile    := projFile;
    engine.WorkerPoolMinSeconds := 0;
    engine.runFit (okLevenbergMarquardt, 50, 1E-8).Free;
    check ('no worker processes were started for Levenberg-Marquardt',
           engine.ProcessesUsed = 0);
  except
    on E: Exception do
       begin
       say ('EXCEPTION ' + E.ClassName + ': ' + E.Message);
       Inc (failures);
       end;
  end;

  try
    if TFile.Exists (projFile) then
       TFile.Delete (projFile);
  except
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
