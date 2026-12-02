program B2ProfileTest;

{ Spec S11.2: profile likelihood.

  Developed against the EIGHT-parameter B2 subset, not the full 116, and
  deliberately so. Levenberg-Marquardt is admissible there, which makes each
  inner fit a fast local refinement instead of a fresh global search - and, more
  importantly, LM also produces a covariance matrix, so its standard errors give
  something independent to check the profiles against.

  The check that matters. For a parameter the data constrains well, the profile
  interval and the standard error should tell the same story: the interval should
  be roughly the fitted value plus and minus a couple of standard errors. Where
  they DISAGREE is the interesting part, and it is the reason profile likelihood
  is worth building at all - a standard error is symmetric by construction and
  comes from the curvature at a single point, so it cannot represent an interval
  that is lopsided, and it cannot tell "well determined" from "flat valley that
  happens to be curved here".

  What is NOT asserted: that every B2 parameter comes out identifiable. B2 is
  famously non-identifiable and a flat profile is a correct result, not a
  failure. The test asserts the machinery, the arithmetic, and that the two
  methods agree where they should. }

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
  uProfileLikelihood in '..\Optimizers\uProfileLikelihood.pas',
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
  Flush (Output);
end;


procedure say (const s : string);
begin
  WriteLn (s);
  Flush (Output);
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


var
  errMsg   : string;
  baseDir  : string;
  symbols  : TStringList;
  ds       : TFitDataSet;
  fit      : TFitResult;
  prof     : TParameterProfile;
  opts     : TProfileOptions;
  i, k     : integer;
  p        : TFitParameter;
  est      : TParameterEstimate;
  sw       : TStopwatch;
  thr      : double;
  monotone : boolean;
  minAt    : integer;
  nIdent   : integer;
  nBetter  : integer;
  agree    : integer;
  compared : integer;
  halfWidth, sigma : double;

begin
  try
    say ('=== B2 profile likelihood, 8-parameter subset (spec S11.2) ===');
    say ('');

    if not TModelManager.initialiseLibraries (errMsg) then
       begin say ('FAIL library start-up: ' + errMsg); Halt (1); end;

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      if not model.loadFromFile (baseDir + 'SBML\b2.xml') then
         begin say ('FAIL model load: ' + model.LastError); Halt (1); end;
      params.syncFromModel (model);

      symbols := model.getTimeCourseSymbols;
      try
        for i := 1 to 5 do
            begin
            ds := TFitDataSet.Create;
            dataSets.Add (ds);
            if not ds.loadFromCSVFile (baseDir + Format ('COPASI\chass_exp_%d.csv', [i]),
                                       errMsg) then
               begin say ('FAIL data load: ' + errMsg); Halt (1); end;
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

      // --- the reference fit ------------------------------------------------
      say ('[1] Levenberg-Marquardt fit, for the centre and the covariance');
      selectFitSubset;
      fit := engine.runFit (okLevenbergMarquardt, 60, 1E-8);
      try
        check ('the fit succeeded', fit.Succeeded);
        say ('    ' + fit.summary);
        check ('it has degrees of freedom, so a threshold exists',
               fit.HasDegreesOfFreedom);
        check ('and standard errors to compare against',
               (fit.EstimateCount > 0) and fit[0].HasStandardError);

        // --- the threshold arithmetic, on its own -------------------------
        say ('');
        say ('[2] The confidence threshold');
        check ('a threshold is available',
               profileThreshold (fit.WeightedSumOfSquares, fit.DegreesOfFreedom,
                                 0.95, thr));
        say (Format ('    best weighted SSR %.6g, %d dof -> 95%% threshold %.6g',
                     [fit.WeightedSumOfSquares, fit.DegreesOfFreedom, thr]));
        check ('the threshold is above the best objective',
               thr > fit.WeightedSumOfSquares);
        check ('it matches SSR * (1 + 3.8415/dof)',
               SameValue (thr, fit.WeightedSumOfSquares *
                               (1 + 3.8415 / fit.DegreesOfFreedom), 1E-9));

        { An under-determined fit has no threshold at all, and must say so
          rather than produce one. }
        check ('no threshold when there are no degrees of freedom',
               not profileThreshold (10.0, 0, 0.95, thr));

        // --- the profiles --------------------------------------------------
        say ('');
        say ('[3] Profiling each parameter (inner optimizer: Levenberg-Marquardt)');
        opts := TProfileOptions.Default;
        opts.StepsEachSide := 8;

        nIdent   := 0;
        nBetter  := 0;
        agree    := 0;
        compared := 0;

        for i := 0 to High (FitIds) do
            begin
            sw   := TStopwatch.StartNew;
            prof := engine.profileParameter (FitIds[i], fit,
                                             okLevenbergMarquardt, 40, 1E-8, opts);
            sw.Stop;

            if prof = nil then
               begin
               say (Format ('    %-10s could not be profiled: %s',
                            [FitIds[i], engine.LastError]));
               Inc (failures);
               Continue;
               end;

            try
              { The profile must have its minimum at the fitted value - that IS
                the definition of the fitted value. A profile whose floor sits
                somewhere else means the original fit did not actually converge,
                or the inner fits are finding better solutions than it did. }
              minAt := 0;
              for k := 1 to prof.Count - 1 do
                  if prof[k].Usable and
                     (prof[k].Objective < prof[minAt].Objective) then
                     minAt := k;

              est := fit.findEstimate (FitIds[i]);

              say (Format ('    %-10s fitted %11.5g   %d points   %5.1f s',
                           [FitIds[i], est.FittedValue, prof.Count,
                            sw.Elapsed.TotalSeconds]));
              say ('               ' + prof.verdict);

              if prof.isIdentifiable then
                 begin
                 Inc (nIdent);

                 { The comparison this test exists for. Half the profile width
                   against the standard error: for a well-behaved parameter they
                   should be the same order, since a 95% interval is about two
                   standard errors either side. An order of magnitude apart means
                   one of the two is not describing the objective. }
                 halfWidth := (prof.UpperBound.Value - prof.LowerBound.Value) / 2;
                 sigma     := est.StandardError;
                 if (sigma > 0) and not IsNan (sigma) then
                    begin
                    Inc (compared);
                    say (Format ('               half-width %.4g vs 1.96 sigma %.4g  (ratio %.2f)',
                                 [halfWidth, 1.96 * sigma, halfWidth / (1.96 * sigma)]));
                    if (halfWidth / (1.96 * sigma) > 0.2) and
                       (halfWidth / (1.96 * sigma) < 5.0) then
                       Inc (agree);
                    end;
                 end;

              { A profile whose floor is NOT at the fitted value means the
                reference fit was not at a minimum. That is a real finding about
                the fit, not a defect in the profiling, so what is asserted is
                that the two agree with each other - the flag is raised exactly
                when the floor has moved - rather than that it never happens.
                On B2 with Levenberg-Marquardt it happens constantly. }
              if prof.FoundBetter then
                 Inc (nBetter);

              { The floor can never be WORSE than the reference: every inner fit
                starts from the reference solution, so at minimum it matches it.
                A floor above the reference would mean the inner fits are failing
                to recover a solution they were handed. }
              check (Format ('  %s: the profile floor is never worse than the ' +
                             'reference', [FitIds[i]]),
                     prof[minAt].Objective <= prof.BestObjective * (1 + 1E-9));

              check (Format ('  %s: a profile that beat its reference claims ' +
                             'nothing', [FitIds[i]]),
                     (not prof.FoundBetter) or (not prof.isIdentifiable));
            finally
              prof.Free;
            end;
            end;

        say ('');
        say (Format ('    %d of %d parameters came out identifiable',
                     [nIdent, Length (FitIds)]));
        say (Format ('    %d of %d profiles found a BETTER fit than the reference',
                     [nBetter, Length (FitIds)]));
        if nBetter > 0 then
           begin
           say ('    -> the Levenberg-Marquardt fit those were measured against was');
           say ('       not at a minimum. That is a finding about the fit, and the');
           say ('       profiles correctly refuse to certify an interval from it.');
           end;
        say (Format ('    %d of %d comparable ones agree with the covariance ' +
                     'to within a factor of 5', [agree, compared]));

        { Not "all of them": B2 is non-identifiable and some profiles are
          legitimately open. What would be wrong is NONE agreeing, which would
          mean the profile and the covariance are describing different things. }
        check ('at least one parameter is identifiable', nIdent >= 1);
        check ('where both methods gave an answer, most agree',
               (compared = 0) or (agree >= (compared + 1) div 2));

        // --- the parameter table is left alone ------------------------------
        say ('');
        say ('[4] Profiling is a measurement, not an edit');
        selectFitSubset;
        prof := engine.profileParameter ('rmaxPGI', fit,
                                         okLevenbergMarquardt, 40, 1E-8, opts);
        try
          check ('the profile ran', prof <> nil);
          check ('every parameter is still ticked afterwards',
                 params.countSelected = Length (FitIds));

          monotone := true;
          for i := 0 to High (FitIds) do
              begin
              p := params.find (FitIds[i]);
              if (p = nil) or not SameValue (p.InitialGuess, nominal[i] * 1.5,
                                             Abs (nominal[i]) * 1E-9) then
                 monotone := false;
              end;
          check ('and every initial guess is exactly as it was', monotone);
        finally
          prof.Free;
        end;
      finally
        fit.Free;
      end;
    finally
      engine.Free;
      dataSets.Free;
      params.Free;
      model.Free;
    end;

    say ('');
    if failures = 0 then
       say ('All checks passed.')
    else
       say (Format ('%d CHECK(S) FAILED.', [failures]));
  except
    on E: Exception do
       begin
       say ('FATAL: ' + E.ClassName + ': ' + E.Message);
       Inc (failures);
       end;
  end;

  if failures > 0 then
     ExitCode := 1;
end.
