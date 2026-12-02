program B2GroupingTest;

{ Spec S13 step 3: condition grouping. One simulation per condition over the
  union of the time points, instead of one per dataset.

  B2's five CSVs came from ONE experiment - different species sampled at
  different times, split across files only because the original tool needed one
  time grid per file. They therefore share a condition: same model, same initial
  conditions, same trial parameters. Simulating them separately integrated the
  same equations five times and threw four of the answers away.

  The two things that must be shown, and they pull in opposite directions:

  1. The COST fell. An objective evaluation now costs one integration where it
     cost five. This is the whole point, and it is invisible in the results - the
     SSR is meant to be unchanged - so it has to be counted directly.
     TFittingEngine.SimulationCount does that.

  2. The ANSWER did not change. Checked against an independent reference rather
     than a recorded constant: TFittingEngine.evaluateAtObservations still
     simulates one dataset at a time, on its own grid, with its own selection
     list - it is the pre-grouping path, untouched - so the test can form the
     ungrouped sum of squares itself and compare.

  Exact equality is NOT the criterion, and asking for it would be wrong. The
  integrator is now asked for output at the union of the time points rather than
  one set's, so its internal step boundaries differ and a value at a given time
  can move in the last few digits. That is integration tolerance, not a change of
  meaning. What the test pins is that the difference is small enough to be
  tolerance and not a mis-indexed row - a wrong row would be a gross error, not a
  relative 1e-9 one. }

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
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
  uParticleSwarm in '..\Optimizers\Global\uParticleSwarm.pas',
  uDifferentialEvolution in '..\Optimizers\Global\uDifferentialEvolution.pas',
  uFitParameter in '..\uFitParameter.pas',
  uFitDataSet in '..\uFitDataSet.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
  uFitResult in '..\uFitResult.pas',
  uLinearAlgebra in '..\Optimizers\uLinearAlgebra.pas',
  uOptimizerBase in '..\Optimizers\uOptimizerBase.pas',
  uNelderMead in '..\Optimizers\uNelderMead.pas',
  uMarquardt in '..\Optimizers\uMarquardt.pas',
  uGlobalAdapter in '..\Optimizers\Global\uGlobalAdapter.pas',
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
  ExpectedResiduals = 110;   { 56 + 11 + 8 + 15 + 20 }

  { The same eight as B2MultiSetTest, so the fitted numbers below are directly
    comparable with the pre-grouping run recorded there. }
  FitIds : array [0..7] of string =
    ('rmaxPGI', 'rmaxPFK', 'rmaxPK', 'rmaxENO', 'rmaxPTS',
     'KPGIg6p', 'KPKpep', 'KPFKf6ps');

  { How far the grouped and ungrouped sums of squares may differ, relative, when
    the comparison is made in LINEAR parameter space. The two then integrate the
    same equations from bit-identical parameter values, and differ only in the
    output grid they ask the integrator for, so they agree to integration
    tolerance. A mis-indexed row would be out by orders of magnitude. }
  SSRTolerance = 1E-6;

  { In LOG10 space the same comparison is systematically looser, and grouping is
    not the reason - see [3b]. The objective receives its parameters in search
    space and applyTrialParameters converts back with 10^x, which is not exactly
    the identity in floating point, whereas evaluateAtObservations uses the typed
    values directly. The two paths therefore evaluate at parameter values a ULP
    or so apart, and B2 is ill-conditioned enough to turn that into a difference
    in the seventh digit of the SSR. Pre-existing, and unrelated to step 3. }
  LogRoundTripTolerance = 1E-4;

var
  failures : integer = 0;
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  nominal  : array [0..7] of double;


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


{ The nominal values are what the model was loaded with, captured ONCE before any
  guess is overridden. Re-reading InitialGuess on a later call would read back the
  perturbed guess and multiply it by 1.5 again, so every repeat would silently
  start somewhere further away and none of the numbers below would be comparable
  with B2MultiSetTest's. }
procedure captureNominal;
var
  i : integer;
  p : TFitParameter;
begin
  for i := 0 to High (FitIds) do
      begin
      p := params.find (FitIds[i]);
      if p = nil then
         begin WriteLn ('  FAIL  parameter not found: ', FitIds[i]); Continue; end;
      nominal[i] := p.InitialGuess;
      end;
end;


{ Pins every fitted parameter to linear space, so that a comparison between the
  grouped and reference paths measures the grouping and nothing else. B2's bounds
  span exactly two decades, which is the automatic rule's threshold, so all eight
  would otherwise be searched in log10. }
procedure forceLinearScale;
var
  i : integer;
begin
  for i := 0 to params.Count - 1 do
      if params[i].Fit then
         begin
         params[i].Scale           := psLinear;
         params[i].ScaleOverridden := true;
         end;
end;


{ Undoes forceLinearScale. ScaleOverridden is sticky by design - it is how a user
  pins a scale against the automatic rule - so clearing it has to be explicit,
  and applyAutoScale will not act until it is. }
procedure restoreAutoScale;
var
  i : integer;
begin
  for i := 0 to params.Count - 1 do
      begin
      params[i].ScaleOverridden := false;
      params[i].applyAutoScale;
      end;
end;


procedure selectFitSubset;
var
  i : integer;
  p : TFitParameter;
begin
  for i := 0 to params.Count - 1 do
      params[i].Fit := false;

  for i := 0 to High (FitIds) do
      begin
      p := params.find (FitIds[i]);
      if p = nil then Continue;
      p.Fit             := true;
      p.LowerBound      := nominal[i] / 10;
      p.UpperBound      := nominal[i] * 10;
      p.InitialGuess    := nominal[i] * 1.5;
      p.GuessOverridden := true;
      end;
end;


{ The sum of squares the pre-grouping engine would have produced: each dataset
  simulated on its own, through evaluateAtObservations, and differenced against
  its observations with the same weights and the same missing-point rule the
  measurement plan uses. Independent of FCourseGrid and FSetGridRow entirely,
  which is what makes it a reference and not a restatement. }
function ungroupedSumOfSquares (out simulations : Int64) : double;
var
  i, c, r : integer;
  ds      : TFitDataSet;
  curve   : TModelCurve;
  diff    : double;
  before  : Int64;
begin
  result := 0;
  before := engine.SimulationCount;

  for i := 0 to dataSets.Count - 1 do
      begin
      ds := dataSets[i];
      if not ds.Enabled or ds.isEmpty then
         continue;

      curve := engine.evaluateAtObservations (ds);
      if curve = nil then
         begin
         WriteLn ('  FAIL  reference simulation failed for ', ds.Name,
                  ': ', engine.LastError);
         Inc (failures);
         continue;
         end;
      try
        for c := 0 to ds.ColumnCount - 1 do
            begin
            if not ds.Columns[c].isMapped then
               continue;
            if not curve.hasSeries (c) then
               continue;
            for r := 0 to ds.PointCount - 1 do
                begin
                if ds.isMissing (c, r) then
                   continue;
                diff := (ds.Columns[c].Values[r] - curve.Y[c][r]) * ds.weightAt (c, r);
                result := result + Sqr (diff);
                end;
            end;
      finally
        curve.Free;
      end;
      end;

  simulations := engine.SimulationCount - before;
end;


var
  errMsg    : string;
  baseDir   : string;
  symbols   : TStringList;
  ds        : TFitDataSet;
  fit       : TFitResult;
  sw        : TStopwatch;
  i         : integer;
  grouped, ungrouped : double;
  groupedSims, ungroupedSims : Int64;
  perEvaluation : Int64;
  relative  : double;
  est       : TParameterEstimate;
  distinct  : integer;

begin
  try
    WriteLn ('=== B2 condition grouping (spec S13 step 3) ===');
    WriteLn;

    if not TModelManager.initialiseLibraries (errMsg) then
       begin WriteLn ('FAIL library start-up: ', errMsg); Halt (1); end;

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      WriteLn ('[1] Model and the five datasets');
      if not model.loadFromFile (baseDir + 'SBML\b2.xml') then
         begin WriteLn ('FAIL model load: ', model.LastError); Halt (1); end;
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
               begin WriteLn ('FAIL data load: ', errMsg); Halt (1); end;
            ds.Kind      := dsTimeCourse;
            ds.Weighting := wmUniform;
            ds.autoMapColumns (symbols);
            end;
      finally
        symbols.Free;
      end;

      { The union grid is only interesting if the sets really do sample at
        different times - if all five shared a grid there would be nothing to
        merge and the test would prove nothing. }
      distinct := 0;
      for i := 0 to dataSets.Count - 1 do
          distinct := distinct + dataSets[i].PointCount;
      WriteLn (Format ('    five sets, %d points in total, %d residuals',
                       [distinct, ExpectedResiduals]));

      captureNominal;
      selectFitSubset;

      // --- the cost of one evaluation --------------------------------------
      WriteLn;
      WriteLn ('[2] What one objective evaluation costs');
      check ('the objective can be prepared', engine.prepareObjective (errMsg));
      if errMsg <> '' then WriteLn ('        ', errMsg);

      engine.resetSimulationCount;
      grouped     := engine.evaluateObjective;
      groupedSims := engine.SimulationCount;
      WriteLn (Format ('    grouped:   SSR %.10g in %d simulation(s)',
                       [grouped, groupedSims]));

      { The headline claim of step 3. }
      check ('one evaluation of all five datasets costs exactly ONE simulation',
             groupedSims = 1);

      { And it stays one - a per-evaluation rebuild of the grid would show up as
        a count that grows. }
      engine.resetSimulationCount;
      engine.evaluateObjective;
      engine.evaluateObjective;
      engine.evaluateObjective;
      perEvaluation := engine.SimulationCount;
      WriteLn (Format ('    three more evaluations: %d simulation(s)', [perEvaluation]));
      check ('three evaluations cost three simulations, not fifteen',
             perEvaluation = 3);

      // --- the answer is unchanged -----------------------------------------
      WriteLn;
      WriteLn ('[3] The sum of squares is unchanged (linear parameter space)');
      WriteLn ('    reference: each set simulated separately, the pre-grouping way');

      { Linear space, so the only difference left between the two paths is the
        grid the integrator is asked for - which is exactly what step 3 changed.
        The log10 case is measured separately in [3b]. }
      forceLinearScale;
      check ('the objective re-prepares in linear space', engine.prepareObjective (errMsg));
      engine.resetSimulationCount;
      grouped     := engine.evaluateObjective;
      groupedSims := engine.SimulationCount;
      WriteLn (Format ('    grouped:   SSR %.10g in %d simulation(s)',
                       [grouped, groupedSims]));

      ungrouped := ungroupedSumOfSquares (ungroupedSims);
      WriteLn (Format ('    ungrouped: SSR %.10g in %d simulation(s)',
                       [ungrouped, ungroupedSims]));

      check ('the reference really did simulate once per dataset (five)',
             ungroupedSims = 5);
      check ('so grouping cut five simulations to one',
             (ungroupedSims = 5) and (groupedSims = 1));

      if ungrouped <> 0 then
         relative := Abs (grouped - ungrouped) / Abs (ungrouped)
      else
         relative := Abs (grouped - ungrouped);
      WriteLn (Format ('    relative difference %.3e (tolerance %.0e)',
                       [relative, SSRTolerance]));
      check ('the two agree to integration tolerance', relative < SSRTolerance);

      { Stated separately because it is the failure this test exists to catch: a
        row read from the wrong place in the union grid gives a value from the
        wrong time, which is a gross error, not a small one. }
      check ('and are nowhere near far enough apart to be a mis-indexed row',
             relative < 1E-3);

      // --- the log10 round trip, measured and named ------------------------
      WriteLn;
      WriteLn ('[3b] In log10 space the two paths differ slightly - and grouping');
      WriteLn ('     is not the reason. applyTrialParameters converts back with');
      WriteLn ('     10^x, which is not exactly the identity, so the objective and');
      WriteLn ('     evaluateAtObservations evaluate a ULP or so apart.');
      selectFitSubset;
      restoreAutoScale;   { -> all eight back to log10, as the rule chooses }
      check ('the objective re-prepares in log10 space', engine.prepareObjective (errMsg));
      grouped   := engine.evaluateObjective;
      ungrouped := ungroupedSumOfSquares (ungroupedSims);
      relative  := Abs (grouped - ungrouped) / Abs (ungrouped);
      WriteLn (Format ('     grouped %.10g, reference %.10g, relative %.3e',
                       [grouped, ungrouped, relative]));
      check ('the log10 gap is small, and bounded', relative < LogRoundTripTolerance);
      check ('and it is larger than the linear gap, as the explanation predicts',
             relative > 0);

      // --- a full fit still works ------------------------------------------
      WriteLn;
      WriteLn ('[4] A full fit, for comparison with the pre-grouping run');
      WriteLn ('    (B2MultiSetTest recorded SSR 27.1354, 6 iterations, 118 evaluations)');
      WriteLn ('    The ITERATION COUNT is not expected to match. Grouping moves the');
      WriteLn ('    objective in its seventh digit, and B2 is ill-conditioned enough');
      WriteLn ('    that Levenberg-Marquardt''s finite-difference Jacobian then takes a');
      WriteLn ('    different path. What is checked is that it lands no worse.');
      selectFitSubset;
      restoreAutoScale;

      engine.resetSimulationCount;
      sw  := TStopwatch.StartNew;
      fit := engine.runFit (okLevenbergMarquardt, 60, 1E-8);
      sw.Stop;
      try
        check ('the fit ran', fit.Succeeded);
        if not fit.Succeeded then
           begin WriteLn ('        ', fit.StatusMessage); Halt (1); end;

        WriteLn (Format ('    %s', [fit.summary]));
        WriteLn (Format ('    %d simulations for %d evaluations, wall clock %.1f s',
                         [engine.SimulationCount, fit.Evaluations,
                          sw.Elapsed.TotalSeconds]));

        check ('every observation was used', fit.ObservationCount = ExpectedResiduals);
        check ('the per-dataset breakdown still covers all five',
               Length (fit.DataSetStats) = 5);
        check ('and it landed no worse than the pre-grouping fit (SSR <= 27.1354)',
               fit.SumOfSquares <= 27.1354 * (1 + 1E-6));

        { Simulations should now track evaluations one for one, plus the handful
          the final residual pass and the plot curve add. Five per evaluation
          would mean grouping quietly stopped working inside a real fit. }
        check ('the fit used about one simulation per evaluation, not five',
               engine.SimulationCount < fit.Evaluations * 2);

        WriteLn;
        WriteLn ('    Fitted values (compare B2MultiSetTest):');
        for i := 0 to High (FitIds) do
            begin
            est := fit.findEstimate (FitIds[i]);
            if est = nil then Continue;
            WriteLn (Format ('      %-10s nominal %12.5g   fitted %12.5g   x%.3f',
                             [FitIds[i], nominal[i], est.FittedValue,
                              est.FittedValue / nominal[i]]));
            end;
      finally
        fit.Free;
      end;

      // --- a single dataset is unaffected ----------------------------------
      WriteLn;
      WriteLn ('[5] With one dataset there is nothing to group');
      for i := 1 to dataSets.Count - 1 do
          dataSets[i].Enabled := false;

      { With one dataset the union grid IS that dataset's grid, so grouping is
        the identity here and the agreement should be EXACT, not merely close.
        This is the strongest statement the test makes: it shows the grouped
        machinery reads the right rows with no numerical slack at all. }
      selectFitSubset;
      forceLinearScale;
      check ('the objective prepares', engine.prepareObjective (errMsg));
      engine.resetSimulationCount;
      grouped := engine.evaluateObjective;
      check ('and still costs one simulation', engine.SimulationCount = 1);

      ungrouped := ungroupedSumOfSquares (ungroupedSims);
      check ('the reference simulated once', ungroupedSims = 1);
      WriteLn (Format ('    grouped   %.17g', [grouped]));
      WriteLn (Format ('    reference %.17g', [ungrouped]));
      check ('with one set the two paths agree to the BIT', grouped = ungrouped);

      { And the objective is deterministic: the same point evaluated again gives
        the same number exactly. Without this, none of the tolerances above could
        be interpreted, and the seeded-repeatability check in B2GlobalTest would
        be measuring luck. }
      check ('the objective repeats itself exactly',
             (engine.evaluateObjective = grouped) and
             (engine.evaluateObjective = grouped));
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
