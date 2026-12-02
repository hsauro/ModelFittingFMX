program BootstrapProbe;

{ Diagnostic, not a test. Why is the bootstrap standard deviation coming back
  about 20% below Levenberg-Marquardt's covariance standard error on the
  three-parameter model?

  Varies one thing at a time:
    - replicate count      is it just a noisy sd from 60 draws?
    - noise realisation    is it this one dataset?
    - residual inflation   is the sqrt(n/(n-p)) correction the wrong size?
    - number of points     does it close as n grows, i.e. is it asymptotic? }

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

var
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;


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

  ds    := dataSets[0];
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
      if p = nil then continue;
      p.Fit := true;
      p.InitialGuess := guesses[i];
      p.LowerBound := 0.001;
      p.UpperBound := 10.0;
      end;
end;


{ One condition, reported as the ratio of bootstrap sd to LM standard error for
  each parameter. }
procedure trial (const label_ : string;
                 points, replicates, noiseSeed : integer;
                 sigma : double; inflate : boolean;
                 weighting : TWeightingMode);
var
  fit   : TFitResult;
  boot  : TBootstrapResult;
  opts  : TBootstrapOptions;
  s     : TBootstrapStat;
  est   : TParameterEstimate;
  i     : integer;
  line  : string;
begin
  generateData (points, 12.0, sigma, noiseSeed);
  dataSets[0].Weighting := weighting;
  selectForFitting (['k1', 'k2', 'k3'], [0.5, 0.5, 0.35]);

  fit := engine.runFit (okLevenbergMarquardt, 200, 1E-10);
  try
    if not fit.Succeeded then
       begin
       WriteLn (label_, ': fit failed - ', fit.StatusMessage);
       exit;
       end;

    opts                  := TBootstrapOptions.Default;
    opts.Replicates       := replicates;
    opts.Seed             := 20260727;
    opts.InflateResiduals := inflate;

    boot := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-10, opts, nil);
    try
      if boot = nil then
         begin
         WriteLn (label_, ': bootstrap failed - ', engine.LastError);
         exit;
         end;

      line := '';
      for i := 0 to boot.ParameterCount - 1 do
          begin
          s   := boot.statFor (i);
          est := fit.findEstimate (s.Id);
          if (est = nil) or not est.HasStandardError or (est.StandardError = 0) then
             continue;
          line := line + Format ('  %s %.3f', [s.Id, s.StdDev / est.StandardError]);
          end;

      WriteLn (Format ('%-42s n=%3d reps=%3d ok=%3d %s',
               [label_, fit.ObservationCount, replicates, boot.Succeeded, line]));
    finally
      boot.Free;
    end;
  finally
    fit.Free;
  end;
end;


{ The ground truth. "How much would the fitted value move if the experiment were
  repeated" is not a matter of opinion - it can be measured directly by actually
  repeating the experiment. Generates `datasets` fresh noisy datasets from the
  TRUE parameters, fits each, and reports the spread of the answers, alongside
  the average of what LM's covariance claimed and what the bootstrap claimed.

  Whichever of the two is further from this column is the one that is wrong. }
procedure monteCarlo (points, trials : integer; sigma : double;
                      weighting : TWeightingMode);
var
  fit    : TFitResult;
  boot   : TBootstrapResult;
  opts   : TBootstrapOptions;
  est    : TParameterEstimate;
  s      : TBootstrapStat;
  values : array [0..2] of TArray<double>;
  seArr  : array [0..2] of TArray<double>;
  bsArr  : array [0..2] of TArray<double>;
  ids    : array [0..2] of string;
  d, i   : integer;
begin
  ids[0] := 'k1'; ids[1] := 'k2'; ids[2] := 'k3';
  for i := 0 to 2 do
      begin
      SetLength (values[i], 0);
      SetLength (seArr[i], 0);
      SetLength (bsArr[i], 0);
      end;

  for d := 1 to trials do
      begin
      generateData (points, 12.0, sigma, 1000 + d);
      dataSets[0].Weighting := weighting;
      selectForFitting (['k1', 'k2', 'k3'], [0.5, 0.5, 0.35]);

      fit := engine.runFit (okLevenbergMarquardt, 200, 1E-10);
      try
        if not fit.Succeeded then
           continue;

        for i := 0 to 2 do
            begin
            est := fit.findEstimate (ids[i]);
            if est = nil then continue;
            SetLength (values[i], Length (values[i]) + 1);
            values[i][High (values[i])] := est.FittedValue;
            if est.HasStandardError then
               begin
               SetLength (seArr[i], Length (seArr[i]) + 1);
               seArr[i][High (seArr[i])] := est.StandardError;
               end;
            end;

        { A bootstrap on a subset of the datasets only - 40 replicates each is
          plenty to average over many datasets, and doing it on all of them
          would take minutes for no extra information. }
        if d <= 40 then
           begin
           opts                  := TBootstrapOptions.Default;
           opts.Replicates       := 40;
           opts.Seed             := 500 + d;
           opts.InflateResiduals := true;

           boot := engine.runBootstrap (fit, okLevenbergMarquardt, 200, 1E-10,
                                        opts, nil);
           try
             if boot <> nil then
                for i := 0 to boot.ParameterCount - 1 do
                    begin
                    s := boot.statFor (i);
                    if s.Id <> ids[i] then continue;
                    SetLength (bsArr[i], Length (bsArr[i]) + 1);
                    bsArr[i][High (bsArr[i])] := s.StdDev;
                    end;
           finally
             boot.Free;
           end;
           end;
      finally
        fit.Free;
      end;
      end;

  WriteLn (Format ('%d datasets of %d points, sigma %.2f',
           [trials, points, sigma]));
  WriteLn ('       true sd    mean LM se   mean boot sd   LM/true   boot/true');
  for i := 0 to 2 do
      if (Length (values[i]) > 2) and (Length (seArr[i]) > 0)
         and (Length (bsArr[i]) > 0) then
         WriteLn (Format ('  %-3s %10.6f %12.6f %14.6f %9.3f %11.3f',
                  [ids[i],
                   StdDev (values[i]), Mean (seArr[i]), Mean (bsArr[i]),
                   Mean (seArr[i]) / StdDev (values[i]),
                   Mean (bsArr[i]) / StdDev (values[i])]));
end;


var
  errMsg : string;
begin
  if not TModelManager.initialiseLibraries (errMsg) then
     begin
     WriteLn ('library start-up: ', errMsg);
     Halt (1);
     end;

  model    := TModelManager.Create;
  params   := TFitParameterList.Create;
  dataSets := TFitDataSetList.Create;
  dataSets.Add (TFitDataSet.Create);
  engine   := TFittingEngine.Create (model, dataSets, params);
  try
    params.syncFromModel (model);
    WriteLn ('ratio = bootstrap sd / LM standard error; 1.000 is agreement');
    WriteLn;

    WriteLn ('-- replicate count (is 60 draws simply too few?) --');
    trial ('60 replicates',   25,  60, 7, 0.15, true, wmMeanSquare);
    trial ('200 replicates',  25, 200, 7, 0.15, true, wmMeanSquare);
    trial ('600 replicates',  25, 600, 7, 0.15, true, wmMeanSquare);

    WriteLn;
    WriteLn ('-- noise realisation (is it this one dataset?) --');
    trial ('seed 7',   25, 200,  7, 0.15, true, wmMeanSquare);
    trial ('seed 21',  25, 200, 21, 0.15, true, wmMeanSquare);
    trial ('seed 99',  25, 200, 99, 0.15, true, wmMeanSquare);

    WriteLn;
    WriteLn ('-- residual inflation --');
    trial ('inflation on',  25, 200, 7, 0.15, true,  wmMeanSquare);
    trial ('inflation off', 25, 200, 7, 0.15, false, wmMeanSquare);

    WriteLn;
    WriteLn ('-- weighting mode --');
    trial ('mean-square weighting', 25, 200, 7, 0.15, true, wmMeanSquare);
    trial ('uniform weighting',     25, 200, 7, 0.15, true, wmUniform);

    WriteLn;
    WriteLn ('-- number of points (does it close as n grows?) --');
    trial ('25 points',  25, 200, 7, 0.15, true, wmMeanSquare);
    trial ('50 points',  50, 200, 7, 0.15, true, wmMeanSquare);
    trial ('100 points', 100, 200, 7, 0.15, true, wmMeanSquare);

    WriteLn;
    WriteLn ('-- noise level --');
    trial ('sigma 0.05', 25, 200, 7, 0.05, true, wmMeanSquare);
    trial ('sigma 0.15', 25, 200, 7, 0.15, true, wmMeanSquare);
    trial ('sigma 0.40', 25, 200, 7, 0.40, true, wmMeanSquare);

    WriteLn;
    WriteLn ('== ground truth: repeat the experiment and look ==');
    monteCarlo (25, 300, 0.15, wmMeanSquare);
  finally
    engine.Free;
    dataSets.Free;
    params.Free;
    model.Free;
  end;
end.

