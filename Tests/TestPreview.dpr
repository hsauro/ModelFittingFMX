program TestPreview;

{ M3 smoke test: TFittingEngine's simulation preview, without the UI.

  Runs against the real RoadRunner, so it also checks that the mapped symbols
  the Data tab produces are ones the simulator actually accepts. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.IOUtils,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uModelManager in '..\uModelManager.pas',
  uFitParameter in '..\uFitParameter.pas',
  uFitDataSet in '..\uFitDataSet.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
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
  ModelText =
    'J1: $Xo -> S1; k1*Xo;'  + sLineBreak +
    'J2: S1 -> S2;  k2*S1;'  + sLineBreak +
    'J3: S2 -> ;    k3*S2;'  + sLineBreak +
    'Xo = 10; S1 = 0; S2 = 0;' + sLineBreak +
    'k1 = 0.4; k2 = 0.6; k3 = 0.3;';

  DataText =
    'time,S1,S2'#13#10 +
    '0,0,0'#13#10 +
    '2,4.8,2.6'#13#10 +
    '4,6.2,5.0'#13#10 +
    '6,6.6,6.0'#13#10 +
    '8,6.6,6.5'#13#10 +
    '10,6.7,6.6'#13#10;

var
  failures : integer = 0;
  section  : string = '';

  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;


procedure heading (const text : string);
begin
  section := text;
  WriteLn (text);
end;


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


function activeSet : TFitDataSet;
begin
  result := dataSets[0];
end;


procedure loadSampleData;
var
  errMsg  : string;
  symbols : TStringList;
begin
  activeSet.loadFromText (DataText, 'test', errMsg);
  symbols := model.getTimeCourseSymbols;
  try
    activeSet.autoMapColumns (symbols);
  finally
    symbols.Free;
  end;
end;

// ---------------------------------------------------------------------------

procedure testPreviewShape;
var
  curve : TModelCurve;
begin
  heading ('Preview curve shape');
  curve := engine.buildPreviewCurve (activeSet);
  try
    check ('a curve is produced', curve <> nil);
    if curve = nil then
       begin
       WriteLn ('        ', engine.LastError);
       exit;
       end;

    check ('denser than the data', curve.PointCount > activeSet.PointCount);
    check ('one slot per data column', curve.SeriesCount = activeSet.ColumnCount);
    check ('S1 series present', curve.hasSeries (0));
    check ('S2 series present', curve.hasSeries (1));
    check ('starts at t=0', Abs (curve.X[0]) < 1e-12);
    check ('ends at the last data time',
           Abs (curve.X[curve.PointCount - 1] - 10.0) < 1e-9);
    check ('S1 starts at its initial condition', Abs (curve.Y[0][0]) < 1e-9);
    check ('S1 rises above 6 by the end', curve.Y[0][curve.PointCount - 1] > 6.0);
  finally
    curve.Free;
  end;
end;


{ An unmapped column must not silently borrow a neighbour's model values. }
procedure testUnmappedColumnHasNoSeries;
var
  curve : TModelCurve;
begin
  heading ('Unmapped column produces no model series');
  activeSet.Columns[1].Symbol := '';
  try
    curve := engine.buildPreviewCurve (activeSet);
    try
      check ('curve still produced', curve <> nil);
      if curve = nil then exit;
      check ('mapped column keeps its series', curve.hasSeries (0));
      check ('unmapped column has none', not curve.hasSeries (1));
    finally
      curve.Free;
    end;
  finally
    loadSampleData;   { restore the mapping for later tests }
  end;
end;


{ The preview must reflect the parameter grid, not whatever the model was
  loaded with - otherwise editing a guess would appear to do nothing. }
procedure testGuessesDriveTheCurve;
var
  curve  : TModelCurve;
  before : double;
  after  : double;
  k1     : TFitParameter;
begin
  heading ('Initial guesses drive the preview');
  params.syncFromModel (model);

  curve := engine.buildPreviewCurve (activeSet);
  try
    before := curve.Y[0][curve.PointCount - 1];
  finally
    curve.Free;
  end;

  k1 := params.find ('k1');
  check ('k1 is in the parameter table', k1 <> nil);
  if k1 = nil then exit;

  k1.InitialGuess := 0.8;    { double the input flux }
  curve := engine.buildPreviewCurve (activeSet);
  try
    after := curve.Y[0][curve.PointCount - 1];
  finally
    curve.Free;
  end;

  check ('doubling k1 raises the S1 plateau', after > before * 1.5);
  WriteLn (Format ('        S1(10): %.4f -> %.4f', [before, after]));

  { And the model must actually be holding the guess afterwards. }
  check ('guess was written into the model',
         Abs (model.getParameterValue (model.indexOfParameter ('k1')) - 0.8) < 1e-12);
end;


{ FR-19. The preview overwrites the model's parameters, so there has to be a
  way back to the values the model was loaded with. }
procedure testRestoreOriginals;
begin
  heading ('Restoring original values (FR-19)');
  check ('model currently holds the edited guess',
         Abs (model.getParameterValue (model.indexOfParameter ('k1')) - 0.8) < 1e-12);

  engine.restoreOriginalValues;
  check ('k1 is back to 0.4',
         Abs (model.getParameterValue (model.indexOfParameter ('k1')) - 0.4) < 1e-12);
  check ('k2 untouched at 0.6',
         Abs (model.getParameterValue (model.indexOfParameter ('k2')) - 0.6) < 1e-12);

  { The guess in the table is the user's and must survive the reset. }
  check ('the typed guess is not clobbered',
         Abs (params.find ('k1').InitialGuess - 0.8) < 1e-12);

  params.find ('k1').InitialGuess := 0.4;
end;


{ Two columns naming one symbol (replicates) must both resolve. }
procedure testDuplicateSymbolMapping;
var
  ds     : TFitDataSet;
  errMsg : string;
  curve  : TModelCurve;
  r      : integer;
  same   : boolean;
begin
  heading ('Two columns mapped to the same symbol');
  ds := TFitDataSet.Create;
  try
    ds.loadFromText ('time,repA,repB'#13#10'0,0,0'#13#10'5,6,6'#13#10'10,6.7,6.6'#13#10,
                     'replicates', errMsg);
    ds.Columns[0].Symbol := '[S1]';
    ds.Columns[1].Symbol := '[S1]';

    dataSets.Add (ds);
    try
      curve := engine.buildPreviewCurve (ds);
      try
        check ('curve produced', curve <> nil);
        if curve = nil then
           begin
           WriteLn ('        ', engine.LastError);
           exit;
           end;
        check ('both columns get a series',
               curve.hasSeries (0) and curve.hasSeries (1));

        same := true;
        for r := 0 to curve.PointCount - 1 do
            if Abs (curve.Y[0][r] - curve.Y[1][r]) > 1e-12 then
               same := false;
        check ('and both carry the same model values', same);
      finally
        curve.Free;
      end;
    finally
      dataSets.Extract (ds);   { the list owns its entries; hand this one back }
    end;
  finally
    ds.Free;
  end;
end;


procedure testRepeatedPreviewIsStable;
var
  curve : TModelCurve;
  first : double;
  i     : integer;
  stable : boolean;
begin
  heading ('Repeated previews do not drift');
  curve := engine.buildPreviewCurve (activeSet);
  try
    first := curve.Y[0][curve.PointCount - 1];
  finally
    curve.Free;
  end;

  stable := true;
  for i := 1 to 4 do
      begin
      curve := engine.buildPreviewCurve (activeSet);
      try
        if Abs (curve.Y[0][curve.PointCount - 1] - first) > 1e-9 then
           stable := false;
      finally
        curve.Free;
      end;
      end;

  { Without a reset between runs the integrator would carry the previous end
    state into the next simulation. }
  check ('five consecutive previews agree', stable);
end;


procedure testGuardConditions;
var
  empty : TFitDataSet;
  curve : TModelCurve;
begin
  heading ('Guard conditions');

  empty := TFitDataSet.Create;
  try
    curve := engine.buildPreviewCurve (empty);
    check ('empty dataset yields no curve', curve = nil);
    check ('with a reason', Trim (engine.LastError) <> '');
    curve.Free;
  finally
    empty.Free;
  end;

  { Every column unmapped. }
  activeSet.Columns[0].Symbol := '';
  activeSet.Columns[1].Symbol := '';
  curve := engine.buildPreviewCurve (activeSet);
  check ('nothing mapped yields no curve', curve = nil);
  WriteLn ('        ', engine.LastError);
  curve.Free;

  loadSampleData;

  { Dose-response arrived in M6, but a set that has not said what it sweeps
    still cannot be previewed - and must say so rather than silently plotting a
    time course against dose values. (Before M6 this checked for the words
    "milestone M6"; the capability now exists, so the reason has changed.) }
  activeSet.Kind        := dsSteadyState;
  activeSet.SweptSymbol := '';
  curve := engine.buildPreviewCurve (activeSet);
  check ('dose-response with no swept species yields no curve', curve = nil);
  check ('and asks for one', Pos ('boundary species', LowerCase (engine.LastError)) > 0);
  WriteLn ('        ', engine.LastError);
  curve.Free;
  activeSet.Kind := dsTimeCourse;
end;


{ simulateTimes is bound locally (uSimulateTimes) because the shared CommonCode
  binding does not wrap it, so the binding itself needs pinning. It is compared
  against simulateEx run on a SEPARATE, throwaway RoadRunner instance: the two
  entry points cannot share an instance (see the uSimulateTimes header), and an
  earlier version of this test compared them on one instance and passed for the
  wrong reason - simulateTimes was quietly ignoring its argument and
  reproducing the uniform grid simulateEx had left behind. }
procedure testSimulateTimesAgreesWithSimulateEx;
var
  reference : TModelManager;
  viaEx     : T2DMatrix;
  viaTimes  : T2DMatrix;
  grid      : TArray<double>;
  i         : integer;
  agree     : boolean;
  worst     : double;
begin
  heading ('simulateTimes matches simulateEx on a uniform grid');
  check ('the entry point is available', simulateTimesAvailable);
  if not simulateTimesAvailable then
     exit;

  reference := TModelManager.Create;
  try
    reference.loadFromAntimony (ModelText);
    reference.RoadRunner.reset;
    viaEx := reference.RoadRunner.simulateEx (0, 10, 6);
    try
      SetLength (grid, 6);
      for i := 0 to 5 do
          grid[i] := i * 2.0;

      model.RoadRunner.reset;
      viaTimes := simulateAtTimes (model.RoadRunner, grid);
      try
        check ('same row count', viaTimes.r = viaEx.r);

        agree := true;
        worst := 0;
        for i := 0 to Min (viaEx.r, viaTimes.r) - 1 do
            begin
            worst := Max (worst, Abs (viaTimes[i, 0] - viaEx[i, 0]));
            worst := Max (worst, Abs (viaTimes[i, 1] - viaEx[i, 1]));
            if Abs (viaTimes[i, 1] - viaEx[i, 1]) > 1e-6 then
               agree := false;
            end;
        check ('values agree to 1e-6', agree);
        WriteLn (Format ('        largest difference: %.3e', [worst]));
      finally
        viaTimes.Free;
      end;
    finally
      viaEx.Free;
    end;
  finally
    reference.Free;
  end;
end;


{ Regression guard for the landmine documented in uSimulateTimes: the engine
  must never leave the instance in a state where a later call fails. }
procedure testPreviewAndObservationsCoexist;
var
  curve : TModelCurve;
  i     : integer;
  ok    : boolean;
begin
  heading ('Preview and observation runs can be interleaved');
  ok := true;
  for i := 1 to 3 do
      begin
      curve := engine.buildPreviewCurve (activeSet);
      if curve = nil then
         begin
         ok := false;
         WriteLn ('        preview ', i, ' failed: ', engine.LastError);
         end;
      curve.Free;

      curve := engine.evaluateAtObservations (activeSet);
      if curve = nil then
         begin
         ok := false;
         WriteLn ('        observations ', i, ' failed: ', engine.LastError);
         end;
      curve.Free;
      end;
  check ('three preview/observation round trips all succeed', ok);
end;


{ The whole point: arbitrary observation times, hit exactly. }
procedure testSimulateTimesOnIrregularGrid;
var
  m    : T2DMatrix;
  grid : TArray<double>;
  i    : integer;
  exact : boolean;
begin
  heading ('simulateTimes lands on non-uniform times');
  if not simulateTimesAvailable then
     exit;

  grid := TArray<double>.Create (0.0, 0.7, 1.3, 4.4, 9.1);

  model.RoadRunner.reset;
  m := simulateAtTimes (model.RoadRunner, grid);
  try
    Write (Format ('        returned %d x %d, headers:', [m.r, m.c]));
    for i := 0 to m.columnHeader.Count - 1 do
        Write (' [', m.columnHeader[i], ']');
    WriteLn;
    check ('one row per requested time', m.r = Length (grid));

    exact := true;
    for i := 0 to Min (m.r, Length (grid)) - 1 do
        if Abs (m[i, 0] - grid[i]) > 1e-9 then
           exact := false;
    check ('every row is at the requested time', exact);
    check ('values are monotonic and sane for S1',
           (m[0, 1] < m[1, 1]) and (m[1, 1] < m[4, 1]) and (m[4, 1] < 7.0));
    for i := 0 to m.r - 1 do
        WriteLn (Format ('        requested t=%6.3f  ->  returned t=%6.3f  S1=%8.5f',
                 [grid[i], m[i, 0], m[i, 1]]));
  finally
    m.Free;
  end;
end;


procedure testSimulateTimesRejectsBadInput;
var
  grid : TArray<double>;
  m    : T2DMatrix;
  raised : boolean;
begin
  heading ('simulateTimes guards its inputs');
  if not simulateTimesAvailable then
     exit;

  raised := false;
  try
    grid := TArray<double>.Create (0.0, 5.0, 2.0);
    m := simulateAtTimes (model.RoadRunner, grid);
    m.Free;
  except
    on E: ESimulateTimes do
       raised := true;
  end;
  check ('out-of-order times are rejected', raised);

  raised := false;
  try
    grid := TArray<double>.Create (1.0);
    m := simulateAtTimes (model.RoadRunner, grid);
    m.Free;
  except
    on E: ESimulateTimes do
       raised := true;
  end;
  check ('a single time point is rejected', raised);
end;


{ The engine's residual input for M4. }
procedure testEvaluateAtObservations;
var
  ds     : TFitDataSet;
  errMsg : string;
  curve  : TModelCurve;
  i      : integer;
  exact  : boolean;
begin
  heading ('evaluateAtObservations on unevenly sampled data');

  ds := TFitDataSet.Create;
  try
    { Deliberately uneven, and not starting at zero. }
    ds.loadFromText ('time,S1'#13#10 +
                     '0.5,1.8'#13#10 +
                     '0.9,3.0'#13#10 +
                     '3.7,6.0'#13#10 +
                     '9.4,6.7'#13#10, 'uneven', errMsg);
    ds.Columns[0].Symbol := '[S1]';

    dataSets.Add (ds);
    try
      curve := engine.evaluateAtObservations (ds);
      try
        check ('a curve is produced', curve <> nil);
        if curve = nil then
           begin
           WriteLn ('        ', engine.LastError);
           exit;
           end;

        check ('one value per observation', curve.PointCount = ds.PointCount);
        check ('the mapped column has values', curve.hasSeries (0));

        exact := true;
        for i := 0 to curve.PointCount - 1 do
            if Abs (curve.X[i] - ds.Independent[i]) > 1e-9 then
               exact := false;
        check ('evaluated at the observation times exactly', exact);

        { The leading zero row that anchors the integration must be discarded,
          not returned as an extra point. }
        check ('the prepended t=0 row is not returned',
               Abs (curve.X[0] - 0.5) < 1e-9);

        for i := 0 to curve.PointCount - 1 do
            WriteLn (Format ('        t=%5.2f  model=%8.5f  observed=%8.5f',
                     [curve.X[i], curve.Y[0][i], ds.Columns[0].Values[i]]));

        check ('model is close to the observations',
               Abs (curve.Y[0][3] - 6.7) < 0.5);
      finally
        curve.Free;
      end;
    finally
      dataSets.Extract (ds);
    end;
  finally
    ds.Free;
  end;
end;


{ Starting the integration at t0 instead of 0 would give the wrong answer
  entirely; this pins that the prepended anchor row is doing its job. }
procedure testLateStartingDataIsIntegratedFromZero;
var
  ds        : TFitDataSet;
  errMsg    : string;
  curve     : TModelCurve;
  viaEx     : T2DMatrix;
  atFive    : double;
  reference : TModelManager;
begin
  heading ('Data starting after t=0 is still integrated from t=0');

  { A separate instance: simulateEx and simulateTimes must not share one. }
  reference := TModelManager.Create;
  try
    reference.loadFromAntimony (ModelText);
    reference.RoadRunner.reset;
    viaEx := reference.RoadRunner.simulateEx (0, 5, 51);
    try
      atFive := viaEx[50, 1];
    finally
      viaEx.Free;
    end;
  finally
    reference.Free;
  end;

  ds := TFitDataSet.Create;
  try
    ds.loadFromText ('time,S1'#13#10'5,0'#13#10'7,0'#13#10'9,0'#13#10, 'late', errMsg);
    ds.Columns[0].Symbol := '[S1]';
    dataSets.Add (ds);
    try
      curve := engine.evaluateAtObservations (ds);
      try
        check ('a curve is produced', curve <> nil);
        if curve = nil then exit;
        WriteLn (Format ('        S1 at t=5: expected %.5f, got %.5f',
                 [atFive, curve.Y[0][0]]));
        check ('S1 at t=5 matches a run from zero',
               Abs (curve.Y[0][0] - atFive) < 1e-4);
        check ('and is not the initial condition',
               Abs (curve.Y[0][0]) > 1.0);
      finally
        curve.Free;
      end;
    finally
      dataSets.Extract (ds);
    end;
  finally
    ds.Free;
  end;
end;


var
  errMsg : string;
begin
  try
    WriteLn ('M3 - simulation preview');
    WriteLn ('-----------------------');

    if not TModelManager.initialiseLibraries (errMsg) then
       begin
       WriteLn ('  FAIL  library start-up: ', errMsg);
       Halt (1);
       end;

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    dataSets.Add (TFitDataSet.Create);
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      if not model.loadFromAntimony (ModelText) then
         begin
         WriteLn ('  FAIL  model load: ', model.LastError);
         Halt (1);
         end;
      params.syncFromModel (model);
      loadSampleData;

      testPreviewShape;
      testUnmappedColumnHasNoSeries;
      testGuessesDriveTheCurve;
      testRestoreOriginals;
      testDuplicateSymbolMapping;
      testRepeatedPreviewIsStable;
      testGuardConditions;
      testSimulateTimesOnIrregularGrid;
      testSimulateTimesAgreesWithSimulateEx;
      testSimulateTimesRejectsBadInput;
      testEvaluateAtObservations;
      testLateStartingDataIsIntegratedFromZero;
      testPreviewAndObservationsCoexist;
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
       WriteLn (failures, ' check(s) FAILED.');
    Halt (failures);
  except
    on E: Exception do
       begin
       WriteLn ('EXCEPTION in "', section, '" - ', E.ClassName, ': ', E.Message);
       Halt (2);
       end;
  end;
end.
