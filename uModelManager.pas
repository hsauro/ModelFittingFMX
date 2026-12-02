unit uModelManager;

{ Owns the active kinetic model.

  Responsibilities (spec S5):
    - load the Antimony/SBML DLLs once at start-up
    - convert Antimony text to SBML and push it into RoadRunner
    - load a model from an .ant / .xml / .sbml file
    - expose the model's global parameters (the fittable quantities in v1)

  Nothing in here touches the UI: the form asks for a load and reads back
  LastError / the parameter list. }

interface

Uses
  System.Classes, System.SysUtils, System.Generics.Collections,
  uRoadRunner;

type
  { How the source text handed to the manager should be interpreted. }
  TModelSourceKind = (mskAntimony, mskSBML);

  TModelManager = class (TObject)
    private
      FRoadRunner    : TRoadRunner;
      FParameterIds  : TStringList;   { global parameter ids, refreshed on load }
      FAntimonyText  : string;
      FSBMLText      : string;
      FModelLoaded   : boolean;
      FLastError     : string;
      FSourceFile    : string;

      function  getParameterCount : integer;
      function  getParameterId (index : integer) : string;
      procedure refreshParameterIds;
      procedure clearModelState;
    public
      { Loads libantimony and roadrunner_c_api. Call once, before any
        TModelManager is created. Returns False with errMsg set on failure. }
      class function initialiseLibraries (var errMsg : string) : boolean;

      { True when the source text looks like XML rather than Antimony. }
      class function looksLikeSBML (const text : string) : boolean;

      { WRITING A VALUE INTO A ROADRUNNER MODEL IS NOT THREAD-SAFE, EVEN ACROSS
        SEPARATE INSTANCES. These serialise it process-wide.

        Measured with Tests\RRErrorRaceProbe.dpr - eight threads, eight instances
        of BioPreDyn B2, each loaded serially beforehand, 150 iterations each:

          no parameter access at all      1200 simulations, exit 0
          144 READS per iteration         exit 0
          144 WRITES per iteration        STATUS_HEAP_CORRUPTION (0xC0000374)

        So concurrent simulation is fine and concurrent reading is fine;
        libSetGlobalParameterByIndex has state it shares between instances, and
        two threads in it at once corrupt the heap. The process is killed by
        Windows outright - no exception, no dialog, no Delphi error code - which
        is why the full B2 parallel fit appeared to "just vanish".

        A lock costs almost nothing here. Writing 144 parameters is 144 trivial
        calls; the integration that follows is a multi-dataset ODE solve, and that
        stays fully parallel. Parallelism is preserved, which is the point.

        Recursive (Windows CRITICAL_SECTION), so a caller may hold the lock across
        a batch of writes - see TFittingEngine.applyTrialParameters - and the
        individual setters may still take it without deadlocking. }
      class procedure beginModelWrites;
      class procedure endModelWrites;

      constructor Create;
      destructor  Destroy; override;

      { Compile Antimony -> SBML and load the SBML into RoadRunner.
        Returns False and sets LastError if either step fails. }
      function loadFromAntimony (const antimonyText : string) : boolean;

      { Load SBML straight into RoadRunner; also back-converts to Antimony so
        the editor has something readable to show.

        needAntimony = False skips that back-conversion, for a model instance
        nobody will read the text of - the fitting engine's worker pool. It is
        the expensive half of loading, so a pool of twenty is far cheaper
        without it. }
      function loadFromSBML (const sbmlText : string;
                             needAntimony : boolean = true) : boolean;

      { Sniffs the file content and routes to one of the two above. }
      function loadFromFile (const fileName : string) : boolean;

      { Converts Antimony text to SBML, for export. A pure text conversion that
        does not touch the loaded model, so the editor's current text can be
        exported without a recompile first. False with errMsg set on failure. }
      function antimonyToSBML (const antimonyText : string;
                               out sbml, errMsg : string) : boolean;

      { Current value of a global parameter, by index into ParameterIds. }
      function  getParameterValue (index : integer) : double;
      procedure setParameterValue (index : integer; value : double);
      function  indexOfParameter (const id : string) : integer;

      { Symbols a data column can be mapped onto (FR-6). Caller owns the list. }
      function  getTimeCourseSymbols : TStringList;

      { Boundary species, the only quantity a v1 dose-response may sweep
        (FR-7 / spec Q3). Caller owns the list. }
      function  getBoundarySpeciesSymbols : TStringList;

      { True when id names a boundary species of the current model, matched the
        way uFitDataSet matches symbols so '[Xo]' and 'Xo' both find it. A model
        reload can drop the species a dataset still names, so the dose-response
        path checks before it sweeps. }
      function  isBoundarySpecies (const id : string) : boolean;

      { True when id is something the model can report a value for - i.e. it
        appears in the time-course selection list the mapping dropdown is built
        from. Matching follows normaliseSymbol, so '[S1]' and 'S1' agree.

        Worth checking before a dose-response sweep: RoadRunner's getValue
        answers 0 for an id it does not recognise rather than failing, so an
        unknown symbol would otherwise turn into a column of plausible-looking
        zero model values and a silently wrong fit. }
      function  knowsSymbol (const id : string) : boolean;

      { M6. Read/write any model symbol by id - the swept boundary species on
        the way in, the observed species/fluxes on the way out. Check the id
        with knowsSymbol first; getSymbolValue cannot tell an unknown symbol
        from a genuine zero. }
      function  getSymbolValue (const id : string) : double;
      procedure setSymbolValue (const id : string; value : double);

      { Solves for the steady state the model is currently configured for.
        Raises if the solver does not converge. }
      procedure solveSteadyState;

      property RoadRunner     : TRoadRunner read FRoadRunner;
      property ModelLoaded    : boolean     read FModelLoaded;
      property LastError      : string      read FLastError;
      property AntimonyText   : string      read FAntimonyText;
      property SBMLText       : string      read FSBMLText;
      property SourceFile     : string      read FSourceFile;
      property ParameterCount : integer     read getParameterCount;
      property ParameterIds[index : integer] : string read getParameterId;
  end;

implementation

Uses
  System.IOUtils, System.StrUtils, System.SyncObjs,
  uCommonTypes, uAntimonyAPI,
  { for normaliseSymbol only - the '[Xo]' vs 'Xo' rule must be the one the
    dataset already maps columns by, not a second, subtly different one. }
  uFitDataSet;

var
  { See TModelManager.beginModelWrites. Process-wide, not per instance. }
  GModelWriteLock : TCriticalSection;

// ---------------------------------------------------------------------------
// Library start-up
// ---------------------------------------------------------------------------

class function TModelManager.initialiseLibraries (var errMsg : string) : boolean;
var
  rrErr : AnsiString;
begin
  result := false;
  errMsg := '';

  if not uAntimonyAPI.loadAntimonyLibrary (errMsg) then
     begin
     errMsg := 'Unable to load the Antimony library. This is usually the result of a ' +
               'bad installation: ' + errMsg;
     exit;
     end;

  if not uRoadRunner.loadRoadRunner (rrErr) then
     begin
     errMsg := 'Unable to load the libRoadRunner library. This is usually the result of a ' +
               'bad installation: ' + string (rrErr);
     exit;
     end;

  result := true;
end;


class function TModelManager.looksLikeSBML (const text : string) : boolean;
var
  trimmed : string;
begin
  trimmed := TrimLeft (text);
  result := trimmed.StartsWith ('<') or
            (Pos ('<sbml', LowerCase (trimmed)) > 0);
end;

// ---------------------------------------------------------------------------
// Construction
// ---------------------------------------------------------------------------

constructor TModelManager.Create;
begin
  inherited Create;
  FRoadRunner   := TRoadRunner.Create;
  FParameterIds := TStringList.Create;
  FModelLoaded  := false;
end;


destructor TModelManager.Destroy;
begin
  FParameterIds.Free;
  FRoadRunner.Free;
  inherited;
end;


procedure TModelManager.clearModelState;
begin
  FModelLoaded := false;
  FParameterIds.Clear;
  FSBMLText := '';
end;

// ---------------------------------------------------------------------------
// Loading
// ---------------------------------------------------------------------------

function TModelManager.loadFromAntimony (const antimonyText : string) : boolean;
var
  conversion : TModelErrorState;
begin
  result := false;
  FLastError := '';
  FAntimonyText := antimonyText;

  if Trim (antimonyText) = '' then
     begin
     FLastError := 'There is no model to compile - the Antimony editor is empty.';
     clearModelState;
     exit;
     end;

  try
    conversion := uAntimonyAPI.getSBMLFromAntimony (AnsiString (antimonyText));
  except
    on E: Exception do
       begin
       FLastError := 'Antimony error: ' + E.Message;
       clearModelState;
       exit;
       end;
  end;

  if not conversion.ok then
     begin
     FLastError := 'Antimony error: ' + conversion.errMsg;
     clearModelState;
     exit;
     end;

  result := loadFromSBML (conversion.sbmlStr);
  { loadFromSBML overwrites FAntimonyText with the round-tripped version; keep
    what the user actually typed so their formatting and comments survive. }
  if result then
     FAntimonyText := antimonyText;
end;


function TModelManager.loadFromSBML (const sbmlText : string;
                                     needAntimony : boolean = true) : boolean;
begin
  result := false;
  FLastError := '';

  try
    if not FRoadRunner.loadSBMLFromString (sbmlText) then
       begin
       FLastError := 'RoadRunner could not load the model: ' + FRoadRunner.getLastError;
       clearModelState;
       exit;
       end;
  except
    on E: Exception do
       begin
       FLastError := 'RoadRunner error: ' + E.Message;
       clearModelState;
       exit;
       end;
  end;

  FSBMLText    := sbmlText;
  FModelLoaded := true;

  { Best effort only - a model that RoadRunner accepted but libantimony will not
    round-trip is still a usable model, so a failure here is not fatal.

    Skipped entirely for a worker copy (needAntimony = False). The Antimony text
    exists so the editor has something readable to show; a fitting worker never
    shows anything. On BioPreDyn B2 this conversion is the dominant cost of
    creating an instance, and a pool builds one per logical processor. }
  if needAntimony then
     try
       FAntimonyText := string (uAntimonyAPI.getAntimonyFromSBML (AnsiString (sbmlText)));
     except
       on E: Exception do
          FAntimonyText := '';
     end
  else
     FAntimonyText := '';

  refreshParameterIds;
  result := true;
end;


function TModelManager.loadFromFile (const fileName : string) : boolean;
var
  contents : string;
begin
  result := false;
  FLastError := '';

  if not TFile.Exists (fileName) then
     begin
     FLastError := 'Unable to locate the model file [' + fileName + ']';
     exit;
     end;

  try
    contents := TFile.ReadAllText (fileName);
  except
    on E: Exception do
       begin
       FLastError := 'Unable to read [' + fileName + ']: ' + E.Message;
       exit;
       end;
  end;

  if looksLikeSBML (contents) then
     result := loadFromSBML (contents)
  else
     result := loadFromAntimony (contents);

  if result then
     FSourceFile := fileName;
end;


function TModelManager.antimonyToSBML (const antimonyText : string;
                                       out sbml, errMsg : string) : boolean;
var
  conversion : TModelErrorState;
begin
  result := false;
  sbml   := '';
  errMsg := '';

  if Trim (antimonyText) = '' then
     begin
     errMsg := 'There is no model to export - the Antimony editor is empty.';
     exit;
     end;

  try
    conversion := uAntimonyAPI.getSBMLFromAntimony (AnsiString (antimonyText));
  except
    on E: Exception do
       begin
       errMsg := 'Antimony error: ' + E.Message;
       exit;
       end;
  end;

  if not conversion.ok then
     begin
     errMsg := 'Antimony error: ' + conversion.errMsg;
     exit;
     end;

  sbml   := conversion.sbmlStr;
  result := true;
end;

// ---------------------------------------------------------------------------
// Global parameters
// ---------------------------------------------------------------------------

procedure TModelManager.refreshParameterIds;
var
  ids : TStringList;
begin
  FParameterIds.Clear;
  if not FModelLoaded then
     exit;

  { getGlobalParameterIds hands back a list the caller owns. }
  ids := FRoadRunner.getGlobalParameterIds;
  try
    FParameterIds.Assign (ids);
  finally
    ids.Free;
  end;
end;


function TModelManager.getParameterCount : integer;
begin
  result := FParameterIds.Count;
end;


function TModelManager.getParameterId (index : integer) : string;
begin
  if (index < 0) or (index >= FParameterIds.Count) then
     raise ERangeError.CreateFmt ('Global parameter index %d is out of range', [index]);
  result := FParameterIds[index];
end;


function TModelManager.getParameterValue (index : integer) : double;
begin
  if not FModelLoaded then
     raise Exception.Create ('No model is loaded.');
  result := FRoadRunner.getGlobalParameterByIndex (index);
end;


procedure TModelManager.setParameterValue (index : integer; value : double);
begin
  if not FModelLoaded then
     raise Exception.Create ('No model is loaded.');

  { Serialised - see beginModelWrites. This is the exact call the probe proved
    unsafe across instances. }
  beginModelWrites;
  try
    FRoadRunner.setGlobalParameterByIndex (index, value);
  finally
    endModelWrites;
  end;
end;


function TModelManager.indexOfParameter (const id : string) : integer;
begin
  result := FParameterIds.IndexOf (id);
end;


{ Every species a data column may be mapped onto.

  This used to return RoadRunner's current time-course SELECTION list, which is
  wrong in a way that stayed hidden while there was one dataset. The selection
  list is not a property of the model - the engine overwrites it with just the
  species it is about to simulate. So after previewing or fitting one dataset,
  asking "what can I map onto?" came back with that dataset's species and
  nothing else, and a second dataset measuring anything different could not be
  mapped at all: the symbol was missing from the drop-down and auto-mapping
  silently matched none of its columns.

  Reading the floating species from the model instead makes the answer depend on
  the model, which is what every caller assumed it already did. RoadRunner
  returns these bracketed, e.g. [cglcex] - the same form the selection list gave
  and the same form stored in saved projects, so existing mappings still match. }
function TModelManager.getTimeCourseSymbols : TStringList;
begin
  if not FModelLoaded then
     begin
     result := TStringList.Create;
     exit;
     end;
  result := FRoadRunner.getFloatingSpeciesIds;
end;


function TModelManager.getBoundarySpeciesSymbols : TStringList;
begin
  if not FModelLoaded then
     begin
     result := TStringList.Create;
     exit;
     end;
  { RoadRunner returns these already bracketed, e.g. [Xo], which is the form
    setValue expects for a concentration. }
  result := FRoadRunner.getBoundarySpeciesIds;
end;


{ Shared by isBoundarySpecies and knowsSymbol; frees the list it is handed. }
function listContainsSymbol (symbols : TStringList; const id : string) : boolean;
var
  key : string;
  i   : integer;
begin
  result := false;
  try
    key := normaliseSymbol (id);
    if key = '' then
       exit;

    for i := 0 to symbols.Count - 1 do
        if normaliseSymbol (symbols[i]) = key then
           exit (true);
  finally
    symbols.Free;
  end;
end;


function TModelManager.isBoundarySpecies (const id : string) : boolean;
begin
  if not FModelLoaded then
     exit (false);
  result := listContainsSymbol (getBoundarySpeciesSymbols, id);
end;


function TModelManager.knowsSymbol (const id : string) : boolean;
begin
  if not FModelLoaded then
     exit (false);
  result := listContainsSymbol (getTimeCourseSymbols, id);
end;

// ---------------------------------------------------------------------------
// Steady state (M6 / FR-14)
// ---------------------------------------------------------------------------

function TModelManager.getSymbolValue (const id : string) : double;
begin
  if not FModelLoaded then
     raise Exception.Create ('No model is loaded.');

  result := FRoadRunner.getValue (AnsiString (id));
end;


procedure TModelManager.setSymbolValue (const id : string; value : double);
begin
  if not FModelLoaded then
     raise Exception.Create ('No model is loaded.');

  { Serialised for the same reason as setParameterValue - it is a model write,
    and the dose-response sweep calls it from worker threads (one setSymbolValue
    per dose inside TFittingEngine.sweepOverDoses).

    The getLastError inside the lock is deliberate: that reads roadrunner's
    PROCESS-GLOBAL error string, so it must not run while another thread is in a
    call that could rewrite it. Holding the write lock across both is what makes
    the pair safe. }
  beginModelWrites;
  try
    { Unlike getValue, setValue reports failure honestly. }
    if not FRoadRunner.setValue (AnsiString (id), value) then
       raise Exception.CreateFmt ('The model would not accept a value for "%s": %s',
                                  [id, FRoadRunner.getLastError]);
  finally
    endModelWrites;
  end;
end;


class procedure TModelManager.beginModelWrites;
begin
  GModelWriteLock.Enter;
end;


class procedure TModelManager.endModelWrites;
begin
  GModelWriteLock.Leave;
end;


procedure TModelManager.solveSteadyState;
begin
  if not FModelLoaded then
     raise Exception.Create ('No model is loaded.');
  FRoadRunner.steadyState;
end;

initialization
  { One lock for the whole process, because the state roadrunner shares is
    process-wide: a per-instance lock would guard nothing. }
  GModelWriteLock := TCriticalSection.Create;

finalization
  GModelWriteLock.Free;

end.
