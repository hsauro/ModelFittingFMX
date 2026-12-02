program ParallelProbe;

{ Can several RoadRunner instances be simulated CONCURRENTLY, in one process,
  with results identical to doing it serially?

  This question has to be answered before the fitting engine is reworked to
  evaluate a population in parallel, because the answer decides the design. The
  engine change is large; discovering afterwards that the DLL cannot do this
  would waste all of it. So: no engine code here, no optimizers, just the
  simulator driven the way a worker pool would drive it.

  What makes this worth testing rather than assuming. Every roadrunner_c_api
  entry point takes an explicit rrHandle, so instances look separable - but
  libroadrunner compiles each loaded model through LLVM, and an LLVM context is
  classically NOT thread-safe. Model LOADING is therefore the suspect operation,
  which is why the design under test loads every instance serially up front and
  only parallelises the cheap steady part: reset, set parameters, simulate.

  Three things are checked, in increasing strictness:

  1. It does not crash or raise.
  2. Parallel results equal serial results BIT FOR BIT. Not "close" - the same
     instance integrating the same grid from the same state must give the same
     answer, and anything less means state is leaking.
  3. No CROSS-TALK. Each instance is given a DIFFERENT parameter value, so if
     instance i somehow reads instance j's parameters the answer is wrong in a
     way that a same-parameters test could never reveal. This is the check that
     actually matters, and the one a naive "it ran and looked fine" test misses.

  A failure here is not a defeat: it means population evaluation has to
  parallelise some other way (a process pool, or a lock around the DLL), and it
  is far cheaper to learn it now. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.Diagnostics,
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
  Workers   = 8;      { more than a typical core count, to force real overlap }
  GridPts   = 40;
  TEnd      = 300.0;

  { The parameter each worker is given a different value of. A B2 rate constant
    the model is genuinely sensitive to, so cross-talk shows up in the output. }
  ProbeParam = 'rmaxPGI';

var
  failures : integer = 0;
  models   : array [0..Workers - 1] of TModelManager;
  grid     : TArray<double>;
  nominal  : double;      { the probe parameter's value as the model was loaded }

  { [worker][point] for one observed species, from the serial pass. }
  serialY  : array [0..Workers - 1] of TArray<double>;
  parY     : array [0..Workers - 1] of TArray<double>;

  { Exceptions from inside TParallel.For, captured rather than allowed to
    escape - an exception crossing a parallel boundary in Delphi surfaces as an
    aggregate and would obscure which worker failed. }
  errLock  : TCriticalSection;
  errText  : string;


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


{ The value handed to worker i: a spread wide enough that any mix-up changes the
  trajectory unmistakably, but all within a decade so every one still integrates. }
function probeValue (worker : integer) : double;
begin
  result := nominal * (0.5 + 0.15 * worker);
end;


{ One worker's simulation: put its own parameter value in, reset, integrate.
  Exactly the sequence the objective performs, and nothing else - in particular
  no model loading, which is the operation suspected of being unsafe. }
function simulateOne (worker : integer; out y : TArray<double>) : boolean;
var
  mgr     : TModelManager;
  results : uRR2DSimpleMatrix.T2DMatrix;
  r       : integer;
begin
  result := false;
  SetLength (y, 0);
  mgr := models[worker];

  try
    mgr.setParameterValue (mgr.indexOfParameter (ProbeParam), probeValue (worker));
    mgr.RoadRunner.reset;
    results := uSimulateTimes.simulateAtTimes (mgr.RoadRunner, grid);
    try
      SetLength (y, results.r);
      for r := 0 to results.r - 1 do
          y[r] := results[r, 1];        { column 0 is time, 1 is the observable }
      result := true;
    finally
      results.Free;
    end;
  except
    on E: Exception do
       begin
       errLock.Enter;
       try
         errText := errText + Format ('worker %d: %s: %s'#10,
                                      [worker, E.ClassName, E.Message]);
       finally
         errLock.Leave;
       end;
       end;
  end;
end;


var
  errMsg    : string;
  baseDir   : string;
  sbml      : string;
  selection : TStringList;
  i, r      : integer;
  sw        : TStopwatch;
  serialMs, parallelMs : Int64;
  identical : boolean;
  distinct  : boolean;
  ok        : array [0..Workers - 1] of boolean;

begin
  try
    WriteLn ('=== Can RoadRunner instances simulate in parallel? ===');
    WriteLn (Format ('    %d instances, %d-point grid, model = BioPreDyn B2',
                     [Workers, GridPts]));
    WriteLn;

    errLock := TCriticalSection.Create;
    try
      if not TModelManager.initialiseLibraries (errMsg) then
         begin WriteLn ('FAIL library start-up: ', errMsg); Halt (1); end;

      baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

      { --- load every instance SERIALLY ---------------------------------- }
      WriteLn ('[1] Loading instances serially (the suspect step kept off the threads)');
      sw := TStopwatch.StartNew;

      models[0] := TModelManager.Create;
      if not models[0].loadFromFile (baseDir + 'SBML\b2.xml') then
         begin WriteLn ('FAIL model load: ', models[0].LastError); Halt (1); end;
      sbml := models[0].SBMLText;

      for i := 1 to Workers - 1 do
          begin
          models[i] := TModelManager.Create;
          if not models[i].loadFromSBML (sbml) then
             begin
             WriteLn (Format ('FAIL instance %d load: %s', [i, models[i].LastError]));
             Halt (1);
             end;
          end;
      sw.Stop;
      WriteLn (Format ('    %d instances loaded in %.2f s',
                       [Workers, sw.Elapsed.TotalSeconds]));
      check ('every instance loaded', true);

      { Checked before it is read: getParameterValue (-1) would raise. }
      check ('the probe parameter exists',
             models[0].indexOfParameter (ProbeParam) >= 0);
      if models[0].indexOfParameter (ProbeParam) < 0 then
         begin WriteLn ('cannot probe without ', ProbeParam); Halt (1); end;

      nominal := models[0].getParameterValue (models[0].indexOfParameter (ProbeParam));
      WriteLn (Format ('    %s nominal = %g', [ProbeParam, nominal]));

      { One identical selection list on every instance: time plus one species. }
      selection := TStringList.Create;
      try
        selection.Add ('time');
        selection.Add ('cg6p');
        for i := 0 to Workers - 1 do
            models[i].RoadRunner.setTimeCourseSelectionListEx (selection);
      finally
        selection.Free;
      end;

      SetLength (grid, GridPts);
      for r := 0 to GridPts - 1 do
          grid[r] := TEnd * r / (GridPts - 1);

      { simulateTimes resolves a cached function pointer on first use. Force it
        here, on this thread, so no worker races to resolve it. }
      check ('simulateTimes is available', uSimulateTimes.simulateTimesAvailable);

      { --- serial reference --------------------------------------------- }
      WriteLn;
      WriteLn ('[2] Serial pass - the reference');
      sw := TStopwatch.StartNew;
      for i := 0 to Workers - 1 do
          ok[i] := simulateOne (i, serialY[i]);
      sw.Stop;
      serialMs := sw.ElapsedMilliseconds;

      identical := true;
      for i := 0 to Workers - 1 do
          if not ok[i] or (Length (serialY[i]) <> GridPts) then
             identical := false;
      check ('every instance simulated serially', identical);
      WriteLn (Format ('    %d ms', [serialMs]));
      if errText <> '' then WriteLn (errText);

      { Each worker was given a different parameter, so the reference curves must
        themselves differ. If they do not, the probe is not actually testing
        anything and every later comparison would pass vacuously. }
      distinct := true;
      for i := 1 to Workers - 1 do
          if serialY[i][GridPts - 1] = serialY[0][GridPts - 1] then
             distinct := false;
      check ('different parameters really do give different curves', distinct);

      { --- parallel pass ------------------------------------------------- }
      WriteLn;
      WriteLn ('[3] Parallel pass - the same work across threads');
      errText := '';
      sw := TStopwatch.StartNew;
      TParallel.For (0, Workers - 1,
        procedure (idx : Integer)
        var
          y : TArray<double>;
        begin
          ok[idx] := simulateOne (idx, y);
          parY[idx] := y;
        end);
      sw.Stop;
      parallelMs := sw.ElapsedMilliseconds;

      if errText <> '' then
         begin
         WriteLn ('    exceptions raised on worker threads:');
         WriteLn (errText);
         end;
      check ('no worker raised', errText = '');

      identical := true;
      for i := 0 to Workers - 1 do
          if not ok[i] then identical := false;
      check ('every instance simulated in parallel', identical);
      WriteLn (Format ('    %d ms (serial %d ms)', [parallelMs, serialMs]));
      if (parallelMs > 0) and (serialMs > 0) then
         WriteLn (Format ('    speed-up x%.2f', [serialMs / parallelMs]));

      { --- the strict comparisons --------------------------------------- }
      WriteLn;
      WriteLn ('[4] Parallel results equal serial results, bit for bit');
      identical := true;
      for i := 0 to Workers - 1 do
          begin
          if Length (parY[i]) <> Length (serialY[i]) then
             begin
             identical := false;
             WriteLn (Format ('        worker %d: %d points, expected %d',
                              [i, Length (parY[i]), Length (serialY[i])]));
             Continue;
             end;
          for r := 0 to High (serialY[i]) do
              if parY[i][r] <> serialY[i][r] then
                 begin
                 identical := false;
                 WriteLn (Format ('        worker %d point %d: %.17g parallel vs %.17g serial',
                                  [i, r, parY[i][r], serialY[i][r]]));
                 Break;
                 end;
          end;
      check ('every point matches exactly', identical);

      WriteLn;
      WriteLn ('[5] No cross-talk: each worker kept its OWN parameter value');
      WriteLn ('    (worker i''s parallel curve must match worker i''s serial curve');
      WriteLn ('     and NOT any other worker''s)');
      identical := true;
      for i := 0 to Workers - 1 do
          begin
          if Length (parY[i]) = 0 then Continue;
          for r := 0 to Workers - 1 do
              if (r <> i) and (Length (serialY[r]) > 0) then
                 if parY[i][GridPts - 1] = serialY[r][GridPts - 1] then
                    begin
                    identical := false;
                    WriteLn (Format ('        worker %d''s result matches worker %d''s parameters',
                                     [i, r]));
                    end;
          end;
      check ('no worker produced another worker''s answer', identical);

      WriteLn;
      WriteLn ('    Final values, serial vs parallel:');
      for i := 0 to Workers - 1 do
          if (Length (serialY[i]) > 0) and (Length (parY[i]) > 0) then
             WriteLn (Format ('      worker %d  %.17g  %.17g  %s',
                              [i, serialY[i][GridPts - 1], parY[i][GridPts - 1],
                               BoolToStr (serialY[i][GridPts - 1] =
                                          parY[i][GridPts - 1], true)]));

      for i := 0 to Workers - 1 do
          models[i].Free;
    finally
      errLock.Free;
    end;

    WriteLn;
    if failures = 0 then
       begin
       WriteLn ('All checks passed - a worker pool of RoadRunner instances is viable.');
       WriteLn ('Load serially, then evaluate in parallel.');
       end
    else
       WriteLn (Format ('%d CHECK(S) FAILED - do NOT parallelise this way.', [failures]));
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
