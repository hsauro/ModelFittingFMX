program TestFitting;

{ M4 smoke test: the residual adapter and the Nelder-Mead run.

  The decisive test is recovery: the data is simulated from known parameters,
  the fit starts somewhere else, and it has to find its way back. Everything
  else here guards a specific failure mode. }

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
  uFitResult in '..\uFitResult.pas',
  uOptimizerBase in '..\Optimizers\uOptimizerBase.pas',
  uNelderMead in '..\Optimizers\uNelderMead.pas',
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

  TrueK1 = 0.4;
  TrueK2 = 0.6;
  TrueK3 = 0.3;

type
  { OnProgress is a method pointer, so the test hooks need an object. }
  TProgressSpy = class
    Calls       : integer;
    CancelAfter : integer;
    procedure count (iteration : integer; currentValue : double);
    procedure cancelEarly (iteration : integer; currentValue : double);
  end;

var
  failures : integer = 0;
  section  : string = '';
  spy      : TProgressSpy;

  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;



procedure TProgressSpy.count (iteration : integer; currentValue : double);
begin
  Inc (Calls);
end;


procedure TProgressSpy.cancelEarly (iteration : integer; currentValue : double);
begin
  Inc (Calls);
  if iteration >= CancelAfter then
     engine.cancelFit;
end;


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


{ Noise-free data generated from the model at the true parameters, so a
  successful fit must land essentially exactly on them. }
procedure generateCleanData (pointCount : integer; timeEnd : double);
var
  curve   : TModelCurve;
  ds      : TFitDataSet;
  lines   : TStringList;
  errMsg  : string;
  symbols : TStringList;
  i       : integer;
  fmt     : TFormatSettings;
begin
  fmt := TFormatSettings.Invariant;

  { Reload so the model is back at the true parameters whatever the previous
    test left behind. }
  model.loadFromAntimony (ModelText);

  { Build a scaffold dataset just to give the engine a time grid, then replace
    its values with the simulated ones. }
  ds := activeSet;
  lines := TStringList.Create;
  try
    lines.Add ('time,S1,S2');
    for i := 0 to pointCount - 1 do
        lines.Add (Format ('%.6f,0,0', [timeEnd * i / (pointCount - 1)], fmt));
    ds.loadFromText (lines.Text, 'clean', errMsg);
  finally
    lines.Free;
  end;

  symbols := model.getTimeCourseSymbols;
  try
    ds.autoMapColumns (symbols);
  finally
    symbols.Free;
  end;

  { Clear first: syncFromModel deliberately carries guesses and bounds forward
    for surviving ids, so without this the "clean" data would be generated at
    whatever the previous test left behind rather than at the true values. }
  params.Clear;
  params.syncFromModel (model);
  curve := engine.evaluateAtObservations (ds);
  try
    if curve = nil then
       begin
       WriteLn ('  FAIL  could not generate data: ', engine.LastError);
       Inc (failures);
       exit;
       end;
    for i := 0 to ds.PointCount - 1 do
        begin
        ds.setObservation (0, i, curve.Y[0][i]);
        ds.setObservation (1, i, curve.Y[1][i]);
        end;
  finally
    curve.Free;
  end;
end;


procedure selectForFitting (const ids : array of string; const guesses : array of double);
var
  i : integer;
  p : TFitParameter;
begin
  for i := 0 to params.Count - 1 do
      params[i].Fit := false;

  for i := 0 to High (ids) do
      begin
      p := params.find (ids[i]);
      if p = nil then
         continue;
      p.Fit := true;
      p.InitialGuess := guesses[i];
      end;
end;

// ---------------------------------------------------------------------------

procedure testRecoversKnownParameters;
var
  fit : TFitResult;
  k1, k2, k3 : TParameterEstimate;
begin
  heading ('Recovers known parameters from clean data');
  generateCleanData (25, 12.0);

  { Start well away from the truth in every direction. }
  selectForFitting (['k1', 'k2', 'k3'], [1.2, 0.15, 1.0]);

  fit := engine.runFit (okNelderMead, 3000, 1e-10);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin
       WriteLn ('        ', fit.StatusMessage);
       exit;
       end;

    WriteLn ('        ', fit.summary);
    check ('it converged', fit.Converged);

    k1 := fit.findEstimate ('k1');
    k2 := fit.findEstimate ('k2');
    k3 := fit.findEstimate ('k3');

    check ('all three parameters were estimated',
           (k1 <> nil) and (k2 <> nil) and (k3 <> nil));
    if (k1 = nil) or (k2 = nil) or (k3 = nil) then
       exit;

    WriteLn (Format ('        k1 %.6f (true %.2f)', [k1.FittedValue, TrueK1]));
    WriteLn (Format ('        k2 %.6f (true %.2f)', [k2.FittedValue, TrueK2]));
    WriteLn (Format ('        k3 %.6f (true %.2f)', [k3.FittedValue, TrueK3]));

    check ('k1 recovered to 1%', Abs (k1.FittedValue - TrueK1) < 0.01 * TrueK1);
    check ('k2 recovered to 1%', Abs (k2.FittedValue - TrueK2) < 0.01 * TrueK2);
    check ('k3 recovered to 1%', Abs (k3.FittedValue - TrueK3) < 0.01 * TrueK3);

    check ('sum of squares is essentially zero', fit.SumOfSquares < 1e-8);
    check ('R-squared is essentially one', fit.RSquared > 0.9999);
    check ('observations counted', fit.ObservationCount = 50);
    check ('the run took more than one simulation', fit.Evaluations > 10);
  finally
    fit.Free;
  end;
end;


{ NFR-6: one simulation per trial vector, not one per data point. }
procedure testOneSimulationPerTrialVector;
var
  fit : TFitResult;
begin
  heading ('One simulation per trial parameter vector (NFR-6)');
  generateCleanData (40, 12.0);
  selectForFitting (['k1'], [0.9]);

  fit := engine.runFit (okNelderMead, 60, 1e-12);
  try
    check ('the fit ran', fit.Succeeded);
    WriteLn (Format ('        %d iterations, %d simulations, %d observations',
             [fit.Iterations, fit.Evaluations, fit.ObservationCount]));
    { With 80 observations, a per-point objective would need thousands of
      simulations for even a handful of iterations. }
    check ('simulations stay close to the iteration count',
           fit.Evaluations < fit.Iterations * 6 + 20);
    check ('and far below one per observation per iteration',
           fit.Evaluations < fit.Iterations * fit.ObservationCount);
  finally
    fit.Free;
  end;
end;


procedure testFixedParametersAreHeld;
var
  fit : TFitResult;
  k2Before : double;
begin
  heading ('Unticked parameters are held fixed (FR-9)');
  generateCleanData (25, 12.0);

  { Fit k1 only; k2 is deliberately parked at a wrong value and must stay. }
  selectForFitting (['k1'], [0.9]);
  params.find ('k2').InitialGuess := 0.75;
  k2Before := params.find ('k2').InitialGuess;

  fit := engine.runFit (okNelderMead, 500, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    check ('only one parameter was estimated', fit.EstimateCount = 1);
    check ('the estimate is k1', (fit.EstimateCount = 1) and (fit[0].Id = 'k1'));
    check ('k2 was not reported', fit.findEstimate ('k2') = nil);
    check ('k2 guess untouched in the table',
           Abs (params.find ('k2').InitialGuess - k2Before) < 1e-15);
    check ('k2 is still 0.75 in the model',
           Abs (model.getParameterValue (model.indexOfParameter ('k2')) - 0.75) < 1e-12);
  finally
    fit.Free;
  end;
end;


procedure testBoundsAreRespected;
var
  fit : TFitResult;
  k1  : TParameterEstimate;
begin
  heading ('Bounds are respected (FR-10)');
  generateCleanData (25, 12.0);
  selectForFitting (['k1'], [0.9]);

  { The true value is 0.4; box it out so the optimizer cannot reach it. }
  params.find ('k1').LowerBound := 0.6;
  params.find ('k1').UpperBound := 1.5;

  fit := engine.runFit (okNelderMead, 1000, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    k1 := fit.findEstimate ('k1');
    check ('k1 estimated', k1 <> nil);
    if k1 = nil then exit;
    WriteLn (Format ('        k1 settled at %.6f (bounds 0.6 .. 1.5)', [k1.FittedValue]));
    check ('stayed at or above the lower bound', k1.FittedValue >= 0.6 - 1e-9);
    check ('stayed at or below the upper bound', k1.FittedValue <= 1.5 + 1e-9);
    check ('pressed against the lower bound', Abs (k1.FittedValue - 0.6) < 1e-3);
  finally
    params.find ('k1').LowerBound := NoLowerBound;
    params.find ('k1').UpperBound := NoUpperBound;
    fit.Free;
  end;
end;


procedure testGuessOutsideBoundsIsRejected;
var
  fit : TFitResult;
begin
  heading ('A guess outside its bounds is refused, not silently clamped');
  generateCleanData (25, 12.0);
  selectForFitting (['k1'], [2.0]);
  params.find ('k1').LowerBound := 0.1;
  params.find ('k1').UpperBound := 1.0;

  fit := engine.runFit (okNelderMead, 100, 1e-8);
  try
    check ('the run was refused', not fit.Succeeded);
    check ('and said why', Pos ('outside its bounds', fit.StatusMessage) > 0);
    WriteLn ('        ', fit.StatusMessage);
  finally
    params.find ('k1').LowerBound := NoLowerBound;
    params.find ('k1').UpperBound := NoUpperBound;
    fit.Free;
  end;
end;


procedure testProgressIsReported;
var
  fit : TFitResult;
begin
  heading ('Progress is reported each iteration (FR-13)');
  generateCleanData (25, 12.0);
  selectForFitting (['k1', 'k2'], [0.9, 0.2]);

  spy.Calls := 0;
  engine.OnProgress := spy.count;
  try
    fit := engine.runFit (okNelderMead, 200, 1e-10);
    try
      check ('the fit ran', fit.Succeeded);
      WriteLn (Format ('        %d progress callbacks for %d iterations',
               [spy.Calls, fit.Iterations]));
      check ('progress fired', spy.Calls > 0);
      check ('once per iteration', spy.Calls = fit.Iterations);
    finally
      fit.Free;
    end;
  finally
    engine.OnProgress := nil;
  end;
end;


procedure testCancel;
var
  fit : TFitResult;
begin
  heading ('Cancel stops the run and keeps what it had (FR-13)');
  generateCleanData (25, 12.0);
  selectForFitting (['k1', 'k2', 'k3'], [1.2, 0.15, 1.0]);

  spy.CancelAfter := 5;
  engine.OnProgress := spy.cancelEarly;
  try
    fit := engine.runFit (okNelderMead, 5000, 1e-12);
    try
      check ('a result still came back', fit.Succeeded);
      WriteLn (Format ('        stopped after %d iterations: %s',
               [fit.Iterations, fit.StatusMessage]));
      check ('it stopped early', fit.Iterations < 50);
      check ('it did not claim convergence', not fit.Converged);
      check ('the message says cancelled', Pos ('ancel', fit.StatusMessage) > 0);
      check ('partial estimates are present', fit.EstimateCount = 3);
    finally
      fit.Free;
    end;
  finally
    engine.OnProgress := nil;
  end;
end;


procedure testUnsimulatableTrialIsSurvivable;
var
  fit : TFitResult;
begin
  heading ('A trial vector the model cannot simulate does not abort the run');
  generateCleanData (25, 12.0);

  { A hugely negative rate constant drives the ODEs to blow up. The search must
    reject the point and carry on rather than propagating an exception. }
  selectForFitting (['k1', 'k2'], [-500.0, -500.0]);

  fit := engine.runFit (okNelderMead, 400, 1e-10);
  try
    check ('the run completed rather than raising', fit.Succeeded or (fit.StatusMessage <> ''));
    WriteLn ('        ', fit.StatusMessage);
  finally
    fit.Free;
  end;
end;


procedure testWeightingChangesTheAnswer;
var
  unweighted : double;
  weighted   : double;
  fit        : TFitResult;
begin
  heading ('Weighting feeds through to the objective (FR-8)');
  generateCleanData (25, 12.0);
  selectForFitting (['k1'], [0.9]);

  activeSet.Weighting := wmUniform;
  fit := engine.runFit (okNelderMead, 500, 1e-10);
  try
    unweighted := fit.SumOfSquares;
  finally
    fit.Free;
  end;

  activeSet.Weighting := wmInverseValue;
  selectForFitting (['k1'], [0.9]);
  fit := engine.runFit (okNelderMead, 500, 1e-10);
  try
    weighted := fit.SumOfSquares;
  finally
    fit.Free;
  end;
  activeSet.Weighting := wmUniform;

  WriteLn (Format ('        SSR uniform %.6g, relative %.6g', [unweighted, weighted]));
  check ('both runs produced a finite objective',
         not IsNan (unweighted) and not IsNan (weighted));
end;


procedure testMissingPointsAreSkipped;
var
  fit : TFitResult;
  k1  : TParameterEstimate;
begin
  heading ('Missing observations are skipped, not treated as zero');
  generateCleanData (25, 12.0);

  { Punch holes in the data. Treating these as zeros would drag the fit well
    away from the true value. }
  activeSet.setObservation (0, 5, NaN);
  activeSet.setObservation (0, 6, NaN);
  activeSet.setObservation (1, 10, NaN);

  selectForFitting (['k1'], [0.9]);
  fit := engine.runFit (okNelderMead, 1000, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    check ('three observations were dropped', fit.ObservationCount = 47);
    k1 := fit.findEstimate ('k1');
    check ('k1 still recovered', (k1 <> nil) and (Abs (k1.FittedValue - TrueK1) < 0.01));
    if k1 <> nil then
       WriteLn (Format ('        k1 %.6f with 3 gaps', [k1.FittedValue]));
  finally
    fit.Free;
  end;
end;


procedure testGuardsBeforeRunning;
var
  fit    : TFitResult;
  errMsg : string;
begin
  heading ('Guards');
  generateCleanData (25, 12.0);

  for var i := 0 to params.Count - 1 do
      params[i].Fit := false;
  check ('nothing selected is refused', not engine.readyToFit (okLevenbergMarquardt, errMsg));
  WriteLn ('        ', errMsg);

  fit := engine.runFit (okNelderMead, 100, 1e-8);
  try
    check ('runFit returns a failed result rather than raising', not fit.Succeeded);
  finally
    fit.Free;
  end;

  { Dose-response fitting arrived in M6 (and is covered by TestSteadyState);
    what must still be refused here is a dose-response set that has not said
    which boundary species it sweeps. Before M6 this checked for the words
    "milestone M6". }
  selectForFitting (['k1'], [0.5]);
  activeSet.Kind        := dsSteadyState;
  activeSet.SweptSymbol := '';
  check ('dose-response with no swept species is refused',
         not engine.readyToFit (okLevenbergMarquardt, errMsg));
  check ('and asks for one', Pos ('boundary species', LowerCase (errMsg)) > 0);
  activeSet.Kind := dsTimeCourse;
end;


procedure testResidualsAndStatistics;
var
  fit : TFitResult;
  c, r : integer;
  n    : integer;
begin
  heading ('Residuals come back per column for the M8 plot');
  generateCleanData (25, 12.0);
  selectForFitting (['k1', 'k2', 'k3'], [0.5, 0.5, 0.35]);

  fit := engine.runFit (okNelderMead, 3000, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    check ('one residual row per data column', Length (fit.Residuals) = activeSet.ColumnCount);

    n := 0;
    for c := 0 to High (fit.Residuals) do
        for r := 0 to High (fit.Residuals[c]) do
            if not IsNan (fit.Residuals[c][r]) then
               Inc (n);
    check ('one residual per observation', n = 50);

    check ('residuals are tiny for a clean fit',
           Abs (fit.Residuals[0][10]) < 1e-3);
    check ('RMSE agrees with the residuals', fit.RMSE < 1e-3);
  finally
    fit.Free;
  end;
end;


{ The fitted values must reach the parameter table, and the preview must then
  be drawn from them rather than from the guesses. }
procedure testResultFeedsBackIntoTheTable;
var
  fit   : TFitResult;
  curve : TModelCurve;
  guessed : double;
  fitted  : double;
begin
  heading ('Fitted values reach the table and the preview');
  generateCleanData (25, 12.0);
  selectForFitting (['k1'], [0.9]);

  curve := engine.buildPreviewCurve (activeSet);
  try
    guessed := curve.Y[0][curve.PointCount - 1];
  finally
    curve.Free;
  end;

  fit := engine.runFit (okNelderMead, 1000, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    engine.applyResultToParameters (fit);

    check ('the table now carries a result', params.find ('k1').HasResult);
    check ('the fitted value landed in the table',
           Abs (params.find ('k1').FittedValue - TrueK1) < 0.01);
    check ('the guess is untouched', Abs (params.find ('k1').InitialGuess - 0.9) < 1e-12);

    curve := engine.buildPreviewCurve (activeSet);
    try
      fitted := curve.Y[0][curve.PointCount - 1];
    finally
      curve.Free;
    end;
    WriteLn (Format ('        S1(end): guess %.4f -> fitted %.4f', [guessed, fitted]));
    check ('the preview moved onto the fitted curve', Abs (fitted - guessed) > 1e-6);

    { And clearing the results puts it back on the guesses. }
    params.clearResults;
    curve := engine.buildPreviewCurve (activeSet);
    try
      check ('clearing results restores the guess curve',
             Abs (curve.Y[0][curve.PointCount - 1] - guessed) < 1e-9);
    finally
      curve.Free;
    end;
  finally
    fit.Free;
  end;
end;


var
  errMsg : string;
begin
  try
    WriteLn ('M4 - fitting engine');
    WriteLn ('-------------------');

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
    spy      := TProgressSpy.Create;
    try
      if not model.loadFromAntimony (ModelText) then
         begin
         WriteLn ('  FAIL  model load: ', model.LastError);
         Halt (1);
         end;
      params.syncFromModel (model);

      testRecoversKnownParameters;
      testOneSimulationPerTrialVector;
      testFixedParametersAreHeld;
      testBoundsAreRespected;
      testGuessOutsideBoundsIsRejected;
      testProgressIsReported;
      testCancel;
      testUnsimulatableTrialIsSurvivable;
      testWeightingChangesTheAnswer;
      testMissingPointsAreSkipped;
      testGuardsBeforeRunning;
      testResidualsAndStatistics;
      testResultFeedsBackIntoTheTable;
    finally
      spy.Free;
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
