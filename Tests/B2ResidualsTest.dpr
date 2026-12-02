program B2ResidualsTest;

{ Spec S13 step 4, the half that can be tested headlessly: per-dataset residual
  storage.

  The bug this closes. TFitResult.Residuals has always held EVERY active set's
  columns, concatenated with set 0's first - that is how the headline statistics
  come out covering the whole problem. What was missing was the BOUNDARIES, so a
  caller could only read from the start of the array and had to assume the dataset
  it cared about was the first one. The residual plot did exactly that, and
  therefore drew set 0's residuals whichever dataset was selected: with five B2
  sets loaded, four of them displayed another set's numbers under their own name.

  TFitResult.residualColumn (setIndex, column) is the fix. What is checked here:

  - every dataset's block is reachable, and has the right shape for THAT dataset
    (B2's five sets have 4, 1, 1, 1 and 2 columns and 14, 11, 8, 15 and 10 rows,
    so a block belonging to the wrong set is detectable by shape alone);
  - the residuals really are that dataset's, verified by re-deriving each set's
    sum of squares from its own block and matching it against the per-dataset
    breakdown the engine reported independently;
  - a column index outside a set's block is refused rather than answered with the
    neighbouring set's numbers, which is the specific failure the boundaries
    exist to prevent;
  - the flat Residuals array still starts with set 0, so nothing that read it the
    old way changed meaning. }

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

  { Per B2 file: mapped columns and rows. A residual block from the wrong set
    fails on one or the other. }
  ExpectedColumns : array [0..4] of integer = (4, 1, 1, 1, 2);
  ExpectedRows    : array [0..4] of integer = (14, 11, 8, 15, 10);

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


var
  errMsg   : string;
  baseDir  : string;
  symbols  : TStringList;
  ds       : TFitDataSet;
  fit      : TFitResult;
  i, c, r  : integer;
  p        : TFitParameter;
  col      : TArray<double>;
  ssr      : double;
  used     : integer;
  mapped   : integer;
  shapesOk : boolean;
  allOk    : boolean;

begin
  try
    WriteLn ('=== B2 per-dataset residuals (spec S13 step 4) ===');
    WriteLn;

    if not TModelManager.initialiseLibraries (errMsg) then
       begin WriteLn ('FAIL library start-up: ', errMsg); Halt (1); end;

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      WriteLn ('[1] Five datasets, one fit');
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

      for i := 0 to High (FitIds) do
          begin
          p := params.find (FitIds[i]);
          if p = nil then Continue;
          nominal[i]        := p.InitialGuess;
          p.Fit             := true;
          p.LowerBound      := nominal[i] / 10;
          p.UpperBound      := nominal[i] * 10;
          p.InitialGuess    := nominal[i] * 1.5;
          p.GuessOverridden := true;
          end;

      fit := engine.runFit (okLevenbergMarquardt, 40, 1E-8);
      try
        check ('the fit ran', fit.Succeeded);
        if not fit.Succeeded then
           begin WriteLn ('        ', fit.StatusMessage); Halt (1); end;
        WriteLn (Format ('    %s', [fit.summary]));

        // --- the layout ---------------------------------------------------
        WriteLn;
        WriteLn ('[2] Every dataset has a residual block');
        check ('the layout covers all five datasets', fit.DataSetCount = 5);
        { The names are whatever the datasets are called at the time of the fit -
          loadFromCSVFile names a set after the file it came from, which overrides
          the name set above. Checked against the datasets themselves rather than
          against literals, so this states the contract (the layout names the sets
          in FActiveSets order) instead of restating the loader's behaviour. }
        check ('and names them, in the order they were fitted',
               (Length (fit.DataSetNames) = 5) and
               (fit.DataSetNames[0] = dataSets[0].Name) and
               (fit.DataSetNames[4] = dataSets[4].Name));

        { Before this work the only reachable block was the first one, and it was
          reached by indexing Residuals directly. That still has to work. }
        check ('the flat array still starts with set 0, so old readers are unchanged',
               (Length (fit.Residuals) > 0) and
               (Length (fit.residualColumn (0, 0)) = Length (fit.Residuals[0])));

        // --- shapes -------------------------------------------------------
        WriteLn;
        WriteLn ('[3] Each block has ITS dataset''s shape, not the first one''s');
        shapesOk := true;
        for i := 0 to dataSets.Count - 1 do
            begin
            ds     := dataSets[i];
            mapped := 0;
            for c := 0 to ds.ColumnCount - 1 do
                begin
                col := fit.residualColumn (i, c);
                if Length (col) = 0 then
                   continue;
                Inc (mapped);
                if Length (col) <> ExpectedRows[i] then
                   begin
                   shapesOk := false;
                   WriteLn (Format ('        set %d column %d has %d rows, expected %d',
                                    [i, c, Length (col), ExpectedRows[i]]));
                   end;
                end;

            WriteLn (Format ('    %-14s %d block(s) of %d rows',
                             [ds.Name, mapped, ExpectedRows[i]]));
            if mapped <> ExpectedColumns[i] then
               begin
               shapesOk := false;
               WriteLn (Format ('        expected %d block(s)', [ExpectedColumns[i]]));
               end;
            end;
        check ('every block matches its own dataset''s shape', shapesOk);

        { The decisive one. Sets 2, 3 and 4 have a single column each, while set 0
          has four - so if the boundaries were ignored and every set read from the
          top, these would come back with set 0's 14 rows instead of their own. }
        check ('a one-column set does not report set 0''s four columns',
               (Length (fit.residualColumn (1, 0)) = 11) and
               (Length (fit.residualColumn (1, 1)) = 0));

        // --- the numbers belong to the right dataset ----------------------
        WriteLn;
        WriteLn ('[4] Each block''s numbers are that dataset''s');
        WriteLn ('    (its sum of squares re-derived from the block, against the');
        WriteLn ('     per-dataset breakdown the engine reported separately)');
        allOk := true;
        for i := 0 to High (fit.DataSetStats) do
            begin
            ds   := dataSets[i];
            ssr  := 0;
            used := 0;
            for c := 0 to ds.ColumnCount - 1 do
                begin
                col := fit.residualColumn (i, c);
                for r := 0 to Length (col) - 1 do
                    begin
                    if IsNan (col[r]) or ds.isMissing (c, r) then
                       continue;
                    ssr := ssr + Sqr (col[r]);
                    Inc (used);
                    end;
                end;

            WriteLn (Format ('    %-14s %3d points, SSR from block %12.6g, reported %12.6g',
                             [ds.Name, used, ssr, fit.DataSetStats[i].SumOfSquares]));

            if (used <> fit.DataSetStats[i].PointCount) or
               (Abs (ssr - fit.DataSetStats[i].SumOfSquares) >
                1E-9 * Max (1, Abs (fit.DataSetStats[i].SumOfSquares))) then
               allOk := false;
            end;
        check ('every dataset''s block reproduces its reported sum of squares', allOk);

        { And they are genuinely different numbers - a test that passed because
          every set returned the same block would be worthless. }
        check ('the blocks are not all the same data',
               fit.residualColumn (0, 0)[0] <> fit.residualColumn (1, 0)[0]);

        // --- boundaries are enforced --------------------------------------
        WriteLn;
        WriteLn ('[5] Out-of-range asks are refused, not answered with a neighbour''s');
        check ('a column past set 1''s single block is empty',
               Length (fit.residualColumn (1, 5)) = 0);
        check ('a dataset index past the end is empty',
               Length (fit.residualColumn (5, 0)) = 0);
        check ('a negative index is empty',
               (Length (fit.residualColumn (-1, 0)) = 0) and
               (Length (fit.residualColumn (0, -1)) = 0));
      finally
        fit.Free;
      end;

      // --- single dataset -------------------------------------------------
      WriteLn;
      WriteLn ('[6] A single-dataset fit still behaves as it always did');
      for i := 1 to dataSets.Count - 1 do
          dataSets[i].Enabled := false;

      fit := engine.runFit (okLevenbergMarquardt, 20, 1E-8);
      try
        check ('the fit ran', fit.Succeeded);
        check ('the layout has one entry', fit.DataSetCount = 1);
        check ('and its block is the flat array',
               Length (fit.residualColumn (0, 0)) = Length (fit.Residuals[0]));
        check ('there is no second dataset to read',
               Length (fit.residualColumn (1, 0)) = 0);
      finally
        fit.Free;
      end;

      { The fallback for a result with no layout - what a project read back from
        disk looks like, since the file stores the residual matrix but not the
        dataset boundaries. Set 0 must still resolve. }
      WriteLn;
      WriteLn ('[7] A result with no layout (as loaded from a project file)');
      fit := TFitResult.Create;
      try
        fit.setResiduals ([[1.0, 2.0, 3.0], [4.0, 5.0]]);
        check ('set 0 reads the matrix as before',
               (Length (fit.residualColumn (0, 0)) = 3) and
               (fit.residualColumn (0, 1)[1] = 5.0));
        check ('and no other set is invented',
               Length (fit.residualColumn (1, 0)) = 0);
      finally
        fit.Free;
      end;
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
