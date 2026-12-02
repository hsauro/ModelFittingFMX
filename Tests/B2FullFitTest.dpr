program B2FullFitTest;

{ Reproduction attempt for a hard crash reported from the GUI: fitting the FULL
  B2 problem - all 116 parameters the published COPASI file estimates - with
  differential evolution and the parallel worker pool, the process exited
  silently with no exception dialog.

  Everything the automated tests cover so far fits EIGHT parameters. This fits
  116, which changes several things at once:

    - the search dimension, and with it the population size the optimizers pick;
    - the number of model-parameter writes per objective evaluation;
    - the problem becomes under-determined (116 parameters, 110 observations),
      which is the case only the global optimizers are allowed to attempt;
    - and it runs for far longer, so anything that leaks or races has time to.

  A silent exit means the process died without a Delphi exception - heap
  corruption or an access violation - so the useful output here is whether it
  finishes at all, not the fitted values. Run it and see.

  Built with -$Q+ -$R+ like the application, so overflow and range faults surface
  here rather than only in the GUI. }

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
  { The 28 the published COPASI file does NOT estimate: ten fixed quantities and
    eighteen initial concentrations. Everything else is fitted. }
  NotFitted : array [0..27] of string = (
    'Dil', 'mu', 'cfeed', 'catp', 'cadp', 'camp',
    'cnad', 'cnadh', 'cnadp', 'cnadph',
    'cdhap_init', 'ce4p_init', 'cf6p_init', 'cfdp_init', 'cg1p_init',
    'cg6p_init', 'cgap_init', 'cglcex_init', 'cpep_init', 'cpg2_init',
    'cpg3_init', 'cpg_init', 'cpgp_init', 'cpyr_init', 'crib5p_init',
    'cribu5p_init', 'csed7p_init', 'cxyl5p_init');

var
  model    : TModelManager;
  params   : TFitParameterList;
  dataSets : TFitDataSetList;
  engine   : TFittingEngine;
  failures : integer = 0;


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
  Flush (Output);   { unbuffered: if the process dies, the last line still shows }
end;


function isExcluded (const id : string) : boolean;
var
  i : integer;
begin
  for i := 0 to High (NotFitted) do
      if SameText (id, NotFitted[i]) then
         exit (true);
  result := false;
end;


var
  errMsg   : string;
  baseDir  : string;
  symbols  : TStringList;
  ds       : TFitDataSet;
  fit      : TFitResult;
  i        : integer;
  p        : TFitParameter;
  ticked   : integer;
  gens     : integer;
  cores    : integer;
  sw       : TStopwatch;

begin
  try
    { Optional command-line control so the crash can be bracketed:
        B2FullFitTest [generations] [maxWorkers]
      maxWorkers 1 forces the serial path. }
    gens  := 10;
    cores := 0;    { 0 = one per logical processor }
    if ParamCount >= 1 then TryStrToInt (ParamStr (1), gens);
    if ParamCount >= 2 then TryStrToInt (ParamStr (2), cores);

    say ('=== B2, all 116 parameters, differential evolution ===');
    say (Format ('    %d generations, maxWorkers %d, %d logical processors',
                 [gens, cores, TThread.ProcessorCount]));
    say ('');

    if not TModelManager.initialiseLibraries (errMsg) then
       begin say ('FAIL library start-up: ' + errMsg); Halt (1); end;

    baseDir := ExtractFilePath (ParamStr (0)) + '..\..\BioPreDyn-Bench\B2\';

    model    := TModelManager.Create;
    params   := TFitParameterList.Create;
    dataSets := TFitDataSetList.Create;
    engine   := TFittingEngine.Create (model, dataSets, params);
    try
      say ('[1] Model and five datasets');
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

      // --- tick everything except the 28, bound at x10 ---------------------
      say ('');
      say ('[2] Ticking every parameter except the 28 held fixed, bounds x10');
      ticked := 0;
      for i := 0 to params.Count - 1 do
          begin
          p := params[i];
          p.Fit := not isExcluded (p.Id);
          if not p.Fit then
             Continue;

          if (p.InitialGuess > 0) and not IsNan (p.InitialGuess) then
             begin
             p.LowerBound := p.InitialGuess / 10;
             p.UpperBound := p.InitialGuess * 10;
             end
          else
             { No multiplicative range around zero - same rule the Set bounds
               button uses. Untick it rather than leave it unbounded, since a
               population method refuses unbounded parameters anyway. }
             p.Fit := false;

          if p.Fit then Inc (ticked);
          end;

      say (Format ('    %d of %d parameters ticked', [ticked, params.Count]));
      check ('116 parameters are ticked', ticked = 116);

      check ('the problem is under-determined, as B2 is (116 > 110)',
             ticked > 110);
      check ('a population method accepts it',
             engine.readyToFit (okDifferentialEvolution, errMsg));
      if errMsg <> '' then say ('        ' + errMsg);

      check ('Levenberg-Marquardt still refuses it',
             not engine.readyToFit (okLevenbergMarquardt, errMsg));

      // --- the run ---------------------------------------------------------
      say ('');
      say ('[3] Running - a silent exit here IS the bug being hunted');
      engine.Parallel   := cores <> 1;
      engine.MaxWorkers := cores;

      sw  := TStopwatch.StartNew;
      fit := engine.runFit (okDifferentialEvolution, gens, 1E-8);
      sw.Stop;
      try
        say (Format ('    returned after %.1f s on %d worker(s)',
                     [sw.Elapsed.TotalSeconds, engine.WorkerCount]));
        check ('the fit returned without killing the process', true);
        check ('the fit succeeded', fit.Succeeded);
        if not fit.Succeeded then
           say ('        ' + fit.StatusMessage)
        else
           begin
           say ('    ' + fit.summary);
           say (Format ('    %d simulations, pool build %d ms',
                        [engine.SimulationCount, engine.PoolBuildMs]));
           check ('every one of the 116 got an estimate',
                  fit.EstimateCount = ticked);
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
