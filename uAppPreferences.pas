unit uAppPreferences;

{ Settings that belong to the PERSON and the MACHINE, not to the project.

  The dividing line matters more than the file format. A setting that can change
  a fitted number has to travel with the project, or two people opening the same
  .omex get different answers - that is the whole reason uFitProject grew a
  version 4 (spec S11.2a). What lives here is the remainder: things that change
  how long a run takes, or how the answer is displayed, and nothing else.

    MaxWorkers, Parallel   how much of the machine a fit may use. Results are
                           identical either way (B2ParallelTest proves it to the
                           bit); only the wall clock and the fan noise change.
    PreviewPoints          how smooth the preview curve is. Presentation.
    RSquaredFloor          when the results pane calls a fit worth checking. A
                           display threshold, not a calculation.

  Stored as JSON under the user's home directory so it survives a reinstall and
  is readable and hand-editable if something goes wrong. UI-free, so the rules
  above can be tested without a form. }

interface

Uses
  System.SysUtils, System.Classes, System.IOUtils, System.JSON, System.Math;

type
  TAppPreferences = record
    { 0 = one model instance per logical processor. Lower it to keep the machine
      usable during a long fit; 1 is the single-threaded path. }
    MaxWorkers        : integer;

    { Whether a population method may evaluate its generation across threads. }
    Parallel          : boolean;

    { Points in a preview curve, and in a dose-response preview. The dose figure
      is lower because each of its points is a steady-state solve rather than one
      row of a single integration. }
    PreviewPoints     : integer;
    PreviewDosePoints : integer;

    { R-squared below which the results pane adds a "worth checking" note. 0.90
      suits the clean synthetic models; real, noisy biological data legitimately
      sits under it, which is why it is adjustable rather than fixed. }
    RSquaredFloor     : double;

    class function Default : TAppPreferences; static;

    { Pulls every value back inside a usable range. Applied on load, so a
      hand-edited or corrupt file degrades to something sane instead of, say,
      asking for zero preview points. }
    procedure clampToSane;
  end;

{ Where the file lives. Public so a diagnostic can report it. }
function preferencesFileName : string;

{ Never raises and never reports failure: a missing or unreadable preferences
  file is not an error, it just means the defaults apply. Losing a preference is
  an inconvenience; refusing to start over one would not be. }
function loadPreferences : TAppPreferences;

{ True when the file was written. Worth reporting - silently failing to save a
  preference means the user sets it again every session and never learns why. }
function savePreferences (const prefs : TAppPreferences; out errMsg : string) : boolean;

implementation

const
  PreferencesFolder = 'ModelFitting';
  PreferencesFile   = 'preferences.json';

class function TAppPreferences.Default : TAppPreferences;
begin
  result.MaxWorkers        := 0;      { one per logical processor }
  result.Parallel          := true;
  result.PreviewPoints     := 200;
  result.PreviewDosePoints := 50;
  result.RSquaredFloor     := 0.90;
end;


procedure TAppPreferences.clampToSane;
begin
  MaxWorkers        := EnsureRange (MaxWorkers, 0, 256);
  PreviewPoints     := EnsureRange (PreviewPoints, 10, 20000);
  PreviewDosePoints := EnsureRange (PreviewDosePoints, 5, 2000);

  { A floor of 1 would flag every fit and a floor of 0 would flag none; either
    makes the warning useless rather than merely wrong. }
  if IsNan (RSquaredFloor) then
     RSquaredFloor := 0.90;
  RSquaredFloor := EnsureRange (RSquaredFloor, 0.0, 0.9999);
end;


function preferencesFileName : string;
begin
  result := TPath.Combine (TPath.Combine (TPath.GetHomePath, PreferencesFolder),
                           PreferencesFile);
end;


function loadPreferences : TAppPreferences;
var
  text : string;
  root : TJSONObject;
  v    : TJSONValue;

  function num (const name : string; def : double) : double;
  var
    j : TJSONValue;
  begin
    j := root.Values[name];
    if (j = nil) or not (j is TJSONNumber) then
       exit (def);
    result := (j as TJSONNumber).AsDouble;
  end;

  function bool (const name : string; def : boolean) : boolean;
  var
    j : TJSONValue;
  begin
    j := root.Values[name];
    if j is TJSONBool then
       result := (j as TJSONBool).AsBoolean
    else
       result := def;
  end;

begin
  result := TAppPreferences.Default;

  try
    if not TFile.Exists (preferencesFileName) then
       exit;

    text := TFile.ReadAllText (preferencesFileName, TEncoding.UTF8);
    v    := TJSONObject.ParseJSONValue (text);
    if not (v is TJSONObject) then
       begin
       v.Free;
       exit;
       end;

    root := v as TJSONObject;
    try
      result.MaxWorkers        := Round (num ('maxWorkers',        result.MaxWorkers));
      result.Parallel          :=        bool ('parallel',         result.Parallel);
      result.PreviewPoints     := Round (num ('previewPoints',     result.PreviewPoints));
      result.PreviewDosePoints := Round (num ('previewDosePoints', result.PreviewDosePoints));
      result.RSquaredFloor     :=        num ('rSquaredFloor',     result.RSquaredFloor);
    finally
      root.Free;
    end;
  except
    { Deliberately swallowed - see the interface comment. A bad preferences file
      must not stop the application starting. }
    on E: Exception do
       result := TAppPreferences.Default;
  end;

  result.clampToSane;
end;


function savePreferences (const prefs : TAppPreferences; out errMsg : string) : boolean;
var
  root : TJSONObject;
  dir  : string;
begin
  result := false;
  errMsg := '';

  try
    dir := TPath.GetDirectoryName (preferencesFileName);
    if not TDirectory.Exists (dir) then
       TDirectory.CreateDirectory (dir);

    root := TJSONObject.Create;
    try
      root.AddPair ('maxWorkers',        TJSONNumber.Create (prefs.MaxWorkers));
      root.AddPair ('parallel',          TJSONBool.Create   (prefs.Parallel));
      root.AddPair ('previewPoints',     TJSONNumber.Create (prefs.PreviewPoints));
      root.AddPair ('previewDosePoints', TJSONNumber.Create (prefs.PreviewDosePoints));
      root.AddPair ('rSquaredFloor',     TJSONNumber.Create (prefs.RSquaredFloor));

      TFile.WriteAllText (preferencesFileName, root.Format (2), TEncoding.UTF8);
      result := true;
    finally
      root.Free;
    end;
  except
    on E: Exception do
       errMsg := Format ('Preferences could not be saved to %s: %s',
                         [preferencesFileName, E.Message]);
  end;
end;

end.
