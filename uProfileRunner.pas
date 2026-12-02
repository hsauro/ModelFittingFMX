unit uProfileRunner;

{ Runs profile likelihood on a background thread (spec S11.2).

  The same arrangement as uFitRunner and for the same reason: a profile is
  2 x StepsEachSide inner fits per parameter - about thirteen seconds each on
  BioPreDyn B2 - so a set of eight is minutes of work and the form must stay
  alive through it.

  Unlike a fit, this produces a LIST of results, one per parameter, and it is
  worth reporting them as they arrive rather than at the end: the first few
  verdicts are useful long before the last parameter finishes, and on a long run
  the user needs to see it progressing through named parameters rather than
  watching a number tick. Hence OnParameterDone. }

interface

Uses
  System.Classes, System.SysUtils, System.Generics.Collections,
  uFittingEngine, uFitResult, uFitParameter, uProfileLikelihood;

type
  { One parameter's profile has finished. The runner still owns it; the handler
    should read it, not keep it. }
  TProfileDoneEvent = procedure (profile : TParameterProfile;
                                 index, total : integer) of object;
  TProfileAllDoneEvent = procedure (cancelled : boolean) of object;
  TProfileProgressEvent = procedure (const id : string;
                                     step, total : integer) of object;

  TProfileRunner = class (TThread)
    private
      FEngine   : TFittingEngine;
      FFitResult : TFitResult;
      FIds      : TArray<string>;
      FKind     : TOptimizerKind;
      FMaxIter  : integer;
      FTolerance : double;
      FOptions  : TProfileOptions;

      { Owned here until detached. }
      FProfiles : TObjectList<TParameterProfile>;

      { Parameters that produced NO profile, and why.

        An earlier version simply skipped them - `if prof <> nil then add` with no
        else - so a run in which every parameter failed produced an empty list, no
        report at all (showProfileReport gives up on an empty list) and a plot
        captioned "Profile likelihood" with nothing in it. The user pressed a
        button and the program said nothing whatsoever. Never again. }
      FSkipped : TStringList;

      FOnDone      : TProfileDoneEvent;
      FOnAllDone   : TProfileAllDoneEvent;
      FOnProgress  : TProfileProgressEvent;

      FCancelled   : boolean;

      { Marshalling state, written on the worker and read on the UI thread
        inside Synchronize. }
      FCurrentId    : string;
      FCurrentIndex : integer;
      FLastProfile  : TParameterProfile;

      procedure marshalledParameterDone;
      procedure marshalledAllDone;
      procedure marshalledProgress;
      procedure engineProgress (iteration : integer; currentValue : double);
    protected
      procedure Execute; override;
    public
      constructor Create (engine : TFittingEngine;
                          fitResult : TFitResult;
                          const ids : TArray<string>;
                          kind : TOptimizerKind;
                          maxIterations : integer; tolerance : double;
                          const options : TProfileOptions;
                          onProgress : TProfileProgressEvent;
                          onDone : TProfileDoneEvent;
                          onAllDone : TProfileAllDoneEvent);
      destructor Destroy; override;

      { Stops after the parameter currently in flight. Cancelling mid-parameter
        leaves that profile half-walked, and a half-walked profile would report
        "unidentifiable" for the side it never reached - a wrong answer rather
        than no answer - so the partial one is discarded. }
      procedure cancel;

      { Hands the completed profiles to the caller, which takes ownership. }
      function detachProfiles : TObjectList<TParameterProfile>;

      { "id: reason" for every parameter that produced no profile. Read after the
        run; the runner keeps ownership. }
      property Skipped : TStringList read FSkipped;

      property Cancelled : boolean read FCancelled;
  end;

implementation

constructor TProfileRunner.Create (engine : TFittingEngine;
                                   fitResult : TFitResult;
                                   const ids : TArray<string>;
                                   kind : TOptimizerKind;
                                   maxIterations : integer; tolerance : double;
                                   const options : TProfileOptions;
                                   onProgress : TProfileProgressEvent;
                                   onDone : TProfileDoneEvent;
                                   onAllDone : TProfileAllDoneEvent);
begin
  inherited Create (True);
  FreeOnTerminate := false;

  FEngine     := engine;
  FFitResult  := fitResult;
  FIds        := Copy (ids);
  FKind       := kind;
  FMaxIter    := maxIterations;
  FTolerance  := tolerance;
  FOptions    := options;
  FOnProgress := onProgress;
  FOnDone     := onDone;
  FOnAllDone  := onAllDone;
  FCancelled  := false;

  FProfiles := TObjectList<TParameterProfile>.Create (true);
  FSkipped  := TStringList.Create;
end;


destructor TProfileRunner.Destroy;
begin
  { A dangling method pointer on the engine would fire into freed memory on the
    next run - the same trap uFitRunner guards against. }
  if (FEngine <> nil) and (TMethod (FEngine.OnProgress).Data = Self) then
     FEngine.OnProgress := nil;

  FProfiles.Free;
  FSkipped.Free;
  inherited;
end;


procedure TProfileRunner.cancel;
begin
  FCancelled := true;
  FEngine.cancelFit;   { stops the inner fit and the walk currently running }
end;


function TProfileRunner.detachProfiles : TObjectList<TParameterProfile>;
begin
  result    := FProfiles;
  FProfiles := nil;
end;


procedure TProfileRunner.Execute;
var
  i    : integer;
  prof : TParameterProfile;
begin
  FEngine.OnProgress := engineProgress;
  try
    for i := 0 to High (FIds) do
        begin
        if FCancelled or Terminated then
           Break;

        FCurrentId    := FIds[i];
        FCurrentIndex := i;
        Synchronize (marshalledProgress);

        prof := nil;
        try
          prof := FEngine.profileParameter (FIds[i], FFitResult, FKind,
                                            FMaxIter, FTolerance, FOptions);
          if prof = nil then
             FSkipped.Add (FIds[i] + ': ' + FEngine.LastError);
        except
          on E: Exception do
             begin
             { A failure here is reported, not swallowed. It is still not allowed
               to kill the thread - one awkward parameter must not lose the
               profiles already computed. }
             prof := nil;
             FSkipped.Add (Format ('%s: %s: %s', [FIds[i], E.ClassName, E.Message]));
             end;
        end;

        { A cancel landing mid-parameter leaves the walk incomplete, and an
          incomplete walk reads as "no threshold crossing on that side" - i.e.
          unidentifiable - which is a wrong answer rather than a missing one.
          Discarded. }
        if FCancelled then
           begin
           prof.Free;
           Break;
           end;

        if prof <> nil then
           begin
           FProfiles.Add (prof);
           FLastProfile := prof;
           Synchronize (marshalledParameterDone);
           end;
        end;
  finally
    FEngine.OnProgress := nil;
    Synchronize (marshalledAllDone);
  end;
end;


procedure TProfileRunner.engineProgress (iteration : integer; currentValue : double);
begin
  { The inner fits report their own iterations, which is far too much detail for
    a run measured in parameters. Swallowed; marshalledProgress reports the
    parameter instead. }
end;


procedure TProfileRunner.marshalledProgress;
begin
  if Assigned (FOnProgress) then
     FOnProgress (FCurrentId, FCurrentIndex + 1, Length (FIds));
end;


procedure TProfileRunner.marshalledParameterDone;
begin
  if Assigned (FOnDone) then
     FOnDone (FLastProfile, FCurrentIndex + 1, Length (FIds));
end;


procedure TProfileRunner.marshalledAllDone;
begin
  if Assigned (FOnAllDone) then
     FOnAllDone (FCancelled);
end;

end.
