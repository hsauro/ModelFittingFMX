unit uBootstrapRunner;

{ Runs a bootstrap on a background thread (spec S11.2c).

  The same arrangement as uFitRunner and uProfileRunner, and here the reason is
  starker than for either: a bootstrap is `Replicates` COMPLETE FITS. At the
  default 200, a fit that takes half a second becomes a hundred seconds, and a
  468-second B2 fit becomes about 26 hours. A modal wait is not an option.

  Unlike a profile, there is nothing partial worth showing as it goes - a single
  replicate's fitted value on its own says nothing. So progress is a count and a
  running failure tally, not a stream of results. The failure tally is reported
  live on purpose: a run where most replicates fail still produces an interval,
  computed from the handful that worked, and the user has to be able to watch
  that happening rather than read the answer afterwards as if all 200 counted. }

interface

Uses
  System.Classes, System.SysUtils,
  uFittingEngine, uFitResult, uBootstrap;

type
  { replicate of total have been attempted; `failed` is how many of them were
    discarded. Fired on the UI thread. }
  TBootstrapProgressEvent = procedure (replicate, total, failed : integer) of object;
  TBootstrapDoneEvent = procedure (cancelled : boolean) of object;

  TBootstrapRunner = class (TThread)
    private
      FEngine    : TFittingEngine;
      FFitResult : TFitResult;
      FKind      : TOptimizerKind;
      FMaxIter   : integer;
      FTolerance : double;
      FOptions   : TBootstrapOptions;

      { Owned here until detached. }
      FResult    : TBootstrapResult;

      FError     : string;
      FCancelled : boolean;

      FOnProgress : TBootstrapProgressEvent;
      FOnDone     : TBootstrapDoneEvent;

      { Marshalling state, written on the worker and read on the UI thread
        inside Synchronize. }
      FAtReplicate : integer;
      FFailedSoFar : integer;

      procedure marshalledProgress;
      procedure marshalledDone;

      { Handed to the engine as its per-replicate callback. Runs on THIS thread,
        not the UI thread, so it marshals before touching the form. }
      function  replicateDone (replicate, total : integer;
                               succeeded : boolean) : boolean;
    protected
      procedure Execute; override;
    public
      constructor Create (engine : TFittingEngine;
                          fitResult : TFitResult;
                          kind : TOptimizerKind;
                          maxIterations : integer; tolerance : double;
                          const options : TBootstrapOptions;
                          onProgress : TBootstrapProgressEvent;
                          onDone : TBootstrapDoneEvent);
      destructor Destroy; override;

      { Stops after the replicate currently in flight.

        Unlike a cancelled profile, what has been collected so far is KEPT. A
        half-walked profile would report a wrong answer for the side it never
        reached; a bootstrap stopped at replicate 60 of 200 simply has 60
        replicates, which is a smaller sample and nothing worse. Whether 60 is
        enough to quote an interval from is decided by TBootstrapResult, which
        refuses below MinimumUsableReplicates. }
      procedure cancel;

      { Hands the result to the caller, which takes ownership. nil if the run
        could not start; Error says why. }
      function detachResult : TBootstrapResult;

      property Error     : string  read FError;
      property Cancelled : boolean read FCancelled;
  end;

implementation

constructor TBootstrapRunner.Create (engine : TFittingEngine;
                                     fitResult : TFitResult;
                                     kind : TOptimizerKind;
                                     maxIterations : integer; tolerance : double;
                                     const options : TBootstrapOptions;
                                     onProgress : TBootstrapProgressEvent;
                                     onDone : TBootstrapDoneEvent);
begin
  inherited Create (True);
  FreeOnTerminate := false;

  FEngine     := engine;
  FFitResult  := fitResult;
  FKind       := kind;
  FMaxIter    := maxIterations;
  FTolerance  := tolerance;
  FOptions    := options;
  FOnProgress := onProgress;
  FOnDone     := onDone;
  FCancelled  := false;
  FResult     := nil;
  FError      := '';
end;


destructor TBootstrapRunner.Destroy;
begin
  { A dangling method pointer on the engine would fire into freed memory on the
    next run - the trap uFitRunner and uProfileRunner both guard against. }
  if (FEngine <> nil) and (TMethod (FEngine.OnProgress).Data = Self) then
     FEngine.OnProgress := nil;

  FResult.Free;
  inherited;
end;


procedure TBootstrapRunner.cancel;
begin
  FCancelled := true;
  FEngine.cancelFit;   { stops the replicate currently running }
end;


function TBootstrapRunner.detachResult : TBootstrapResult;
begin
  result  := FResult;
  FResult := nil;
end;


function TBootstrapRunner.replicateDone (replicate, total : integer;
                                         succeeded : boolean) : boolean;
begin
  if not succeeded then
     Inc (FFailedSoFar);

  FAtReplicate := replicate;

  { Every replicate, not every tenth. A replicate is a whole fit, so even the
    fastest problem produces these at a human pace, and on a slow one the count
    is the only sign the application has not hung. }
  Synchronize (marshalledProgress);

  result := not (FCancelled or Terminated);
end;


procedure TBootstrapRunner.Execute;
begin
  FFailedSoFar := 0;
  FAtReplicate := 0;

  try
    try
      FResult := FEngine.runBootstrap (FFitResult, FKind, FMaxIter, FTolerance,
                                       FOptions, replicateDone);
      if FResult = nil then
         FError := FEngine.LastError;
    except
      { Reported, not swallowed, and not allowed to kill the thread silently -
        the form is waiting on OnDone and would otherwise never re-enable its
        buttons. }
      on E: Exception do
         begin
         FResult := nil;
         FError  := Format ('%s: %s', [E.ClassName, E.Message]);
         end;
    end;
  finally
    if (FResult <> nil) and FResult.Cancelled then
       FCancelled := true;
    Synchronize (marshalledDone);
  end;
end;


procedure TBootstrapRunner.marshalledProgress;
begin
  if Assigned (FOnProgress) then
     FOnProgress (FAtReplicate, FOptions.Replicates, FFailedSoFar);
end;


procedure TBootstrapRunner.marshalledDone;
begin
  if Assigned (FOnDone) then
     FOnDone (FCancelled);
end;

end.
