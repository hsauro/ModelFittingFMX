program ProfileRepro;

{ Reproduction for a report from the GUI: load TwoStepSteadyState.omex, fit with
  Levenberg-Marquardt, press "Profile likelihood..." - the lower plot takes the
  title and stays empty.

  An empty plot with a correct title means drawProfiles ran with nothing to draw,
  so the question is why every profile came back missing. This walks the same
  sequence the form does and prints what profileParameter actually said, which
  the form currently throws away - the runner treats a nil profile as "nothing to
  add" and reports neither the parameter nor the reason. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uCSVWriter in '..\uCSVWriter.pas',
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

var
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  proj     : TFitProject;
  fit      : TFitResult;
  prof     : TParameterProfile;
  opts     : TProfileOptions;
  errMsg   : string;
  i, k     : integer;
  p        : TFitParameter;
  nNil     : integer;
  est2     : TParameterEstimate;
  nowObj   : double;


procedure say (const s : string);
begin
  WriteLn (s);
  Flush (Output);
end;

begin
  try
    say ('=== Profile on TwoStepSteadyState.omex ===');

    if not TModelManager.initialiseLibraries (errMsg) then
       begin say ('FAIL libraries: ' + errMsg); Halt (1); end;

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    engine   := TFittingEngine.Create (model, dataSets, params);
    proj     := TFitProject.Create;
    try
      { The same sequence ufMain.openProjectFile performs. }
      if not proj.loadFromFile (ExtractFilePath (ParamStr (0)) +
                                '..\..\TwoStepSteadyState.omex', errMsg) then
         begin say ('FAIL project load: ' + errMsg); Halt (1); end;

      if not model.loadFromAntimony (proj.ModelText) then
         begin say ('FAIL model compile: ' + model.LastError); Halt (1); end;

      params.syncFromModel (model);
      proj.applyParametersTo (params);
      proj.moveDataSetsInto (dataSets);

      say (Format ('    %d parameters, %d dataset(s)',
                   [params.Count, dataSets.Count]));
      for i := 0 to params.Count - 1 do
          begin
          p := params[i];
          say (Format ('    %-6s fit=%-5s guess=%-10g lower=%-10g upper=%-10g scale=%s',
                       [p.Id, BoolToStr (p.Fit, true), p.InitialGuess,
                        p.LowerBound, p.UpperBound,
                        scaleToStr (p.effectiveScale)]));
          end;

      { The path the user reported: profile the RESTORED result, without re-fitting.
        The rest of this program always re-fits first, which is why it never
        reproduced the fault. }
      say ('');
      say ('[0] Profiling the SAVED result, with no re-fit');
      if not proj.hasResult then
         say ('    the project carries no saved fit result at all')
      else
         begin
         fit := proj.detachResult;
         try
           say (Format ('    restored: succeeded=%s SSR=%.8g weightedSSR=%.8g dof=%d hasDof=%s',
                        [BoolToStr (fit.Succeeded, true), fit.SumOfSquares,
                         fit.WeightedSumOfSquares, fit.DegreesOfFreedom,
                         BoolToStr (fit.HasDegreesOfFreedom, true)]));
           say (Format ('    estimates=%d observationCount=%d',
                        [fit.EstimateCount, fit.ObservationCount]));
           for i := 0 to fit.EstimateCount - 1 do
               say (Format ('       %-6s fitted %g', [fit[i].Id, fit[i].FittedValue]));

           { Is the SAVED fit still the optimum of the CURRENT objective? The
             engine has changed since that file was written - condition grouping
             moved the objective in its seventh digit - so the saved parameter
             values may no longer sit at a minimum. Profiling from a stale optimum
             gives a legitimately different curve, and this is how to tell. }
           for i := 0 to params.Count - 1 do
               begin
               est2 := fit.findEstimate (params[i].Id);
               if est2 <> nil then
                  params[i].InitialGuess := est2.FittedValue;
               end;

           if engine.prepareObjective (errMsg) then
              begin
              nowObj := engine.evaluateObjective;
              say (Format ('    objective recomputed at the restored values: %.10g',
                           [nowObj]));
              say (Format ('    stored with the file                       : %.10g',
                           [fit.WeightedSumOfSquares]));
              say (Format ('    difference %.3e relative',
                           [Abs (nowObj - fit.WeightedSumOfSquares) /
                            Max (1E-30, Abs (fit.WeightedSumOfSquares))]));
              end
           else
              say ('    could not recompute: ' + errMsg);

           opts := TProfileOptions.Default;
           opts.StepsEachSide := 12;
           for i := 0 to params.Count - 1 do
               begin
               if not params[i].Fit then Continue;
               prof := engine.profileParameter (params[i].Id, fit,
                                                okLevenbergMarquardt, 100, 1E-8, opts);
               if prof = nil then
                  say (Format ('    %-6s -> NIL: %s', [params[i].Id, engine.LastError]))
               else
                  try
                    say (Format ('    %-6s -> %d points, foundBetter=%s',
                                 [params[i].Id, prof.Count,
                                  BoolToStr (prof.FoundBetter, true)]));
                    say ('               ' + prof.verdict);
                  finally
                    prof.Free;
                  end;
               end;
         finally
           fit.Free;
         end;
         end;

      say ('');
      say ('[1] Levenberg-Marquardt');
      if not engine.readyToFit (okLevenbergMarquardt, errMsg) then
         begin say ('    NOT READY: ' + errMsg); Halt (1); end;

      fit := engine.runFit (okLevenbergMarquardt, 200, 1E-8);
      try
         say ('    ' + fit.summary);
         say (Format ('    succeeded=%s estimates=%d dof=%d hasDof=%s',
                      [BoolToStr (fit.Succeeded, true), fit.EstimateCount,
                       fit.DegreesOfFreedom,
                       BoolToStr (fit.HasDegreesOfFreedom, true)]));

         { Spec S11.2a. The interval must not depend on how finely the walk
           sampled. Same fit, same parameter, three sampling densities - if the
           bisection refinement works these agree; before it, 4 and 12 differed
           eightfold in width. }
         say ('');
         say ('[1b] Does the interval depend on the sampling? (it must not)');
         for k := 0 to 2 do
             begin
             opts := TProfileOptions.Default;
             case k of
               0 : opts.StepsEachSide := 4;
               1 : opts.StepsEachSide := 8;
             else  opts.StepsEachSide := 16;
             end;

             prof := engine.profileParameter ('k1', fit, okLevenbergMarquardt,
                                              100, 1E-8, opts);
             if prof = nil then
                say ('    k1 -> NIL: ' + engine.LastError)
             else
                try
                  if prof.isIdentifiable then
                     say (Format ('    %2d steps/side, %2d points -> %.8g to %.8g   width %.3e',
                                  [opts.StepsEachSide, prof.Count,
                                   prof.LowerBound.Value, prof.UpperBound.Value,
                                   prof.UpperBound.Value - prof.LowerBound.Value]))
                  else
                     say (Format ('    %2d steps/side -> %s',
                                  [opts.StepsEachSide, prof.verdict]));
                finally
                  prof.Free;
                end;
             end;

         say ('');
         say ('[2] Profiling each ticked parameter, printing the reason on failure');
         opts := TProfileOptions.Default;
         opts.StepsEachSide := 6;

         nNil := 0;
         for i := 0 to params.Count - 1 do
             begin
             if not params[i].Fit then Continue;

             prof := engine.profileParameter (params[i].Id, fit,
                                              okLevenbergMarquardt, 100, 1E-8, opts);
             if prof = nil then
                begin
                Inc (nNil);
                say (Format ('    %-6s -> NIL. LastError: "%s"',
                             [params[i].Id, engine.LastError]));
                Continue;
                end;

             try
               say (Format ('    %-6s -> %d points, threshold=%s',
                            [params[i].Id, prof.Count,
                             BoolToStr (prof.HasThreshold, true)]));
               for k := 0 to prof.Count - 1 do
                   say (Format ('               value %-12g objective %-12g usable=%s',
                                [prof[k].Value, prof[k].Objective,
                                 BoolToStr (prof[k].Usable, true)]));
               say ('               ' + prof.verdict);
             finally
               prof.Free;
             end;
             end;

         say ('');
         if nNil > 0 then
            say (Format ('%d parameter(s) produced NO profile - that is the bug.', [nNil]))
         else
            say ('Every parameter produced a profile, so the fault is in the drawing.');
      finally
        fit.Free;
      end;
    finally
      proj.Free;
      engine.Free;
      dataSets.Free;
      params.Free;
      model.Free;
    end;
  except
    on E: Exception do
       say ('FATAL: ' + E.ClassName + ': ' + E.Message);
  end;
end.
