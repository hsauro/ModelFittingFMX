program RRErrorRaceProbe;

{ Is libroadrunner's PROCESS-GLOBAL error buffer the thing corrupting the heap?

  The hypothesis. `getLastError` is declared `function : PAnsiChar` with NO
  rrHandle (uRoadRunner.API line 60), so there is exactly one error string for
  the whole process, not one per instance. The C API's setError does the usual
  free-then-strdup on it. Two instances failing at the same moment therefore free
  and reallocate the same pointer concurrently, on the DLL's heap, and that is
  STATUS_HEAP_CORRUPTION (0xC0000374) - which is precisely the exit code the full
  B2 parallel fit dies with.

  Note what the hypothesis does NOT require: it does not require the application
  to call getLastError at all. The damage is done inside the DLL when it SETS the
  error, before control returns. If this is right, no amount of care on the Delphi
  side can prevent it.

  The experiment. Several threads, each with its OWN RoadRunner instance (loaded
  serially first, which is the documented requirement), each simulating the same
  model over and over. Two modes:

    good   nominal parameters - every simulation succeeds, so the DLL never sets
           an error. Expect survival.
    bad    absurd parameters - most simulations fail, so the DLL sets the error
           constantly from every thread. Expect heap corruption.

  If good survives and bad dies, the error buffer is the culprit and the
  conclusion is about libroadrunner, not about this application's threading.
  If both die, concurrent simulation is unsafe for a broader reason. If both
  survive, the fault is somewhere in the engine between the optimizer and the DLL
  and this probe has narrowed it enormously.

  Usage:  RRErrorRaceProbe good|get|put|set|bad [threads] [iters] [logLevel] }

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  System.SysUtils,
  System.Classes,
  System.Math,
  System.SyncObjs,
  System.Diagnostics,
  System.Generics.Collections,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uModelManager in '..\uModelManager.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
  uFitParameter in '..\uFitParameter.pas',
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

type
  TMode = (mGood, mGet, mPut, mSet, mBad, mBadLocked, mPutOnly, mPutOne);

  TSimThread = class (TThread)
    private
      FModel : TModelManager;
      FMode  : TMode;
      FIters : integer;
      FOk    : integer;
      FFail  : integer;
      FLane  : integer;
    protected
      procedure Execute; override;
    public
      constructor Create (model : TModelManager; mode : TMode;
                          iters, lane : integer);
      property Ok   : integer read FOk;
      property Fail : integer read FFail;
  end;

var
  grid     : TArray<double>;
  paramIds : TArray<string>;
  logLock  : TCriticalSection;


procedure say (const text : string);
begin
  logLock.Enter;
  try
    WriteLn (text);
    Flush (Output);
  finally
    logLock.Leave;
  end;
end;


constructor TSimThread.Create (model : TModelManager; mode : TMode;
                               iters, lane : integer);
begin
  inherited Create (true);
  FreeOnTerminate := false;
  FModel := model;
  FMode  := mode;
  FIters := iters;
  FLane  := lane;
  FOk    := 0;
  FFail  := 0;
end;


procedure TSimThread.Execute;
var
  i, k    : integer;
  results : T2DMatrix;
  idx     : integer;
  keep    : double;   { stops the compiler discarding a read-only mode }
begin
  keep := 0;
  for i := 1 to FIters do
      begin
      if Terminated then
         Break;

      { In `bad` mode the parameters are driven somewhere the integrator cannot
        follow, so the DLL sets its global error on nearly every call. In `good`
        mode nothing is touched and every call succeeds. }
      if FMode in [mGet, mPut, mSet, mBad, mBadLocked, mPutOnly, mPutOne] then
         for k := 0 to High (paramIds) do
             begin
             idx := FModel.indexOfParameter (paramIds[k]);
             if idx < 0 then
                continue;

             case FMode of
               { Far outside anything the integrator can follow. }
               mBad, mBadLocked :
                 FModel.setParameterValue (idx, 1E12 * (1 + FLane));

               { READ only - libGetGlobalParameterByIndex, nothing written. }
               mGet : keep := keep + FModel.getParameterValue (idx);

               { WRITE only - libSetGlobalParameterByIndex, no read paired with
                 it. A benign constant, so the model still solves. }
               { RAW, bypassing TModelManager.setParameterValue - that now takes
                 the process-wide lock, so going through it would test the lock
                 rather than the DLL. These two modes exist to characterise the
                 DLL's own behaviour. }
               mPut, mPutOnly :
                 FModel.RoadRunner.setGlobalParameterByIndex (idx, 1.0);

               { One raw write per iteration, not 144. }
               mPutOne : if k = 0 then
                            FModel.RoadRunner.setGlobalParameterByIndex (idx, 1.0);
             else
               { Read AND write, still benign. }
               FModel.setParameterValue (idx, FModel.getParameterValue (idx));
             end;
             end;

      { badlocked: the whole reset+simulate is inside the process-wide model
        write lock, so no two threads can be in the integrator at once. If this
        survives where `bad` dies, serialising the simulate call is SUFFICIENT -
        there is no third shared thing - and the only question left is what that
        costs. If it still dies, something else is shared and the diagnosis is
        incomplete. }
      { The whole point of putonly: skip the simulation entirely. }
      if FMode = mPutOnly then
         begin
         Inc (FOk);
         continue;
         end;

      if FMode = mBadLocked then
         TModelManager.beginModelWrites;
      try
        try
          FModel.RoadRunner.reset;
          results := uSimulateTimes.simulateAtTimes (FModel.RoadRunner, grid, true);
          try
            Inc (FOk);
          finally
            results.Free;
          end;
        finally
          if FMode = mBadLocked then
             TModelManager.endModelWrites;
        end;
      except
        { A failed simulation is the POINT in bad mode. Counted, not reported -
          reporting each one would flood the log and slow the race down, which is
          the opposite of what this probe wants. }
        on E: Exception do
           Inc (FFail);
      end;
      end;
end;


var
  errMsg   : string;
  baseDir  : string;
  models   : TObjectList<TModelManager>;
  threads  : TObjectList<TSimThread>;
  mode     : TMode;
  nThreads : integer;
  nIters   : integer;
  i        : integer;
  totalOk  : integer;
  totalBad : integer;
  watch    : TStopwatch;
  m        : TModelManager;
  plist    : TFitParameterList;
  logLevel : string;
  names    : TStringList;
begin
  logLock := TCriticalSection.Create;
  try
    { Three modes, because `bad` alone confounds two things: it perturbs 144
      parameters AND it makes the simulation fail. `set` does the perturbation
      with a benign value so the simulation still succeeds, which separates
      "concurrent setParameterValue" from "concurrent failure". }
    if SameText (ParamStr (1), 'bad') then
       mode := mBad
    else if SameText (ParamStr (1), 'set') then
       mode := mSet
    else if SameText (ParamStr (1), 'get') then
       mode := mGet
    else if SameText (ParamStr (1), 'put') then
       mode := mPut
    else if SameText (ParamStr (1), 'badlocked') then
       mode := mBadLocked
    { putonly: 144 writes and NOTHING ELSE - no reset, no simulate. If this
      corrupts, setGlobalParameterByIndex is implicated on its own.
      putone: a SINGLE write per iteration, to tell "the call is unsafe" from
      "144 of them in a burst is unsafe". }
    else if SameText (ParamStr (1), 'putonly') then
       mode := mPutOnly
    else if SameText (ParamStr (1), 'putone') then
       mode := mPutOne
    else
       mode := mGood;

    if not TryStrToInt (ParamStr (2), nThreads) then nThreads := 8;
    if not TryStrToInt (ParamStr (3), nIters)   then nIters   := 200;

    { Optional 4th argument: a roadrunner log level, e.g. OFF.

      Testing whether the corruption on the FAILURE path lives in the DLL's
      logging/error machinery. `put` and `set` are fixed by serialising parameter
      writes, but `bad` - writes PLUS failing simulations - still dies, so
      something on the failure path is also shared. If silencing the log fixes it,
      parallelism survives; if not, the only remaining lever is serialising the
      simulate call itself, which would defeat the purpose. }
    logLevel := ParamStr (4);

    say (Format ('=== roadrunner global-error race probe: mode=%s threads=%d iters=%d ===',
                 [ParamStr (1), nThreads, nIters]));

    if not TModelManager.initialiseLibraries (errMsg) then
       begin say ('FAIL library start-up: ' + errMsg); Halt (1); end;

    if logLevel <> '' then
       if Assigned (TRoadRunnerAPI.libSetLogLevel) then
          begin
          TRoadRunnerAPI.libSetLogLevel (PAnsiChar (AnsiString (logLevel)));
          say ('log level set to ' + logLevel);
          end
       else
          say ('this DLL does not export setLogLevel');

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    { An observation grid. Deliberately the same for every thread: the point is
      concurrency, not variety. }
    SetLength (grid, 40);
    for i := 0 to High (grid) do
        grid[i] := i * 5.0;

    models  := TObjectList<TModelManager>.Create (true);
    threads := TObjectList<TSimThread>.Create (true);
    try
      { Loaded SERIALLY, before any thread starts - the condition ParallelProbe
        established for instance safety. If the probe still corrupts, it is not
        because that rule was broken. }
      say ('loading instances serially...');
      for i := 1 to nThreads do
          begin
          m := TModelManager.Create;
          if not m.loadFromFile (baseDir + 'SBML\b2.xml') then
             begin say ('FAIL model load: ' + m.LastError); Halt (1); end;
          models.Add (m);
          end;
      say (Format ('%d instances loaded', [models.Count]));

      { The parameter names come from the first instance; every instance has the
        same model so the same names apply. Read through TFitParameterList
        because TModelManager's own enumeration is private. }
      SetLength (paramIds, 0);
      plist := TFitParameterList.Create;
      try
        plist.syncFromModel (models[0]);
        for i := 0 to plist.Count - 1 do
            begin
            SetLength (paramIds, Length (paramIds) + 1);
            paramIds[High (paramIds)] := plist[i].Id;
            end;
      finally
        plist.Free;
      end;
      say (Format ('%d parameters available to disturb', [Length (paramIds)]));

      { Resolve simulateTimes on THIS thread, so the lazy resolution is not part
        of what is being tested. }
      if not uSimulateTimes.simulateTimesAvailable then
         begin say ('FAIL this DLL has no simulateTimes'); Halt (1); end;

      { `list` mode: print every integrator setting this DLL exposes, with its
        type and hint. Looking for a lever that stops CVODE reaching its
        (non-thread-safe) error path on a failing step - setLogLevel did not, and
        it did not even silence sundials' own messages, which are written
        directly rather than through roadrunner's logger. }
      if SameText (ParamStr (1), 'list') then
         begin
         names := models[0].RoadRunner.getListOfIntegratorParameterNames;
         try
           say (Format ('%d integrator settings:', [names.Count]));
           for i := 0 to names.Count - 1 do
               say (Format ('  %-34s type %d   %s',
                            [names[i],
                             models[0].RoadRunner.getIntegratorParameterType (names[i]),
                             models[0].RoadRunner.getIntegratorParameterHint (names[i])]));
         finally
           names.Free;
         end;
         Halt (0);
         end;

      say ('starting threads...');
      watch := TStopwatch.StartNew;
      for i := 0 to models.Count - 1 do
          threads.Add (TSimThread.Create (models[i], mode, nIters, i));
      for i := 0 to threads.Count - 1 do
          threads[i].Start;
      for i := 0 to threads.Count - 1 do
          threads[i].WaitFor;
      watch.Stop;

      totalOk  := 0;
      totalBad := 0;
      for i := 0 to threads.Count - 1 do
          begin
          totalOk  := totalOk  + threads[i].Ok;
          totalBad := totalBad + threads[i].Fail;
          end;

      say ('');
      say ('THE PROCESS SURVIVED.');
      say (Format ('  %d simulations succeeded, %d failed, in %.1f s',
                   [totalOk, totalBad, watch.ElapsedMilliseconds / 1000]));
      if (mode = mBad) and (totalBad = 0) then
         say ('  WARNING: bad mode produced no failures, so the race was never ' +
              'exercised - the disturbance was not big enough.');
    finally
      threads.Free;
      models.Free;
    end;
  finally
    logLock.Free;
  end;
end.
