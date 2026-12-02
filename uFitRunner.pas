unit uFitRunner;

{ Runs one fit on a worker thread (FR-13, NFR-5).

  The numerical work stays in TFittingEngine.runFit, which is synchronous and
  knows nothing about threads - spec S11.2 wants that entry point callable
  directly, many times over, by bootstrapping and profile likelihood. This unit
  is only the thread wrapper and the marshalling of callbacks back to the UI. }

interface

Uses
  System.Classes, System.SysUtils,
  uFitDataSet, uFittingEngine, uFitResult;

type
  { Fires on the main thread. The runner still owns fitResult when this is
    called; take a copy of anything needed beyond the handler, or set
    KeepResult to hand ownership over. }
  TFitCompleteEvent = procedure (fitResult : TFitResult) of object;
  TFitProgressUpdate = procedure (iteration : integer; currentValue : double) of object;

  TFitRunner = class (TThread)
    private
      FEngine        : TFittingEngine;
      FKind          : TOptimizerKind;
      FMaxIterations : integer;
      FTolerance     : double;

      { Spec S11.1c. Follow a global run with a Levenberg-Marquardt polish. }
      FPolish        : boolean;

      FResult        : TFitResult;

      FOnComplete    : TFitCompleteEvent;
      FOnProgress    : TFitProgressUpdate;

      { Latest values seen from the optimizer, read by the marshalled update. }
      FLastIteration : integer;
      FLastValue     : double;

      procedure engineProgress (iteration : integer; currentValue : double);
      procedure marshalledProgress;
      procedure marshalledComplete;
    protected
      procedure Execute; override;
    public
      { The datasets come from the engine's own list - every enabled one takes
        part (spec S13 step 2) - so the runner no longer names one. }
      constructor Create (engine : TFittingEngine;
                          kind : TOptimizerKind;
                          maxIterations : integer; tolerance : double;
                          onProgress : TFitProgressUpdate;
                          onComplete : TFitCompleteEvent;
                          polish : boolean = false);
      destructor Destroy; override;

      { FR-13. Asks the optimizer to stop at its next iteration boundary. }
      procedure cancel;

      { Hands ownership of the result to the caller; the runner will no longer
        free it. Call this from the completion handler if the result needs to
        outlive the runner - which it does, because the runner is freed on the
        next run. }
      function detachResult : TFitResult;

      property FitResult : TFitResult read FResult;
  end;

implementation

constructor TFitRunner.Create (engine : TFittingEngine;
                               kind : TOptimizerKind;
                               maxIterations : integer; tolerance : double;
                               onProgress : TFitProgressUpdate;
                               onComplete : TFitCompleteEvent;
                               polish : boolean = false);
begin
  inherited Create (True);          { suspended; the caller starts it }
  FreeOnTerminate := false;         { the owner reads FitResult after the fact }

  FEngine        := engine;
  FKind          := kind;
  FMaxIterations := maxIterations;
  FTolerance     := tolerance;
  FPolish        := polish;
  FOnProgress    := onProgress;
  FOnComplete    := onComplete;

  FEngine.OnProgress := engineProgress;
end;


destructor TFitRunner.Destroy;
begin
  { Leaving a dangling method pointer on the engine would fire into freed
    memory on the next run. }
  if (FEngine <> nil) and (TMethod (FEngine.OnProgress).Data = Self) then
     FEngine.OnProgress := nil;

  FResult.Free;
  inherited;
end;


procedure TFitRunner.cancel;
begin
  FEngine.cancelFit;
end;


function TFitRunner.detachResult : TFitResult;
begin
  result  := FResult;
  FResult := nil;
end;


procedure TFitRunner.Execute;
begin
  try
    FResult := FEngine.runFitWithPolish (FKind, FMaxIterations, FTolerance, FPolish);
  except
    on E: Exception do
       begin
       { runFit is documented not to raise, but a thread that dies silently is
         far worse than one that reports, so this stays. }
       FResult := TFitResult.Create;
       FResult.Succeeded     := false;
       FResult.StatusMessage := 'The fit failed unexpectedly: ' + E.Message;
       end;
  end;

  Synchronize (marshalledComplete);
end;


{ Called on the worker thread, from inside the optimizer. }
procedure TFitRunner.engineProgress (iteration : integer; currentValue : double);
begin
  FLastIteration := iteration;
  FLastValue     := currentValue;

  if not Assigned (FOnProgress) then
     exit;

  { Queue rather than Synchronize: the optimizer must not block waiting for a
    repaint, and a dropped intermediate update costs nothing because each one
    carries the whole state. }
  Queue (marshalledProgress);
end;


procedure TFitRunner.marshalledProgress;
begin
  if Assigned (FOnProgress) then
     FOnProgress (FLastIteration, FLastValue);
end;


procedure TFitRunner.marshalledComplete;
begin
  if Assigned (FOnComplete) then
     FOnComplete (FResult);
end;

end.
