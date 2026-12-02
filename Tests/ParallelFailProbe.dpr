program ParallelFailProbe;

{ Follow-up to ParallelProbe, which asked the wrong question.

  ParallelProbe showed that concurrent instances SIMULATING SUCCESSFULLY give
  bit-identical results with no cross-talk. It never made a simulation fail. A
  global optimizer makes them fail constantly - PSO scatters trial vectors across
  the whole box and a large fraction of them are not integrable - and B2ParallelTest
  then died with 0xC0000374, STATUS_HEAP_CORRUPTION.

  The suspect is the failure path, not the success path. uSimulateTimes line ~142:

      if data = nil then
         raise ESimulateTimes.Create ('simulateTimes failed: ' + roadRunner.getLastError);

  getLastError is declared `function : PAnsiChar` - it takes NO rrHandle, so it
  is process-global. Two threads failing at once are reading, and causing the DLL
  to rewrite, one shared error buffer.

  This probe isolates that. Every worker is given a deliberately absurd parameter
  value so its integration is guaranteed to fail, and they all fail at once,
  repeatedly. Two variants:

    quiet = False - the failure message is built from getLastError, as today.
    quiet = True  - the failure is reported without consulting getLastError.

  If the first crashes and the second does not, the global error buffer is the
  problem and the fix is to keep the objective's hot path away from it. If both
  crash, the DLL's error handling is globally unsafe and population evaluation
  cannot parallelise this way at all. Either answer is worth knowing before any
  more code is written. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.Threading,
  System.SyncObjs,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uModelManager in '..\uModelManager.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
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
  Workers = 8;
  Rounds  = 40;      { many rounds: a race needs repetition to show up }
  GridPts = 30;
  TEnd    = 300.0;
  BadParam = 'rmaxPGI';

var
  models : array [0..Workers - 1] of TModelManager;
  grid   : TArray<double>;
  fails  : integer;
  oks    : integer;
  quiet  : boolean;


{ Forces a failure: a rate constant so large the system is impossibly stiff. }
procedure poison (mgr : TModelManager);
begin
  mgr.setParameterValue (mgr.indexOfParameter (BadParam), 1E30);
end;


procedure oneAttempt (worker : integer);
var
  mgr     : TModelManager;
  results : uRR2DSimpleMatrix.T2DMatrix;
begin
  mgr := models[worker];
  try
    poison (mgr);
    mgr.RoadRunner.reset;
    results := uSimulateTimes.simulateAtTimes (mgr.RoadRunner, grid, quiet);
    try
      TInterlocked.Increment (oks);
    finally
      results.Free;
    end;
  except
    { A failed trial vector is an ordinary event in a search. All that matters
      here is that failing does not corrupt the process. }
    on E: Exception do
       TInterlocked.Increment (fails);
  end;
end;


var
  errMsg  : string;
  baseDir : string;
  sbml    : string;
  sel     : TStringList;
  i, r    : integer;

begin
  try
    quiet := FindCmdLineSwitch ('quiet', ['-', '/'], true);
    WriteLn ('=== Concurrent FAILING simulations ===');
    WriteLn (Format ('    %d workers x %d rounds, quiet = %s',
                     [Workers, Rounds, BoolToStr (quiet, true)]));
    if quiet then
       WriteLn ('    (failures reported WITHOUT consulting the global getLastError)')
    else
       WriteLn ('    (failure messages built from the global getLastError, as today)');
    WriteLn;

    if not TModelManager.initialiseLibraries (errMsg) then
       begin WriteLn ('FAIL library start-up: ', errMsg); Halt (1); end;

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    models[0] := TModelManager.Create;
    if not models[0].loadFromFile (baseDir + 'SBML\b2.xml') then
       begin WriteLn ('FAIL model load: ', models[0].LastError); Halt (1); end;
    sbml := models[0].SBMLText;
    for i := 1 to Workers - 1 do
        begin
        models[i] := TModelManager.Create;
        if not models[i].loadFromSBML (sbml) then
           begin WriteLn ('FAIL copy load'); Halt (1); end;
        end;

    sel := TStringList.Create;
    try
      sel.Add ('time');
      sel.Add ('cg6p');
      for i := 0 to Workers - 1 do
          models[i].RoadRunner.setTimeCourseSelectionListEx (sel);
    finally
      sel.Free;
    end;

    SetLength (grid, GridPts);
    for i := 0 to GridPts - 1 do
        grid[i] := TEnd * i / (GridPts - 1);

    if not uSimulateTimes.simulateTimesAvailable then
       begin WriteLn ('FAIL simulateTimes missing'); Halt (1); end;

    fails := 0;
    oks   := 0;

    WriteLn ('Running... (a crash here IS the result)');
    for r := 1 to Rounds do
        begin
        TParallel.For (0, Workers - 1,
          procedure (idx : Integer)
          begin
            oneAttempt (idx);
          end);
        if (r mod 10) = 0 then
           WriteLn (Format ('    round %d: %d failed, %d succeeded', [r, fails, oks]));
        end;

    WriteLn;
    WriteLn (Format ('Survived %d concurrent attempts: %d failed, %d succeeded.',
                     [Rounds * Workers, fails, oks]));
    if fails = 0 then
       WriteLn ('WARNING: nothing actually failed, so the failure path was never exercised.')
    else
       WriteLn ('No crash - the failure path held up under this variant.');

    for i := 0 to Workers - 1 do
        models[i].Free;
  except
    on E: Exception do
       begin
       WriteLn (ErrOutput, 'FATAL: ', E.ClassName, ': ', E.Message);
       ExitCode := 1;
       end;
  end;
end.
