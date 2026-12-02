program TestLogScaleFit;

{ Spec S14: fitting with parameters searched in log10 space, through the real
  engine and a real model.

  TestParameterScale covers the parameter class and OptimizerBench measures what
  the transform is worth. What is checked here is the thing neither of those can
  see: that the engine converts between the two spaces in every direction, so
  what the user reads is in model units even though the optimizer never worked
  in them.

  The four things that could go wrong, and are checked:
    - a fitted value comes back as log10 of itself,
    - a standard error stays in log10 units while the table calls it model units,
    - the bounds handed to the optimizer are not the ones the user set,
    - an all-linear fit stops matching what it produced before any of this. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uModelManager in '..\uModelManager.pas',
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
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

  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;


procedure heading (const text : string);
begin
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


{ Data straight from the model at its true parameters. Noise-free by default,
  so any discrepancy in what comes back is the transform's doing and nothing
  else; the standard-error test asks for noise, because an error bar computed
  from perfect data is ~1e-15 and cannot tell a correct conversion from a
  wrong one. }
procedure generateData (pointCount : integer; timeEnd : double; noiseSD : double = 0.0);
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


{ Select ids for fitting with the given guesses, bounds and scale. Bounds are
  set before the scale so the automatic rule has run by the time it is pinned. }
procedure setup (const ids : array of string; const guesses : array of double;
                 lo, hi : double; scale : TParameterScale);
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
      p.Fit          := true;
      p.InitialGuess := guesses[i];
      p.LowerBound   := lo;
      p.UpperBound   := hi;
      p.Scale           := scale;
      p.ScaleOverridden := true;
      end;
end;


// ---------------------------------------------------------------------------

procedure testAutoRuleReachesTheEngine;
var
  p : TFitParameter;
begin
  heading ('Bounds spanning 100x select log10 without being asked');
  generateData (25, 12.0);

  p := params.find ('k1');
  p.Fit        := true;
  p.LowerBound := 0.01;
  p.UpperBound := 10.0;      { 1000x }
  check ('the rule chose log10', p.Scale = psLog10);
  check ('and it is usable',     p.effectiveScale = psLog10);

  p.UpperBound := 0.05;      { now only 5x }
  check ('a narrow range reverts to linear', p.Scale = psLinear);
end;


procedure testRecoversInModelUnits;
var
  fit : TFitResult;
  k1, k2, k3 : TParameterEstimate;
begin
  heading ('A log10 fit returns model units, not logarithms');
  generateData (25, 12.0);
  setup (['k1', 'k2', 'k3'], [1.0, 0.2, 0.9], 0.001, 10.0, psLog10);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;

    WriteLn ('        ', fit.summary);

    k1 := fit.findEstimate ('k1');
    k2 := fit.findEstimate ('k2');
    k3 := fit.findEstimate ('k3');
    check ('all three estimated', (k1 <> nil) and (k2 <> nil) and (k3 <> nil));
    if (k1 = nil) or (k2 = nil) or (k3 = nil) then exit;

    WriteLn (Format ('        k1=%.6f  k2=%.6f  k3=%.6f',
                     [k1.FittedValue, k2.FittedValue, k3.FittedValue]));

    { The decisive check. log10(0.4) is -0.398, so a missing conversion shows
      up immediately as a negative number rather than as a small error. }
    check ('k1 recovered in model units', Abs (k1.FittedValue - TrueK1) < 1e-4);
    check ('k2 recovered in model units', Abs (k2.FittedValue - TrueK2) < 1e-4);
    check ('k3 recovered in model units', Abs (k3.FittedValue - TrueK3) < 1e-4);
    check ('every value is positive', (k1.FittedValue > 0) and
                                      (k2.FittedValue > 0) and (k3.FittedValue > 0));

    { And the model itself must be left holding the solution in model units,
      since the plot redraws from it. }
    check ('the model holds the fitted k1',
           Abs (model.getParameterValue (model.indexOfParameter ('k1')) - TrueK1) < 1e-4);
  finally
    fit.Free;
  end;
end;


{ Compares the log10 and linear fits for one parameter, and - the point of the
  exercise - checks the reported error is far closer to the linear answer than
  the UNCONVERTED log10 figure would have been. Reconstructing the raw figure
  as converted/(value*ln 10) makes the test state exactly what it is ruling
  out, instead of relying on a tolerance that happens to be tight enough. }
procedure compareErrors (const id : string; logFit, linFit : TFitResult);
var
  a, b     : TParameterEstimate;
  raw      : double;
  factor   : double;
begin
  a := logFit.findEstimate (id);
  b := linFit.findEstimate (id);
  if (a = nil) or (b = nil) then
     begin check (id + ' estimated in both fits', false); exit; end;

  factor := Abs (a.FittedValue) * Ln (10);
  raw    := a.StandardError / factor;      { what would have been reported unconverted }

  WriteLn (Format ('        %-3s log10 %.6f +/- %.4g   linear %.6f +/- %.4g   ' +
                   '(unconverted would be %.4g, factor %.3f)',
                   [id, a.FittedValue, a.StandardError,
                    b.FittedValue, b.StandardError, raw, factor]));

  check (id + ': both fits agree on the value',
         Abs (a.FittedValue - b.FittedValue) < 1e-3 * Max (Abs (b.FittedValue), 1e-9));
  check (id + ': an error is reported', a.HasStandardError and (a.StandardError > 0));
  check (id + ': the error is a real number',
         not IsNan (a.StandardError) and not IsInfinite (a.StandardError));
  check (id + ': the error matches the linear fit',
         Abs (a.StandardError - b.StandardError) <= 0.05 * b.StandardError);
  check (id + ': and is much closer to it than the unconverted figure',
         Abs (a.StandardError - b.StandardError) < Abs (raw - b.StandardError));
end;


procedure testStandardErrorsAreInModelUnits;
var
  logFit, linFit : TFitResult;
begin
  heading ('Standard errors convert back by the delta method');

  { Noise, so the error bars are real quantities rather than 1e-15 rounding
    dust that any conversion would satisfy. The same seed for both runs, so the
    two fits see identical data and the only difference is the search space.

    k2 and k3 are checked as well as k1 deliberately: the conversion factor is
    value*ln(10), which for k1 = 0.4 is 0.92 - so close to 1 that a missing
    conversion would barely show. At k2 = 0.6 the factor is 1.38 and at
    k3 = 0.3 it is 0.69, where it plainly does show. }
  RandSeed := 20260726;
  generateData (25, 12.0, 0.02);
  setup (['k1', 'k2', 'k3'], [1.0, 0.2, 0.9], 0.001, 10.0, psLog10);
  logFit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    RandSeed := 20260726;
    generateData (25, 12.0, 0.02);
    setup (['k1', 'k2', 'k3'], [1.0, 0.2, 0.9], 0.001, 10.0, psLinear);
    linFit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
    try
      check ('both fits succeeded', logFit.Succeeded and linFit.Succeeded);
      if not (logFit.Succeeded and linFit.Succeeded) then exit;

      compareErrors ('k1', logFit, linFit);
      compareErrors ('k2', logFit, linFit);
      compareErrors ('k3', logFit, linFit);
    finally
      linFit.Free;
    end;
  finally
    logFit.Free;
  end;
end;


procedure testBoundsStillHold;
var
  fit : TFitResult;
  k1  : TParameterEstimate;
begin
  heading ('Bounds are respected in the space the user set them');

  { An upper bound below the true value, so the fit must stop against it. If
    the bounds were transformed wrongly the fitted value would sail past. }
  generateData (25, 12.0);
  setup (['k1'], [0.05], 0.001, 0.2, psLog10);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit ran', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;

    k1 := fit.findEstimate ('k1');
    if k1 = nil then begin check ('k1 estimated', false); exit; end;

    WriteLn (Format ('        k1=%.6f (bounded to 0.001 .. 0.2, truth %.1f)',
                     [k1.FittedValue, TrueK1]));
    check ('k1 stayed at or below its upper bound', k1.FittedValue <= 0.2 + 1e-9);
    check ('k1 stayed at or above its lower bound', k1.FittedValue >= 0.001 - 1e-9);
  finally
    fit.Free;
  end;
end;


procedure testGuessOutsideBoundsReportsModelUnits;
var
  fit : TFitResult;
begin
  heading ('A rejected guess is reported in model units');

  generateData (25, 12.0);
  setup (['k1'], [50.0], 0.001, 10.0, psLog10);   { guess above the upper bound }

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit was refused', not fit.Succeeded);
    WriteLn ('        ', fit.StatusMessage);
    { The message must quote 50, not log10(50) = 1.699. }
    check ('the message quotes the value the user typed',
           Pos ('50', fit.StatusMessage) > 0);
  finally
    fit.Free;
  end;
end;


procedure testAllLinearIsUnchanged;
var
  fit : TFitResult;
  k1  : TParameterEstimate;
begin
  heading ('An all-linear fit is untouched by any of this');

  generateData (25, 12.0);
  setup (['k1', 'k2', 'k3'], [1.0, 0.2, 0.9], 0.001, 10.0, psLinear);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then exit;

    k1 := fit.findEstimate ('k1');
    check ('k1 recovered', (k1 <> nil) and (Abs (k1.FittedValue - TrueK1) < 1e-4));
    check ('and it still reports a standard error',
           (k1 <> nil) and k1.HasStandardError and (k1.StandardError > 0));
  finally
    fit.Free;
  end;
end;


var
  errMsg : string;
begin
  try
    WriteLn ('=== TestLogScaleFit (spec S14) ===');
    WriteLn;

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

      testAutoRuleReachesTheEngine;         WriteLn;
      testRecoversInModelUnits;             WriteLn;
      testStandardErrorsAreInModelUnits;    WriteLn;
      testBoundsStillHold;                  WriteLn;
      testGuessOutsideBoundsReportsModelUnits; WriteLn;
      testAllLinearIsUnchanged;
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
       WriteLn (Format ('%d CHECK(S) FAILED.', [failures]));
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
