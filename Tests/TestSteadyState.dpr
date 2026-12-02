program TestSteadyState;

{ M6 smoke test: steady-state / dose-response fitting over a boundary-species
  sweep (FR-7, FR-14, spec Q3).

  The model is chosen so the steady state has a closed form:

      J1: $Xo -> S1;  Vm*Xo/(Km + Xo)      (saturating input)
      J2: S1  ->   ;  k2*S1                (first-order removal)

      at steady state   Vm*Xo/(Km + Xo) = k2*S1
      so                S1(Xo) = Vm*Xo / (k2*(Km + Xo))

  That matters: the sweep is checked against exact arithmetic *before* any fit
  is attempted, so a later failure to recover Vm and Km can be read as a
  problem with the optimizer path rather than with the sweep underneath it.
  Observations are computed from the formula too, never from the engine, so the
  test cannot agree with a wrong engine by construction.

  With k2 held fixed, Vm and Km are identifiable: the curve's plateau fixes
  Vm/k2 and its half-saturation point fixes Km. Freeing k2 as well makes only
  the ratio Vm/k2 determined, which the last case exercises deliberately. }

{$APPTYPE CONSOLE}

uses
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
    'J1: $Xo -> S1; Vm*Xo/(Km + Xo);' + sLineBreak +
    'J2: S1 -> ;    k2*S1;'           + sLineBreak +
    'Xo = 1; S1 = 0;'                 + sLineBreak +
    'Vm = 5; Km = 2; k2 = 0.7;';

  TrueVm = 5.0;
  TrueKm = 2.0;
  TrueK2 = 0.7;

var
  failures : integer = 0;
  section  : string = '';

  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;

  sweptId  : string;   { whatever the model calls its boundary species }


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


{ The closed form the whole suite is measured against. }
function analyticS1 (dose, vm, km, k2 : double) : double;
begin
  result := vm * dose / (k2 * (km + dose));
end;


{ A dose-response dataset over Xo whose observations come from the formula,
  not from the engine. }
procedure generateDoseData (pointCount : integer; firstDose, lastDose, noiseSD : double);
var
  ds      : TFitDataSet;
  lines   : TStringList;
  symbols : TStringList;
  errMsg  : string;
  fmt     : TFormatSettings;
  dose    : double;
  i       : integer;
begin
  fmt := TFormatSettings.Invariant;
  model.loadFromAntimony (ModelText);

  ds := activeSet;
  lines := TStringList.Create;
  try
    lines.Add ('Xo,S1');
    for i := 0 to pointCount - 1 do
        begin
        dose := firstDose + (lastDose - firstDose) * i / (pointCount - 1);
        lines.Add (Format ('%.10f,%.10f',
                   [dose, analyticS1 (dose, TrueVm, TrueKm, TrueK2) + gaussian (noiseSD)],
                   fmt));
        end;
    ds.loadFromText (lines.Text, 'dose response', errMsg);
  finally
    lines.Free;
  end;

  symbols := model.getTimeCourseSymbols;
  try
    ds.autoMapColumns (symbols);
  finally
    symbols.Free;
  end;

  ds.Kind        := dsSteadyState;
  ds.SweptSymbol := sweptId;

  params.Clear;
  params.syncFromModel (model);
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
      { Km <= -Xo puts a pole in the rate law and Vm < 0 is meaningless; a
        positive floor keeps the search in the physically sensible region
        rather than relying on it never wandering out. }
      p.LowerBound := 1e-6;
      end;
end;

// ---------------------------------------------------------------------------
// The model's own vocabulary
// ---------------------------------------------------------------------------

procedure testSymbolDiscovery;
var
  species : TStringList;
begin
  heading ('Boundary species discovery');

  species := model.getBoundarySpeciesSymbols;
  try
    check ('the model reports exactly one boundary species', species.Count = 1);
    if species.Count = 0 then
       exit;
    sweptId := species[0];
    WriteLn ('        swept symbol is "', sweptId, '"');
  finally
    species.Free;
  end;

  check ('it is recognised as a boundary species', model.isBoundarySpecies (sweptId));
  check ('"Xo" matches it whatever the bracketing', model.isBoundarySpecies ('Xo'));
  check ('S1 is not a boundary species', not model.isBoundarySpecies ('S1'));
  check ('the model knows S1 as a readable symbol', model.knowsSymbol ('S1'));
  check ('an invented symbol is not known', not model.knowsSymbol ('NoSuchThing'));
end;

// ---------------------------------------------------------------------------
// The sweep itself, against the closed form
// ---------------------------------------------------------------------------

procedure testSweepMatchesClosedForm;
var
  curve    : TModelCurve;
  expected : double;
  worst    : double;
  i        : integer;
begin
  heading ('The sweep reproduces the analytic steady state');
  generateDoseData (12, 0.25, 20.0, 0.0);

  curve := engine.evaluateAtObservations (activeSet);
  try
    check ('the sweep produced a curve', curve <> nil);
    if curve = nil then
       begin WriteLn ('        ', engine.LastError); exit; end;

    check ('one point per observed dose', curve.PointCount = activeSet.PointCount);
    check ('the mapped column carries values', curve.hasSeries (0));
    if not curve.hasSeries (0) then
       exit;

    worst := 0;
    for i := 0 to curve.PointCount - 1 do
        begin
        expected := analyticS1 (curve.X[i], TrueVm, TrueKm, TrueK2);
        worst    := Max (worst, Abs (curve.Y[0][i] - expected));
        end;

    WriteLn (Format ('        largest deviation from the closed form: %.3e', [worst]));
    check ('every dose matches the closed form', worst < 1e-6);

    { The doses must come back in the order they were asked for, or residuals
      would pair observations with the wrong model values. }
    check ('the first dose is the first observed dose',
           Abs (curve.X[0] - activeSet.Independent[0]) < 1e-12);
    check ('the last dose is the last observed dose',
           Abs (curve.X[curve.PointCount - 1] -
                activeSet.Independent[activeSet.PointCount - 1]) < 1e-12);
  finally
    curve.Free;
  end;
end;


procedure testSweepRestoresSweptSpecies;
var
  before, after : double;
  curve         : TModelCurve;
begin
  heading ('A sweep leaves the swept species where it found it');
  generateDoseData (8, 0.5, 10.0, 0.0);

  before := model.getSymbolValue (sweptId);
  curve  := engine.evaluateAtObservations (activeSet);
  try
    check ('the sweep ran', curve <> nil);
  finally
    curve.Free;
  end;

  after := model.getSymbolValue (sweptId);
  WriteLn (Format ('        %s was %g before and %g after', [sweptId, before, after]));
  check ('the dose was put back', Abs (after - before) < 1e-12);
end;


procedure testPreviewSpansTheDoseRange;
var
  curve : TModelCurve;
begin
  heading ('The preview curve spans the observed dose range');
  generateDoseData (6, 1.0, 15.0, 0.0);

  curve := engine.buildPreviewCurve (activeSet);
  try
    check ('the preview was built', curve <> nil);
    if curve = nil then
       begin WriteLn ('        ', engine.LastError); exit; end;

    check ('it is denser than the data', curve.PointCount > activeSet.PointCount);
    check ('it starts at the first dose', Abs (curve.X[0] - 1.0) < 1e-9);
    check ('it ends at the last dose',
           Abs (curve.X[curve.PointCount - 1] - 15.0) < 1e-9);

    { A time-course preview starts at zero; a dose sweep must not, or it would
      invent a dose the user never measured at. }
    check ('it does not silently start from zero', curve.X[0] > 0.5);
  finally
    curve.Free;
  end;
end;

// ---------------------------------------------------------------------------
// Fitting
// ---------------------------------------------------------------------------

procedure testMarquardtRecoversParameters;
var
  fit    : TFitResult;
  vm, km : TParameterEstimate;
begin
  heading ('LM recovers Vm and Km from clean dose-response data');
  generateDoseData (15, 0.25, 25.0, 0.0);
  selectForFitting (['Vm', 'Km'], [1.0, 8.0]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1e-10);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;

    WriteLn ('        ', fit.summary);
    check ('it converged', fit.Converged);

    vm := fit.findEstimate ('Vm');
    km := fit.findEstimate ('Km');
    check ('both were estimated', (vm <> nil) and (km <> nil));
    if (vm = nil) or (km = nil) then exit;

    WriteLn (Format ('        Vm %.6f (true %.1f), Km %.6f (true %.1f)',
             [vm.FittedValue, TrueVm, km.FittedValue, TrueKm]));
    check ('Vm recovered', Abs (vm.FittedValue - TrueVm) < 0.001);
    check ('Km recovered', Abs (km.FittedValue - TrueKm) < 0.001);
    check ('the residual sum of squares is negligible', fit.SumOfSquares < 1e-12);

    { Fixed parameters must not move. }
    check ('k2 was held fixed',
           Abs (model.getSymbolValue ('k2') - TrueK2) < 1e-12);
  finally
    fit.Free;
  end;
end;


procedure testStandardErrorsFromNoisyData;
var
  fit    : TFitResult;
  vm, km : TParameterEstimate;
begin
  heading ('LM reports usable standard errors on noisy dose-response data');
  RandSeed := 20260724;
  generateDoseData (30, 0.25, 25.0, 0.05);
  selectForFitting (['Vm', 'Km'], [3.0, 4.0]);

  fit := engine.runFit (okLevenbergMarquardt, 300, 1e-12);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;

    vm := fit.findEstimate ('Vm');
    km := fit.findEstimate ('Km');
    if (vm = nil) or (km = nil) then
       begin check ('both were estimated', false); exit; end;

    WriteLn (Format ('        Vm %.4f +/- %.4f, Km %.4f +/- %.4f',
             [vm.FittedValue, vm.StandardError, km.FittedValue, km.StandardError]));

    check ('Vm has a standard error', vm.HasStandardError);
    check ('Km has a standard error', km.HasStandardError);
    check ('the errors are positive and finite',
           (vm.StandardError > 0) and (km.StandardError > 0) and
           not IsNan (vm.StandardError) and not IsInfinite (vm.StandardError) and
           not IsNan (km.StandardError) and not IsInfinite (km.StandardError));

    { The point of an error bar: it should cover the truth. Three sigma is
      loose enough not to fail on an unlucky noise draw. }
    check ('Vm is within three sigma of the truth',
           Abs (vm.FittedValue - TrueVm) < 3 * vm.StandardError);
    check ('Km is within three sigma of the truth',
           Abs (km.FittedValue - TrueKm) < 3 * km.StandardError);
  finally
    fit.Free;
  end;
end;


procedure testNelderMeadAgrees;
var
  fit    : TFitResult;
  vm, km : TParameterEstimate;
begin
  heading ('Nelder-Mead fits the same data, without error estimates');
  generateDoseData (15, 0.25, 25.0, 0.0);
  selectForFitting (['Vm', 'Km'], [1.0, 8.0]);

  fit := engine.runFit (okNelderMead, 2000, 1e-12);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;

    WriteLn ('        ', fit.summary);
    check ('it names Nelder-Mead', fit.OptimizerName = 'Nelder-Mead');

    vm := fit.findEstimate ('Vm');
    km := fit.findEstimate ('Km');
    if (vm = nil) or (km = nil) then
       begin check ('both were estimated', false); exit; end;

    WriteLn (Format ('        Vm %.6f, Km %.6f', [vm.FittedValue, km.FittedValue]));
    { Looser than LM: a simplex stops when the simplex is small, not when the
      gradient vanishes. }
    check ('Vm recovered', Abs (vm.FittedValue - TrueVm) < 0.01);
    check ('Km recovered', Abs (km.FittedValue - TrueKm) < 0.01);

    { Spec Q2: covariance errors are a Levenberg-Marquardt product only. }
    check ('no standard error is claimed for Vm', not vm.HasStandardError);
    check ('no standard error is claimed for Km', not km.HasStandardError);
  finally
    fit.Free;
  end;
end;


{ Vm and k2 enter the steady state only as Vm/k2, so fitting both leaves the
  pair undetermined even though the curve is fitted perfectly. The fit must
  still land on the right ratio rather than failing or wandering off. }
procedure testNonIdentifiablePairStillFitsTheData;
var
  fit    : TFitResult;
  vm, k2 : TParameterEstimate;
  ratio  : double;
begin
  heading ('A non-identifiable pair still reproduces the data');
  generateDoseData (15, 0.25, 25.0, 0.0);
  selectForFitting (['Vm', 'k2'], [4.0, 0.5]);

  fit := engine.runFit (okLevenbergMarquardt, 300, 1e-12);
  try
    check ('the fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin WriteLn ('        ', fit.StatusMessage); exit; end;

    vm := fit.findEstimate ('Vm');
    k2 := fit.findEstimate ('k2');
    if (vm = nil) or (k2 = nil) then
       begin check ('both were estimated', false); exit; end;

    ratio := vm.FittedValue / k2.FittedValue;
    WriteLn (Format ('        Vm %.4f, k2 %.4f, ratio %.6f (true %.6f)',
             [vm.FittedValue, k2.FittedValue, ratio, TrueVm / TrueK2]));

    check ('the determined combination Vm/k2 is recovered',
           Abs (ratio - TrueVm / TrueK2) < 0.01);
    check ('the data is still fitted', fit.SumOfSquares < 1e-10);
  finally
    fit.Free;
  end;
end;

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

procedure testValidation;
var
  errMsg : string;
  saved  : string;
  curve  : TModelCurve;
begin
  heading ('Dose-response validation');
  generateDoseData (10, 0.5, 12.0, 0.0);
  selectForFitting (['Vm', 'Km'], [1.0, 8.0]);

  check ('a properly configured dose-response set is ready to fit',
         engine.readyToFit (okLevenbergMarquardt, errMsg));
  if not engine.readyToFit (okLevenbergMarquardt, errMsg) then
     WriteLn ('        ', errMsg);

  saved := activeSet.SweptSymbol;

  { No swept species chosen. }
  activeSet.SweptSymbol := '';
  check ('a set with no swept species is refused',
         not engine.readyToFit (okLevenbergMarquardt, errMsg));
  WriteLn ('        ', errMsg);
  check ('the message names the swept species',
         Pos ('boundary species', LowerCase (errMsg)) > 0);

  check ('and the preview is refused for the same reason',
         engine.buildPreviewCurve (activeSet) = nil);

  { A floating species is not a legal sweep in v1 (spec Q3). }
  activeSet.SweptSymbol := 'S1';
  check ('sweeping a floating species is refused',
         not engine.readyToFit (okLevenbergMarquardt, errMsg));
  WriteLn ('        ', errMsg);

  { A symbol the model has never heard of. }
  activeSet.SweptSymbol := 'NoSuchSpecies';
  check ('sweeping an unknown symbol is refused',
         not engine.readyToFit (okLevenbergMarquardt, errMsg));

  curve := engine.buildPreviewCurve (activeSet);
  try
    check ('and no curve is produced for it', curve = nil);
  finally
    curve.Free;
  end;

  activeSet.SweptSymbol := saved;
  check ('putting the swept species back restores readiness',
         engine.readyToFit (okLevenbergMarquardt, errMsg));
end;


{ The two ways of reaching a steady state must agree. Integration is ~600x
  faster than the Newton solver (roadrunner's steadyState carries a large fixed
  cost per call), so it is the default - but only if it lands on the same
  answer, which is what this checks. }
procedure testSteadyStateMethods;
var
  viaIntegration, viaSolver : TModelCurve;
  options : TSteadyStateOptions;
  errMsg  : string;
  worst   : double;
  i       : integer;
  ticks   : TStopwatch;
  msInt, msSolve : double;
begin
  heading ('Steady-state methods agree');
  generateDoseData (10, 0.25, 20.0, 0.0);

  check ('integration is the default', activeSet.SteadyState.Method = ssmIntegrate);
  WriteLn (Format ('        default: step %g over %d point(s), tolerance %g',
           [activeSet.SteadyState.StepEnd, activeSet.SteadyState.StepPoints,
            activeSet.SteadyState.Tolerance]));

  ticks := TStopwatch.StartNew;
  viaIntegration := engine.evaluateAtObservations (activeSet);
  msInt := ticks.Elapsed.TotalMilliseconds;

  options := activeSet.SteadyState;
  options.Method := ssmSolver;
  activeSet.SteadyState := options;

  ticks := TStopwatch.StartNew;
  viaSolver := engine.evaluateAtObservations (activeSet);
  msSolve := ticks.Elapsed.TotalMilliseconds;

  try
    check ('both methods produced a curve',
           (viaIntegration <> nil) and (viaSolver <> nil));
    if (viaIntegration = nil) or (viaSolver = nil) then
       begin WriteLn ('        ', engine.LastError); exit; end;

    WriteLn (Format ('        integrate %.1f ms, solver %.1f ms for %d doses (%.0fx)',
             [msInt, msSolve, activeSet.PointCount, msSolve / Max (msInt, 0.001)]));

    worst := 0;
    for i := 0 to viaIntegration.PointCount - 1 do
        worst := Max (worst, Abs (viaIntegration.Y[0][i] - viaSolver.Y[0][i]));
    WriteLn (Format ('        largest difference between methods: %.3e', [worst]));
    check ('the two methods agree', worst < 1e-6);

    { Agreeing with each other is not enough - both must be the true steady
      state. This is what would catch integration stopping short. }
    worst := 0;
    for i := 0 to viaIntegration.PointCount - 1 do
        worst := Max (worst, Abs (viaIntegration.Y[0][i] -
                                  analyticS1 (viaIntegration.X[i], TrueVm, TrueKm, TrueK2)));
    WriteLn (Format ('        integration vs closed form: %.3e', [worst]));
    check ('integration matches the closed form', worst < 1e-6);

    worst := 0;
    for i := 0 to viaSolver.PointCount - 1 do
        worst := Max (worst, Abs (viaSolver.Y[0][i] -
                                  analyticS1 (viaSolver.X[i], TrueVm, TrueKm, TrueK2)));
    check ('the solver matches the closed form', worst < 1e-6);
  finally
    viaIntegration.Free;
    viaSolver.Free;
  end;

  activeSet.SteadyState := TSteadyStateOptions.Default;
end;


{ Presimulation and the step/tolerance settings must be validated, not silently
  ignored. }
procedure testSteadyStateOptions;
var
  options : TSteadyStateOptions;
  errMsg  : string;
begin
  heading ('Steady-state options');
  generateDoseData (10, 0.25, 20.0, 0.0);

  { These go through readyToFit, which stops at "tick a parameter" unless
    something is selected - the refusals would otherwise pass for the wrong
    reason. }
  selectForFitting (['Vm', 'Km'], [1.0, 8.0]);

  options := TSteadyStateOptions.Default;

  { Settings that cannot be simulated must be reported, not silently ignored. }
  options.StepEnd := 0;
  activeSet.SteadyState := options;
  check ('a zero step is refused', not engine.readyToFit (okLevenbergMarquardt, errMsg));
  check ('and the message names the step',
         Pos ('step', LowerCase (errMsg)) > 0);
  WriteLn ('        ', errMsg);

  options := TSteadyStateOptions.Default;
  options.StepPoints := 1;
  activeSet.SteadyState := options;
  check ('a single step point is refused',
         not engine.readyToFit (okLevenbergMarquardt, errMsg));
  WriteLn ('        ', errMsg);

  { The preview must refuse for the same reason, not crash on the bad grid. }
  check ('and the preview refuses it too', engine.buildPreviewCurve (activeSet) = nil);

  options := TSteadyStateOptions.Default;
  options.Tolerance := 0;
  activeSet.SteadyState := options;
  check ('a zero tolerance is refused', not engine.readyToFit (okLevenbergMarquardt, errMsg));
  WriteLn ('        ', errMsg);

  { A model that cannot settle must say so rather than return a wrong answer.
    One step of 1e-9 time units cannot reach steady state from S1 = 0. }
  options := TSteadyStateOptions.Default;
  options.StepEnd  := 1E-9;
  options.MaxSteps := 2;
  activeSet.SteadyState := options;
  check ('a sweep that cannot settle is refused',
         engine.buildPreviewCurve (activeSet) = nil);
  WriteLn ('        ', engine.LastError);
  { It must not send the user to the Newton solver: on an oscillating model
    that converges onto the unstable centre of the oscillation, which noise
    makes unrealisable and no experiment samples. }
  check ('the message explains what did not settle',
         Pos ('did not settle', LowerCase (engine.LastError)) > 0);
  check ('and does not recommend the Newton solver',
         Pos ('solver', LowerCase (engine.LastError)) = 0);

  activeSet.SteadyState := TSteadyStateOptions.Default;
  check ('restoring the defaults restores readiness',
         engine.readyToFit (okLevenbergMarquardt, errMsg));
end;


{ The dose-response path must not need simulateTimes - it never integrates.
  This is the guard that used to reject every steady-state fit outright. }
procedure testDoesNotDependOnSimulateTimes;
var
  errMsg : string;
begin
  heading ('The dose-response path is independent of simulateTimes');
  generateDoseData (10, 0.5, 12.0, 0.0);
  selectForFitting (['Vm', 'Km'], [1.0, 8.0]);

  WriteLn ('        simulateTimes is ',
           BoolToStr (uSimulateTimes.simulateTimesAvailable, True), ' in this build');

  check ('a dose-response fit is allowed regardless',
         engine.readyToFit (okLevenbergMarquardt, errMsg));
  if not engine.readyToFit (okLevenbergMarquardt, errMsg) then
     WriteLn ('        ', errMsg);
end;

// ---------------------------------------------------------------------------

var
  errMsg : string;

begin
  try
    WriteLn ('M6 - steady state / dose response');
    WriteLn ('---------------------------------');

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

      testSymbolDiscovery;
      if sweptId = '' then
         begin
         WriteLn ('  FAIL  no boundary species to sweep; the rest cannot run.');
         Halt (1);
         end;

      testSweepMatchesClosedForm;
      testSweepRestoresSweptSpecies;
      testPreviewSpansTheDoseRange;
      testMarquardtRecoversParameters;
      testStandardErrorsFromNoisyData;
      testNelderMeadAgrees;
      testNonIdentifiablePairStillFitsTheData;
      testSteadyStateMethods;
      testSteadyStateOptions;
      testValidation;
      testDoesNotDependOnSimulateTimes;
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
