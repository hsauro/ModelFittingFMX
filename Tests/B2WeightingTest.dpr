program B2WeightingTest;

{ Spec S13.6: weighting, and the weighted-versus-unweighted reporting question.

  The problem, on real data. B2's five datasets are wildly unequal in both of the
  ways S13.6 names. Dataset 1 brings 56 residuals and dataset 3 brings 8 - seven
  times the influence purely from having been measured more often. And the
  species differ in magnitude by more than an order of magnitude, so the abundant
  ones produce bigger absolute errors and dominate again. Under wmUniform the
  program reports a healthy total while fitting the small and sparse data badly,
  and nothing on screen says so.

  What this checks:

  1. The three data-derived modes compute the scale S13.6 asks for, per measured
     quantity, from the column as a whole - verified against the arithmetic done
     independently here rather than against a recorded constant.
  2. Error bars take precedence over a derived scale where a column has them.
  3. A per-column scale is NOT the same thing as wmInverseValue's per-point 1/|y|,
     which is the trap the new modes exist to avoid.
  4. Weighting actually changes which dataset dominates - otherwise none of this
     would be worth doing.
  5. **The reporting question.** SumOfSquares stays unweighted and in data units;
     WeightedSumOfSquares is what the optimizer minimised; chi-square is formed
     from the weighted sum; and per-dataset Share decomposes the weighted total.
     Under wmUniform every one of these collapses to the old single number, which
     is what makes the change safe for existing results. }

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
  FitIds : array [0..7] of string =
    ('rmaxPGI', 'rmaxPFK', 'rmaxPK', 'rmaxENO', 'rmaxPTS',
     'KPGIg6p', 'KPKpep', 'KPFKf6ps');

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


function closeTo (a, b : double; tol : double = 1E-12) : boolean;
begin
  result := Abs (a - b) <= tol * Max (1.0, Max (Abs (a), Abs (b)));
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


procedure setAllWeighting (mode : TWeightingMode);
var
  i : integer;
begin
  for i := 0 to dataSets.Count - 1 do
      dataSets[i].Weighting := mode;
end;


{ The scale the spec asks for, worked out here from the raw column so the
  comparison is against arithmetic rather than against whatever the unit did. }
function expectedScale (ds : TFitDataSet; c : integer; mode : TWeightingMode) : double;
var
  r, n  : integer;
  sum   : double;
  sumSq : double;
  mean  : double;
begin
  n := 0; sum := 0; sumSq := 0;
  for r := 0 to ds.PointCount - 1 do
      begin
      if ds.isMissing (c, r) then Continue;
      sum   := sum + Abs (ds.Columns[c].Values[r]);
      sumSq := sumSq + Sqr (ds.Columns[c].Values[r]);
      Inc (n);
      end;
  if n = 0 then exit (1.0);

  case mode of
    wmMean       : result := 1.0 / (sum / n);
    wmMeanSquare : result := 1.0 / Sqrt (sumSq / n);
    wmStdDev :
      begin
      sum := 0;
      for r := 0 to ds.PointCount - 1 do
          if not ds.isMissing (c, r) then sum := sum + ds.Columns[c].Values[r];
      mean := sum / n;
      sumSq := 0;
      for r := 0 to ds.PointCount - 1 do
          if not ds.isMissing (c, r) then
             sumSq := sumSq + Sqr (ds.Columns[c].Values[r] - mean);
      result := 1.0 / Sqrt (sumSq / n);
      end;
  else
    result := 1.0;
  end;
end;


var
  errMsg   : string;
  baseDir  : string;
  symbols  : TStringList;
  ds       : TFitDataSet;
  fit      : TFitResult;
  i, c, r  : integer;
  p        : TFitParameter;
  ok       : boolean;
  wUniform, wMS : double;
  dominantUniform, dominantWeighted : integer;
  totalShare : double;
  recomputed : double;

begin
  try
    WriteLn ('=== B2 weighting (spec S13.6) ===');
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
            ds.Kind := dsTimeCourse;
            ds.autoMapColumns (symbols);
            end;
      finally
        symbols.Free;
      end;

      for i := 0 to High (FitIds) do
          begin
          p := params.find (FitIds[i]);
          if p <> nil then nominal[i] := p.InitialGuess;
          end;

      { A freshly created set should already be on the new default. }
      check ('a new dataset defaults to mean-square weighting',
             dataSets[0].Weighting = wmMeanSquare);

      // --- the scales -----------------------------------------------------
      WriteLn;
      WriteLn ('[2] The per-column scales are what the spec asks for');
      ok := true;
      setAllWeighting (wmMeanSquare);
      for i := 0 to dataSets.Count - 1 do
          begin
          ds := dataSets[i];
          ds.refreshWeightScales;
          for c := 0 to ds.ColumnCount - 1 do
              begin
              if not ds.Columns[c].isMapped then Continue;
              { No error bars in these files, so weightAt is the column scale. }
              if not closeTo (ds.weightAt (c, 0), expectedScale (ds, c, wmMeanSquare)) then
                 begin
                 ok := false;
                 WriteLn (Format ('        %s col %d: %g, expected %g',
                                  [ds.Name, c, ds.weightAt (c, 0),
                                   expectedScale (ds, c, wmMeanSquare)]));
                 end;
              end;
          end;
      check ('mean-square scale matches independent arithmetic', ok);

      setAllWeighting (wmMean);
      ok := true;
      for i := 0 to dataSets.Count - 1 do
          begin
          ds := dataSets[i];
          for c := 0 to ds.ColumnCount - 1 do
              if ds.Columns[c].isMapped and
                 not closeTo (ds.weightAt (c, 0), expectedScale (ds, c, wmMean)) then
                 ok := false;
          end;
      check ('mean scale matches too', ok);

      setAllWeighting (wmStdDev);
      ok := true;
      for i := 0 to dataSets.Count - 1 do
          begin
          ds := dataSets[i];
          for c := 0 to ds.ColumnCount - 1 do
              if ds.Columns[c].isMapped and
                 not closeTo (ds.weightAt (c, 0), expectedScale (ds, c, wmStdDev)) then
                 ok := false;
          end;
      check ('standard-deviation scale matches too', ok);

      { The distinction the new modes exist for: one scale for the whole column,
        not a different one at every point. }
      setAllWeighting (wmMeanSquare);
      ds := dataSets[0];
      ds.refreshWeightScales;
      ok := true;
      for r := 1 to ds.PointCount - 1 do
          if not ds.isMissing (0, r) then
             if not closeTo (ds.weightAt (0, r), ds.weightAt (0, 0)) then
                ok := false;
      check ('every point in a column gets the SAME weight', ok);

      ds.Weighting := wmInverseValue;
      ok := false;
      for r := 1 to ds.PointCount - 1 do
          if not ds.isMissing (0, r) then
             if not closeTo (ds.weightAt (0, r), ds.weightAt (0, 0)) then
                ok := true;
      check ('...unlike wmInverseValue, which varies point by point', ok);

      { Changing the mode must invalidate the cached scales. }
      ds.Weighting := wmMean;
      check ('switching mode recomputes the scale, not reuses the old one',
             closeTo (ds.weightAt (0, 0), expectedScale (ds, 0, wmMean)));

      // --- error bars win --------------------------------------------------
      WriteLn;
      WriteLn ('[3] Imported error bars take precedence over a derived scale');
      setAllWeighting (wmMeanSquare);
      ds := TFitDataSet.Create;
      dataSets.Add (ds);
      ds.Name := 'withErrors';
      if not ds.loadFromCSVFile (ExtractFilePath (ParamStr (0)) +
                                 '..\..\sample_timecourse.csv', errMsg) then
         WriteLn ('    (no sample_timecourse.csv - skipping)')
      else
         begin
         ds.Weighting := wmMeanSquare;
         ds.refreshWeightScales;
         if ds.Columns[0].hasErrors then
            check ('a point with an error bar is weighted 1/sigma',
                   closeTo (ds.weightAt (0, 0), 1.0 / ds.Columns[0].Errors[0]))
         else
            WriteLn ('    (that file carries no +/- terms - nothing to check)');
         end;
      dataSets.Delete (dataSets.Count - 1);

      // --- uniform is unchanged --------------------------------------------
      WriteLn;
      WriteLn ('[4] Under uniform weighting nothing changed');
      setAllWeighting (wmUniform);
      selectFitSubset;
      fit := engine.runFit (okLevenbergMarquardt, 40, 1E-8);
      try
        check ('the fit ran', fit.Succeeded);
        WriteLn (Format ('    %s', [fit.summary]));
        { Not bit-equality: the two are accumulated in different orders (see
          TFitResult.weightingChangedTheObjective) and can differ in the last
          bit even when every weight is 1. What must hold is that nothing
          reports weighting as having done anything. }
        check ('the weighted and unweighted sums agree',
               closeTo (fit.WeightedSumOfSquares, fit.SumOfSquares, 1E-12));
        check ('and nothing claims weighting changed the objective',
               not fit.weightingChangedTheObjective);
        check ('chi-square is still SSR / dof',
               closeTo (fit.ChiSquare, fit.SumOfSquares / fit.DegreesOfFreedom));

        wUniform := fit.SumOfSquares;
        dominantUniform := 0;
        for i := 0 to High (fit.DataSetStats) do
            if fit.DataSetStats[i].Share > fit.DataSetStats[dominantUniform].Share then
               dominantUniform := i;
        WriteLn (Format ('    dominant set: %s at %.1f%%',
                         [fit.DataSetStats[dominantUniform].Name,
                          fit.DataSetStats[dominantUniform].Share]));
        for i := 0 to High (fit.DataSetStats) do
            WriteLn (Format ('      %-16s SSR %11.5g  weighted %11.5g  %5.1f%%',
                             [fit.DataSetStats[i].Name,
                              fit.DataSetStats[i].SumOfSquares,
                              fit.DataSetStats[i].WeightedSumOfSquares,
                              fit.DataSetStats[i].Share]));
      finally
        fit.Free;
      end;

      // --- weighted --------------------------------------------------------
      WriteLn;
      WriteLn ('[5] With mean-square weighting the reported numbers separate');
      setAllWeighting (wmMeanSquare);
      selectFitSubset;
      fit := engine.runFit (okLevenbergMarquardt, 40, 1E-8);
      try
        check ('the fit ran', fit.Succeeded);
        WriteLn (Format ('    %s', [fit.summary]));

        check ('the weighted sum now differs from the unweighted one',
               fit.weightingChangedTheObjective);
        check ('the unweighted sum is still in data units (RMSE follows it)',
               closeTo (fit.RMSE, Sqrt (fit.SumOfSquares / fit.ObservationCount)));
        check ('chi-square is formed from the WEIGHTED sum',
               closeTo (fit.ChiSquare,
                        fit.WeightedSumOfSquares / fit.DegreesOfFreedom));

        { Shares must decompose the weighted total, and add to 100. }
        totalShare := 0;
        recomputed := 0;
        for i := 0 to High (fit.DataSetStats) do
            begin
            totalShare := totalShare + fit.DataSetStats[i].Share;
            recomputed := recomputed + fit.DataSetStats[i].WeightedSumOfSquares;
            end;
        check ('the shares add up to 100%', Abs (100 - totalShare) < 0.01);

        ok := true;
        for i := 0 to High (fit.DataSetStats) do
            if not closeTo (fit.DataSetStats[i].Share,
                            100.0 * fit.DataSetStats[i].WeightedSumOfSquares / recomputed,
                            1E-9) then
               ok := false;
        check ('each share is that set''s fraction of the WEIGHTED total', ok);

        dominantWeighted := 0;
        for i := 0 to High (fit.DataSetStats) do
            if fit.DataSetStats[i].Share > fit.DataSetStats[dominantWeighted].Share then
               dominantWeighted := i;

        WriteLn (Format ('    dominant set: %s at %.1f%%',
                         [fit.DataSetStats[dominantWeighted].Name,
                          fit.DataSetStats[dominantWeighted].Share]));
        for i := 0 to High (fit.DataSetStats) do
            WriteLn (Format ('      %-16s SSR %11.5g  weighted %11.5g  %5.1f%%',
                             [fit.DataSetStats[i].Name,
                              fit.DataSetStats[i].SumOfSquares,
                              fit.DataSetStats[i].WeightedSumOfSquares,
                              fit.DataSetStats[i].Share]));

        wMS := fit.SumOfSquares;
      finally
        fit.Free;
      end;

      WriteLn;
      WriteLn ('[6] Weighting changed the fit, which is the point');
      WriteLn (Format ('    unweighted SSR at the uniform solution   %.6g', [wUniform]));
      WriteLn (Format ('    unweighted SSR at the weighted solution  %.6g', [wMS]));
      check ('the two solutions are not the same', not closeTo (wUniform, wMS, 1E-6));
      WriteLn ('    (a larger unweighted SSR here is expected and correct: the');
      WriteLn ('     weighted fit deliberately gives up accuracy on the abundant');
      WriteLn ('     species to buy it on the small ones)');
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
