program TestMarquardt;

{ M5 smoke test: Levenberg-Marquardt and its covariance standard errors,
  plus the small linear-algebra unit it stands on.

  The headline checks are (a) LM recovers known parameters, and (b) the
  standard errors are real - positive, finite, scaling with the noise, and
  wide enough to cover the truth. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uModelManager in '..\uModelManager.pas',
  uFitParameter in '..\uFitParameter.pas',
  uFitDataSet in '..\uFitDataSet.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
  uFitResult in '..\uFitResult.pas',
  uLinearAlgebra in '..\Optimizers\uLinearAlgebra.pas',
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


function gaussian (sd : double) : double;
begin
  result := Sqrt (-2 * Ln (Random)) * Cos (2 * Pi * Random) * sd;
end;


{ Data from the model at the true parameters, with optional Gaussian noise. }
procedure generateData (pointCount : integer; timeEnd, noiseSD : double);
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
  model.loadFromAntimony (ModelText);

  ds := activeSet;
  lines := TStringList.Create;
  try
    lines.Add ('time,S1,S2');
    for i := 0 to pointCount - 1 do
        lines.Add (Format ('%.6f,0,0', [timeEnd * i / (pointCount - 1)], fmt));
    ds.loadFromText (lines.Text, 'gen', errMsg);
  finally
    lines.Free;
  end;

  symbols := model.getTimeCourseSymbols;
  try
    ds.autoMapColumns (symbols);
  finally
    symbols.Free;
  end;

  params.Clear;
  params.syncFromModel (model);
  curve := engine.evaluateAtObservations (ds);
  try
    for i := 0 to ds.PointCount - 1 do
        begin
        ds.setObservation (0, i, curve.Y[0][i] + gaussian (noiseSD));
        ds.setObservation (1, i, curve.Y[1][i] + gaussian (noiseSD));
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
      if p = nil then continue;
      p.Fit := true;
      p.InitialGuess := guesses[i];
      end;
end;

// ---------------------------------------------------------------------------
// Linear algebra
// ---------------------------------------------------------------------------

procedure testLinearAlgebra;
var
  a    : TMatrix2;
  b, x : TArray<double>;
  inv  : TMatrix2;
  ok   : boolean;
  identity : double;
begin
  heading ('Linear algebra');

  { A well-known 3x3 solve. }
  a := TMatrix2.Create (
         TArray<double>.Create (2, 1, -1),
         TArray<double>.Create (-3, -1, 2),
         TArray<double>.Create (-2, 1, 2));
  b := TArray<double>.Create (8, -11, -3);
  ok := solveLinearSystem (a, b, x);
  check ('solve succeeds', ok);
  if ok then
     begin
     check ('x0 = 2',  Abs (x[0] - 2) < 1e-9);
     check ('x1 = 3',  Abs (x[1] - 3) < 1e-9);
     check ('x2 = -1', Abs (x[2] + 1) < 1e-9);
     end;

  { Inverse: A * inv(A) = I. }
  ok := invertMatrix (a, inv);
  check ('invert succeeds', ok);
  if ok then
     begin
     identity := a[0][0]*inv[0][0] + a[0][1]*inv[1][0] + a[0][2]*inv[2][0];
     check ('diagonal of A*inv is 1', Abs (identity - 1) < 1e-9);
     identity := a[0][0]*inv[0][1] + a[0][1]*inv[1][1] + a[0][2]*inv[2][1];
     check ('off-diagonal of A*inv is 0', Abs (identity) < 1e-9);
     end;

  { A singular matrix must be reported, not silently inverted. }
  a := TMatrix2.Create (
         TArray<double>.Create (1, 2),
         TArray<double>.Create (2, 4));
  check ('singular solve refused', not solveLinearSystem (a, TArray<double>.Create (1, 2), x));
  check ('singular invert refused', not invertMatrix (a, inv));
end;

// ---------------------------------------------------------------------------
// Levenberg-Marquardt
// ---------------------------------------------------------------------------

procedure testRecoversFromCleanData;
var
  fit : TFitResult;
  k1, k2, k3 : TParameterEstimate;
begin
  heading ('LM recovers known parameters from clean data');
  generateData (25, 12.0, 0.0);
  selectForFitting (['k1', 'k2', 'k3'], [1.0, 0.2, 0.9]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;

    WriteLn ('        ', fit.summary);
    check ('it converged', fit.Converged);
    check ('it names Levenberg-Marquardt', fit.OptimizerName = 'Levenberg-Marquardt');

    k1 := fit.findEstimate ('k1');
    k2 := fit.findEstimate ('k2');
    k3 := fit.findEstimate ('k3');
    check ('all three estimated', (k1 <> nil) and (k2 <> nil) and (k3 <> nil));
    if (k1 = nil) or (k2 = nil) or (k3 = nil) then exit;

    WriteLn (Format ('        k1 %.6f, k2 %.6f, k3 %.6f',
             [k1.FittedValue, k2.FittedValue, k3.FittedValue]));
    check ('k1 recovered', Abs (k1.FittedValue - TrueK1) < 0.001);
    check ('k2 recovered', Abs (k2.FittedValue - TrueK2) < 0.001);
    check ('k3 recovered', Abs (k3.FittedValue - TrueK3) < 0.001);

    { LM is derivative-based, so clean data should converge in far fewer
      iterations than the simplex. }
    check ('converged quickly', fit.Iterations < 40);
  finally
    fit.Free;
  end;
end;


procedure testStandardErrors;
var
  fit : TFitResult;
  i   : integer;
  k1  : TParameterEstimate;
  allPositive : boolean;
begin
  heading ('LM reports covariance standard errors (spec Q2)');
  RandSeed := 1234;
  generateData (30, 12.0, 0.2);
  selectForFitting (['k1', 'k2', 'k3'], [0.5, 0.5, 0.35]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;
    WriteLn ('        ', fit.summary);

    allPositive := true;
    for i := 0 to fit.EstimateCount - 1 do
        begin
        WriteLn (Format ('        %s = %.5f +/- %.5f',
                 [fit[i].Id, fit[i].FittedValue, fit[i].StandardError]));
        check (fit[i].Id + ' has a standard error', fit[i].HasStandardError);
        if not (fit[i].StandardError > 0) or IsNan (fit[i].StandardError) or
           IsInfinite (fit[i].StandardError) then
           allPositive := false;
        end;
    check ('every standard error is positive and finite', allPositive);

    { With noise this size the truth should sit within a few sigma. }
    k1 := fit.findEstimate ('k1');
    check ('the true k1 lies within 4 sigma of the estimate',
           Abs (k1.FittedValue - TrueK1) < 4 * k1.StandardError);
  finally
    fit.Free;
  end;
end;


procedure testCorrelationMatrix;
var
  fit    : TFitResult;
  n, i, j : integer;
  worst  : double;
  inRange : boolean;
begin
  heading ('LM reports a parameter correlation matrix (FR-18b)');
  RandSeed := 4242;
  generateData (30, 12.0, 0.2);
  selectForFitting (['k1', 'k2', 'k3'], [0.5, 0.5, 0.35]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;

    check ('a correlation matrix is available', fit.HasCorrelation);
    if not fit.HasCorrelation then
       exit;

    n := fit.EstimateCount;
    check ('it is square and matches the parameter count',
           (Length (fit.Correlation) = n) and (Length (fit.Correlation[0]) = n));

    WriteLn ('        correlation matrix:');
    for i := 0 to n - 1 do
        begin
        Write ('        ');
        for j := 0 to n - 1 do
            Write (Format ('%8.4f', [fit.Correlation[i][j]]));
        WriteLn;
        end;

    { Diagonal is exactly 1. }
    worst := 0;
    for i := 0 to n - 1 do
        worst := Max (worst, Abs (fit.Correlation[i][i] - 1.0));
    check ('the diagonal is unity', worst < 1e-12);

    { Symmetric, and every entry within [-1, 1]. }
    worst   := 0;
    inRange := true;
    for i := 0 to n - 1 do
        for j := 0 to n - 1 do
            begin
            worst := Max (worst, Abs (fit.Correlation[i][j] - fit.Correlation[j][i]));
            if (fit.Correlation[i][j] < -1.0000001) or (fit.Correlation[i][j] > 1.0000001) then
               inRange := false;
            end;
    check ('it is symmetric', worst < 1e-9);
    check ('every entry lies in [-1, 1]', inRange);
  finally
    fit.Free;
  end;
end;


procedure testNelderMeadHasNoCorrelation;
var
  fit : TFitResult;
begin
  heading ('Nelder-Mead reports no correlation matrix (spec Q2)');
  RandSeed := 4242;
  generateData (25, 12.0, 0.1);
  selectForFitting (['k1', 'k2'], [0.5, 0.5]);

  fit := engine.runFit (okNelderMead, 1000, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    check ('no correlation matrix is claimed', not fit.HasCorrelation);
  finally
    fit.Free;
  end;
end;


procedure testErrorsGrowWithNoise;
var
  fit      : TFitResult;
  lowError : double;
  hiError  : double;
begin
  heading ('Standard errors grow with the noise level');

  RandSeed := 777;
  generateData (30, 12.0, 0.1);
  selectForFitting (['k1'], [0.5]);
  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    lowError := fit.findEstimate ('k1').StandardError;
  finally
    fit.Free;
  end;

  RandSeed := 777;
  generateData (30, 12.0, 0.5);
  selectForFitting (['k1'], [0.5]);
  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    hiError := fit.findEstimate ('k1').StandardError;
  finally
    fit.Free;
  end;

  WriteLn (Format ('        sigma(k1): noise 0.1 -> %.5f,  noise 0.5 -> %.5f',
           [lowError, hiError]));
  check ('more noise gives a larger standard error', hiError > lowError);
end;


procedure testNelderMeadHasNoErrors;
var
  fit : TFitResult;
  i   : integer;
  none : boolean;
begin
  heading ('Nelder-Mead reports no standard errors (spec Q2)');
  generateData (25, 12.0, 0.2);
  selectForFitting (['k1', 'k2'], [0.5, 0.5]);

  fit := engine.runFit (okNelderMead, 1000, 1e-9);
  try
    check ('the fit ran', fit.Succeeded);
    none := true;
    for i := 0 to fit.EstimateCount - 1 do
        if fit[i].HasStandardError then
           none := false;
    check ('no estimate carries a standard error', none);
  finally
    fit.Free;
  end;
end;


procedure testAgreesWithNelderMead;
var
  lmFit, nmFit : TFitResult;
  lm, nm : double;
begin
  heading ('LM and Nelder-Mead reach the same optimum');
  RandSeed := 42;
  generateData (30, 12.0, 0.15);

  selectForFitting (['k1', 'k2', 'k3'], [0.6, 0.4, 0.5]);
  lmFit := engine.runFit (okLevenbergMarquardt, 200, 1e-11);
  selectForFitting (['k1', 'k2', 'k3'], [0.6, 0.4, 0.5]);
  nmFit := engine.runFit (okNelderMead, 5000, 1e-12);
  try
    check ('both succeeded', lmFit.Succeeded and nmFit.Succeeded);
    lm := lmFit.findEstimate ('k1').FittedValue;
    nm := nmFit.findEstimate ('k1').FittedValue;
    WriteLn (Format ('        k1:  LM %.6f,  NM %.6f', [lm, nm]));
    check ('k1 agrees to 3 significant figures', Abs (lm - nm) < 1e-3);
    check ('SSR agrees', Abs (lmFit.SumOfSquares - nmFit.SumOfSquares) <
                         0.01 * (nmFit.SumOfSquares + 1e-12));
  finally
    lmFit.Free;
    nmFit.Free;
  end;
end;


procedure testBoundsRespected;
var
  fit : TFitResult;
  k1  : TParameterEstimate;
begin
  heading ('LM respects bounds (FR-10)');
  generateData (25, 12.0, 0.0);
  selectForFitting (['k1'], [0.9]);
  params.find ('k1').LowerBound := 0.6;   { true value 0.4 is boxed out }
  params.find ('k1').UpperBound := 1.5;

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    k1 := fit.findEstimate ('k1');
    if k1 = nil then exit;
    WriteLn (Format ('        k1 settled at %.6f (bounds 0.6 .. 1.5)', [k1.FittedValue]));
    check ('stayed within bounds',
           (k1.FittedValue >= 0.6 - 1e-9) and (k1.FittedValue <= 1.5 + 1e-9));
    check ('pressed against the lower bound', Abs (k1.FittedValue - 0.6) < 1e-2);
  finally
    params.find ('k1').LowerBound := NoLowerBound;
    params.find ('k1').UpperBound := NoUpperBound;
    fit.Free;
  end;
end;


procedure testSingleParameter;
var
  fit : TFitResult;
  k2  : TParameterEstimate;
begin
  heading ('LM with a single fitted parameter');
  generateData (25, 12.0, 0.0);
  selectForFitting (['k2'], [1.2]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    k2 := fit.findEstimate ('k2');
    check ('k2 recovered', (k2 <> nil) and (Abs (k2.FittedValue - TrueK2) < 0.001));
    check ('a standard error is reported', (k2 <> nil) and k2.HasStandardError);
    if k2 <> nil then
       WriteLn (Format ('        k2 = %.6f +/- %.6f', [k2.FittedValue, k2.StandardError]));
  finally
    fit.Free;
  end;
end;


var
  errMsg : string;
begin
  try
    WriteLn ('M5 - Levenberg-Marquardt');
    WriteLn ('------------------------');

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

      testLinearAlgebra;
      testRecoversFromCleanData;
      testStandardErrors;
      testCorrelationMatrix;
      testNelderMeadHasNoCorrelation;
      testErrorsGrowWithNoise;
      testNelderMeadHasNoErrors;
      testAgreesWithNelderMead;
      testBoundsRespected;
      testSingleParameter;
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
