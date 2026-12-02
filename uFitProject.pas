unit uFitProject;

{ Save / load a fitting project (spec S5, FR-20..FR-22, milestone M7).

  A project is everything needed to reproduce a fit: the model text, the
  dataset(s) with their column->symbol mapping, weighting and steady-state
  settings, the parameter selection (fit flags, guesses, bounds) and the
  optimizer choice + tuning. Written as JSON, so a project is human-readable and
  hand-editable (spec S5).

  This unit is UI-free and drives nothing: saving reads the live objects, and
  loading parses into an in-memory project that the caller then applies. The
  model *compile* stays with the caller, because a project restore has to
  compile before it can sync parameters against the model, and the sequencing -
  and any error it raises - belongs where the UI can report it:

      proj := TFitProject.Create;
      proj.loadFromFile (name, err);
      model.loadFromAntimony (proj.ModelText);     // caller compiles
      parameters.syncFromModel (model);            // caller syncs
      proj.applyParametersTo (parameters);         // overlay saved selection
      proj.moveDataSetsInto (dataSets);            // adopt restored data

  The result of the last fit is saved too, when there is one: a user who saves
  after fitting expects to see that fit again on reload, not a blank Results tab
  and a re-run. The result section (fitted values, standard errors, goodness-of-
  fit, correlation, residuals) is optional - a project saved before any fit, or
  one whose result was invalidated by an edit, simply omits it. }

interface

Uses
  System.SysUtils, System.Classes, System.Math, System.JSON, System.Zip,
  System.Generics.Collections,
  uModelManager, uFitDataSet, uFitParameter, uParameterScale,
  uFittingEngine, uFitResult, uProfileLikelihood, uBootstrap;

const
  ProjectFormatName    = 'ModelFittingProject';

  { 2 (spec S14): each parameter entry gained "scale" and "scaleOverridden".
    3 (spec S13 step 2): each dataset entry gained "enabled" and "weight".
    4 (spec S11.2a): the optimizer entry gained "seed", "stallGenerations" and
      "populationSize", and a new "profile" entry records the profile-likelihood
      settings.
    5 (spec S11.2b): a "numerics" entry records the integrator tolerances, the
      log10 span ratio and the Levenberg-Marquardt derivative step.
    6 (spec S11.2c): a "bootstrap" entry records the replicate count, confidence
      level, resampling seed and whether residuals are inflated.

    Every addition is optional on read, so an older archive still loads and
    simply gets the defaults its version implied - a version 1 or 2 project has
    no "enabled", and comes back with every dataset switched on, which is what
    it meant.

    Version 4 exists for REPRODUCIBILITY, not because the UI can set all of it
    yet. A saved fit is only reproducible if the file says what produced it, and
    that has to be written down BEFORE a default ever changes - otherwise an old
    project silently acquires whatever the new default is. Only values that CAN
    vary are stored: spanRatio, the Levenberg-Marquardt derivative step and the
    integrator tolerances are compile-time constants with no setter, so writing
    them would record a constant and add format surface for nothing. They join
    the file when something can change them. }
  ProjectFormatVersion = 6;

  { A project is now a COMBINE/OMEX archive (a ZIP), not a single JSON file. }
  ProjectFileExtension = '.omex';

  { Fixed entry names inside the archive. Datasets are data/datasetN.csv - see
    dataFileName. }
  ManifestEntry = 'manifest.xml';
  ProjectEntry  = 'project.json';

  { OMEX manifest namespace and the format URIs its entries are tagged with.
    SBML/CSV have community URIs; the project JSON has no standard one, so a
    purl-style custom media type stands in. }
  ManifestNamespace = 'http://identifiers.org/combine.specifications/omex-manifest';
  OmexFormatURI     = 'http://identifiers.org/combine.specifications/omex';
  CsvFormatURI      = 'http://purl.org/NET/mediatypes/text/csv';
  ProjectFormatURI  = 'http://purl.org/NET/mediatypes/application/x-mfit+json';

type
  EFitProjectError = class (Exception);

  { The optimizer choice + tuning, which live on the UI rather than on any
    domain object, so they travel through the project as a plain record. }
  { Spec S11.2a. Profile-likelihood settings, recorded per project because they
    change the reported confidence interval. Confidence and RefineSteps change it
    directly; StepsEachSide and StopFactor decide how far the walk ranges, and so
    whether an open side is found at all. }
  TProjectProfile = record
    Confidence    : double;    { 0.95 etc }
    StepsEachSide : integer;
    RefineSteps   : integer;
    StopFactor    : double;

    class function Default : TProjectProfile; static;
  end;

  { Spec S11.2b. Numerical settings that change results and were previously
    compile-time constants.

    They are recorded even though three of the four are still effectively fixed,
    because the reason for writing settings down is that they MIGHT change - a
    new build, a new roadrunner, or someone exposing a control. Four numbers in
    the JSON removes a class of silent irreproducibility.

    The integrator tolerances were the worst of them: tightenIntegratorTolerances
    is called only from the ssmIntegrate steady-state sweep, so a TIME-COURSE fit
    never set them at all and silently inherited whatever the DLL defaulted to -
    undeclared and unrecorded. Zero here means "whatever the simulator is already
    using", and saving pins the observed value so the project reproduces even if
    that default later moves. }
  TProjectNumerics = record
    { 0 = leave the simulator's own setting alone. }
    RelativeTolerance : double;
    AbsoluteTolerance : double;

    { Bounds spanning at least this factor put a parameter into log10 space. }
    SpanRatio         : double;

    { Levenberg-Marquardt's finite-difference step for the Jacobian. On an
      ill-conditioned problem this decides how good the Jacobian is, and with it
      the whole path the fit takes. }
    DerivativeStep    : double;

    class function Default : TProjectNumerics; static;
  end;

  TProjectOptimizer = record
    Kind          : TOptimizerKind;
    MaxIterations : integer;
    Tolerance     : double;

    { Spec S11.2a. The population methods' tuning parameters. Reachable through
      TOptimizerBase.setTuningParameter (FR-12) and therefore able to vary, which
      is why they are written down. Seed in particular decides the whole search
      path, so a fit is not reproducible without it. }
    Seed           : integer;
    StallGenerations : integer;
    PopulationSize : integer;   { 0 = the optimizer picks from the dimension }

    { Spec S11.1b. Whether a population method evaluates its generation across
      cores. Saved because it is a user preference, not because the file needs it
      to reproduce the fit - the answer is identical either way. }
    Parallel      : boolean;

    class function Default : TProjectOptimizer; static;
  end;

  { One parameter's saved selection. Fitted value / std error are not here (see
    the unit header). }
  TSavedParameter = record
    Id           : string;
    Fit          : boolean;
    InitialGuess : double;
    LowerBound   : double;
    UpperBound   : double;

    { Spec S14. The space the parameter is estimated in.

      For a parameter the user has not overridden this is strictly redundant -
      restoring the bounds re-runs the automatic rule and arrives at the same
      answer - and it is written anyway so the file says plainly what the fit
      will do rather than leaving it to be re-derived.

      ScaleOverridden is NOT redundant. It records that the user chose the scale
      themselves, and without it their choice would be silently replaced by the
      rule's on the next load. }
    Scale           : TParameterScale;
    ScaleOverridden : boolean;
  end;

  TFitProject = class (TObject)
    private
      FModelText   : string;
      FModelIsSBML : boolean;   { the text is SBML rather than Antimony }
      FSourceFile  : string;

      FOptimizer   : TProjectOptimizer;
      FProfile     : TProjectProfile;
      FNumerics    : TProjectNumerics;
      FBootstrap   : TBootstrapOptions;
      FParameters  : TList<TSavedParameter>;
      FDataSets    : TFitDataSetList;   { owned until moved out }
      FResult      : TFitResult;        { owned until detached; nil when none }

      { Set only for the span of loadFromFile, so readDataSet can pull each
        dataset's CSV entry out of the archive currently being read. }
      FLoadZip     : TZipFile;

      function  dataFileName (index : integer) : string;
      function  buildManifest : string;

      procedure writeDataSet (parent : TJSONObject; ds : TFitDataSet; const dataFile : string);
      procedure readDataSet (obj : TJSONObject);
      procedure writeParameters (parent : TJSONObject);
      procedure readParameters (arr : TJSONArray);
      procedure writeOptimizer (parent : TJSONObject);
      procedure writeProfile (parent : TJSONObject);
      procedure readProfile (obj : TJSONObject);
      procedure writeNumerics (parent : TJSONObject);
      procedure readNumerics (obj : TJSONObject);
      procedure writeBootstrap (parent : TJSONObject);
      procedure readBootstrap (obj : TJSONObject);
      procedure readOptimizer (obj : TJSONObject);
      procedure writeResult (parent : TJSONObject);
      procedure readResult (obj : TJSONObject);

      function  buildJSON : TJSONObject;
      procedure readJSON (root : TJSONObject);
    public
      constructor Create;
      destructor  Destroy; override;

      { Fills the project from the live state, ready to save. Copies what it
        needs; holds no reference to the arguments afterwards. fitResult may be
        nil (no fit yet); a result that did not succeed is not saved. }
      procedure captureFrom (model : TModelManager; dataSets : TFitDataSetList;
                             parameters : TFitParameterList;
                             const optimizer : TProjectOptimizer;
                             fitResult : TFitResult = nil);

      { Overrides the model text captured from the model - used when the editor
        holds edits the model has not been re-compiled from, so Save persists
        what the user sees rather than the last compiled version. }
      procedure setModelText (const text : string; isSBML : boolean);

      { FR-20. Returns False with errMsg set; never raises. }
      function saveToFile (const fileName : string; out errMsg : string) : boolean;

      { FR-21. Parses the file into this project. Returns False with errMsg set;
        never raises. Does not touch the model - see the unit header. }
      function loadFromFile (const fileName : string; out errMsg : string) : boolean;

      { Overlays the saved selection (fit / guess / bounds) onto parameters
        already synced from the compiled model, matching by id. A saved id the
        model no longer has is skipped; a model parameter the project did not
        mention keeps its synced defaults. }
      procedure applyParametersTo (parameters : TFitParameterList);

      { Hands the restored datasets to target, which takes ownership; this
        project is left with none. target is cleared first. }
      procedure moveDataSetsInto (target : TFitDataSetList);

      { True when the file carried a saved fit result. }
      function  hasResult : boolean;

      { Hands the restored result to the caller, which takes ownership; this
        project is left with none. nil when there was no saved result. }
      function  detachResult : TFitResult;

      property ModelText   : string  read FModelText;
      property ModelIsSBML : boolean read FModelIsSBML;
      property SourceFile  : string  read FSourceFile;
      property Optimizer   : TProjectOptimizer read FOptimizer;

      { Spec S11.2a. Profile-likelihood settings. Writable so the form can record
        what the user last used without rebuilding the whole project. }
      property Profile     : TProjectProfile read FProfile write FProfile;

      { Spec S11.2b. Numerical settings that change results. }
      property Numerics    : TProjectNumerics read FNumerics write FNumerics;

      { Spec S11.2c. Bootstrap settings. All four change the reported interval,
        so they travel with the project rather than with the machine. }
      property Bootstrap   : TBootstrapOptions read FBootstrap write FBootstrap;
      property DataSets    : TFitDataSetList read FDataSets;
  end;

implementation

Uses
  System.IOUtils, uCSVReader, uCSVWriter;

// ---------------------------------------------------------------------------
// JSON number helpers - the awkward corners
// ---------------------------------------------------------------------------

{ JSON has no NaN or Infinity, and both carry meaning here: Infinity is the
  "no bound" sentinel (uFitParameter), NaN is a missing observation. Both go out
  as JSON null and are read back per context. }
function numberOrNull (const value : double) : TJSONValue;
var
  fmt  : TFormatSettings;
  text : string;
begin
  if IsNan (value) or IsInfinite (value) then
     exit (TJSONNull.Create);

  { The shortest text that reads back to the identical double: try the default
    ~15 significant figures first, which keeps clean numbers clean (2.0679 not
    2.0678999...), and fall back to full round-trip precision only when that
    would lose a bit. Exactness matters - a restored project must re-run
    identically. }
  fmt  := TFormatSettings.Invariant;
  text := FloatToStr (value, fmt);
  if StrToFloat (text, fmt) <> value then
     text := Format ('%.17g', [value], fmt);

  { The string constructor stores the text verbatim, so the precision chosen
    here is what lands in the file. }
  result := TJSONNumber.Create (text);
end;


{ Reads a member that is either a number or null. A null means "absent", which
  the caller maps to whatever its sentinel is (NaN for data, +/-Inf for bounds). }
function readNumber (obj : TJSONObject; const name : string;
                     const nullValue : double) : double;
var
  v : TJSONValue;
begin
  v := obj.Values[name];
  if (v = nil) or (v is TJSONNull) then
     exit (nullValue);
  result := (v as TJSONNumber).AsDouble;
end;


function readInt (obj : TJSONObject; const name : string; def : integer) : integer;
var
  v : TJSONValue;
begin
  v := obj.Values[name];
  if v is TJSONNumber then
     result := (v as TJSONNumber).AsInt
  else
     result := def;
end;


function readBool (obj : TJSONObject; const name : string; def : boolean) : boolean;
var
  v : TJSONValue;
begin
  v := obj.Values[name];
  if v is TJSONBool then
     result := (v as TJSONBool).AsBoolean
  else
     result := def;
end;


function readStr (obj : TJSONObject; const name : string; const def : string = '') : string;
var
  v : TJSONValue;
begin
  v := obj.Values[name];
  if v is TJSONString then
     result := (v as TJSONString).Value
  else
     result := def;
end;


{ Builds a JSON array from a double array, NaN/Inf becoming null. }
function arrayToJSON (const values : TArray<double>) : TJSONArray;
var
  i : integer;
begin
  result := TJSONArray.Create;
  for i := 0 to High (values) do
      result.AddElement (numberOrNull (values[i]));
end;


{ The inverse. A null element becomes nullValue. }
function jsonToArray (arr : TJSONArray; const nullValue : double) : TArray<double>;
var
  i : integer;
  v : TJSONValue;
begin
  if arr = nil then
     exit (nil);
  SetLength (result, arr.Count);
  for i := 0 to arr.Count - 1 do
      begin
      v := arr.Items[i];
      if (v = nil) or (v is TJSONNull) then
         result[i] := nullValue
      else
         result[i] := (v as TJSONNumber).AsDouble;
      end;
end;


{ A rectangular double matrix as an array of arrays. }
function matrixToJSON (const m : TArray<TArray<double>>) : TJSONArray;
var
  i : integer;
begin
  result := TJSONArray.Create;
  for i := 0 to High (m) do
      result.AddElement (arrayToJSON (m[i]));
end;


function jsonToMatrix (arr : TJSONArray; const nullValue : double) : TArray<TArray<double>>;
var
  i : integer;
begin
  if arr = nil then
     exit (nil);
  SetLength (result, arr.Count);
  for i := 0 to arr.Count - 1 do
      if arr.Items[i] is TJSONArray then
         result[i] := jsonToArray (arr.Items[i] as TJSONArray, nullValue)
      else
         result[i] := nil;
end;


function readInt64 (obj : TJSONObject; const name : string; def : Int64) : Int64;
var
  v : TJSONValue;
begin
  v := obj.Values[name];
  if v is TJSONNumber then
     result := (v as TJSONNumber).AsInt64
  else
     result := def;
end;


{ An independent copy of a result, so the project can outlive the run's own
  object (which the UI owns and reuses on the next fit). }
function cloneFitResult (source : TFitResult) : TFitResult;
var
  i    : integer;
  est  : TParameterEstimate;
begin
  result := TFitResult.Create;
  result.Succeeded     := source.Succeeded;
  result.Converged     := source.Converged;
  result.StatusMessage := source.StatusMessage;
  result.OptimizerName := source.OptimizerName;
  result.SumOfSquares  := source.SumOfSquares;

  { Was missing, which is why a SAVED project carried a zero weighted sum even
    after the writer learned to write one - the clone had already lost it. }
  result.WeightedSumOfSquares := source.WeightedSumOfSquares;

  result.ChiSquare     := source.ChiSquare;
  result.RMSE          := source.RMSE;
  result.RSquared      := source.RSquared;
  result.setInformationCriteria (source.AIC, source.AICc);
  result.Iterations    := source.Iterations;
  result.Evaluations   := source.Evaluations;
  result.ObservationCount := source.ObservationCount;
  result.ElapsedMs     := source.ElapsedMs;

  for i := 0 to source.EstimateCount - 1 do
      begin
      est := result.addEstimate (source[i].Id, source[i].InitialGuess,
                                 source[i].FittedValue);
      est.StandardError    := source[i].StandardError;
      est.HasStandardError := source[i].HasStandardError;
      end;

  result.setResiduals (source.Residuals);

  { Spec S13 step 4. Carried on the in-memory copy so a save-then-plot in the same
    session keeps the per-dataset residuals. The FILE does not store the
    boundaries, so a result read back from disk has no layout and
    TFitResult.residualColumn falls back to treating the matrix as one set's. }
  result.setDataSetLayout (source.DataSetNames, source.DataSetColumnBase);
  if source.HasCorrelation then
     result.setCorrelation (source.Correlation);
end;

// ---------------------------------------------------------------------------
// TProjectOptimizer
// ---------------------------------------------------------------------------

class function TProjectNumerics.Default : TProjectNumerics;
begin
  result.RelativeTolerance := 0;      { the simulator's own }
  result.AbsoluteTolerance := 0;
  result.SpanRatio         := 100;    { matches uFitParameter's own default }
  result.DerivativeStep    := 1E-4;   { matches LM_DEFAULT_DERIV_STEP }
end;


class function TProjectProfile.Default : TProjectProfile;
var
  o : TProfileOptions;
begin
  { Taken from TProfileOptions.Default so there is ONE set of defaults rather than
    two that can drift apart. }
  o := TProfileOptions.Default;
  result.Confidence    := o.Confidence;
  result.StepsEachSide := o.StepsEachSide;
  result.RefineSteps   := o.RefineSteps;
  result.StopFactor    := o.StopFactor;
end;


class function TProjectOptimizer.Default : TProjectOptimizer;
begin
  result.Kind          := okLevenbergMarquardt;
  result.Seed             := 1;
  result.StallGenerations := 60;
  result.PopulationSize   := 0;
  { Spec S11.1b. On by default, and on for a project saved before the setting
    existed: it changes speed, not answers. }
  result.Parallel      := true;
  result.MaxIterations := 200;
  result.Tolerance     := 1E-6;
end;

// ---------------------------------------------------------------------------
// Enum <-> string. Stored as words so the file survives an enum being
// re-ordered, and reads sensibly to a human.
// ---------------------------------------------------------------------------

function kindToStr (kind : TDataSetKind) : string;
begin
  if kind = dsSteadyState then result := 'steadyState' else result := 'timeCourse';
end;

function strToKind (const s : string) : TDataSetKind;
begin
  if SameText (s, 'steadyState') then result := dsSteadyState else result := dsTimeCourse;
end;

function weightingToStr (w : TWeightingMode) : string;
begin
  case w of
    wmFromDataErrors : result := 'fromDataErrors';
    wmInverseValue   : result := 'inverseValue';
    wmMean           : result := 'mean';
    wmMeanSquare     : result := 'meanSquare';
    wmStdDev         : result := 'stdDev';
  else
    result := 'uniform';
  end;
end;

{ An unrecognised word falls back to uniform rather than failing the load. Note
  that this differs from TFitDataSet's own default (wmMeanSquare): a project that
  named a mode this build does not know should get the neutral one, not a
  data-derived one it did not ask for. }
function strToWeighting (const s : string) : TWeightingMode;
begin
  if SameText (s, 'fromDataErrors') then result := wmFromDataErrors
  else if SameText (s, 'inverseValue') then result := wmInverseValue
  else if SameText (s, 'mean') then result := wmMean
  else if SameText (s, 'meanSquare') then result := wmMeanSquare
  else if SameText (s, 'stdDev') then result := wmStdDev
  else result := wmUniform;
end;

function methodToStr (m : TSteadyStateMethod) : string;
begin
  if m = ssmSolver then result := 'solver' else result := 'integrate';
end;

function strToMethod (const s : string) : TSteadyStateMethod;
begin
  if SameText (s, 'solver') then result := ssmSolver else result := ssmIntegrate;
end;

function optimizerToStr (kind : TOptimizerKind) : string;
begin
  case kind of
    okNelderMead            : result := 'nelderMead';
    okParticleSwarm         : result := 'particleSwarm';
    okDifferentialEvolution : result := 'differentialEvolution';
  else
    result := 'levenbergMarquardt';
  end;
end;

{ An unrecognised word falls back to Levenberg-Marquardt rather than failing the
  load: a project written by a newer build should still open, with the optimizer
  choice quietly reset, instead of taking the whole file down with it. }
function strToOptimizer (const s : string) : TOptimizerKind;
begin
  if SameText (s, 'nelderMead') then
     result := okNelderMead
  else if SameText (s, 'particleSwarm') then
     result := okParticleSwarm
  else if SameText (s, 'differentialEvolution') then
     result := okDifferentialEvolution
  else
     result := okLevenbergMarquardt;
end;

// ---------------------------------------------------------------------------
// Construction
// ---------------------------------------------------------------------------

constructor TFitProject.Create;
begin
  inherited Create;
  FParameters := TList<TSavedParameter>.Create;
  FDataSets   := TFitDataSetList.Create;   { owns its sets }
  FOptimizer  := TProjectOptimizer.Default;
  FProfile    := TProjectProfile.Default;
  FNumerics   := TProjectNumerics.Default;
  FBootstrap  := TBootstrapOptions.Default;
end;


destructor TFitProject.Destroy;
begin
  FParameters.Free;
  FDataSets.Free;
  FResult.Free;
  inherited;
end;

// ---------------------------------------------------------------------------
// Capture (for saving)
// ---------------------------------------------------------------------------

procedure TFitProject.captureFrom (model : TModelManager; dataSets : TFitDataSetList;
                                   parameters : TFitParameterList;
                                   const optimizer : TProjectOptimizer;
                                   fitResult : TFitResult = nil);
var
  i        : integer;
  saved    : TSavedParameter;
  source   : TFitDataSet;
  copy     : TFitDataSet;
  c        : integer;
begin
  { Prefer the Antimony text the user actually authored; fall back to SBML only
    when there is no Antimony (a model loaded from SBML that would not
    round-trip). }
  if Trim (model.AntimonyText) <> '' then
     begin
     FModelText   := model.AntimonyText;
     FModelIsSBML := false;
     end
  else
     begin
     FModelText   := model.SBMLText;
     FModelIsSBML := true;
     end;
  FSourceFile := model.SourceFile;

  FOptimizer := optimizer;

  FParameters.Clear;
  for i := 0 to parameters.Count - 1 do
      begin
      saved.Id           := parameters[i].Id;
      saved.Fit          := parameters[i].Fit;
      saved.InitialGuess := parameters[i].InitialGuess;
      saved.LowerBound   := parameters[i].LowerBound;
      saved.UpperBound   := parameters[i].UpperBound;
      saved.Scale           := parameters[i].Scale;
      saved.ScaleOverridden := parameters[i].ScaleOverridden;
      FParameters.Add (saved);
      end;

  { Deep-copy the datasets so the project is independent of the live ones. }
  FDataSets.Clear;
  for i := 0 to dataSets.Count - 1 do
      begin
      source := dataSets[i];
      copy := TFitDataSet.Create;
      copy.Name        := source.Name;
      copy.Enabled     := source.Enabled;
      copy.Weight      := source.Weight;
      copy.Kind        := source.Kind;
      copy.Weighting   := source.Weighting;
      copy.SweptSymbol := source.SweptSymbol;
      copy.SteadyState := source.SteadyState;
      copy.setIndependentData (source.IndependentHeader, source.independentValues);
      for c := 0 to source.ColumnCount - 1 do
          copy.addColumnData (source.Columns[c].Header, source.Columns[c].Symbol,
                              source.Columns[c].valuesCopy, source.Columns[c].errorsCopy);
      FDataSets.Add (copy);
      end;

  { Only a real result is worth carrying; a failed run leaves the Results tab
    with nothing to restore. }
  FreeAndNil (FResult);
  if (fitResult <> nil) and fitResult.Succeeded then
     FResult := cloneFitResult (fitResult);
end;

// ---------------------------------------------------------------------------
// JSON out
// ---------------------------------------------------------------------------

procedure TFitProject.writeOptimizer (parent : TJSONObject);
var
  obj : TJSONObject;
begin
  obj := TJSONObject.Create;
  obj.AddPair ('kind', optimizerToStr (FOptimizer.Kind));
  obj.AddPair ('maxIterations', TJSONNumber.Create (FOptimizer.MaxIterations));
  obj.AddPair ('tolerance', numberOrNull (FOptimizer.Tolerance));
  obj.AddPair ('parallel', TJSONBool.Create (FOptimizer.Parallel));

  { Version 4. Written even when the UI cannot yet set them, so the file records
    what the fit actually used and a later change of default cannot rewrite
    history. }
  obj.AddPair ('seed', TJSONNumber.Create (FOptimizer.Seed));
  obj.AddPair ('stallGenerations', TJSONNumber.Create (FOptimizer.StallGenerations));
  obj.AddPair ('populationSize', TJSONNumber.Create (FOptimizer.PopulationSize));

  parent.AddPair ('optimizer', obj);
end;


procedure TFitProject.writeProfile (parent : TJSONObject);
var
  obj : TJSONObject;
begin
  obj := TJSONObject.Create;
  obj.AddPair ('confidence', numberOrNull (FProfile.Confidence));
  obj.AddPair ('stepsEachSide', TJSONNumber.Create (FProfile.StepsEachSide));
  obj.AddPair ('refineSteps', TJSONNumber.Create (FProfile.RefineSteps));
  obj.AddPair ('stopFactor', numberOrNull (FProfile.StopFactor));
  parent.AddPair ('profile', obj);
end;


{ Absent in a version 3 or earlier archive, which gets the current defaults - the
  values those files were in fact computed with, since they were constants then. }
procedure TFitProject.writeNumerics (parent : TJSONObject);
var
  obj : TJSONObject;
begin
  obj := TJSONObject.Create;
  obj.AddPair ('relativeTolerance', numberOrNull (FNumerics.RelativeTolerance));
  obj.AddPair ('absoluteTolerance', numberOrNull (FNumerics.AbsoluteTolerance));
  obj.AddPair ('spanRatio',         numberOrNull (FNumerics.SpanRatio));
  obj.AddPair ('derivativeStep',    numberOrNull (FNumerics.DerivativeStep));
  parent.AddPair ('numerics', obj);
end;


{ Absent before version 5, which gets the defaults - the constants those files
  were in fact computed with. }
procedure TFitProject.readNumerics (obj : TJSONObject);
begin
  FNumerics := TProjectNumerics.Default;
  if obj = nil then
     exit;

  FNumerics.RelativeTolerance := readNumber (obj, 'relativeTolerance',
                                             FNumerics.RelativeTolerance);
  FNumerics.AbsoluteTolerance := readNumber (obj, 'absoluteTolerance',
                                             FNumerics.AbsoluteTolerance);
  FNumerics.SpanRatio         := readNumber (obj, 'spanRatio', FNumerics.SpanRatio);
  FNumerics.DerivativeStep    := readNumber (obj, 'derivativeStep',
                                             FNumerics.DerivativeStep);
end;


{ Spec S11.2c. Every field changes the reported interval, so all four travel with
  the project. The SEED especially: without it a quoted interval can be
  approximately reproduced but never exactly, and "approximately" is not what a
  saved result should mean. }
procedure TFitProject.writeBootstrap (parent : TJSONObject);
var
  obj : TJSONObject;
begin
  obj := TJSONObject.Create;
  obj.AddPair ('replicates',       TJSONNumber.Create (FBootstrap.Replicates));
  obj.AddPair ('confidence',       numberOrNull (FBootstrap.Confidence));
  obj.AddPair ('seed',             TJSONNumber.Create (FBootstrap.Seed));
  obj.AddPair ('inflateResiduals', TJSONBool.Create (FBootstrap.InflateResiduals));
  parent.AddPair ('bootstrap', obj);
end;


{ Absent before version 6, which gets the defaults - no earlier file could have
  been bootstrapped at all. }
procedure TFitProject.readBootstrap (obj : TJSONObject);
var
  v : TJSONValue;
begin
  FBootstrap := TBootstrapOptions.Default;
  if obj = nil then
     exit;

  FBootstrap.Replicates := readInt    (obj, 'replicates', FBootstrap.Replicates);
  FBootstrap.Confidence := readNumber (obj, 'confidence', FBootstrap.Confidence);
  FBootstrap.Seed       := readInt    (obj, 'seed',       FBootstrap.Seed);

  v := obj.Values['inflateResiduals'];
  if v is TJSONBool then
     FBootstrap.InflateResiduals := (v as TJSONBool).AsBoolean;
end;


procedure TFitProject.readProfile (obj : TJSONObject);
begin
  FProfile := TProjectProfile.Default;
  if obj = nil then
     exit;

  FProfile.Confidence    := readNumber (obj, 'confidence',    FProfile.Confidence);
  FProfile.StepsEachSide := readInt    (obj, 'stepsEachSide', FProfile.StepsEachSide);
  FProfile.RefineSteps   := readInt    (obj, 'refineSteps',   FProfile.RefineSteps);
  FProfile.StopFactor    := readNumber (obj, 'stopFactor',    FProfile.StopFactor);
end;


procedure TFitProject.writeParameters (parent : TJSONObject);
var
  arr : TJSONArray;
  obj : TJSONObject;
  i   : integer;
begin
  arr := TJSONArray.Create;
  for i := 0 to FParameters.Count - 1 do
      begin
      obj := TJSONObject.Create;
      obj.AddPair ('id', FParameters[i].Id);
      obj.AddPair ('fit', TJSONBool.Create (FParameters[i].Fit));
      obj.AddPair ('initialGuess', numberOrNull (FParameters[i].InitialGuess));
      { Infinity -> null: an absent bound. }
      obj.AddPair ('lowerBound', numberOrNull (FParameters[i].LowerBound));
      obj.AddPair ('upperBound', numberOrNull (FParameters[i].UpperBound));
      obj.AddPair ('scale', scaleToStr (FParameters[i].Scale));
      obj.AddPair ('scaleOverridden',
                   TJSONBool.Create (FParameters[i].ScaleOverridden));
      arr.AddElement (obj);
      end;
  parent.AddPair ('parameters', arr);
end;


{ Writes the dataset's metadata only - the numeric arrays go to the CSV named by
  dataFile, which saveToFile adds as a separate archive entry. The columns array
  carries just the header->symbol mapping now; the values and errors live in the
  CSV, keyed to columns by position (and, on read, by header). }
procedure TFitProject.writeDataSet (parent : TJSONObject; ds : TFitDataSet;
                                    const dataFile : string);
var
  obj     : TJSONObject;
  ss      : TJSONObject;
  cols    : TJSONArray;
  colObj  : TJSONObject;
  c       : integer;
  options : TSteadyStateOptions;
begin
  obj := TJSONObject.Create;
  obj.AddPair ('name', ds.Name);
  obj.AddPair ('enabled', TJSONBool.Create (ds.Enabled));
  obj.AddPair ('weight', numberOrNull (ds.Weight));
  obj.AddPair ('kind', kindToStr (ds.Kind));
  obj.AddPair ('weighting', weightingToStr (ds.Weighting));
  obj.AddPair ('independentHeader', ds.IndependentHeader);
  obj.AddPair ('sweptSymbol', ds.SweptSymbol);

  options := ds.SteadyState;
  ss := TJSONObject.Create;
  ss.AddPair ('method', methodToStr (options.Method));
  ss.AddPair ('stepEnd', numberOrNull (options.StepEnd));
  ss.AddPair ('stepPoints', TJSONNumber.Create (options.StepPoints));
  ss.AddPair ('tolerance', numberOrNull (options.Tolerance));
  ss.AddPair ('maxSteps', TJSONNumber.Create (options.MaxSteps));
  ss.AddPair ('presimulate', TJSONBool.Create (options.Presimulate));
  obj.AddPair ('steadyState', ss);

  obj.AddPair ('dataFile', dataFile);

  cols := TJSONArray.Create;
  for c := 0 to ds.ColumnCount - 1 do
      begin
      colObj := TJSONObject.Create;
      colObj.AddPair ('header', ds.Columns[c].Header);
      colObj.AddPair ('symbol', ds.Columns[c].Symbol);
      cols.AddElement (colObj);
      end;
  obj.AddPair ('columns', cols);

  (parent.Values['datasets'] as TJSONArray).AddElement (obj);
end;


{ The archive entry name for dataset index. A subfolder keeps the data grouped
  and out of the way of manifest.xml / project.json at the root. }
function TFitProject.dataFileName (index : integer) : string;
begin
  result := Format ('data/dataset%d.csv', [index]);
end;


{ The OMEX manifest: the archive itself, the project JSON (the master entry),
  and one line per dataset CSV. }
function TFitProject.buildManifest : string;
var
  sb : TStringBuilder;
  i  : integer;
begin
  sb := TStringBuilder.Create;
  try
    sb.AppendLine ('<?xml version="1.0" encoding="UTF-8"?>');
    sb.Append ('<omexManifest xmlns="').Append (ManifestNamespace).AppendLine ('">');
    sb.Append ('  <content location="." format="').Append (OmexFormatURI).AppendLine ('"/>');
    sb.Append ('  <content location="./').Append (ProjectEntry)
      .Append ('" format="').Append (ProjectFormatURI).AppendLine ('" master="true"/>');
    for i := 0 to FDataSets.Count - 1 do
        sb.Append ('  <content location="./').Append (dataFileName (i))
          .Append ('" format="').Append (CsvFormatURI).AppendLine ('"/>');
    sb.AppendLine ('</omexManifest>');
    result := sb.ToString;
  finally
    sb.Free;
  end;
end;


procedure TFitProject.writeResult (parent : TJSONObject);
var
  obj  : TJSONObject;
  arr  : TJSONArray;
  est  : TJSONObject;
  i    : integer;
begin
  if (FResult = nil) or not FResult.Succeeded then
     exit;

  obj := TJSONObject.Create;
  obj.AddPair ('optimizerName', FResult.OptimizerName);
  obj.AddPair ('converged', TJSONBool.Create (FResult.Converged));
  obj.AddPair ('status', FResult.StatusMessage);
  obj.AddPair ('sumOfSquares', numberOrNull (FResult.SumOfSquares));

  { Spec S11.2a. The WEIGHTED sum is what the optimizer minimised, and profile
    likelihood measures every point against it - so a project that omits it cannot
    be profiled after loading without re-fitting first. Omitting it is exactly the
    bug this line fixes. }
  obj.AddPair ('weightedSumOfSquares', numberOrNull (FResult.WeightedSumOfSquares));
  obj.AddPair ('chiSquare', numberOrNull (FResult.ChiSquare));
  obj.AddPair ('rmse', numberOrNull (FResult.RMSE));
  obj.AddPair ('rSquared', numberOrNull (FResult.RSquared));
  { AIC / AICc: null when unavailable (a zero-SSR fit, or too small a sample for
    AICc). Written even so, for a self-describing file; readResult tolerates the
    key being absent in projects saved before this field existed. }
  obj.AddPair ('aic', numberOrNull (FResult.AIC));
  obj.AddPair ('aicc', numberOrNull (FResult.AICc));
  obj.AddPair ('iterations', TJSONNumber.Create (FResult.Iterations));
  obj.AddPair ('evaluations', TJSONNumber.Create (FResult.Evaluations));
  obj.AddPair ('observationCount', TJSONNumber.Create (FResult.ObservationCount));
  obj.AddPair ('elapsedMs', TJSONNumber.Create (FResult.ElapsedMs));

  arr := TJSONArray.Create;
  for i := 0 to FResult.EstimateCount - 1 do
      begin
      est := TJSONObject.Create;
      est.AddPair ('id', FResult[i].Id);
      est.AddPair ('initialGuess', numberOrNull (FResult[i].InitialGuess));
      est.AddPair ('fittedValue', numberOrNull (FResult[i].FittedValue));
      est.AddPair ('standardError', numberOrNull (FResult[i].StandardError));
      est.AddPair ('hasStandardError', TJSONBool.Create (FResult[i].HasStandardError));
      arr.AddElement (est);
      end;
  obj.AddPair ('estimates', arr);

  if FResult.HasCorrelation then
     obj.AddPair ('correlation', matrixToJSON (FResult.Correlation));

  obj.AddPair ('residuals', matrixToJSON (FResult.Residuals));

  parent.AddPair ('result', obj);
end;


function TFitProject.buildJSON : TJSONObject;
var
  modelObj : TJSONObject;
  i        : integer;
begin
  result := TJSONObject.Create;
  result.AddPair ('format', ProjectFormatName);
  result.AddPair ('version', TJSONNumber.Create (ProjectFormatVersion));

  modelObj := TJSONObject.Create;
  if FModelIsSBML then
     modelObj.AddPair ('source', 'sbml')
  else
     modelObj.AddPair ('source', 'antimony');
  modelObj.AddPair ('text', FModelText);
  modelObj.AddPair ('sourceFile', FSourceFile);
  result.AddPair ('model', modelObj);

  writeOptimizer (result);
  writeProfile (result);
  writeNumerics (result);
  writeBootstrap (result);
  writeParameters (result);

  result.AddPair ('datasets', TJSONArray.Create);
  for i := 0 to FDataSets.Count - 1 do
      writeDataSet (result, FDataSets[i], dataFileName (i));

  writeResult (result);
end;


{ FR-20. The project is a COMBINE/OMEX archive: a ZIP holding manifest.xml, the
  project JSON (metadata + a CSV reference per dataset), and one CSV per dataset.
  System.Zip (TZipFile) is built in, so this adds no dependency. }
function TFitProject.saveToFile (const fileName : string; out errMsg : string) : boolean;
var
  root : TJSONObject;
  zip  : TZipFile;
  i    : integer;

  procedure addText (const entry, text : string);
  begin
    zip.Add (TEncoding.UTF8.GetBytes (text), entry, zcDeflate);
  end;

begin
  result := false;
  errMsg := '';
  try
    root := buildJSON;
    try
      zip := TZipFile.Create;
      try
        { Overwrite: a re-save replaces the archive rather than merging into a
          stale one. }
        if TFile.Exists (fileName) then
           TFile.Delete (fileName);
        zip.Open (fileName, zmWrite);

        addText (ManifestEntry, buildManifest);
        { Indented so the JSON stays human-readable once unzipped (spec S5). }
        addText (ProjectEntry, root.Format (2));
        for i := 0 to FDataSets.Count - 1 do
            addText (dataFileName (i), datasetToCSVText (FDataSets[i]));

        zip.Close;
      finally
        zip.Free;
      end;
    finally
      root.Free;
    end;
    result := true;
  except
    on E: Exception do
       errMsg := 'Could not save the project: ' + E.Message;
  end;
end;

// ---------------------------------------------------------------------------
// JSON in
// ---------------------------------------------------------------------------

procedure TFitProject.readOptimizer (obj : TJSONObject);
begin
  FOptimizer := TProjectOptimizer.Default;
  if obj = nil then
     exit;
  FOptimizer.Kind          := strToOptimizer (readStr (obj, 'kind'));
  FOptimizer.MaxIterations := readInt (obj, 'maxIterations', FOptimizer.MaxIterations);
  FOptimizer.Tolerance     := readNumber (obj, 'tolerance', FOptimizer.Tolerance);

  { Absent in a project written before the setting existed, and the default is
    True, so an older project opens with it on - which is right: it is faster and
    gives the same answer. }
  FOptimizer.Parallel      := readBool (obj, 'parallel', FOptimizer.Parallel);

  { Version 4. An older archive keeps the defaults, which are the constants it was
    computed with. }
  FOptimizer.Seed             := readInt (obj, 'seed', FOptimizer.Seed);
  FOptimizer.StallGenerations := readInt (obj, 'stallGenerations',
                                          FOptimizer.StallGenerations);
  FOptimizer.PopulationSize   := readInt (obj, 'populationSize',
                                          FOptimizer.PopulationSize);
end;


procedure TFitProject.readParameters (arr : TJSONArray);
var
  i     : integer;
  obj   : TJSONObject;
  saved : TSavedParameter;
begin
  FParameters.Clear;
  if arr = nil then
     exit;
  for i := 0 to arr.Count - 1 do
      begin
      if not (arr.Items[i] is TJSONObject) then
         continue;
      obj := arr.Items[i] as TJSONObject;
      saved.Id           := readStr (obj, 'id');
      saved.Fit          := readBool (obj, 'fit', false);
      saved.InitialGuess := readNumber (obj, 'initialGuess', 0);
      { A null bound means "no bound": the +/-Infinity sentinels. }
      saved.LowerBound   := readNumber (obj, 'lowerBound', NoLowerBound);
      saved.UpperBound   := readNumber (obj, 'upperBound', NoUpperBound);

      { Absent in a version 1 archive: strToScale reads anything unrecognised -
        including an empty string - as linear, and the parameter is treated as
        not overridden, so the automatic rule takes over when the bounds are
        applied. That is precisely version 1 behaviour. }
      saved.Scale           := strToScale (readStr (obj, 'scale'));
      saved.ScaleOverridden := readBool (obj, 'scaleOverridden', false);

      if saved.Id <> '' then
         FParameters.Add (saved);
      end;
end;


procedure TFitProject.readDataSet (obj : TJSONObject);
var
  ds       : TFitDataSet;
  ss       : TJSONValue;
  ssObj    : TJSONObject;
  options  : TSteadyStateOptions;
  cols     : TJSONValue;
  colArr   : TJSONArray;
  colObj   : TJSONObject;
  c, r     : integer;
  dataFile : string;
  csvBytes : TBytes;
  csv      : TCSV;
  rows, ncols : integer;
  indep    : TArray<double>;
  vals, errs : TArray<double>;
  symbolByHeader : TDictionary<string, string>;
  header, symbol : string;
begin
  ds := TFitDataSet.Create;
  try
    ds.Name        := readStr (obj, 'name');

    { Absent before version 3: a project saved then had no way to switch a set
      off, so every set was in the fit at weight 1. }
    ds.Enabled     := readBool (obj, 'enabled', true);
    ds.Weight      := readNumber (obj, 'weight', 1.0);
    if not (ds.Weight > 0) or IsNan (ds.Weight) then
       ds.Weight := 1.0;

    ds.Kind        := strToKind (readStr (obj, 'kind'));
    ds.Weighting   := strToWeighting (readStr (obj, 'weighting'));
    ds.SweptSymbol := readStr (obj, 'sweptSymbol');

    options := TSteadyStateOptions.Default;
    ss := obj.Values['steadyState'];
    if ss is TJSONObject then
       begin
       ssObj := ss as TJSONObject;
       options.Method      := strToMethod (readStr (ssObj, 'method'));
       options.StepEnd     := readNumber (ssObj, 'stepEnd', options.StepEnd);
       options.StepPoints  := readInt (ssObj, 'stepPoints', options.StepPoints);
       options.Tolerance   := readNumber (ssObj, 'tolerance', options.Tolerance);
       options.MaxSteps    := readInt (ssObj, 'maxSteps', options.MaxSteps);
       options.Presimulate := readBool (ssObj, 'presimulate', options.Presimulate);
       end;
    ds.SteadyState := options;

    { The header->symbol mapping is metadata (kept in the JSON so the CSV stays a
      plain data table). Read it into a lookup, then take the numeric data from
      the CSV and match each CSV column to its symbol by header. }
    symbolByHeader := TDictionary<string, string>.Create;
    try
      cols := obj.Values['columns'];
      if cols is TJSONArray then
         begin
         colArr := cols as TJSONArray;
         for c := 0 to colArr.Count - 1 do
             if colArr.Items[c] is TJSONObject then
                begin
                colObj := colArr.Items[c] as TJSONObject;
                symbolByHeader.AddOrSetValue (readStr (colObj, 'header'),
                                              readStr (colObj, 'symbol'));
                end;
         end;

      dataFile := readStr (obj, 'dataFile');
      if (dataFile = '') or (FLoadZip = nil) or (FLoadZip.IndexOf (dataFile) < 0) then
         raise EFitProjectError.CreateFmt (
           'The project archive is missing its data file "%s".', [dataFile]);

      FLoadZip.Read (dataFile, csvBytes);

      csv := TCSV.Create (nil);
      try
        csv.ReadCSVFromString (TEncoding.UTF8.GetString (csvBytes));
        rows  := csv.rows;
        ncols := csv.cols;

        if ncols <= 0 then
           ds.setIndependentData (readStr (obj, 'independentHeader', 'x'), nil)
        else
           begin
           { Column 0 is the independent variable; NaN cells are missing points,
             exactly as the inline form used to carry them. }
           SetLength (indep, rows);
           for r := 0 to rows - 1 do
               indep[r] := csv.data[r, 0];
           ds.setIndependentData (readStr (obj, 'independentHeader', csv.header[0]),
                                  indep);

           for c := 1 to ncols - 1 do
               begin
               SetLength (vals, rows);
               SetLength (errs, rows);
               for r := 0 to rows - 1 do
                   begin
                   vals[r] := csv.data[r, c];
                   errs[r] := csv.error[r, c];
                   end;
               header := csv.header[c];
               if not symbolByHeader.TryGetValue (header, symbol) then
                  symbol := '';
               ds.addColumnData (header, symbol, vals, errs);
               end;
           end;
      finally
        csv.Free;
      end;
    finally
      symbolByHeader.Free;
    end;

    FDataSets.Add (ds);
  except
    ds.Free;
    raise;
  end;
end;


procedure TFitProject.readResult (obj : TJSONObject);
var
  estimates : TJSONValue;
  arr       : TJSONArray;
  estObj    : TJSONObject;
  est       : TParameterEstimate;
  corr      : TJSONValue;
  resid     : TJSONValue;
  i         : integer;
begin
  FreeAndNil (FResult);
  if obj = nil then
     exit;

  FResult := TFitResult.Create;
  FResult.Succeeded     := true;
  FResult.OptimizerName := readStr (obj, 'optimizerName');
  FResult.Converged     := readBool (obj, 'converged', false);
  FResult.StatusMessage := readStr (obj, 'status');
  FResult.SumOfSquares  := readNumber (obj, 'sumOfSquares', 0);

  { Spec S11.2a. Absent in any project saved before the weighted sum was recorded.
    Falling back to the unweighted sum is EXACTLY right for those files - weighting
    defaulted to uniform then, which makes the two identical - and merely wrong by
    a constant factor for a file saved in the brief window where weighting was on
    but this key was not written. In that case the reference objective is too high,
    every profile point beats it, and TParameterProfile.FoundBetter says so and
    declines to quote an interval: the user is told to re-run the fit, which is the
    correct advice. Far better than the zero it used to default to, which produced
    a plausible-looking curve measured against nothing. }
  FResult.WeightedSumOfSquares :=
    readNumber (obj, 'weightedSumOfSquares', FResult.SumOfSquares);
  FResult.ChiSquare     := readNumber (obj, 'chiSquare', 0);
  FResult.RMSE          := readNumber (obj, 'rmse', 0);
  FResult.RSquared      := readNumber (obj, 'rSquared', 0);
  { A missing aic (an older project, or an unavailable criterion saved as null)
    reads back as NaN, which leaves HasInformationCriteria False so the report
    simply omits the line. }
  FResult.setInformationCriteria (readNumber (obj, 'aic', NaN),
                                  readNumber (obj, 'aicc', NaN));
  FResult.Iterations    := readInt (obj, 'iterations', 0);
  FResult.Evaluations   := readInt (obj, 'evaluations', 0);
  FResult.ObservationCount := readInt (obj, 'observationCount', 0);
  FResult.ElapsedMs     := readInt64 (obj, 'elapsedMs', 0);

  estimates := obj.Values['estimates'];
  if estimates is TJSONArray then
     begin
     arr := estimates as TJSONArray;
     for i := 0 to arr.Count - 1 do
         begin
         if not (arr.Items[i] is TJSONObject) then
            continue;
         estObj := arr.Items[i] as TJSONObject;
         est := FResult.addEstimate (readStr (estObj, 'id'),
                                     readNumber (estObj, 'initialGuess', 0),
                                     readNumber (estObj, 'fittedValue', 0));
         est.StandardError    := readNumber (estObj, 'standardError', 0);
         est.HasStandardError := readBool (estObj, 'hasStandardError', false);
         end;
     end;

  resid := obj.Values['residuals'];
  if resid is TJSONArray then
     FResult.setResiduals (jsonToMatrix (resid as TJSONArray, NaN));

  { setCorrelation only "takes" if it is square and matches the estimate count
    (TFitResult.getHasCorrelation), so a mismatched file degrades to no matrix. }
  corr := obj.Values['correlation'];
  if corr is TJSONArray then
     FResult.setCorrelation (jsonToMatrix (corr as TJSONArray, 0));
end;


procedure TFitProject.readJSON (root : TJSONObject);
var
  modelObj : TJSONValue;
  datasets : TJSONValue;
  arr      : TJSONArray;
  version  : integer;
  i        : integer;
begin
  if not SameText (readStr (root, 'format'), ProjectFormatName) then
     raise EFitProjectError.Create ('This is not a Model Fitting project file.');

  version := readInt (root, 'version', 0);
  if version > ProjectFormatVersion then
     raise EFitProjectError.CreateFmt (
       'This project was saved by a newer version of the application ' +
       '(format version %d; this build understands up to %d).',
       [version, ProjectFormatVersion]);

  modelObj := root.Values['model'];
  if modelObj is TJSONObject then
     begin
     FModelText   := readStr (modelObj as TJSONObject, 'text');
     FModelIsSBML := SameText (readStr (modelObj as TJSONObject, 'source'), 'sbml');
     FSourceFile  := readStr (modelObj as TJSONObject, 'sourceFile');
     end
  else
     begin
     FModelText   := '';
     FModelIsSBML := false;
     FSourceFile  := '';
     end;

  if root.Values['optimizer'] is TJSONObject then
     readOptimizer (root.Values['optimizer'] as TJSONObject)
  else
     readOptimizer (nil);

  if root.Values['profile'] is TJSONObject then
     readProfile (root.Values['profile'] as TJSONObject)
  else
     readProfile (nil);

  if root.Values['numerics'] is TJSONObject then
     readNumerics (root.Values['numerics'] as TJSONObject)
  else
     readNumerics (nil);

  if root.Values['bootstrap'] is TJSONObject then
     readBootstrap (root.Values['bootstrap'] as TJSONObject)
  else
     readBootstrap (nil);

  if root.Values['parameters'] is TJSONArray then
     readParameters (root.Values['parameters'] as TJSONArray)
  else
     readParameters (nil);

  FDataSets.Clear;
  datasets := root.Values['datasets'];
  if datasets is TJSONArray then
     begin
     arr := datasets as TJSONArray;
     for i := 0 to arr.Count - 1 do
         if arr.Items[i] is TJSONObject then
            readDataSet (arr.Items[i] as TJSONObject);
     end;

  if root.Values['result'] is TJSONObject then
     readResult (root.Values['result'] as TJSONObject)
  else
     readResult (nil);
end;


{ FR-21. Opens the COMBINE/OMEX archive, reads its project JSON, and pulls each
  dataset's CSV out of the same archive (readDataSet, via FLoadZip). A plain
  file that is not a ZIP - such as a pre-archive .mfit - fails cleanly at Open;
  there is no legacy loader by design. }
function TFitProject.loadFromFile (const fileName : string; out errMsg : string) : boolean;
var
  zip   : TZipFile;
  bytes : TBytes;
  root  : TJSONValue;
begin
  result := false;
  errMsg := '';

  if not TFile.Exists (fileName) then
     begin
     errMsg := 'The project file could not be found: ' + fileName;
     exit;
     end;

  zip := TZipFile.Create;
  try
    try
      zip.Open (fileName, zmRead);
    except
      on E: Exception do
         begin
         errMsg := 'This is not a Model Fitting archive (a COMBINE/OMEX zip was '
                   + 'expected): ' + E.Message;
         exit;
         end;
    end;

    if zip.IndexOf (ProjectEntry) < 0 then
       begin
       errMsg := 'The archive does not contain ' + ProjectEntry + '.';
       exit;
       end;

    try
      zip.Read (ProjectEntry, bytes);
    except
      on E: Exception do
         begin
         errMsg := 'Could not read the project entry: ' + E.Message;
         exit;
         end;
    end;

    root := nil;
    try
      try
        root := TJSONObject.ParseJSONValue (TEncoding.UTF8.GetString (bytes));
      except
        on E: Exception do
           begin
           errMsg := 'The project entry is not valid JSON: ' + E.Message;
           exit;
           end;
      end;

      if not (root is TJSONObject) then
         begin
         errMsg := 'The project entry is empty or malformed.';
         exit;
         end;

      { readDataSet reads each CSV from the open archive through this. }
      FLoadZip := zip;
      try
        try
          readJSON (root as TJSONObject);
          result := true;
        except
          on E: Exception do
             errMsg := E.Message;
        end;
      finally
        FLoadZip := nil;
      end;
    finally
      root.Free;
    end;
  finally
    zip.Free;
  end;
end;

// ---------------------------------------------------------------------------
// Apply to live state (after the caller has compiled + synced)
// ---------------------------------------------------------------------------

procedure TFitProject.applyParametersTo (parameters : TFitParameterList);
var
  i     : integer;
  fp    : TFitParameter;
begin
  for i := 0 to FParameters.Count - 1 do
      begin
      fp := parameters.find (FParameters[i].Id);
      if fp = nil then
         continue;   { the recompiled model no longer has this parameter }
      fp.Fit          := FParameters[i].Fit;
      fp.InitialGuess := FParameters[i].InitialGuess;
      fp.LowerBound   := FParameters[i].LowerBound;
      fp.UpperBound   := FParameters[i].UpperBound;

      { Order matters. Assigning the bounds above has already re-run the
        automatic scale rule, which is the right answer for a parameter the user
        left alone. Only a scale they chose themselves overrides it - otherwise
        a stored scale would outlive the bounds that justified it. }
      if FParameters[i].ScaleOverridden then
         begin
         fp.Scale           := FParameters[i].Scale;
         fp.ScaleOverridden := true;
         end;
      end;
end;


procedure TFitProject.moveDataSetsInto (target : TFitDataSetList);
begin
  target.Clear;
  { Hand each set over and stop owning it, so freeing this project later does
    not free datasets the target is now using. }
  FDataSets.OwnsObjects := false;
  try
    while FDataSets.Count > 0 do
          begin
          target.Add (FDataSets[0]);
          FDataSets.Delete (0);
          end;
  finally
    FDataSets.OwnsObjects := true;
  end;
end;


procedure TFitProject.setModelText (const text : string; isSBML : boolean);
begin
  FModelText   := text;
  FModelIsSBML := isSBML;
end;


function TFitProject.hasResult : boolean;
begin
  result := FResult <> nil;
end;


function TFitProject.detachResult : TFitResult;
begin
  result  := FResult;
  FResult := nil;   { ownership passes to the caller }
end;

end.
