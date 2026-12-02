program TestProject;

{ M7 smoke test: save/load a fitting project (uFitProject, FR-20..FR-22).

  The headline check is a full round-trip - build a project with every awkward
  case (Infinity bounds, a NaN missing point, both dataset kinds, non-default
  steady-state options), save it, load it into fresh objects, and confirm every
  field survives byte-for-byte. Numbers are compared exactly, not within a
  tolerance: a restored project must re-run identically, so the persistence has
  to be lossless. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.IOUtils,
  System.Zip,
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
  uBootstrap in '..\Optimizers\uBootstrap.pas',
  uFitProject in '..\uFitProject.pas',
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

var
  failures : integer = 0;
  section  : string = '';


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


{ Exact equality, but NaN = NaN so a missing point round-trips cleanly. }
function sameValue (a, b : double) : boolean;
begin
  result := (IsNan (a) and IsNan (b)) or (a = b);
end;


{ A dataset list carrying one time-course and one dose-response set, exercising
  a NaN point, imported errors, both weightings and non-default steady-state
  options. }
function buildDataSets : TFitDataSetList;
var
  tc, ss  : TFitDataSet;
  options : TSteadyStateOptions;
begin
  result := TFitDataSetList.Create;

  tc := TFitDataSet.Create;
  tc.Name      := 'time course';
  tc.Kind      := dsTimeCourse;
  tc.Weighting := wmFromDataErrors;
  { Spec S13 step 2. Non-default on both, so a value that failed to save would
    come back as the default and be caught rather than coincidentally match. }
  tc.Enabled   := false;
  tc.Weight    := 2.5;
  tc.setIndependentData ('time', TArray<double>.Create (0, 1, 2, 3));
  { A NaN in row 2 marks a missing measurement. }
  tc.addColumnData ('S1', '[S1]',
                    TArray<double>.Create (0.1, 1.2, NaN, 3.4),
                    TArray<double>.Create (0.05, 0.05, 0.05, 0.05));
  tc.addColumnData ('S2', '[S2]',
                    TArray<double>.Create (0.0, 0.5, 1.0, 1.5),
                    TArray<double>.Create (0.1, 0.1, 0.1, 0.1));
  result.Add (tc);

  ss := TFitDataSet.Create;
  ss.Name        := 'dose response';
  ss.Kind        := dsSteadyState;
  ss.Weighting   := wmInverseValue;
  ss.SweptSymbol := '[Xo]';
  ss.setIndependentData ('Xo', TArray<double>.Create (1, 2, 3));
  ss.addColumnData ('S1', '[S1]',
                    TArray<double>.Create (5, 6, 7),
                    TArray<double>.Create (0, 0, 0));

  options := TSteadyStateOptions.Default;
  options.Method      := ssmSolver;
  options.StepEnd     := 30;
  options.StepPoints  := 8;
  options.Tolerance   := 1E-8;
  options.MaxSteps    := 50;
  options.Presimulate := false;
  ss.SteadyState := options;
  result.Add (ss);
end;


procedure setupParameters (params : TFitParameterList);
var
  p : TFitParameter;
begin
  p := params.find ('k1');
  p.Fit := true;  p.InitialGuess := 0.55;  p.LowerBound := 0.1;  p.UpperBound := 1.0;

  { Spec S14. These bounds span 10x, so the automatic rule would choose linear.
    The user overrules it. That choice must survive the round trip - if only the
    scale were saved and not the fact that it was chosen, reloading would hand
    the parameter back to the rule and quietly undo them. }
  p.Scale := psLog10;  p.ScaleOverridden := true;

  { k2 is held fixed with no bounds - the Infinity sentinels must survive. }
  p := params.find ('k2');
  p.Fit := false; p.InitialGuess := 0.6;
  p.LowerBound := NoLowerBound; p.UpperBound := NoUpperBound;

  { One-sided bound: lower set, upper open. }
  p := params.find ('k3');
  p.Fit := true;  p.InitialGuess := 0.3;  p.LowerBound := 0.05;  p.UpperBound := NoUpperBound;
end;


procedure testRoundTrip;
var
  model       : TModelManager;
  params      : TFitParameterList;
  dataSets    : TFitDataSetList;
  optimizer   : TProjectOptimizer;
  saveProj    : TFitProject;
  loadProj    : TFitProject;
  loadedSets  : TFitDataSetList;
  loadedParams: TFitParameterList;
  fileName    : string;
  errMsg      : string;
  tc, ss      : TFitDataSet;
  k1, k2, k3  : TFitParameter;
begin
  heading ('Project round-trip');

  fileName := TPath.Combine (TPath.GetTempPath, 'roundtrip' + ProjectFileExtension);

  model    := TModelManager.Create;
  params   := TFitParameterList.Create;
  dataSets := buildDataSets;
  saveProj := TFitProject.Create;
  try
    if not model.loadFromAntimony (ModelText) then
       begin check ('model compiles', false); WriteLn ('        ', model.LastError); exit; end;
    params.syncFromModel (model);
    setupParameters (params);

    optimizer.Kind          := okNelderMead;
    optimizer.MaxIterations := 1234;
    optimizer.Tolerance     := 1E-9;

    saveProj.captureFrom (model, dataSets, params, optimizer);
    check ('save succeeds', saveProj.saveToFile (fileName, errMsg));
    if errMsg <> '' then WriteLn ('        ', errMsg);
    check ('the file exists', TFile.Exists (fileName));
  finally
    saveProj.Free;
    dataSets.Free;
    params.Free;
    model.Free;
  end;

  { --- reload into entirely fresh objects --- }
  model        := TModelManager.Create;
  loadedParams := TFitParameterList.Create;
  loadedSets   := TFitDataSetList.Create;
  loadProj     := TFitProject.Create;
  try
    check ('load succeeds', loadProj.loadFromFile (fileName, errMsg));
    if errMsg <> '' then WriteLn ('        ', errMsg);

    { Model text }
    check ('model text round-trips', Trim (loadProj.ModelText) = Trim (ModelText));
    check ('model is marked Antimony, not SBML', not loadProj.ModelIsSBML);

    { Optimizer }
    check ('optimizer kind round-trips', loadProj.Optimizer.Kind = okNelderMead);
    check ('optimizer max iterations round-trips', loadProj.Optimizer.MaxIterations = 1234);
    check ('optimizer tolerance round-trips', loadProj.Optimizer.Tolerance = 1E-9);

    { Parameters - compile + sync first, exactly as the UI would. }
    if not model.loadFromAntimony (loadProj.ModelText) then
       begin check ('restored model compiles', false); exit; end;
    loadedParams.syncFromModel (model);
    loadProj.applyParametersTo (loadedParams);

    k1 := loadedParams.find ('k1');
    k2 := loadedParams.find ('k2');
    k3 := loadedParams.find ('k3');
    check ('all three parameters present', (k1 <> nil) and (k2 <> nil) and (k3 <> nil));

    check ('k1 fit flag', k1.Fit);
    check ('k1 guess', k1.InitialGuess = 0.55);
    check ('k1 lower bound', k1.LowerBound = 0.1);
    check ('k1 upper bound', k1.UpperBound = 1.0);

    check ('k2 held fixed', not k2.Fit);
    check ('k2 lower bound is open (-Inf)', IsInfinite (k2.LowerBound) and (k2.LowerBound < 0));
    check ('k2 upper bound is open (+Inf)', IsInfinite (k2.UpperBound) and (k2.UpperBound > 0));

    check ('k3 fit flag', k3.Fit);
    check ('k3 lower bound', k3.LowerBound = 0.05);
    check ('k3 upper bound is open (+Inf)', IsInfinite (k3.UpperBound) and (k3.UpperBound > 0));

    { Parameter scale (spec S14). k1's log10 was the user's own choice against
      the rule, so it must come back exactly as they left it. }
    check ('k1 scale round-trips as log10', k1.Scale = psLog10);
    check ('k1 is still marked as overridden by the user', k1.ScaleOverridden);
    check ('and the engine will honour it', k1.effectiveScale = psLog10);

    { k2 and k3 were never touched, so the rule owns them: an open bound cannot
      be logged, so both are linear and unpinned. }
    check ('k2 scale is linear', k2.Scale = psLinear);
    check ('k2 is not marked as overridden', not k2.ScaleOverridden);
    check ('k3 scale is linear', k3.Scale = psLinear);
    check ('k3 is not marked as overridden', not k3.ScaleOverridden);

    { Datasets }
    loadProj.moveDataSetsInto (loadedSets);
    check ('two datasets restored', loadedSets.Count = 2);
    if loadedSets.Count <> 2 then exit;

    tc := loadedSets[0];
    check ('time-course name', tc.Name = 'time course');
    check ('time-course kind', tc.Kind = dsTimeCourse);
    check ('time-course weighting', tc.Weighting = wmFromDataErrors);
    check ('time-course enabled flag round-trips', not tc.Enabled);
    check ('time-course weight round-trips', tc.Weight = 2.5);
    check ('time-course independent header', tc.IndependentHeader = 'time');
    check ('time-course point count', tc.PointCount = 4);
    check ('time-course column count', tc.ColumnCount = 2);
    check ('independent values', sameValue (tc.Independent[3], 3));
    check ('S1 symbol mapping', tc.Columns[0].Symbol = '[S1]');
    check ('S1 header', tc.Columns[0].Header = 'S1');
    check ('S1 value', tc.Columns[0].Values[1] = 1.2);
    check ('the NaN missing point survives', tc.isMissing (0, 2));
    check ('S1 imported error', tc.Columns[0].Errors[0] = 0.05);
    check ('S2 symbol mapping', tc.Columns[1].Symbol = '[S2]');

    ss := loadedSets[1];
    { The second set was left at its defaults, so it must come back switched on
      at weight 1 - proving the fields are read per set, not shared. }
    check ('a set left alone stays enabled at weight 1',
           ss.Enabled and (ss.Weight = 1.0));
    check ('dose-response name', ss.Name = 'dose response');
    check ('dose-response kind', ss.Kind = dsSteadyState);
    check ('dose-response weighting', ss.Weighting = wmInverseValue);
    check ('swept symbol', ss.SweptSymbol = '[Xo]');
    check ('dose independent header', ss.IndependentHeader = 'Xo');
    check ('steady-state method', ss.SteadyState.Method = ssmSolver);
    check ('steady-state stepEnd', ss.SteadyState.StepEnd = 30);
    check ('steady-state stepPoints', ss.SteadyState.StepPoints = 8);
    check ('steady-state tolerance', ss.SteadyState.Tolerance = 1E-8);
    check ('steady-state maxSteps', ss.SteadyState.MaxSteps = 50);
    check ('steady-state presimulate off', not ss.SteadyState.Presimulate);
  finally
    loadProj.Free;
    loadedSets.Free;
    loadedParams.Free;
    model.Free;
    if TFile.Exists (fileName) then
       TFile.Delete (fileName);
  end;
end;


{ The fit result must survive a save/load too, so reopening a project shows the
  fit rather than a blank Results tab. }
procedure testResultRoundTrip;
var
  model     : TModelManager;
  params    : TFitParameterList;
  dataSets  : TFitDataSetList;
  optimizer : TProjectOptimizer;
  profile   : TProjectProfile;
  numerics  : TProjectNumerics;
  bootstrap : TBootstrapOptions;
  saveProj  : TFitProject;
  loadProj  : TFitProject;
  res       : TFitResult;
  restored  : TFitResult;
  fresh     : TFitResult;
  e1, e2    : TParameterEstimate;
  residuals : TArray<TArray<double>>;
  corr      : TArray<TArray<double>>;
  fileName  : string;
  errMsg    : string;
begin
  heading ('Fit result round-trip');
  fileName := TPath.Combine (TPath.GetTempPath, 'result' + ProjectFileExtension);

  model    := TModelManager.Create;
  params   := TFitParameterList.Create;
  dataSets := buildDataSets;
  saveProj := TFitProject.Create;
  res      := TFitResult.Create;
  try
    model.loadFromAntimony (ModelText);
    params.syncFromModel (model);

    res.Succeeded        := true;
    res.Converged        := true;
    res.OptimizerName    := 'Levenberg-Marquardt';
    res.StatusMessage    := 'Converged after 12 iterations.';
    res.SumOfSquares     := 0.0316;

    { Spec S11.2a. Deliberately DIFFERENT from SumOfSquares, and deliberately not
      a multiple of it. This field was added to TFitResult and then missed by all
      three things that copy a result - the JSON writer, the JSON reader and
      cloneFitResult - so it came back as zero, which profile likelihood then used
      as the value every point is measured against. A later fix introduced a
      fallback getter, which made an accumulator elsewhere start from the wrong
      figure and produce exactly double. Both bugs reached the user. A value that
      is neither zero nor a multiple of the unweighted sum catches either. }
    res.WeightedSumOfSquares := 0.0117;

    res.ChiSquare        := 0.0029;
    res.RMSE             := 0.049;
    res.RSquared         := 0.9993;
    res.Iterations       := 12;
    res.Evaluations      := 88;
    res.ObservationCount := 13;
    res.ElapsedMs        := 280;

    e1 := res.addEstimate ('k1', 0.5, 0.4013);
    e1.StandardError := 0.0102; e1.HasStandardError := true;
    e2 := res.addEstimate ('k2', 0.5, 0.6007);
    e2.StandardError := 0.0201; e2.HasStandardError := true;

    SetLength (residuals, 1);
    residuals[0] := TArray<double>.Create (0.01, -0.02, NaN, 0.015);
    res.setResiduals (residuals);

    SetLength (corr, 2);
    corr[0] := TArray<double>.Create (1.0, 0.83);
    corr[1] := TArray<double>.Create (0.83, 1.0);
    res.setCorrelation (corr);

    { Spec S11.2a. Values that must survive because they decide what a fit and a
      profile actually did. Chosen unlike the defaults so a copier that drops one
      shows up as the default rather than as the value asked for. }
    optimizer := TProjectOptimizer.Default;
    optimizer.Seed             := 12345;
    optimizer.StallGenerations := 37;
    optimizer.PopulationSize   := 24;

    saveProj.captureFrom (model, dataSets, params, optimizer, res);

    profile := TProjectProfile.Default;
    profile.Confidence    := 0.90;
    profile.StepsEachSide := 7;
    profile.RefineSteps   := 3;
    profile.StopFactor    := 2.5;
    saveProj.Profile := profile;

    { Spec S11.2b. The four numerical settings that change a fitted number.
      Deliberately unlike the defaults - 0 tolerances, spanRatio 100,
      derivativeStep 1E-4 - so a dropped field reads as the default and fails. }
    numerics := TProjectNumerics.Default;
    numerics.RelativeTolerance := 3.5E-9;
    numerics.AbsoluteTolerance := 7.25E-13;
    numerics.SpanRatio         := 250;
    numerics.DerivativeStep    := 2.5E-5;
    saveProj.Numerics := numerics;

    { Spec S11.2c. The seed matters most of the four: without it a quoted
      interval can be reproduced approximately and never exactly. }
    bootstrap                  := TBootstrapOptions.Default;
    bootstrap.Replicates       := 137;
    bootstrap.Confidence       := 0.68;
    bootstrap.Seed             := 987654;
    bootstrap.InflateResiduals := false;
    saveProj.Bootstrap := bootstrap;

    check ('save with a result succeeds', saveProj.saveToFile (fileName, errMsg));
    if errMsg <> '' then WriteLn ('        ', errMsg);
  finally
    saveProj.Free; res.Free; dataSets.Free; params.Free; model.Free;
  end;

  loadProj := TFitProject.Create;
  try
    check ('load succeeds', loadProj.loadFromFile (fileName, errMsg));
    check ('the project reports a result', loadProj.hasResult);

    restored := loadProj.detachResult;
    try
      check ('a result was handed back', restored <> nil);
      if restored = nil then exit;

      check ('optimizer name', restored.OptimizerName = 'Levenberg-Marquardt');
      check ('converged flag', restored.Converged);
      check ('sum of squares', restored.SumOfSquares = 0.0316);

      { The one that was missing. Asserted exactly: it is written to the file as a
        decimal and read back, so anything other than the same double means a
        copier lost or mangled it. }
      check ('weighted sum of squares',
             restored.WeightedSumOfSquares = 0.0117);
      check ('the weighted sum is NOT the unweighted one',
             restored.WeightedSumOfSquares <> restored.SumOfSquares);

      check ('chi-square', restored.ChiSquare = 0.0029);
      check ('RMSE', restored.RMSE = 0.049);
      check ('R-squared', restored.RSquared = 0.9993);
      check ('iterations', restored.Iterations = 12);
      check ('evaluations', restored.Evaluations = 88);
      check ('elapsed ms', restored.ElapsedMs = 280);
      check ('observation count', restored.ObservationCount = 13);
      check ('status message', restored.StatusMessage = 'Converged after 12 iterations.');

      check ('two estimates', restored.EstimateCount = 2);
      check ('k1 fitted value', restored.findEstimate ('k1').FittedValue = 0.4013);
      check ('k1 standard error', restored.findEstimate ('k1').StandardError = 0.0102);
      check ('k1 has a standard error', restored.findEstimate ('k1').HasStandardError);

      { The trap the fallback getter set: WeightedSumOfSquares reads back the
        UNWEIGHTED sum when it was never set, which is right for an older file -
        but writing zero must mean zero, or an accumulator that starts from zero
        silently starts from something else. That is exactly how the total came
        out doubled. }
      restored.WeightedSumOfSquares := 0;
      check ('writing zero to the weighted sum means zero',
             restored.WeightedSumOfSquares = 0);
      restored.WeightedSumOfSquares := 0.0117;

      { Spec S11.2a. Reproducibility: the settings that produced this fit and any
        profile of it have to come back as written. }
      check ('seed survives',              loadProj.Optimizer.Seed = 12345);
      check ('stall generations survive',  loadProj.Optimizer.StallGenerations = 37);
      check ('population size survives',   loadProj.Optimizer.PopulationSize = 24);
      check ('profile confidence survives',
             Abs (loadProj.Profile.Confidence - 0.90) < 1E-12);
      check ('profile steps survive',      loadProj.Profile.StepsEachSide = 7);
      check ('profile refine steps survive', loadProj.Profile.RefineSteps = 3);
      check ('profile stop factor survives',
             Abs (loadProj.Profile.StopFactor - 2.5) < 1E-12);

      { Spec S11.2b. Written as decimals and read back, so these are asserted as
        the same double: anything else means a copier mangled the value rather
        than merely rounded it. }
      check ('relative tolerance survives',
             loadProj.Numerics.RelativeTolerance = 3.5E-9);
      check ('absolute tolerance survives',
             loadProj.Numerics.AbsoluteTolerance = 7.25E-13);
      check ('span ratio survives',
             loadProj.Numerics.SpanRatio = 250);
      check ('derivative step survives',
             loadProj.Numerics.DerivativeStep = 2.5E-5);

      { Spec S11.2c. }
      check ('bootstrap replicates survive',
             loadProj.Bootstrap.Replicates = 137);
      check ('bootstrap confidence survives',
             Abs (loadProj.Bootstrap.Confidence - 0.68) < 1E-12);
      check ('bootstrap seed survives',
             loadProj.Bootstrap.Seed = 987654);
      check ('a bootstrap flag set to FALSE survives',
             not loadProj.Bootstrap.InflateResiduals);

      check ('correlation is available', restored.HasCorrelation);
      check ('correlation off-diagonal', restored.Correlation[0][1] = 0.83);

      check ('residual value survives', restored.Residuals[0][1] = -0.02);
      check ('a missing residual survives as NaN', IsNan (restored.Residuals[0][2]));

      { An older project has no weightedSumOfSquares at all. Simulated by a fresh
        result that never sets it: it must report the unweighted sum, because those
        files were written when weighting defaulted to uniform and the two were
        the same number. }
      fresh := TFitResult.Create;
      try
        fresh.SumOfSquares := 4.25;
        check ('a result that never set the weighted sum reports the unweighted one',
               fresh.WeightedSumOfSquares = 4.25);
      finally
        fresh.Free;
      end;

      { detachResult must leave the project holding nothing. }
      check ('the project no longer reports a result', not loadProj.hasResult);
    finally
      restored.Free;
    end;
  finally
    loadProj.Free;
    if TFile.Exists (fileName) then
       TFile.Delete (fileName);
  end;
end;


{ A project saved with no fit must load with no result, not a fabricated one. }
procedure testNoResultRoundTrip;
var
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  saveProj : TFitProject;
  loadProj : TFitProject;
  fileName : string;
  errMsg   : string;
begin
  heading ('A project with no fit carries no result');
  fileName := TPath.Combine (TPath.GetTempPath, 'noresult' + ProjectFileExtension);

  model    := TModelManager.Create;
  params   := TFitParameterList.Create;
  dataSets := buildDataSets;
  saveProj := TFitProject.Create;
  try
    model.loadFromAntimony (ModelText);
    params.syncFromModel (model);
    { No fitResult argument - the default nil. }
    saveProj.captureFrom (model, dataSets, params, TProjectOptimizer.Default);
    check ('save succeeds', saveProj.saveToFile (fileName, errMsg));
  finally
    saveProj.Free; dataSets.Free; params.Free; model.Free;
  end;

  loadProj := TFitProject.Create;
  try
    check ('load succeeds', loadProj.loadFromFile (fileName, errMsg));
    check ('no result is reported', not loadProj.hasResult);
    check ('and detachResult gives nil', loadProj.detachResult = nil);
  finally
    loadProj.Free;
    if TFile.Exists (fileName) then
       TFile.Delete (fileName);
  end;
end;


{ A file that is not a project must be refused with a message, not a crash. }
{ A COMBINE/OMEX archive whose project.json is whatever the caller says, so a
  malformed-project test reaches the JSON checks instead of stopping at "this is
  not a zip". The manifest is a stub - loadFromFile reads project.json. }
procedure writeArchive (const fileName, projectJson : string);
var
  zip : TZipFile;
begin
  if TFile.Exists (fileName) then
     TFile.Delete (fileName);
  zip := TZipFile.Create;
  try
    zip.Open (fileName, zmWrite);
    zip.Add (TEncoding.UTF8.GetBytes ('<?xml version="1.0" encoding="UTF-8"?>' +
                                      '<omexManifest/>'), ManifestEntry);
    zip.Add (TEncoding.UTF8.GetBytes (projectJson), ProjectEntry);
    zip.Close;
  finally
    zip.Free;
  end;
end;


{ Spec S14.5. A version 1 archive has no "scale" or "scaleOverridden" on its
  parameters. Loading one must not leave every parameter linear regardless of
  its bounds - the automatic rule runs when the bounds are applied, so a
  parameter bounded at 100x arrives as log10 even though the file never said so.
  That is what makes the new field optional rather than required. }
procedure testVersionOneHasNoScale;
var
  proj    : TFitProject;
  params  : TFitParameterList;
  wide    : TFitParameter;
  narrow  : TFitParameter;
  fileName, errMsg : string;
begin
  heading ('A version 1 project gains its scale from its bounds');

  fileName := TPath.Combine (TPath.GetTempPath, 'v1' + ProjectFileExtension);
  writeArchive (fileName,
    '{"format":"' + ProjectFormatName + '","version":1,' +
    '"model":{"source":"antimony","text":"S1 = 1;"},' +
    '"parameters":[' +
      '{"id":"wide","fit":true,"initialGuess":0.05,' +
        '"lowerBound":0.005,"upperBound":0.5},' +      { 100x }
      '{"id":"narrow","fit":true,"initialGuess":0.5,' +
        '"lowerBound":0.4,"upperBound":0.6}' +          { 1.5x }
    ']}');

  proj   := TFitProject.Create;
  params := TFitParameterList.Create;
  try
    check ('a version 1 archive still loads', proj.loadFromFile (fileName, errMsg));
    if errMsg <> '' then WriteLn ('        ', errMsg);

    { Stand in for syncFromModel: the ids the restored project expects. }
    params.Add (TFitParameter.Create ('wide', 0.05));
    params.Add (TFitParameter.Create ('narrow', 0.5));
    proj.applyParametersTo (params);

    wide   := params.find ('wide');
    narrow := params.find ('narrow');
    check ('both parameters restored', (wide <> nil) and (narrow <> nil));
    if (wide = nil) or (narrow = nil) then exit;

    check ('bounds restored', (wide.LowerBound = 0.005) and (wide.UpperBound = 0.5));
    check ('a 100x parameter comes back as log10', wide.Scale = psLog10);
    check ('a narrow one stays linear', narrow.Scale = psLinear);
    check ('neither is marked as user-chosen',
           (not wide.ScaleOverridden) and (not narrow.ScaleOverridden));
  finally
    params.Free;
    proj.Free;
    if TFile.Exists (fileName) then
       TFile.Delete (fileName);
  end;
end;


procedure testBadFiles;
var
  proj     : TFitProject;
  fileName : string;
  errMsg   : string;
begin
  heading ('Malformed and foreign files');

  proj := TFitProject.Create;
  try
    check ('a missing file is refused',
           not proj.loadFromFile (TPath.Combine (TPath.GetTempPath,
                                                 'nope' + ProjectFileExtension), errMsg));
    WriteLn ('        ', errMsg);

    { A project is a COMBINE/OMEX archive, so plain text is refused before its
      contents are ever looked at. }
    fileName := TPath.Combine (TPath.GetTempPath, 'notazip' + ProjectFileExtension);
    TFile.WriteAllText (fileName, 'this is not a zip {{{');
    check ('a file that is not an archive is refused',
           not proj.loadFromFile (fileName, errMsg));
    WriteLn ('        ', errMsg);
    TFile.Delete (fileName);

    { The three below must be real archives carrying a bad project.json.
      Writing bare JSON would only re-test "not a zip" above, and would let a
      broken version check pass unnoticed. }
    fileName := TPath.Combine (TPath.GetTempPath, 'notjson' + ProjectFileExtension);
    writeArchive (fileName, 'this is not json {{{');
    check ('invalid JSON inside the archive is refused',
           not proj.loadFromFile (fileName, errMsg));
    WriteLn ('        ', errMsg);
    TFile.Delete (fileName);

    fileName := TPath.Combine (TPath.GetTempPath, 'foreign' + ProjectFileExtension);
    writeArchive (fileName, '{"format":"SomethingElse","version":1}');
    check ('a foreign project file is refused', not proj.loadFromFile (fileName, errMsg));
    WriteLn ('        ', errMsg);
    TFile.Delete (fileName);

    fileName := TPath.Combine (TPath.GetTempPath, 'newer' + ProjectFileExtension);
    writeArchive (fileName,
      Format ('{"format":"%s","version":%d}', [ProjectFormatName, ProjectFormatVersion + 1]));
    check ('a newer format version is refused', not proj.loadFromFile (fileName, errMsg));
    check ('and the message says so', Pos ('newer', LowerCase (errMsg)) > 0);
    WriteLn ('        ', errMsg);
    TFile.Delete (fileName);
  finally
    proj.Free;
  end;
end;


var
  errMsg : string;

begin
  try
    WriteLn ('M7 - project persistence');
    WriteLn ('------------------------');

    if not TModelManager.initialiseLibraries (errMsg) then
       begin
       WriteLn ('  FAIL  library start-up: ', errMsg);
       Halt (1);
       end;

    testRoundTrip;
    testResultRoundTrip;
    testNoResultRoundTrip;
    testVersionOneHasNoScale;
    testBadFiles;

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
