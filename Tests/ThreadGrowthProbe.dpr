program ThreadGrowthProbe;

{ Diagnostic for a silent process death.

  Symptom: the full BioPreDyn B2 fit (all fittable parameters, differential
  evolution, parallel on) vanishes at around 150 generations with no exception
  and no dialog. Short console runs never showed it.

  Hypothesis under test. TDifferentialEvolution.evaluate launches one
  TParallel.For task per population member. With 116 parameters the population is
  10 x dim clamped to 200, so 200 tasks are launched against a pool of one model
  instance per core. Every task past the instance count BLOCKS in
  TFittingEngine.leaseWorker waiting on the semaphore, and TThreadPool responds
  to blocked threads by creating more. If the pool grows without bound, thread
  creation eventually fails or address space runs out, and neither reports as a
  Delphi exception - the process simply goes.

  What this prints per generation: the process thread count, the private working
  set, and the elapsed time. A steadily climbing thread count confirms it. A flat
  thread count refutes it and the cause is elsewhere.

  Not part of run_tests.bat: it wants the B2 data and takes minutes. }

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  Winapi.TlHelp32,
  Winapi.PsAPI,
  System.SysUtils,
  System.Classes,
  System.Math,
  System.Diagnostics,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uModelManager in '..\uModelManager.pas',
  uFitParameter in '..\uFitParameter.pas',
  uFitDataSet in '..\uFitDataSet.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
  uFitResult in '..\uFitResult.pas',
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uBootstrap in '..\Optimizers\uBootstrap.pas',
  uOptimizerBase in '..\Optimizers\uOptimizerBase.pas',
  uNelderMead in '..\Optimizers\uNelderMead.pas',
  uMarquardt in '..\Optimizers\uMarquardt.pas',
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

{ Every line flushed. The first run of this probe lost its entire trace: Delphi
  buffers WriteLn, the process died abnormally, and the buffer went with it -
  while roadrunner's own messages, written straight to the C runtime, survived.
  The result looked like a crash before the first line of output when in fact the
  output was simply never flushed. }
procedure say (const text : string);
begin
  WriteLn (text);
  Flush (Output);
end;

var
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  watch    : TStopwatch;
  peakThreads : integer = 0;


{ Threads currently in THIS process, counted by walking the system thread
  snapshot. Cheap enough at once per generation. }
function processThreadCount : integer;
var
  snap : THandle;
  te   : TThreadEntry32;
  me   : DWORD;
begin
  result := 0;
  me     := GetCurrentProcessId;
  snap   := CreateToolhelp32Snapshot (TH32CS_SNAPTHREAD, 0);
  if snap = INVALID_HANDLE_VALUE then
     exit;
  try
    te.dwSize := SizeOf (te);
    if Thread32First (snap, te) then
       repeat
         if te.th32OwnerProcessID = me then
            Inc (result);
         te.dwSize := SizeOf (te);
       until not Thread32Next (snap, te);
  finally
    CloseHandle (snap);
  end;
end;


function privateBytesMB : double;
var
  pmc : PROCESS_MEMORY_COUNTERS;
begin
  result := 0;
  pmc.cb := SizeOf (pmc);
  if GetProcessMemoryInfo (GetCurrentProcess, @pmc, SizeOf (pmc)) then
     result := pmc.WorkingSetSize / (1024 * 1024);
end;


{ TFittingEngine.OnProgress is a method pointer, so the reporter needs an
  object to hang off. }
type
  TProbe = class
    procedure report (iteration : integer; currentValue : double);
  end;

  { Samples the process independently of where the fit has got to.

    Needed because the first run of this probe died inside the INITIAL
    population evaluation - before generation 1 - so the per-generation report
    never fired once and produced no trajectory at all. A sampler on its own
    thread reports regardless of what the main thread is doing, and the last
    line it wrote before the process went is the evidence. }
  TSampler = class (TThread)
    protected
      procedure Execute; override;
  end;

var
  probe   : TProbe;
  sampler : TSampler;

procedure TSampler.Execute;
var
  threads : integer;
  tick    : integer;
begin
  tick := 0;
  while not Terminated do
        begin
        threads := processThreadCount;
        if threads > peakThreads then
           peakThreads := threads;

        say (Format ('  [sample %4d]  threads %4d (peak %4d)   working set %7.1f MB',
                     [tick, threads, peakThreads, privateBytesMB]));
        Inc (tick);
        Sleep (500);
        end;
end;


procedure TProbe.report (iteration : integer; currentValue : double);
var
  threads : integer;
begin
  threads := processThreadCount;
  if threads > peakThreads then
     peakThreads := threads;

  if iteration = 1 then
     say (Format ('  pool actually built: %d instance(s), %d ms',
                  [engine.WorkerCount, engine.PoolBuildMs]));

  say (Format ('gen %4d   cost %14.6g   threads %4d (peak %4d)   ' +
                   'working set %7.1f MB   %6.1f s',
                   [iteration, currentValue, threads, peakThreads,
                    privateBytesMB, watch.ElapsedMilliseconds / 1000]));
end;


var
  errMsg  : string;
  baseDir : string;
  symbols : TStringList;
  ds      : TFitDataSet;
  i       : integer;
  p       : TFitParameter;
  fitted  : integer;
  fit     : TFitResult;
  cores   : integer;
  maxWork : integer;
  gens    : integer;
begin
  say ('=== thread-growth probe: full B2, differential evolution, parallel ===');
  say ('');

  if not TModelManager.initialiseLibraries (errMsg) then
     begin say ('FAIL library start-up: ' + errMsg); Halt (1); end;

  baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

  model    := TModelManager.Create;
  params   := TFitParameterList.Create;
  dataSets := TFitDataSetList.Create;
  engine   := TFittingEngine.Create (model, dataSets, params);
  try
    if not model.loadFromFile (baseDir + 'SBML\b2.xml') then
       begin say ('FAIL model load: ' + model.LastError); Halt (1); end;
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
             begin say ('FAIL data load: ' + errMsg); Halt (1); end;
          ds.Kind      := dsTimeCourse;
          ds.Weighting := wmMeanSquare;
          ds.autoMapColumns (symbols);
          end;
    finally
      symbols.Free;
    end;

    { EVERY parameter that can be bounded, which is what the user is running -
      not the eight-parameter subset the other B2 tests use. This is the whole
      point: the population is 10 x dim clamped to 200, so a big fit launches far
      more concurrent tasks than a small one. }
    fitted := 0;
    for i := 0 to params.Count - 1 do
        begin
        p := params[i];
        if (p.InitialGuess <= 0) or IsNan (p.InitialGuess) then
           begin
           p.Fit := false;
           continue;
           end;
        p.Fit        := true;
        p.LowerBound := p.InitialGuess / 10;
        p.UpperBound := p.InitialGuess * 10;
        Inc (fitted);
        end;

    cores := TThread.ProcessorCount;
    say (Format ('%d parameters in the model, %d being fitted', [params.Count, fitted]));
    say (Format ('%d logical processors; population will be %d',
                     [cores, EnsureRange (10 * fitted, 20, 200)]));
    say (Format ('threads before the fit: %d', [processThreadCount]));
    say ('');

    { Bisection switches. `ThreadGrowthProbe serial` turns parallelism off
      entirely; `ThreadGrowthProbe parallel 4` caps the instance count. The point
      is to find out whether the death depends on threads at all - the first two
      runs died with 6 threads and 66 MB, which already rules out pool growth. }
    engine.Parallel := not SameText (ParamStr (1), 'serial');
    if not TryStrToInt (ParamStr (2), maxWork) then
       maxWork := 0;                   { 0 = one instance per logical processor }
    engine.MaxWorkers := maxWork;

    say (Format ('parallel: %s, max workers: %d, SBML text length: %d',
                 [BoolToStr (engine.Parallel, true), engine.MaxWorkers,
                  Length (model.SBMLText)]));
    probe := TProbe.Create;
  engine.OnProgress := probe.report;

  { Started BEFORE runFit, so the pool build is sampled too - it loads 20 copies
    of a large model and is itself a candidate. }
  sampler := TSampler.Create (true);
  sampler.FreeOnTerminate := false;
  sampler.Start;

    if not engine.readyToFit (okDifferentialEvolution, errMsg) then
       begin say ('FAIL not ready: ' + errMsg); Halt (1); end;

    watch := TStopwatch.StartNew;
    say (Format ('worker instances requested: %d', [cores]));
    say ('');

    { Generation cap from the command line, so a ladder of worker counts can be
      run quickly: a configuration that is going to die does so inside the first
      evaluation, and one that survives 25 generations has cleared the failure. }
    if not TryStrToInt (ParamStr (3), gens) then
       gens := 400;
    say (Format ('generation cap: %d', [gens]));

    fit := engine.runFit (okDifferentialEvolution, gens, 1E-8);
    try
      say ('');
      say ('the fit RETURNED rather than the process dying:');
      say ('  ' + fit.summary);
      say (Format ('  worker instances actually built: %d', [engine.WorkerCount]));
      say (Format ('  peak thread count: %d', [peakThreads]));
    finally
      fit.Free;
    end;
  finally
    if sampler <> nil then
       begin
       sampler.Terminate;
       sampler.WaitFor;
       sampler.Free;
       end;
    engine.OnProgress := nil;
    probe.Free;
    engine.Free;
    dataSets.Free;
    params.Free;
    model.Free;
  end;
end.
