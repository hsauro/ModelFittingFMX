program B2SmokeTest;

{ BioPreDyn-Bench B2 (Chassagnole E. coli central carbon metabolism) smoke test
  + recovery fit, headless, against the real RoadRunner/libantimony.

  Stages:
    1. Load b2.xml (SBML -> Antimony round-trip), report model size.
    2. Load experiment chass_exp_1.csv, auto-map the 4 observed species.
    3. Simulate at nominal parameters over the data's (non-uniform) time grid;
       time one simulation; print observed vs model and the nominal SSR.
    4. Recovery fit: perturb a sensitive 8-parameter subset, fit it back with
       Levenberg-Marquardt, Nelder-Mead, and the new global DE (jDE). The DE run
       also prototypes the engine -> scalar-cost adapter the app will need.

  Because the CSV is pseudo-experimental data generated from the nominal model,
  the model already fits at nominal; a good fit should drive the perturbed SSR
  back down to the nominal (noise-floor) SSR and pull the parameters back toward
  their nominal values. }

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
  uFitResult in '..\uFitResult.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
  uOptimizerBase in '..\Optimizers\uOptimizerBase.pas',
  uLinearAlgebra in '..\Optimizers\uLinearAlgebra.pas',
  uNelderMead in '..\Optimizers\uNelderMead.pas',
  uMarquardt in '..\Optimizers\uMarquardt.pas',
  uFittingEngine in '..\uFittingEngine.pas',
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uDifferentialEvolution in '..\Optimizers\Global\uDifferentialEvolution.pas',
  uParticleSwarm in '..\Optimizers\Global\uParticleSwarm.pas',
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
  { The 8 parameters we perturb and fit back - Vmax (rmax*) and key Km of the
    reactions feeding the four observed metabolites (PEP, G6P, PYR, F6P). }
  FitIds : array [0..7] of string =
    ('rmaxPGI', 'rmaxPFK', 'rmaxPK', 'rmaxENO', 'rmaxPTS',
     'KPGIg6p', 'KPKpep', 'KPFKf6ps');

var
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;

  nominal  : array [0..7] of double;   { true values, for the recovery check }


function activeSet : TFitDataSet;
begin
  Result := dataSets[0];
end;


{ Uniform sum of squares of (observed - model) at the observation times, using
  whatever parameter guesses are currently in the table. }
function currentSSR : double;
var
  curve : TModelCurve;
  c, r  : Integer;
begin
  Result := 0;
  curve := engine.evaluateAtObservations (activeSet);
  if curve = nil then
     Exit (NaN);
  try
    for c := 0 to activeSet.ColumnCount - 1 do
        begin
        if not activeSet.Columns[c].isMapped then Continue;
        if not curve.hasSeries (c) then Continue;
        for r := 0 to activeSet.PointCount - 1 do
            if not activeSet.isMissing (c, r) then
               Result := Result + Sqr (activeSet.Columns[c].Values[r] - curve.Y[c][r]);
        end;
  finally
    curve.Free;
  end;
end;


procedure selectFitSubset;
var
  i : Integer;
  p : TFitParameter;
begin
  { Hold everything fixed, then enable just our subset. }
  for i := 0 to params.Count - 1 do
      params[i].Fit := false;

  for i := 0 to High (FitIds) do
      begin
      p := params.find (FitIds[i]);
      if p = nil then
         begin
         WriteLn ('  FAIL  parameter not found: ', FitIds[i]);
         Continue;
         end;
      nominal[i]      := p.InitialGuess;              { synced = nominal }
      p.Fit           := true;
      p.LowerBound    := nominal[i] / 10;
      p.UpperBound    := nominal[i] * 10;
      p.InitialGuess  := nominal[i] * 1.5;            { perturbed start }
      p.GuessOverridden := true;
      end;
end;


{ Reset EVERY parameter (all 116) to its nominal value, not just the fitted
  subset. Essential between fits: otherwise the ~108 held parameters keep
  whatever the previous optimizer left them at, so each fit would solve a
  different (polluted) problem - and two good global optimizers would then agree
  with each other but on the wrong background. This puts every fit on the same
  clean nominal background. }
procedure resetAllToNominal;
var
  i : Integer;
begin
  for i := 0 to params.Count - 1 do
      begin
      params[i].InitialGuess := params[i].OriginalValue;
      params[i].Fit          := false;
      end;
  engine.restoreOriginalValues;
end;


procedure reportRecovery (const caption : string);
var
  i : Integer;
  p : TFitParameter;
  v : double;
begin
  WriteLn ('  ', caption, ' recovered vs nominal:');
  for i := 0 to High (FitIds) do
      begin
      p := params.find (FitIds[i]);
      if (p = nil) or not p.HasResult then Continue;
      v := p.FittedValue;
      WriteLn (Format ('     %-10s nominal %12.5g   fitted %12.5g   ratio %6.3f',
               [FitIds[i], nominal[i], v, v / nominal[i]]));
      end;
end;


procedure runEngineFit (kind : TOptimizerKind; const caption : string);
var
  fit : TFitResult;
  sw  : TStopwatch;
begin
  resetAllToNominal;
  selectFitSubset;   { re-perturb to the same start for a fair comparison }

  sw  := TStopwatch.StartNew;
  fit := engine.runFit (kind, 300, 1E-9);
  sw.Stop;
  try
    { Push the fitted values from the result back onto the parameters (the app
      does this via applyResultToParameters) so reportRecovery can read them. }
    engine.applyResultToParameters (fit);
    WriteLn (Format ('  %-18s  SSR %.6g   %d iter   %.0f ms   converged=%s',
             [caption, fit.SumOfSquares, fit.Iterations, sw.Elapsed.TotalMilliseconds,
              BoolToStr (fit.Converged, True)]));
    reportRecovery (caption);
  finally
    fit.Free;
  end;
end;


{ A global optimizer (DE or PSO) via a scalar-cost adapter over the engine - a
  prototype of what the app's uFittingEngine integration will wrap. Sets the
  subset's guesses from the trial vector, simulates at the observation times,
  returns the SSR. }
procedure runGlobalFit (const opt : IGlobalOptimizer; const caption : string);
var
  i       : Integer;
  lo, hi  : TArray<double>;
  bounds  : TBounds;
  opts    : TGlobalOptimizerOptions;
  res     : TOptimizerResult;
  cost    : TCostFunction;
  sw      : TStopwatch;
begin
  resetAllToNominal;
  selectFitSubset;

  SetLength (lo, Length (FitIds));
  SetLength (hi, Length (FitIds));
  for i := 0 to High (FitIds) do
      begin
      lo[i] := nominal[i] / 10;
      hi[i] := nominal[i] * 10;
      end;
  bounds := TBounds.Create (lo, hi);

  cost :=
    function (const x : TDoubleArray) : double
    var
      k  : Integer;
      pp : TFitParameter;
    begin
      for k := 0 to High (FitIds) do
          begin
          pp := params.find (FitIds[k]);
          if pp <> nil then pp.InitialGuess := x[k];
          end;
      Result := currentSSR;
    end;

  opts := TGlobalOptimizerOptions.Default;
  opts.MaxEvaluations := 4000;
  opts.Seed           := 42;
  opts.Parallel       := false;   { one shared RoadRunner instance - keep serial }

  sw := TStopwatch.StartNew;
  res := opt.Minimize (cost, bounds, opts);
  sw.Stop;

  WriteLn (Format ('  %-18s  SSR %.6g   %d evals   %.0f ms',
           [caption, res.BestCost, res.Evaluations, sw.Elapsed.TotalMilliseconds]));
  WriteLn ('  ', caption, ' recovered vs nominal:');
  for i := 0 to High (FitIds) do
      WriteLn (Format ('     %-10s nominal %12.5g   fitted %12.5g   ratio %6.3f',
               [FitIds[i], nominal[i], res.BestParams[i], res.BestParams[i] / nominal[i]]));
end;

// ---------------------------------------------------------------------------

var
  errMsg   : string;
  baseDir  : string;
  modelPath, dataPath : string;
  symbols  : TStringList;
  curve    : TModelCurve;
  sw       : TStopwatch;
  c, r     : Integer;
  mapped   : Integer;
  nomSSR, pertSSR : double;
begin
  try
    WriteLn ('BioPreDyn-Bench B2 - smoke test + recovery fit');
    WriteLn ('==============================================');

    if not TModelManager.initialiseLibraries (errMsg) then
       begin WriteLn ('FAIL library start-up: ', errMsg); Halt (1); end;

    baseDir   := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';
    modelPath := baseDir + 'SBML\b2.xml';
    dataPath  := baseDir + 'COPASI\chass_exp_1.csv';

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    dataSets.Add (TFitDataSet.Create);
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      // --- Stage 1: model load -------------------------------------------
      WriteLn; WriteLn ('[1] Loading model: ', modelPath);
      sw := TStopwatch.StartNew;
      if not model.loadFromFile (modelPath) then
         begin WriteLn ('FAIL model load: ', model.LastError); Halt (1); end;
      sw.Stop;
      params.syncFromModel (model);
      WriteLn (Format ('    loaded in %.0f ms; %d global parameters',
               [sw.Elapsed.TotalMilliseconds, params.Count]));
      WriteLn (Format ('    Antimony round-trip: %d chars in the editor text',
               [Length (model.AntimonyText)]));

      // --- Stage 2: data + mapping ---------------------------------------
      WriteLn; WriteLn ('[2] Loading data: ', dataPath);
      if not activeSet.loadFromCSVFile (dataPath, errMsg) then
         begin WriteLn ('FAIL data load: ', errMsg); Halt (1); end;
      activeSet.Kind      := dsTimeCourse;
      activeSet.Weighting := wmUniform;

      symbols := model.getTimeCourseSymbols;
      try
        activeSet.autoMapColumns (symbols);
      finally
        symbols.Free;
      end;

      mapped := 0;
      WriteLn (Format ('    %d points, %d columns:', [activeSet.PointCount, activeSet.ColumnCount]));
      for c := 0 to activeSet.ColumnCount - 1 do
          begin
          WriteLn (Format ('      %-8s -> %s', [activeSet.Columns[c].Header,
                   activeSet.Columns[c].Symbol]));
          if activeSet.Columns[c].isMapped then Inc (mapped);
          end;
      WriteLn (Format ('    %d of %d columns auto-mapped', [mapped, activeSet.ColumnCount]));

      // --- Stage 3: nominal simulation -----------------------------------
      WriteLn; WriteLn ('[3] Simulating at nominal parameters');
      sw := TStopwatch.StartNew;
      curve := engine.buildPreviewCurve (activeSet);
      sw.Stop;
      if curve = nil then
         begin WriteLn ('FAIL preview: ', engine.LastError); Halt (1); end;
      try
        WriteLn (Format ('    one simulation: %.1f ms over %d preview points',
                 [sw.Elapsed.TotalMilliseconds, curve.PointCount]));
      finally
        curve.Free;
      end;

      curve := engine.evaluateAtObservations (activeSet);
      try
        WriteLn ('    observed vs model at a few times:');
        for r := 0 to activeSet.PointCount - 1 do
            if r mod 4 = 0 then
               begin
               Write (Format ('      t=%7.2f', [activeSet.Independent[r]]));
               for c := 0 to activeSet.ColumnCount - 1 do
                   Write (Format ('   %s obs %6.3f mdl %6.3f',
                          [activeSet.Columns[c].Header,
                           activeSet.Columns[c].Values[r], curve.Y[c][r]]));
               WriteLn;
               end;
      finally
        curve.Free;
      end;

      nomSSR := currentSSR;
      WriteLn (Format ('    nominal SSR (noise floor): %.6g', [nomSSR]));

      // --- Stage 4: recovery fit -----------------------------------------
      WriteLn; WriteLn ('[4] Recovery fit of ', Length (FitIds), ' parameters (perturbed to 1.5x nominal)');
      selectFitSubset;
      pertSSR := currentSSR;
      WriteLn (Format ('    perturbed SSR (starting point): %.6g', [pertSSR]));
      WriteLn;

      runEngineFit (okLevenbergMarquardt, 'Levenberg-Marquardt');
      WriteLn;
      runEngineFit (okNelderMead, 'Nelder-Mead');
      WriteLn;
      runGlobalFit (TDifferentialEvolution.Create, 'DE (jDE)');
      WriteLn;
      runGlobalFit (TParticleSwarm.Create, 'PSO');

      WriteLn;
      WriteLn (Format ('Summary: nominal SSR %.4g, perturbed %.4g. A good fit returns to ~nominal.',
               [nomSSR, pertSSR]));
    finally
      engine.Free;
      dataSets.Free;
      params.Free;
      model.Free;
    end;
  except
    on E: Exception do
       begin WriteLn ('EXCEPTION ', E.ClassName, ': ', E.Message); Halt (2); end;
  end;
end.
