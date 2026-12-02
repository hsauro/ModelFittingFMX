program TestBootstrapFit;

{ Spec S11.2c: bootstrapping with a real model in the loop.

  TestBootstrap covers the arithmetic without a simulator. What is left, and what
  only a model can answer, is whether the whole loop actually measures anything:
  resample, re-fit, collect, repeat.

  The decisive test is the same one that validated profile likelihood - measure
  the answer against an INDEPENDENT standard. Data is generated with Gaussian
  noise of a known sigma, so Levenberg-Marquardt's covariance standard error is
  a legitimate second opinion here: the model is well determined and the noise
  really is what the covariance assumes.

  EXPECT ABOUT 0.8, NOT 1.0. The two do not agree closely on a problem this
  small, and that is not a fault in either. Measured against the actual truth -
  300 repeated experiments, in Tests\BootstrapProbe.dpr - the bootstrap comes out
  6-9% narrow and the covariance 8-14% wide, which compounds to a ratio near 0.8.
  Both close as the number of observations grows. The band checked below is
  therefore deliberately wide: it is there to catch a bootstrap measuring
  something else entirely, which is what a factor of two would mean, not to
  demand agreement the statistics do not support.

  The other tests guard the failure modes that would be silent: a bootstrap
  leaving resampled data behind, a bootstrap moving the user's guesses, and
  intervals that look like an answer when nothing was resampled at all.

  A three-parameter model with 25 points fits in a few milliseconds, so 60
  replicates run in about a second. Nothing here needs B2. }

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
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uBootstrap in '..\Optimizers\uBootstrap.pas',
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

  { Noise standard deviation, in the units of the data. S1 and S2 both run to
    roughly 6-7 here, so 0.15 is a few percent - visible, but not enough to make
    the fit itself unreliable. }
  NoiseSigma = 0.15;

type
  { The replicate callback is a method pointer, so it needs an object. }
  TReplicateSpy = class
    Calls      : integer;
    Failures   : integer;
    StopAfter  : integer;    { 0 = never stop }
    function note (replicate, total : integer; succeeded : boolean) : boolean;
  end;

var
  failures : integer = 0;

  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  spy      : TReplicateSpy;


function TReplicateSpy.note (replicate, total : integer; succeeded : boolean) : boolean;
begin
  Inc (Calls);
  if not succeeded then
     Inc (Failures);
  result := (StopAfter = 0) or (Calls < StopAfter);
end;


procedure heading (const text : string);
begin
  WriteLn;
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


{ Data from the model at the true parameters, optionally with Gaussian noise of
  the given sigma added. The noise seed is fixed, so every run of this test sees
  exactly the same dataset and the numbers below are stable. }
procedure generateData (pointCount : integer; timeEnd, sigma : double;
                        noiseSeed : integer);
var
  curve   : TModelCurve;
  ds      : TFitDataSet;
  lines   : TStringList;
  errMsg  : string;
  symbols : TStringList;
  i, c    : integer;
  fmt     : TFormatSettings;
  rng     : TRandom;
begin
  fmt := TFormatSettings.Invariant;
  model.loadFromAntimony (ModelText);

  ds    := activeSet;
  lines := TStringList.Create;
  try
    lines.Add ('time,S1,S2');
    for i := 0 to pointCount - 1 do
        lines.Add (Format ('%.6f,0,0', [timeEnd * i / (pointCount - 1)], fmt));
    ds.loadFromText (lines.Text, 'generated', errMsg);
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
    if curve = nil then
       begin
       WriteLn ('  FAIL  could not generate data: ', engine.LastError);
       Inc (failures);
       exit;
       end;

    rng.Seed (UInt64 (noiseSeed));
    for c := 0 to 1 do
        for i := 0 to ds.PointCount - 1 do
            ds.setObservation (c, i, curve.Y[c][i] + sigma * rng.NextGaussian);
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

      { Wide enough that the fit is never against a limit, so nothing below is
        measuring a bound instead of the data. }
      p.LowerBound := 0.001;
      p.UpperBound := 10.0;
      end;
end;


function options (replicates : integer) : TBootstrapOptions;
begin
  result            := TBootstrapOptions.Default;
  result.Replicates := replicates;
  result.Seed       := 20260727;
end;


// ---------------------------------------------------------------------------

{ The one that matters. }
procedure testAgainstCovariance;
var
  fit    : TFitResult;
  boot   : TBootstrapResult;
  s      : TBootstrapStat;
  est    : TParameterEstimate;
  i      : integer;
  ratio  : double;
  agreed : integer;
begin
  heading ('The bootstrap spread agrees with the covariance standard error');

  generateData (25, 12.0, NoiseSigma, 7);
  selectForFitting (['k1', 'k2', 'k3'], [0.5, 0.5, 0.35]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1E-10);
  try
    check ('the reference fit succeeded', fit.Succeeded);
    if not fit.Succeeded then
       begin
       WriteLn ('        ', fit.StatusMessage);
       exit;
       end;
    WriteLn ('        ', fit.summary);

    boot := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-10,
                                 options (60), nil);
    try
      check ('a bootstrap came back', boot <> nil);
      if boot = nil then
         begin
         WriteLn ('        ', engine.LastError);
         exit;
         end;

      WriteLn (Format ('        %d of %d replicates usable, residuals inflated x%.4f',
               [boot.Succeeded, boot.Requested, boot.Inflation]));
      check ('nearly every replicate converged',
             boot.Succeeded >= Round (0.9 * boot.Requested));
      check ('all three parameters were bootstrapped', boot.ParameterCount = 3);

      agreed := 0;
      for i := 0 to boot.ParameterCount - 1 do
          begin
          s   := boot.statFor (i);
          est := fit.findEstimate (s.Id);
          if (est = nil) or not est.HasStandardError then
             continue;

          ratio := s.StdDev / est.StandardError;
          WriteLn (Format ('        %-4s fitted %.5f   bootstrap sd %.5f   ' +
                           'LM se %.5f   ratio %.3f',
                   [s.Id, s.PointEstimate, s.StdDev, est.StandardError, ratio]));
          WriteLn (Format ('             95%% interval  %.5f .. %.5f   bias %.5f',
                   [s.Lower, s.Upper, s.Bias]));

          { Two estimates of the same quantity, expected to land around 0.8 on a
            problem this small - see the header for the measurement behind that
            number. A factor of two apart would mean one of them is measuring
            something else. }
          if (ratio > 0.5) and (ratio < 2.0) then
             Inc (agreed);

          check (s.Id + ': an interval was produced', s.HasInterval);
          check (s.Id + ': the fitted value is inside its own interval',
                 (s.PointEstimate >= s.Lower) and (s.PointEstimate <= s.Upper));
          check (s.Id + ': no replicate stopped on a bound', s.AtBoundCount = 0);

          { A bias comparable with the spread would mean the percentile interval
            is in the wrong PLACE, not merely the wrong width. }
          check (s.Id + ': bias is small next to the spread',
                 Abs (s.Bias) < 0.5 * s.StdDev);
          end;

      check ('every parameter agrees with the covariance to within a factor of two',
             agreed = boot.ParameterCount);
    finally
      boot.Free;
    end;
  finally
    fit.Free;
  end;
end;


procedure testNoNoiseCollapses;
var
  fit  : TFitResult;
  boot : TBootstrapResult;
  s    : TBootstrapStat;
begin
  heading ('Noise-free data produces an interval of essentially zero width');

  { The sanity check in the other direction. With no scatter there is nothing to
    resample, every replicate is the same dataset, and every replicate must
    return the same answer. An interval with real width here would mean the
    spread is coming from the OPTIMIZER wandering rather than from the data -
    which would quietly inflate every interval this feature ever reports. }
  generateData (25, 12.0, 0.0, 1);
  selectForFitting (['k1', 'k2'], [0.45, 0.55]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1E-12);
  try
    check ('the reference fit succeeded', fit.Succeeded);

    boot := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-12,
                                 options (25), nil);
    try
      check ('a bootstrap came back', boot <> nil);
      if boot = nil then exit;

      s := boot.statFor (0);
      WriteLn (Format ('        k1 %.8f  sd %.3g  interval width %.3g',
               [s.PointEstimate, s.StdDev, s.Upper - s.Lower]));
      check ('the spread is negligible', s.StdDev < 1E-6);
      check ('and so is the interval', (s.Upper - s.Lower) < 1E-5);
    finally
      boot.Free;
    end;
  finally
    fit.Free;
  end;
end;


procedure testLeavesEverythingAsItFoundIt;
var
  fit        : TFitResult;
  boot       : TBootstrapResult;
  before     : TArray<double>;
  guessK1    : double;
  ssrBefore  : double;
  ssrAfter   : double;
  i          : integer;
  same       : integer;
begin
  heading ('A bootstrap is a measurement, not an edit');

  generateData (25, 12.0, NoiseSigma, 3);
  selectForFitting (['k1', 'k2'], [0.5, 0.5]);
  guessK1 := params.find ('k1').InitialGuess;

  { The user's data, exactly as it stands before anything is resampled. }
  SetLength (before, activeSet.PointCount);
  for i := 0 to activeSet.PointCount - 1 do
      before[i] := activeSet.Columns[0].Values[i];

  fit := engine.runFit (okLevenbergMarquardt, 200, 1E-10);
  try
    ssrBefore := fit.SumOfSquares;

    boot := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-10,
                                 options (20), nil);
    try
      check ('the bootstrap ran', (boot <> nil) and (boot.Succeeded > 0));
    finally
      boot.Free;
    end;
  finally
    fit.Free;
  end;

  same := 0;
  for i := 0 to activeSet.PointCount - 1 do
      if before[i] = activeSet.Columns[0].Values[i] then
         Inc (same);
  check ('the user''s data is untouched', same = activeSet.PointCount);

  check ('the user''s initial guess is untouched',
         params.find ('k1').InitialGuess = guessK1);

  { The one that would be silent. If the resampled observations were left in the
    engine, the NEXT ordinary fit would be fitting synthetic data and would
    report a perfectly plausible - and completely wrong - sum of squares. }
  selectForFitting (['k1', 'k2'], [0.5, 0.5]);
  fit := engine.runFit (okLevenbergMarquardt, 200, 1E-10);
  try
    ssrAfter := fit.SumOfSquares;
  finally
    fit.Free;
  end;

  WriteLn (Format ('        SSR before %.10g, after %.10g', [ssrBefore, ssrAfter]));
  check ('a fit run afterwards sees the real data again',
         Abs (ssrAfter - ssrBefore) < 1E-9 * Max (Abs (ssrBefore), 1.0));
end;


procedure testReproducible;
var
  fit    : TFitResult;
  a, b   : TBootstrapResult;
  sa, sb : TBootstrapStat;
begin
  heading ('The same seed gives the same intervals');

  generateData (25, 12.0, NoiseSigma, 11);
  selectForFitting (['k1', 'k2'], [0.5, 0.5]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1E-10);
  try
    a := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-10, options (20), nil);
    b := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-10, options (20), nil);
    try
      check ('both runs produced results', (a <> nil) and (b <> nil));
      if (a = nil) or (b = nil) then exit;

      sa := a.statFor (0);
      sb := b.statFor (0);

      { Reproducibility is the whole reason the seed is stored in the project.
        Asserted exactly: anything less means the seed is not actually
        controlling the draws. }
      check ('the same number of replicates survived', a.Succeeded = b.Succeeded);
      check ('the spread is identical', sa.StdDev = sb.StdDev);
      check ('the interval is identical',
             (sa.Lower = sb.Lower) and (sa.Upper = sb.Upper));
    finally
      a.Free;
      b.Free;
    end;
  finally
    fit.Free;
  end;
end;


procedure testCancellation;
var
  fit  : TFitResult;
  boot : TBootstrapResult;
  s    : TBootstrapStat;
begin
  heading ('Cancelling keeps what it had');

  generateData (25, 12.0, NoiseSigma, 5);
  selectForFitting (['k1', 'k2'], [0.5, 0.5]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1E-10);
  try
    spy.Calls     := 0;
    spy.Failures  := 0;
    spy.StopAfter := 6;

    boot := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-10,
                                 options (100), spy.note);
    try
      check ('a result still came back', boot <> nil);
      if boot = nil then exit;

      check ('it stopped where it was told to', spy.Calls = 6);
      check ('it is marked cancelled', boot.Cancelled);
      check ('the replicates it did finish were kept', boot.Succeeded = 6);

      { Six replicates is well below the minimum, so statistics are reported but
        an interval is not. A partial bootstrap must not produce a number that
        looks like an answer. }
      s := boot.statFor (0);
      check ('but no interval is offered from six replicates', not s.HasInterval);
      check ('and the mean is still there', not IsNan (s.Mean));
    finally
      boot.Free;
    end;
  finally
    spy.StopAfter := 0;
    fit.Free;
  end;
end;


procedure testRefusals;
var
  boot : TBootstrapResult;
  fit  : TFitResult;
  i    : integer;
begin
  heading ('Guards');

  generateData (25, 12.0, NoiseSigma, 2);
  selectForFitting (['k1'], [0.5]);
  fit := engine.runFit (okLevenbergMarquardt, 200, 1E-10);
  try
    boot := engine.runBootstrap (nil, okLevenbergMarquardt, 200, 1E-10,
                                 options (10), nil);
    check ('bootstrapping without a fit is refused', boot = nil);
    check ('and says why', Pos ('completed fit', engine.LastError) > 0);
    boot.Free;

    for i := 0 to params.Count - 1 do
        params[i].Fit := false;

    boot := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-10,
                                 options (10), nil);
    check ('bootstrapping with nothing selected is refused', boot = nil);
    WriteLn ('        ', engine.LastError);
    boot.Free;
  finally
    fit.Free;
  end;
end;


var
  errMsg : string;
begin
  try
    WriteLn ('=== TestBootstrapFit (spec S11.2c) ===');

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
    spy      := TReplicateSpy.Create;
    try
      if not model.loadFromAntimony (ModelText) then
         begin
         WriteLn ('  FAIL  model load: ', model.LastError);
         Halt (1);
         end;
      params.syncFromModel (model);

      testAgainstCovariance;
      testNoNoiseCollapses;
      testLeavesEverythingAsItFoundIt;
      testReproducible;
      testCancellation;
      testRefusals;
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
       begin
       WriteLn (failures, ' CHECK(S) FAILED.');
       ExitCode := 1;
       end;
  except
    on E: Exception do
       begin
       WriteLn ('EXCEPTION  ', E.ClassName, ': ', E.Message);
       ExitCode := 1;
       end;
  end;
end.
