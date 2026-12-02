program MFitWorker;

{ A fitting worker process (spec S11.1f).

  One job: be handed batches of trial parameter vectors and answer with their
  costs. It holds its own RoadRunner instance, its own copy of the datasets and
  its own measurement plan, and shares nothing with anybody - which is the entire
  reason it exists. See uWorkerProtocol for why threads could not do this.

  Command line:

      MFitWorker <projectFile> <resultHandle>

  <projectFile>   an .omex written by the parent. Carrying the whole project is
                  what lets the worker rebuild the identical objective - model,
                  datasets, column mapping, weighting, parameter selection,
                  bounds, scales, integrator tolerances - without a bespoke
                  message for each of them. Anything the parent can save, the
                  worker can reproduce.

  <resultHandle>  the inheritable pipe handle to write replies to. NOT stdout:
                  libroadrunner writes CVODE diagnostics straight to stdout, and
                  a spike that used stdout for binary replies deadlocked when
                  16 KB of "CV_CONV_FAILURE" text went down the channel.

  Work arrives on stdin. Diagnostics go to stderr, which the parent points
  somewhere harmless. When stdin closes, the worker exits. }

{$APPTYPE CONSOLE}

uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows,
  {$ENDIF}
  System.SysUtils,
  System.Classes,
  System.Math,
  uWorkerProtocol in '..\uWorkerProtocol.pas',
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uCSVReader in '..\uCSVReader.pas',
  uCSVWriter in '..\uCSVWriter.pas',
  uModelManager in '..\uModelManager.pas',
  uFitParameter in '..\uFitParameter.pas',
  uFitDataSet in '..\uFitDataSet.pas',
  uSimulateTimes in '..\uSimulateTimes.pas',
  uFitResult in '..\uFitResult.pas',
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
  uParticleSwarm in '..\Optimizers\Global\uParticleSwarm.pas',
  uDifferentialEvolution in '..\Optimizers\Global\uDifferentialEvolution.pas',
  uGlobalAdapter in '..\Optimizers\Global\uGlobalAdapter.pas',
  uLinearAlgebra in '..\Optimizers\uLinearAlgebra.pas',
  uOptimizerBase in '..\Optimizers\uOptimizerBase.pas',
  uNelderMead in '..\Optimizers\uNelderMead.pas',
  uMarquardt in '..\Optimizers\uMarquardt.pas',
  uProfileLikelihood in '..\Optimizers\uProfileLikelihood.pas',
  uBootstrap in '..\Optimizers\uBootstrap.pas',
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


procedure note (const text : string);
begin
  WriteLn (ErrOutput, '[worker ' + IntToStr (GetCurrentProcessId) + '] ' + text);
  Flush (ErrOutput);
end;


{ Rebuilds the parent's objective from the project file. The sequence is the one
  documented in uFitProject's header, plus the numerics - which matter more than
  they look. SpanRatio decides which parameters are searched in log10, so it
  changes what a trial vector MEANS; a worker with a different span ratio would
  answer questions the parent never asked. }
function loadProject (const fileName : string; out errMsg : string) : boolean;
var
  proj : TFitProject;
begin
  result := false;

  if not TModelManager.initialiseLibraries (errMsg) then
     exit;

  model    := TModelManager.Create;
  params   := TFitParameterList.Create;
  dataSets := TFitDataSetList.Create;
  engine   := TFittingEngine.Create (model, dataSets, params);

  proj := TFitProject.Create;
  try
    if not proj.loadFromFile (fileName, errMsg) then
       exit;

    { Spec S11.2b. Before syncFromModel, because the scale map is derived when
      bounds are applied and the span ratio governs it. }
    uFitParameter.setSpanRatio (proj.Numerics.SpanRatio);

    if proj.ModelIsSBML then
       begin
       if not model.loadFromSBML (proj.ModelText, false) then
          begin errMsg := 'model load: ' + model.LastError; exit; end;
       end
    else
       if not model.loadFromAntimony (proj.ModelText) then
          begin errMsg := 'model load: ' + model.LastError; exit; end;

    params.syncFromModel (model);
    proj.applyParametersTo (params);
    proj.moveDataSetsInto (dataSets);

    engine.RelativeTolerance := proj.Numerics.RelativeTolerance;
    engine.AbsoluteTolerance := proj.Numerics.AbsoluteTolerance;
    engine.DerivativeStep    := proj.Numerics.DerivativeStep;
  finally
    proj.Free;
  end;

  { Single-threaded and single-PROCESS by construction. A worker never builds a
    thread pool, so it never takes the locks of S11.1e and never pays for them -
    and Parallel := false is also what stops a worker starting workers of its own
    (S11.1g: processPoolWanted refuses immediately when Parallel is off). It never
    sets WorkerProjectFile either, so there are two independent reasons this
    cannot recurse. }
  engine.Parallel   := false;
  engine.MaxWorkers := 1;

  result := engine.prepareObjective (errMsg);
end;


{$IFDEF MSWINDOWS}
function readExactly (h : THandle; var buffer; bytes : integer) : boolean;
var
  got  : cardinal;
  done : integer;
  p    : PByte;
begin
  { A pipe read can return short. Looping is not optional: a partial vector
    silently reinterpreted as a whole one would produce costs for a trial nobody
    proposed. }
  p    := @buffer;
  done := 0;
  while done < bytes do
        begin
        if not ReadFile (h, p[done], bytes - done, got, nil) or (got = 0) then
           exit (false);
        Inc (done, integer (got));
        end;
  result := true;
end;


function writeExactly (h : THandle; const buffer; bytes : integer) : boolean;
var
  put  : cardinal;
  done : integer;
  p    : PByte;
begin
  p    := @buffer;
  done := 0;
  while done < bytes do
        begin
        if not WriteFile (h, p[done], bytes - done, put, nil) or (put = 0) then
           exit (false);
        Inc (done, integer (put));
        end;
  result := true;
end;
{$ENDIF}


procedure serve (resultHandle : THandle);
var
  stdIn   : THandle;
  hello   : TWorkerHello;
  request : TWorkRequest;
  flat    : TArray<double>;
  one     : TArray<double>;
  costs   : TArray<double>;
  b, k    : integer;
  idHeader : TWorkerIdHeader;
  ack      : TWorkerIdAck;
  idLen    : Int32;
  idBytes  : TBytes;
  wanted   : string;
  mine     : TArray<string>;
  permutation : TArray<integer>;
  scale    : Int32;
  p        : TFitParameter;
  rebuildErr : string;
begin
  stdIn := GetStdHandle (STD_INPUT_HANDLE);

  hello.Version        := WorkerProtocolVersion;
  hello.Ok             := 1;
  hello.ParameterCount := Length (engine.PreparedGuess);
  hello.ResidualCount  := engine.measurementCount;

  { Reported BEFORE the handshake write, so running the worker by hand with a
    bogus handle still shows what it built. }

  note (Format ('ready: %d parameters, %d residuals',
                [hello.ParameterCount, hello.ResidualCount]));

  { A self-check, reported once. The objective at the worker's OWN prepared guess
    should be a sane finite number. If it comes back as MaxDouble then the model
    or the data did not survive the project round trip, and every cost this worker
    ever returns will be meaningless - which is exactly the failure the first
    pool run hit, where all 200 costs came back MaxDouble and the timing looked
    like a 53x speed-up. }
  note (Format ('self-check: objective at own guess = %.10g',
                [engine.evaluateObjectiveAt (engine.PreparedGuess)]));

  { The first few entries of the guess IN SEARCH SPACE. Both sides start from the
    same stored InitialGuess, so if these numbers differ the two sides disagree
    about which parameters are log10 - and then a vector from one means something
    else to the other, which is exactly the MaxDouble symptom. }
  for b := 0 to Min (4, High (engine.PreparedGuess)) do
      note (Format ('  guess[%d] = %.17g', [b, engine.PreparedGuess[b]]));

  if not writeExactly (resultHandle, hello, SizeOf (hello)) then
     exit;

  { --- agree on parameter ORDER, not just count -------------------------------

    The parent sends the ids its vectors are ordered by. This worker's own order
    comes from its parameter list, which came from the model, and a round trip
    through a project file can permute it. Without this step entry 3 of a vector
    means a different parameter on each side - which is exactly what happened,
    and it cost nothing but agreed counts to hide it. }
  if not readExactly (stdIn, idHeader, SizeOf (idHeader)) then
     exit;

  mine := engine.fittedParameterIds;
  SetLength (permutation, idHeader.Count);
  ack.Ok      := 1;
  ack.Matched := 0;

  for b := 0 to idHeader.Count - 1 do
      begin
      if not readExactly (stdIn, idLen, SizeOf (idLen)) then
         exit;
      SetLength (idBytes, idLen);
      if idLen > 0 then
         if not readExactly (stdIn, idBytes[0], idLen) then
            exit;
      wanted := TEncoding.UTF8.GetString (idBytes);

      if not readExactly (stdIn, scale, SizeOf (scale)) then
         exit;

      permutation[b] := -1;
      for k := 0 to High (mine) do
          if mine[k] = wanted then
             begin
             permutation[b] := k;
             Inc (ack.Matched);
             Break;
             end;

      { FORCE the parent's scale rather than trusting this side's automatic rule.
        The rule compares Upper/Lower against the span ratio, and for the usual
        "nominal/10 .. nominal*10" bounds that quotient sits exactly on 100 up to
        floating-point rounding - so the two sides can disagree per parameter even
        with identical stored bounds. When they do, the same vector entry means a
        different number on each side and every cost comes back unusable. Marking
        it overridden stops the rule running again. }
      p := params.find (wanted);
      if p <> nil then
         begin
         p.Scale           := TParameterScale (scale);
         p.ScaleOverridden := true;
         end;

      if permutation[b] < 0 then
         begin
         ack.Ok := 0;
         note ('the parent asked for a parameter this worker is not fitting: ' + wanted);
         end;
      end;

  { The scales just changed, so the scale map and the prepared guess have to be
    rebuilt before anything is evaluated. }
  if ack.Ok <> 0 then
     if not engine.prepareObjective (rebuildErr) then
        begin
        ack.Ok := 0;
        note ('re-preparing after applying scales failed: ' + rebuildErr);
        end;

  if (ack.Ok = 0) or (idHeader.Count <> Length (mine)) then
     begin
     ack.Ok := 0;
     note (Format ('parameter order could not be agreed: parent %d, worker %d, matched %d',
                   [idHeader.Count, Length (mine), ack.Matched]));
     end;

  writeExactly (resultHandle, ack, SizeOf (ack));
  if ack.Ok = 0 then
     exit;

  note ('parameter order agreed');

  while true do
        begin
        if not readExactly (stdIn, request, SizeOf (request)) then
           Break;                      { parent closed the pipe - normal exit }

        if (request.BatchCount <= 0) or (request.ParameterCount <= 0) then
           Break;

        SetLength (flat, request.BatchCount * request.ParameterCount);
        if not readExactly (stdIn, flat[0],
                            workPayloadBytes (request.BatchCount,
                                              request.ParameterCount)) then
           Break;

        SetLength (costs, request.BatchCount);
        SetLength (one,   request.ParameterCount);
        for b := 0 to request.BatchCount - 1 do
            begin
            { Permuted into THIS worker's order, entry by entry. Copying the block
              wholesale is what was wrong before. }
            for k := 0 to request.ParameterCount - 1 do
                one[permutation[k]] := flat[b * request.ParameterCount + k];
            try
              costs[b] := engine.evaluateObjectiveAt (one);
            except
              { The objective is documented not to raise, but a worker that dies
                takes its whole batch with it. A large finite cost is what an
                unusable trial vector produces anyway. }
              on E: Exception do
                 costs[b] := MaxDouble;
            end;
            end;

        { One line per batch while the protocol is still being trusted. Without
          it there is no way to tell "the worker never got the batch" from "the
          worker got it and every cost was unusable", and those need completely
          different fixes. }
        note (Format ('batch of %d x %d -> first cost %.10g',
                      [request.BatchCount, request.ParameterCount, costs[0]]));

        if not writeExactly (resultHandle, costs[0],
                             replyBytes (request.BatchCount)) then
           Break;
        end;
end;


var
  errMsg  : string;
  handleN : integer;
  hello   : TWorkerHello;
begin
  if ParamCount < 2 then
     begin
     note ('usage: MFitWorker <projectFile> <resultHandle>');
     Halt (1);
     end;

  if not TryStrToInt (ParamStr (2), handleN) then
     begin note ('bad result handle: ' + ParamStr (2)); Halt (1); end;

  if not loadProject (ParamStr (1), errMsg) then
     begin
     note ('startup failed: ' + errMsg);

     { Tell the parent rather than just dying: it is blocked on the hello and
       would otherwise wait for a worker that is never coming. }
     hello.Version        := WorkerProtocolVersion;
     hello.Ok             := 0;
     hello.ParameterCount := 0;
     hello.ResidualCount  := 0;
     writeExactly (THandle (handleN), hello, SizeOf (hello));
     Halt (2);
     end;

  serve (THandle (handleN));
  note ('exiting');
end.
