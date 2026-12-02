unit uFitParameter;

{ The fittable-parameter table (spec S5 / FR-9, FR-10).

  One TFitParameter per global parameter in the model. The user marks a subset
  as "fit" and optionally gives bounds; unchecked entries are held fixed.
  Results (FittedValue / StdError) are written back here after a run.

  Each parameter also carries the SPACE it is estimated in - linear or log10
  (spec S14). Kinetic constants are bounded as a multiple ("a tenth to ten times
  the published value"), and searching such a range linearly wastes most of the
  effort: for bounds of [x, 100x], 90.9% of a uniform draw lands in the top
  decade. Measured in OptimizerBench, moving to log10 took jDE from 0% to 100%
  success on a Rastrigin-shaped problem with realistic bounds, and PSO from 7%
  to 97% on a simple one. The scale lives here because it is a property of the
  parameter, not of whichever optimizer happens to run. }

interface

Uses
  System.Classes, System.SysUtils, System.Math,
  System.Generics.Collections,
  uGlobalOptimizerTypes, uParameterScale,
  uModelManager;

type
  TFitParameter = class (TObject)
    private
      FId           : string;
      FFit          : boolean;
      FOriginalValue : double;
      FInitialGuess : double;
      FLowerBound   : double;
      FUpperBound   : double;
      FFittedValue  : double;
      FStdError     : double;
      FHasResult    : boolean;
      FGuessOverridden : boolean;
      FScale        : TParameterScale;
      FScaleOverridden : boolean;
      procedure setLowerBound (value : double);
      procedure setUpperBound (value : double);
    public
      constructor Create (const id : string; currentValue : double);

      { Clears the post-fit fields; the user's selection and bounds survive. }
      procedure clearResult;

      { True when this parameter's bounds permit a log10 search: both finite,
        both positive, and a real range between them. A lower bound of zero has
        no logarithm, and NoLowerBound is NegInfinity, so "no bound given" also
        answers False and the parameter stays linear. }
      function canUseLog10 : boolean;

      { The automatic rule (spec S14.3): log10 once the bounds are positive and
        span spanRatio or more, linear otherwise. Does nothing once the user has
        set the scale themselves. Called whenever a bound changes, so choosing
        bounds is all a novice has to do. }
      { 0 uses the project's span ratio (see setSpanRatio). }
      procedure applyAutoScale (spanRatio : double = 0);

      { The scale actually usable right now. Guards against a stored log10
        surviving a later bound edit that invalidated it - the engine asks for
        this, never for Scale directly. }
      function effectiveScale : TParameterScale;

      property Id           : string  read FId;
      property Fit          : boolean read FFit          write FFit;

      { The value the model carried when it was loaded. Both the preview and a
        fit overwrite the model's parameters, so this is the only record of
        where things started, and is what FR-19's reset restores. }
      property OriginalValue : double read FOriginalValue;


      property InitialGuess : double  read FInitialGuess write FInitialGuess;

      { Writing a bound re-runs the automatic scale rule (unless the user has
        pinned the scale), so the two stay consistent without the form having to
        remember to ask. }
      property LowerBound   : double  read FLowerBound   write setLowerBound;
      property UpperBound   : double  read FUpperBound   write setUpperBound;
      property FittedValue  : double  read FFittedValue  write FFittedValue;
      property StdError     : double  read FStdError     write FStdError;
      property HasResult    : boolean read FHasResult    write FHasResult;

      { The space this parameter is estimated in. Set automatically from the
        bounds; the user may override it in the parameter grid, which sets
        ScaleOverridden and stops the automatic rule touching it again - the
        same inherit-until-touched convention as GuessOverridden below. }
      property Scale           : TParameterScale read FScale write FScale;
      property ScaleOverridden : boolean read FScaleOverridden write FScaleOverridden;

      { True once the user has typed a guess of their own. syncFromModel keeps an
        overridden guess across a recompile; an untouched one refreshes to the
        model value, so editing a value in the model text and re-applying moves
        the guess as the user expects. }
      property GuessOverridden : boolean read FGuessOverridden write FGuessOverridden;
  end;

  TFitParameterList = class (TObjectList<TFitParameter>)
    public
      constructor Create;

      function indexOfId (const id : string) : integer;
      function find (const id : string) : TFitParameter;

      { Rebuilds the list from the model's global parameters. Entries whose id
        survives the reload keep the user's fit flag, guess and bounds, so
        re-compiling an edited model does not silently discard their setup. }
      procedure syncFromModel (model : TModelManager);

      { Number of entries currently marked for fitting. }
      function countSelected : integer;

      procedure clearResults;

      { The entries marked for fitting, in list order. Every array below follows
        this same order, and so does the optimizer's parameter vector. }
      function selected : TArray<TFitParameter>;

      { The three things an optimizer needs, built from the selected entries.
        Bounds and guess are in MODEL units; the scale map converts to and from
        the space the optimizer searches (uParameterScale.TScaleMap). The
        engine's adapter is the only place that should combine them. }
      function buildBounds : TBounds;
      function buildScaleMap : TScaleMap;
      function buildInitialGuess : TArray<double>;

      { Re-runs the automatic scale rule over every entry that the user has not
        pinned. Call after bounds are loaded in bulk - from a project file, say -
        where the per-bound setter path was bypassed. }
      procedure refreshAutoScales (spanRatio : double = 0);
  end;

const
  { Sentinel for "no bound given". Written to the grid as an empty cell. }
  NoLowerBound = System.Math.NegInfinity;
  NoUpperBound = System.Math.Infinity;

function boundToStr (value : double) : string;
function strToBound (const s : string; defaultValue : double) : double;

{ For the parameter grid's scale column and for the project file. Deliberately
  the words the user sees, so the two never drift apart. }
function scaleToStr (scale : TParameterScale) : string;
function strToScale (const s : string) : TParameterScale;

{ The message shown when a bound edit has made log10 impossible (spec S14.4).
  Returns an empty string when there is nothing to say. }
function scaleFallbackMessage (p : TFitParameter) : string;

{ Spec S11.2b. The bound span at which a parameter switches to log10 search.

  A unit variable rather than a constant because it is a per-project modelling
  decision - it decides which space parameters are estimated in, and therefore
  changes results - and because applyAutoScale is reached from the bound setters,
  which have nowhere to thread a parameter through from. Set from the loaded
  project; see uFitProject.TProjectNumerics. }
procedure setSpanRatio (value : double);
function  spanRatioInUse : double;

implementation

var
  GSpanRatio : double = 100;


procedure setSpanRatio (value : double);
begin
  { A ratio of 1 or less would put every bounded parameter into log space and a
    huge one would put none there; both make the automatic rule useless. }
  if (value > 1) and not IsNan (value) and not IsInfinite (value) then
     GSpanRatio := value;
end;


function spanRatioInUse : double;
begin
  result := GSpanRatio;
end;



// ---------------------------------------------------------------------------
// TFitParameter
// ---------------------------------------------------------------------------

constructor TFitParameter.Create (const id : string; currentValue : double);
begin
  inherited Create;
  FId            := id;
  FFit           := false;
  FOriginalValue := currentValue;
  FInitialGuess  := currentValue;   { FR-10: guess defaults to the model value }
  FLowerBound   := NoLowerBound;
  FUpperBound   := NoUpperBound;
  FFittedValue  := 0.0;
  FStdError     := 0.0;
  FHasResult    := false;
  FGuessOverridden := false;
  FScale        := psLinear;   { no bounds yet, so nothing to log }
  FScaleOverridden := false;
end;


procedure TFitParameter.clearResult;
begin
  FFittedValue := 0.0;
  FStdError    := 0.0;
  FHasResult   := false;
end;


function TFitParameter.canUseLog10 : boolean;
begin
  result := (FLowerBound > 0)
            and not IsInfinite (FLowerBound) and not IsNan (FLowerBound)
            and not IsInfinite (FUpperBound) and not IsNan (FUpperBound)
            and (FUpperBound > FLowerBound);
end;


procedure TFitParameter.applyAutoScale (spanRatio : double);
begin
  if FScaleOverridden then
     exit;

  { 0 means "the project's setting". The bound setters call this with no argument,
    so without the indirection the span ratio could only ever be the compile-time
    default no matter what a project recorded. }
  if spanRatio <= 0 then
     spanRatio := GSpanRatio;

  if canUseLog10 and (FUpperBound / FLowerBound >= spanRatio) then
     FScale := psLog10
  else
     FScale := psLinear;
end;


function TFitParameter.effectiveScale : TParameterScale;
begin
  if (FScale = psLog10) and not canUseLog10 then
     result := psLinear
  else
     result := FScale;
end;


procedure TFitParameter.setLowerBound (value : double);
begin
  FLowerBound := value;
  applyAutoScale;
end;


procedure TFitParameter.setUpperBound (value : double);
begin
  FUpperBound := value;
  applyAutoScale;
end;

// ---------------------------------------------------------------------------
// TFitParameterList
// ---------------------------------------------------------------------------

constructor TFitParameterList.Create;
begin
  inherited Create (True);   { owns its entries }
end;


function TFitParameterList.indexOfId (const id : string) : integer;
var
  i : integer;
begin
  for i := 0 to Count - 1 do
      if Items[i].Id = id then
         exit (i);
  result := -1;
end;


function TFitParameterList.find (const id : string) : TFitParameter;
var
  index : integer;
begin
  index := indexOfId (id);
  if index < 0 then
     result := nil
  else
     result := Items[index];
end;


procedure TFitParameterList.syncFromModel (model : TModelManager);
var
  i        : integer;
  id       : string;
  previous : TFitParameter;
  current  : TFitParameter;
  carried  : TFitParameterList;
begin
  { Take ownership of the old entries away from the list so they survive the
    Clear, then free them once their settings have been copied across. }
  carried := TFitParameterList.Create;
  try
    for i := 0 to Count - 1 do
        carried.Add (Items[i]);
    OwnsObjects := false;
    try
      Clear;
    finally
      OwnsObjects := true;
    end;

    if model = nil then
       exit;

    for i := 0 to model.ParameterCount - 1 do
        begin
        id      := model.ParameterIds[i];
        current := TFitParameter.Create (id, model.getParameterValue (i));
        Add (current);

        previous := carried.find (id);
        if previous <> nil then
           begin
           current.Fit        := previous.Fit;
           current.LowerBound := previous.LowerBound;
           current.UpperBound := previous.UpperBound;

           { Assigning the bounds above has already re-run the automatic scale
             rule. A scale the user pinned themselves outlives a recompile, the
             same as an edited guess does. }
           if previous.ScaleOverridden then
              begin
              current.Scale           := previous.Scale;
              current.ScaleOverridden := true;
              end;

           { A guess the user edited is theirs to keep; one they never touched
             (current already holds the fresh model value) is left to refresh, so
             a change made in the model text and re-applied reaches the guess. }
           if previous.GuessOverridden then
              begin
              current.InitialGuess    := previous.InitialGuess;
              current.GuessOverridden := true;
              end;
           end;
        end;
  finally
    carried.Free;
  end;
end;


function TFitParameterList.countSelected : integer;
var
  i : integer;
begin
  result := 0;
  for i := 0 to Count - 1 do
      if Items[i].Fit then
         Inc (result);
end;


procedure TFitParameterList.clearResults;
var
  i : integer;
begin
  for i := 0 to Count - 1 do
      Items[i].clearResult;
end;


function TFitParameterList.selected : TArray<TFitParameter>;
var
  i, n : integer;
begin
  SetLength (result, countSelected);
  n := 0;
  for i := 0 to Count - 1 do
      if Items[i].Fit then
         begin
         result[n] := Items[i];
         Inc (n);
         end;
end;


function TFitParameterList.buildBounds : TBounds;
var
  chosen : TArray<TFitParameter>;
  lo, hi : TArray<double>;
  i      : integer;
begin
  chosen := selected;
  SetLength (lo, Length (chosen));
  SetLength (hi, Length (chosen));
  for i := 0 to High (chosen) do
      begin
      lo[i] := chosen[i].LowerBound;
      hi[i] := chosen[i].UpperBound;
      end;
  result := TBounds.Create (lo, hi);
end;


function TFitParameterList.buildScaleMap : TScaleMap;
var
  chosen : TArray<TFitParameter>;
  i      : integer;
begin
  chosen := selected;
  SetLength (result.Scales, Length (chosen));
  for i := 0 to High (chosen) do
      result.Scales[i] := chosen[i].effectiveScale;
end;


function TFitParameterList.buildInitialGuess : TArray<double>;
var
  chosen : TArray<TFitParameter>;
  i      : integer;
begin
  chosen := selected;
  SetLength (result, Length (chosen));
  for i := 0 to High (chosen) do
      result[i] := chosen[i].InitialGuess;
end;


procedure TFitParameterList.refreshAutoScales (spanRatio : double);
var
  i : integer;
begin
  for i := 0 to Count - 1 do
      Items[i].applyAutoScale (spanRatio);
end;

// ---------------------------------------------------------------------------
// Bound formatting - an absent bound shows as an empty cell, not '-INF'
// ---------------------------------------------------------------------------

function boundToStr (value : double) : string;
begin
  if IsInfinite (value) or IsNan (value) then
     result := ''
  else
     result := FloatToStr (value);
end;


function strToBound (const s : string; defaultValue : double) : double;
var
  value : double;
begin
  if Trim (s) = '' then
     result := defaultValue
  else if TryStrToFloat (Trim (s), value) then
     result := value
  else
     result := defaultValue;
end;

// ---------------------------------------------------------------------------
// Scale formatting
// ---------------------------------------------------------------------------

function scaleToStr (scale : TParameterScale) : string;
begin
  if scale = psLog10 then
     result := 'log10'
  else
     result := 'linear';
end;


function strToScale (const s : string) : TParameterScale;
begin
  if SameText (Trim (s), 'log10') then
     result := psLog10
  else
     result := psLinear;   { anything unrecognised, and a v1 project with no
                             scale recorded, reads as linear }
end;


function scaleFallbackMessage (p : TFitParameter) : string;
begin
  result := '';
  if p = nil then
     exit;
  if (p.Scale = psLog10) and not p.canUseLog10 then
     result := Format ('%s: lower bound must be above zero for log10 - ' +
                       'scale used as linear', [p.Id]);
end;

end.
