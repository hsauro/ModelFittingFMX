program B2MultiSetTest;

{ Spec S13 step 2: fitting one model against several datasets at once, on real
  data with the awkward shape the feature exists for.

  BioPreDyn-Bench B2 ships five CSVs. No two share a column and every one has a
  different number of rows:

      chass_exp_1.csv   cpep, cg6p, cpyr, cf6p    14 rows
      chass_exp_2.csv   cglcex                    11 rows
      chass_exp_3.csv   cg1p                       8 rows
      chass_exp_4.csv   cpg                       15 rows
      chass_exp_5.csv   cfdp, cgap                10 rows

  The benchmark's own notes (B2\AMIGO\b2_amigo.m, around line 517) say these
  came from ONE experiment: different species were simply sampled at different
  times, and their tool required one time grid per experiment, so the data had
  to be split. That is exactly the limitation this work removes - a dataset has
  one independent column, so species measured at different times cannot share
  one, however much they belong together.

  What this test is for is structural: five differently-shaped sets fit
  simultaneously, the residual vector comes out the expected length, and every
  set is reported on. B2's known non-identifiability is NOT a criterion here -
  the single-experiment fit in B2SmokeTest already establishes that, and it is
  not what step 2 changes. }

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
  ExpectedResiduals = 110;   { 56 + 11 + 8 + 15 + 20 }

  { The same 8 parameters B2SmokeTest fits, so the two are comparable. }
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


function totalResiduals : integer;
var
  i : integer;
begin
  result := 0;
  for i := 0 to dataSets.Count - 1 do
      if dataSets[i].Enabled then
         result := result + dataSets[i].residualCount;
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
      if p = nil then
         begin WriteLn ('  FAIL  parameter not found: ', FitIds[i]); Continue; end;
      nominal[i]        := p.InitialGuess;      { synced from the model = nominal }
      p.Fit             := true;
      p.LowerBound      := nominal[i] / 10;
      p.UpperBound      := nominal[i] * 10;
      p.InitialGuess    := nominal[i] * 1.5;    { perturbed start }
      p.GuessOverridden := true;
      end;
end;


var
  errMsg    : string;
  baseDir   : string;
  symbols   : TStringList;
  ds        : TFitDataSet;
  fit       : TFitResult;
  sw        : TStopwatch;
  i, c      : integer;
  mapped    : integer;
  totalPts  : integer;
  worst     : integer;
  recovered : integer;
  est       : TParameterEstimate;
  ratio     : double;

begin
  try
    WriteLn ('=== B2 multi-dataset fit (spec S13 step 2) ===');
    WriteLn;

    if not TModelManager.initialiseLibraries (errMsg) then
       begin WriteLn ('FAIL library start-up: ', errMsg); Halt (1); end;

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      WriteLn ('[1] Model');
      if not model.loadFromFile (baseDir + 'SBML\b2.xml') then
         begin WriteLn ('FAIL model load: ', model.LastError); Halt (1); end;
      params.syncFromModel (model);
      WriteLn (Format ('    %d global parameters', [params.Count]));

      // --- five datasets, one per file ------------------------------------
      WriteLn;
      WriteLn ('[2] Datasets');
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

            mapped := 0;
            for c := 0 to ds.ColumnCount - 1 do
                if ds.Columns[c].isMapped then Inc (mapped);

            WriteLn (Format ('    %-14s %2d rows, %d/%d columns mapped, %3d residuals',
                             [ds.Name, ds.PointCount, mapped, ds.ColumnCount,
                              ds.residualCount]));
            end;
      finally
        symbols.Free;
      end;

      check ('five datasets loaded', dataSets.Count = 5);
      totalPts := totalResiduals;
      WriteLn (Format ('    total: %d residuals', [totalPts]));
      check (Format ('the residual vector is %d long', [ExpectedResiduals]),
             totalPts = ExpectedResiduals);

      { The whole point: no two files share a column, and the row counts differ.
        A single dataset could not hold this. }
      check ('the sets really do differ in shape',
             (dataSets[0].PointCount <> dataSets[1].PointCount) and
             (dataSets[0].ColumnCount <> dataSets[4].ColumnCount));

      // --- the fit ---------------------------------------------------------
      WriteLn;
      WriteLn ('[3] Fitting 8 parameters against all five sets');
      selectFitSubset;

      check ('the engine considers the problem ready', engine.readyToFit (okLevenbergMarquardt, errMsg));
      if errMsg <> '' then WriteLn ('        ', errMsg);

      sw  := TStopwatch.StartNew;
      fit := engine.runFit (okLevenbergMarquardt, 60, 1E-8);
      sw.Stop;
      try
        check ('the fit ran', fit.Succeeded);
        if not fit.Succeeded then
           begin WriteLn ('        ', fit.StatusMessage); Halt (1); end;

        WriteLn (Format ('    %s', [fit.summary]));
        WriteLn (Format ('    wall clock %.1f s', [sw.Elapsed.TotalSeconds]));

        check ('every observation was used',
               fit.ObservationCount = ExpectedResiduals);

        // --- per-dataset reporting ---------------------------------------
        WriteLn;
        WriteLn ('[4] Per-dataset breakdown');
        check ('a breakdown was produced', Length (fit.DataSetStats) = 5);

        worst := 0;
        for i := 0 to High (fit.DataSetStats) do
            begin
            WriteLn (Format ('    %-14s %3d pts   SSR %12.5g   RMSE %10.4g   %5.1f%% of the fit',
                             [fit.DataSetStats[i].Name,
                              fit.DataSetStats[i].PointCount,
                              fit.DataSetStats[i].SumOfSquares,
                              fit.DataSetStats[i].RMSE,
                              fit.DataSetStats[i].Share]));
            if fit.DataSetStats[i].Share > fit.DataSetStats[worst].Share then
               worst := i;
            end;

        check ('the shares add up to 100%',
               Abs (100 - (fit.DataSetStats[0].Share + fit.DataSetStats[1].Share +
                           fit.DataSetStats[2].Share + fit.DataSetStats[3].Share +
                           fit.DataSetStats[4].Share)) < 0.01);
        WriteLn (Format ('    dominant set: %s at %.1f%%',
                         [fit.DataSetStats[worst].Name,
                          fit.DataSetStats[worst].Share]));

        // --- parameter recovery ------------------------------------------
        WriteLn;
        WriteLn ('[5] Parameter recovery (started at 1.5x nominal)');
        recovered := 0;
        for i := 0 to High (FitIds) do
            begin
            est := fit.findEstimate (FitIds[i]);
            if est = nil then Continue;
            ratio := est.FittedValue / nominal[i];
            WriteLn (Format ('    %-10s nominal %12.5g   fitted %12.5g   x%.3f',
                             [FitIds[i], nominal[i], est.FittedValue, ratio]));
            if Abs (ratio - 1) < 0.10 then
               Inc (recovered);
            end;
        WriteLn (Format ('    %d of %d within 10%% of nominal', [recovered, Length (FitIds)]));
      finally
        fit.Free;
      end;

      // --- switching a set off ---------------------------------------------
      WriteLn;
      WriteLn ('[6] Disabling a dataset removes it from the fit');
      dataSets[0].Enabled := false;
      WriteLn (Format ('    with chass_exp_1 off: %d residuals (was %d)',
                       [totalResiduals, ExpectedResiduals]));
      check ('the residual count dropped by that set''s 56',
             totalResiduals = ExpectedResiduals - 56);
      check ('the problem is still fittable', engine.readyToFit (okLevenbergMarquardt, errMsg));

      dataSets[0].Enabled := true;
      check ('and switching it back on restores it', totalResiduals = ExpectedResiduals);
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
