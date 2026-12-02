program WorkerSpike;

{ Spike, not production code. ONE question: is the cost of shipping a parameter
  vector to another process and reading a cost back small enough against the 22 ms
  an evaluation takes?

  Why it matters. libroadrunner has two thread-safety faults (spec S11.1e), so
  in-process threads have to serialise the integration and the 11x measured
  ceiling is unreachable. Separate processes share no globals, so both faults
  disappear - but only if the round trip is cheap. If marshalling costs
  milliseconds the whole design is wrong and it is better to know now.

  Runs as BOTH sides of the test:

    WorkerSpike worker      - child: reads vectors from stdin, writes costs to
                              stdout, until stdin closes
    WorkerSpike parent [n]  - spawns one child and times n round trips

  The child does a real B2 evaluation, the same one the fitting engine does, so
  the 22 ms is real work and not a stand-in.

  Windows only. The real implementation has to run on macOS too (CLAUDE.md), which
  means spawning with redirected stdin/stdout rather than named pipes - that is
  what this uses, so the shape carries over even though the spawn call does not. }

{$APPTYPE CONSOLE}

uses
  Winapi.Windows,
  Winapi.MMSystem,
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
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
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

var
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  fitted   : integer;


procedure note (const text : string);
begin
  { stdERR, not stdout: stdout is the binary channel back to the parent and a
    stray line of text on it would be read as doubles. }
  WriteLn (ErrOutput, text);
  Flush (ErrOutput);
end;


{ The same B2 setup the other probes use, so the evaluation cost is the real
  one. In the production version this comes from a project file the parent
  writes, which is how the worker will inherit the datasets, weighting, the
  parameter selection and the measurement plan without a bespoke protocol. }
function buildB2 : boolean;
var
  errMsg  : string;
  baseDir : string;
  symbols : TStringList;
  ds      : TFitDataSet;
  i       : integer;
  p       : TFitParameter;
begin
  result := false;

  if not TModelManager.initialiseLibraries (errMsg) then
     begin note ('library start-up: ' + errMsg); exit; end;

  baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

  model    := TModelManager.Create;
  params   := TFitParameterList.Create;
  dataSets := TFitDataSetList.Create;
  engine   := TFittingEngine.Create (model, dataSets, params);

  if not model.loadFromFile (baseDir + 'SBML\b2.xml') then
     begin note ('model load: ' + model.LastError); exit; end;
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
           begin note ('data load: ' + errMsg); exit; end;
        ds.Kind      := dsTimeCourse;
        ds.Weighting := wmMeanSquare;
        ds.autoMapColumns (symbols);
        end;
  finally
    symbols.Free;
  end;

  fitted := 0;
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

  { One instance, no pool: a worker process is single-threaded by design. That
    is the entire point - no shared state, so no locks. }
  engine.Parallel   := false;
  engine.MaxWorkers := 1;

  if not engine.prepareObjective (errMsg) then
     begin note ('prepareObjective: ' + errMsg); exit; end;

  result := true;
end;


{ --- child ---------------------------------------------------------------- }

procedure runWorker;
var
  stdIn, outPipe : THandle;
  resultHandle   : integer;
  n, got, put    : cardinal;
  count, dim, b : integer;
  vector, one   : TArray<double>;
  costs         : TArray<double>;
begin
  if not buildB2 then
     Halt (2);

  stdIn := GetStdHandle (STD_INPUT_HANDLE);

  { NOT stdout. libroadrunner writes CVODE diagnostics straight to the child's
    stdout, and the first version of this spike used stdout for the binary
    answers - so 16 KB of "CV_CONV_FAILURE..." text went down the channel, the
    parent's 8-byte reads returned text instead of a double, and both sides
    deadlocked.

    A REAL constraint on the production design, not a spike artefact: the result
    channel has to be a pipe of its own, and the child's stdout must be left for
    the DLL to scribble on. The parent passes the inheritable write handle as a
    command-line argument. }
  if not TryStrToInt (ParamStr (2), resultHandle) then
     begin note ('worker: no result handle given'); Halt (4); end;
  outPipe := THandle (resultHandle);

  note (Format ('worker ready, %d parameters fitted', [fitted]));

  { Protocol, deliberately as small as it can be: a 4-byte count, that many
    doubles, and one double back. PSO and DE need only a scalar cost, so nothing
    larger is required until Levenberg-Marquardt joins in and wants the residual
    vector. }
  while true do
        begin
        if not ReadFile (stdIn, count, SizeOf (count), got, nil) or (got = 0) then
           Break;                        { parent closed the pipe: we are done }
        if count <= 0 then
           Break;

        { Message is [batch][dim][batch*dim doubles] and the reply is
          [batch doubles]. Batching exists because a one-vector ping-pong costs
          ~8.7 ms per round trip - scheduler wake latency, not data volume -
          against an evaluation of 7-22 ms. One round trip per worker per
          generation amortises that away; one per evaluation does not. }
        if not ReadFile (stdIn, dim, SizeOf (dim), got, nil) or (got = 0) then
           Break;

        SetLength (vector, count * dim);
        if not ReadFile (stdIn, vector[0], count * dim * SizeOf (double), got, nil)
           or (got <> cardinal (count * dim * SizeOf (double))) then
           Break;

        SetLength (costs, count);
        SetLength (one, dim);
        for b := 0 to count - 1 do
            begin
            Move (vector[b * dim], one[0], dim * SizeOf (double));
            costs[b] := engine.evaluateObjectiveAt (one);
            end;

        if not WriteFile (outPipe, costs[0], count * SizeOf (double), put, nil) then
           Break;
        end;
end;


{ --- parent --------------------------------------------------------------- }

procedure runParent (rounds : integer);
var
  saAttr        : TSecurityAttributes;
  childInRd, childInWr   : THandle;
  childOutRd, childOutWr : THandle;
  si            : TStartupInfo;
  nul           : THandle;
  pi            : TProcessInformation;
  cmd           : string;
  i, k          : integer;
  vector        : TArray<double>;
  cost          : double;
  n             : cardinal;
  count         : integer;
  watch         : TStopwatch;
  ipcTotal      : double;
  localTotal    : double;
  batch, replies : TArray<double>;
  batchSize     : integer;
begin
  { The parent also builds B2, so it can time an IN-PROCESS evaluation of the
    same vector and compare. That comparison is the whole spike. }
  if not buildB2 then
     Halt (2);

  { The REAL initial guess in search space, not a made-up constant. The first
    version sent all-ones, which on B2 means every parameter at ten times nominal
    - stiff enough that one evaluation took 111 ms instead of the ~22 ms a fit
    actually sees, which flattered the overhead percentage fivefold. }
  vector := Copy (engine.PreparedGuess);
  count  := Length (vector);

  saAttr.nLength              := SizeOf (saAttr);
  saAttr.bInheritHandle       := true;
  saAttr.lpSecurityDescriptor := nil;

  if not CreatePipe (childInRd, childInWr, @saAttr, 0) then
     begin note ('CreatePipe (in) failed'); Halt (3); end;
  if not CreatePipe (childOutRd, childOutWr, @saAttr, 0) then
     begin note ('CreatePipe (out) failed'); Halt (3); end;

  { The parent's own ends must NOT be inherited, or the child holds them open and
    a read never sees end-of-file. }
  SetHandleInformation (childInWr,  HANDLE_FLAG_INHERIT, 0);
  SetHandleInformation (childOutRd, HANDLE_FLAG_INHERIT, 0);

  FillChar (si, SizeOf (si), 0);
  si.cb          := SizeOf (si);
  si.dwFlags     := STARTF_USESTDHANDLES;
  si.hStdInput   := childInRd;
  { The child's stdout goes nowhere useful on purpose - see the note in
    runWorker. The results come back on childOutWr, whose handle is passed as an
    argument instead. }
  { Both of the child's text streams go to NUL. Sharing the parent's stderr made
    two processes write hundreds of CVODE diagnostic lines to one file handle,
    which Windows serialises - that showed up as 13 ms of "IPC overhead" that was
    really log contention. A worker's diagnostics must never share a handle with
    anyone else's. }
  nul := CreateFile ('NUL', GENERIC_WRITE, FILE_SHARE_WRITE or FILE_SHARE_READ,
                     @saAttr, OPEN_EXISTING, 0, 0);
  si.hStdOutput  := nul;
  si.hStdError   := nul;

  cmd := Format ('"%s" worker %d', [ParamStr (0), NativeInt (childOutWr)]);
  if not CreateProcess (nil, PChar (cmd), nil, nil, true, 0, nil, nil, si, pi) then
     begin note ('CreateProcess failed'); Halt (3); end;

  { Closing the child's ends in the parent is what makes end-of-file work. }
  CloseHandle (childInRd);
  CloseHandle (childOutWr);
  CloseHandle (nul);

  note (Format ('parent: spawned child, %d round trips of %d doubles',
                [rounds, count]));

  if not TryStrToInt (ParamStr (3), batchSize) then
     batchSize := 10;      { 200 members over 20 workers }
  note (Format ('batch size %d', [batchSize]));

  { A round trip measured 25 ms, which is far too slow for 1.2 KB through a pipe
    and suspiciously close to a scheduler quantum: Windows' default timer
    granularity is 15.6 ms, so waking a thread blocked on a read can cost one.
    timeBeginPeriod(1) asks for 1 ms granularity. Passing a 5th argument of
    'fasttimer' switches it on, so the two can be compared directly. }
  if SameText (ParamStr (4), 'fasttimer') then
     begin
     timeBeginPeriod (1);
     note ('timer resolution raised to 1 ms');
     end;

  ipcTotal   := 0;
  localTotal := 0;

  for k := 1 to rounds do
      begin
      { vary the vector slightly so nothing can be cached }
      vector[0] := 1.0 + k / 10000;

      { A whole batch in one round trip, which is what a generation's stride
        looks like: 200 members over 20 workers is 10 each. }
      SetLength (batch, batchSize * count);
      for i := 0 to batchSize - 1 do
          begin
          vector[0] := 1.0 + (k * batchSize + i) / 100000;
          Move (vector[0], batch[i * count], count * SizeOf (double));
          end;

      watch := TStopwatch.StartNew;
      WriteFile (childInWr, batchSize, SizeOf (batchSize), n, nil);
      WriteFile (childInWr, count, SizeOf (count), n, nil);
      WriteFile (childInWr, batch[0], batchSize * count * SizeOf (double), n, nil);
      SetLength (replies, batchSize);
      if not ReadFile (childOutRd, replies[0], batchSize * SizeOf (double), n, nil)
         or (n <> cardinal (batchSize * SizeOf (double))) then
         begin note ('child stopped answering'); Break; end;
      watch.Stop;
      ipcTotal := ipcTotal + watch.Elapsed.TotalMilliseconds;

      watch := TStopwatch.StartNew;
      for i := 0 to batchSize - 1 do
          begin
          Move (batch[i * count], vector[0], count * SizeOf (double));
          engine.evaluateObjectiveAt (vector);
          end;
      watch.Stop;
      localTotal := localTotal + watch.Elapsed.TotalMilliseconds;
      end;

  CloseHandle (childInWr);
  WaitForSingleObject (pi.hProcess, 5000);
  CloseHandle (pi.hProcess);
  CloseHandle (pi.hThread);
  CloseHandle (childOutRd);
  if SameText (ParamStr (4), 'fasttimer') then
     timeEndPeriod (1);

  note ('');
  note (Format ('  per evaluation, in-process : %8.3f ms',
                [localTotal / (rounds * batchSize)]));
  note (Format ('  per evaluation, via child  : %8.3f ms',
                [ipcTotal / (rounds * batchSize)]));
  note (Format ('  per BATCH round trip       : %8.3f ms', [ipcTotal / rounds]));
  note (Format ('  overhead per evaluation    : %8.3f ms  (%.1f%%)',
                [(ipcTotal - localTotal) / (rounds * batchSize),
                 100 * (ipcTotal - localTotal) / Max (localTotal, 1E-9)]));
end;


var
  rounds : integer;
begin
  if SameText (ParamStr (1), 'worker') then
     runWorker
  else
     begin
     if not TryStrToInt (ParamStr (2), rounds) then
        rounds := 50;
     runParent (rounds);
     end;
end.
