unit uFitDataSet;

{ The experimental dataset being fitted (spec S5, FR-4 .. FR-8).

  Shape: one independent variable (time for a time-course, or the swept
  boundary species for a dose-response) plus one or more observed columns.
  Each observed column carries its own values, optional per-point measurement
  errors, and the model symbol it is mapped onto. A column with no symbol is
  carried but ignored by the fit.

  Multiple datasets (spec S11.4) are a v2 feature, but nothing here assumes it
  is the only one - hence TFitDataSetList and the per-dataset kind / sweep
  settings, which travel with the set rather than living in the engine. }

interface

Uses
  System.Classes, System.SysUtils, System.Math,
  System.Generics.Collections,
  uCSVReader;

type
  { FR-7. Decides whether the engine simulates or solves for steady state. }
  TDataSetKind = (dsTimeCourse, dsSteadyState);

  { FR-8. How a residual is scaled before it enters the sum of squares.

    Spec S13.6. Adding residuals from different sources into one number makes
    them compete, and the competition is not fair by default: a species sitting
    near 4.0 produces larger absolute errors than one near 0.2 and dominates even
    when both were measured equally well. Untreated, the program reports a good
    total while fitting the small data badly.

    The last three are the COPASI scheme, and they differ from wmInverseValue in
    a way that matters: they scale by ONE number per measured quantity, computed
    from that column's data as a whole, rather than by each point's own value.
    Per-point scaling lets a single near-zero observation acquire enormous
    leverage; a per-column scale cannot. That is why these, and not
    wmInverseValue, are what a multi-source fit should use.

    wmMeanSquare is the default (see TFitDataSet.Create). }
  TWeightingMode = (
    wmUniform,          { every point counts equally - absolute error }
    wmFromDataErrors,   { use the '+/-' term imported with each point }
    wmInverseValue,     { relative error, per point: scale by 1/|y| }
    wmMean,             { per column: scale by 1 / mean |y| }
    wmMeanSquare,       { per column: scale by 1 / sqrt (mean y^2) - the default }
    wmStdDev            { per column: scale by 1 / standard deviation of y }
  );

  TObservedColumn = class (TObject)
    private
      FHeader : string;
      FSymbol : string;
      FValues : TArray<double>;
      FErrors : TArray<double>;
      function getValue (index : integer) : double;
      function getError (index : integer) : double;
      function getCount : integer;
    public
      constructor Create (const header : string);

      { True when at least one point carried a '+/-' term. }
      function hasErrors : boolean;
      function isMapped : boolean;

      { Whole-column copies for persistence (M7). A copy, so a caller cannot
        reach into the column's storage through them. }
      function valuesCopy : TArray<double>;
      function errorsCopy : TArray<double>;

      property Header : string read FHeader write FHeader;
      property Symbol : string read FSymbol write FSymbol;
      property Count  : integer read getCount;
      property Values[index : integer] : double read getValue;
      property Errors[index : integer] : double read getError;
  end;

  { How a steady state is reached at each dose of a sweep. }
  TSteadyStateMethod = (
    { Integrate forward in fixed chunks until the rates of change go quiet.
      Measured at ~0.2 ms per dose against ~113 ms for the solver on the same
      model - roughly 600x - because roadrunner's steadyState carries a large
      fixed cost per call that a better starting point does not reduce.

      What it cannot reach is not a real limitation here. It only finds stable
      steady states, but an unstable branch is not something this application
      can fit in any case: noise makes it unrealisable in a natural
      environment, so there is no experimental data on it to fit. And a model
      that oscillates has no steady state to fit at all - the data for it is a
      time course, which is the other dataset kind. }
    ssmIntegrate,

    { roadrunner's steadyState (a Newton solve). Kept as a fallback for a model
      whose approach to steady state is too slow to integrate through, not
      because it reaches states integration cannot - see above. }
    ssmSolver);

  { Steady-state solving is not a trivial numerical problem, so both how it is
    reached and the numbers behind it are the user's to set.

    StepEnd / StepPoints mean "how far to integrate in one go", and serve both
    methods: the chunk size for ssmIntegrate, and the length of the
    presimulation that precedes a solve for ssmSolver. A Newton solve started
    from the model's initial conditions can be far outside the basin of the
    steady state, and integrating briefly first hands it a much better starting
    point.

    Deliberately not long. Integrating for a long time is just a slow way of
    solving for the steady state, and for an oscillatory or bistable model a
    long run can settle somewhere the user did not intend. }
  TSteadyStateOptions = record
    Method      : TSteadyStateMethod;
    StepEnd     : double;    { time units per integration chunk }
    StepPoints  : integer;   { points in that chunk }
    Tolerance   : double;    { ssmIntegrate: stop when sum(rate^2) <= this }
    MaxSteps    : integer;   { ssmIntegrate: give up after this many chunks }
    Presimulate : boolean;   { ssmSolver: integrate once before solving }

    class function Default : TSteadyStateOptions; static;
    { False with a reason when the settings could not be used. }
    function validate (out errMsg : string) : boolean;
  end;

  TFitDataSet = class (TObject)
    private
      FName              : string;
      FSourceFile        : string;
      FEnabled           : boolean;
      FWeight            : double;
      FKind              : TDataSetKind;
      FWeighting         : TWeightingMode;

      { Spec S13.6. One weight scale per column for the data-derived modes,
        computed from that column's data as a whole rather than per point.

        Cached because it is a full pass over the column and the objective asks
        for a weight once per observation per run. Invalidated whenever the mode
        or the data changes; refreshWeightScales rebuilds it, and the engine calls
        that once at the start of every run so a fit can never read a stale one. }
      FColumnScale       : TArray<double>;
      FScalesValid       : boolean;

      FIndependentHeader : string;
      FSweptSymbol       : string;
      FSteadyState       : TSteadyStateOptions;
      FIndependent       : TArray<double>;
      FColumns           : TObjectList<TObservedColumn>;

      procedure setWeighting (value : TWeightingMode);

      { The per-quantity scale for one column under the current mode: 1 for the
        modes that do not use one. }
      function  columnScale (columnIndex : integer) : double;

      function  getColumn (index : integer) : TObservedColumn;
      function  getColumnCount : integer;
      function  getPointCount : integer;
      function  getIndependent (index : integer) : double;
      procedure buildFrom (csv : TCSV; const sourceName : string);
    public
      constructor Create;
      destructor  Destroy; override;

      procedure clear;
      function  isEmpty : boolean;

      { FR-4. Replaces any existing contents. Returns False with errMsg set. }
      function loadFromCSVFile (const fileName : string; out errMsg : string) : boolean;

      { FR-5. Same parser, fed from pasted clipboard text. }
      function loadFromText (const text : string; const sourceName : string;
                             out errMsg : string) : boolean;

      { FR-6. Sets every column whose header names a model symbol. Matching
        ignores case and the [] that RoadRunner wraps concentrations in, so a
        'S1' column finds the '[S1]' selector. Returns how many were mapped. }
      function autoMapColumns (symbols : TStrings) : integer;

      function mappedColumnCount : integer;
      function indexOfHeader (const header : string) : integer;

      { FR-5 hand editing. Pass NaN to mark a point missing. }
      procedure setObservation (columnIndex, pointIndex : integer; value : double);
      procedure setIndependentValue (pointIndex : integer; value : double);

      { A point is missing when its cell was empty or unparseable. Missing
        points are carried so row numbers still line up, but must be skipped
        when residuals are formed. }
      function isMissing (columnIndex, pointIndex : integer) : boolean;

      { Multiplier applied to a residual before squaring: residual * weight.
        Follows from the weighting mode; always finite and positive. }
      function weightAt (columnIndex, pointIndex : integer) : double;

      { Spec S13.6. Recomputes the per-column weight scales from the current
        data. Cheap and idempotent; the engine calls it once per run so the
        objective never reads a scale left over from earlier data. Safe to call
        at any time - weightAt also rebuilds lazily if it finds them stale. }
      procedure refreshWeightScales;

      { Marks the cached scales as needing a rebuild. Called whenever the data or
        the mode changes. }
      procedure invalidateWeightScales;

      { Total number of usable observations across all mapped columns - the
        length of the residual vector the engine will build in M4. }
      function residualCount : integer;

      { The independent column as a plain array: the time grid a simulation is
        run over, or the dose grid a steady-state sweep visits. A copy, so the
        caller cannot reach back into the dataset through it. }
      function independentValues : TArray<double>;

      { M7 persistence. Rebuilds a dataset from stored arrays rather than from
        CSV text, so a saved project restores byte-for-byte instead of being
        re-parsed. Use setIndependentData first (it clears any columns), then
        addColumnData once per observed series. NaN entries mark missing points,
        exactly as an empty CSV cell would. }
      procedure setIndependentData (const header : string; const values : TArray<double>);
      procedure addColumnData (const header, symbol : string;
                               const values, errors : TArray<double>);

      { Checks the set is fit for a run. Reports the first problem found. }
      function validate (out errMsg : string) : boolean;

      property Name              : string  read FName              write FName;
      property SourceFile        : string  read FSourceFile;

      { Spec S13. Whether this set takes part in the next fit.

        Worth more than the one boolean costs: switching a set off, fitting the
        rest, and seeing how well the result predicts the one left out is the
        cheapest honest check that a fit means anything. It also answers "which
        dataset is fighting the others" - disable and re-run. }
      property Enabled           : boolean read FEnabled           write FEnabled;

      { Multiplies every residual from this set before it is squared (spec
        S13.6). The user's lever for "I trust this data more than that data".

        It matters as soon as a fit spans more than one set, because the sets
        compete and the competition is not fair by default: in B2, dataset 1
        contributes 4 species x 14 points = 56 residuals and dataset 3
        contributes 8, so dataset 1 has seven times the influence purely from
        having been measured more often. }
      property Weight            : double  read FWeight            write FWeight;
      property Kind              : TDataSetKind   read FKind       write FKind;
      property Weighting         : TWeightingMode read FWeighting  write setWeighting;
      property IndependentHeader : string  read FIndependentHeader write FIndependentHeader;
      property SweptSymbol       : string  read FSweptSymbol       write FSweptSymbol;

      { Dose-response only; ignored for a time course. }
      property SteadyState : TSteadyStateOptions read FSteadyState write FSteadyState;
      property PointCount        : integer read getPointCount;
      property ColumnCount       : integer read getColumnCount;
      property Independent[index : integer] : double read getIndependent;
      property Columns[index : integer] : TObservedColumn read getColumn; default;
  end;

  { Present from v1 so the engine and the project file can grow into
    multi-dataset fitting (spec S11.4) without reshaping either. }
  TFitDataSetList = class (TObjectList<TFitDataSet>)
    public
      constructor Create;
  end;

{ 'S1', '[S1]' and 's1' all reduce to the same key. }
function normaliseSymbol (const symbol : string) : string;

implementation

// ---------------------------------------------------------------------------
// TSteadyStateOptions
// ---------------------------------------------------------------------------

class function TSteadyStateOptions.Default : TSteadyStateOptions;
begin
  { Integration by default - it is ~600x faster than the solver and, with the
    integrator tolerances the engine tightens, just as accurate. }
  result.Method := ssmIntegrate;

  { Sixty time units suits the usual kinetic model, whose rate constants are
    order 1: long enough that one chunk normally settles it, short enough that
    an oscillatory model is noticed rather than run for ever. }
  result.StepEnd    := 60.0;
  result.StepPoints := 5;

  { On the sum of squared rates of change. }
  result.Tolerance := 1E-6;
  result.MaxSteps  := 100;

  { Solver mode only; free (~0.1 ms) and only ever helps. }
  result.Presimulate := true;
end;


function TSteadyStateOptions.validate (out errMsg : string) : boolean;
begin
  result := false;
  errMsg := '';

  { The step settings drive the solver's presimulation too, so they only go
    unchecked when the solver is being used without one. }
  if (Method = ssmIntegrate) or Presimulate then
     begin
     if not (StepEnd > 0) then
        begin
        errMsg := 'The steady-state integration step must be longer than zero.';
        exit;
        end;

     { simulateTimes needs a grid, not a single instant. }
     if StepPoints < 2 then
        begin
        errMsg := 'The steady-state integration step needs at least two points.';
        exit;
        end;
     end;

  if Method = ssmIntegrate then
     begin
     if not (Tolerance > 0) then
        begin
        errMsg := 'The steady-state tolerance must be greater than zero.';
        exit;
        end;

     if MaxSteps < 1 then
        begin
        errMsg := 'At least one steady-state integration step must be allowed.';
        exit;
        end;
     end;

  result := true;
end;

// ---------------------------------------------------------------------------
// TObservedColumn
// ---------------------------------------------------------------------------

constructor TObservedColumn.Create (const header : string);
begin
  inherited Create;
  FHeader := header;
  FSymbol := '';
end;


function TObservedColumn.getCount : integer;
begin
  result := Length (FValues);
end;


function TObservedColumn.getValue (index : integer) : double;
begin
  result := FValues[index];
end;


function TObservedColumn.getError (index : integer) : double;
begin
  result := FErrors[index];
end;


function TObservedColumn.hasErrors : boolean;
var
  i : integer;
begin
  for i := 0 to Length (FErrors) - 1 do
      if FErrors[i] > 0 then
         exit (true);
  result := false;
end;


function TObservedColumn.isMapped : boolean;
begin
  result := Trim (FSymbol) <> '';
end;


function TObservedColumn.valuesCopy : TArray<double>;
begin
  result := Copy (FValues);
end;


function TObservedColumn.errorsCopy : TArray<double>;
begin
  result := Copy (FErrors);
end;

// ---------------------------------------------------------------------------
// Symbol matching
// ---------------------------------------------------------------------------

function normaliseSymbol (const symbol : string) : string;
begin
  result := Trim (symbol);
  if result.StartsWith ('[') and result.EndsWith (']') then
     result := Copy (result, 2, Length (result) - 2);
  result := LowerCase (Trim (result));
end;

// ---------------------------------------------------------------------------
// TFitDataSet
// ---------------------------------------------------------------------------

constructor TFitDataSet.Create;
begin
  inherited Create;
  FColumns   := TObjectList<TObservedColumn>.Create (True);
  FEnabled   := true;   { a set that has been loaded is one the user wants }
  FWeight    := 1.0;
  FKind      := dsTimeCourse;
  { Spec S13.6. Relative error, not absolute, is the right default the moment a
    fit spans more than one data source - and it is a reasonable default even for
    one, because species in a model routinely differ by orders of magnitude and
    absolute error silently hands the fit to the abundant ones. wmUniform remains
    available and is still the right choice for data that is already on one
    scale. }
  FWeighting := wmMeanSquare;
  FScalesValid := false;
  FIndependentHeader := 'time';
  FSteadyState       := TSteadyStateOptions.Default;
end;


destructor TFitDataSet.Destroy;
begin
  FColumns.Free;
  inherited;
end;


procedure TFitDataSet.clear;
begin
  FColumns.Clear;
  SetLength (FIndependent, 0);
  FName       := '';
  FSourceFile := '';
  FIndependentHeader := 'time';
  FSweptSymbol := '';
  invalidateWeightScales;   { the columns they described are gone }
end;


function TFitDataSet.isEmpty : boolean;
begin
  result := (Length (FIndependent) = 0) or (FColumns.Count = 0);
end;


function TFitDataSet.getColumnCount : integer;
begin
  result := FColumns.Count;
end;


function TFitDataSet.getColumn (index : integer) : TObservedColumn;
begin
  result := FColumns[index];
end;


function TFitDataSet.getPointCount : integer;
begin
  result := Length (FIndependent);
end;


function TFitDataSet.getIndependent (index : integer) : double;
begin
  result := FIndependent[index];
end;


function TFitDataSet.indexOfHeader (const header : string) : integer;
var
  i : integer;
begin
  for i := 0 to FColumns.Count - 1 do
      if SameText (FColumns[i].Header, header) then
         exit (i);
  result := -1;
end;

// ---------------------------------------------------------------------------
// Import
// ---------------------------------------------------------------------------

{ Column 0 of the source is the independent variable (FR-4); the rest become
  observed columns. }
procedure TFitDataSet.buildFrom (csv : TCSV; const sourceName : string);
var
  r, c   : integer;
  column : TObservedColumn;
begin
  FColumns.Clear;
  SetLength (FIndependent, csv.rows);

  { New data means new scales. }
  invalidateWeightScales;

  if csv.numberOfHeaders > 0 then
     FIndependentHeader := csv.header[0]
  else
     FIndependentHeader := 'x';

  for r := 0 to csv.rows - 1 do
      FIndependent[r] := csv.data[r, 0];

  for c := 1 to csv.cols - 1 do
      begin
      if c < csv.numberOfHeaders then
         column := TObservedColumn.Create (csv.header[c])
      else
         column := TObservedColumn.Create ('Column ' + IntToStr (c + 1));
      FColumns.Add (column);

      SetLength (column.FValues, csv.rows);
      SetLength (column.FErrors, csv.rows);
      for r := 0 to csv.rows - 1 do
          begin
          column.FValues[r] := csv.data[r, c];
          column.FErrors[r] := csv.error[r, c];
          end;
      end;

  FName       := sourceName;
  FSourceFile := '';
end;


function TFitDataSet.loadFromCSVFile (const fileName : string; out errMsg : string) : boolean;
var
  csv : TCSV;
begin
  result := false;
  errMsg := '';

  if not FileExists (fileName) then
     begin
     errMsg := 'Unable to locate the data file [' + fileName + ']';
     exit;
     end;

  csv := TCSV.Create (nil);
  try
    try
      csv.ReadCSV (fileName);
    except
      on E: Exception do
         begin
         errMsg := 'Could not read [' + ExtractFileName (fileName) + ']: ' + E.Message;
         exit;
         end;
    end;

    if csv.cols < 2 then
       begin
       errMsg := 'The file needs at least two columns: the independent variable ' +
                 'followed by one or more measured series.';
       exit;
       end;

    buildFrom (csv, ExtractFileName (fileName));
    FSourceFile := fileName;
    result := true;
  finally
    csv.Free;
  end;
end;


function TFitDataSet.loadFromText (const text : string; const sourceName : string;
                                   out errMsg : string) : boolean;
var
  csv : TCSV;
begin
  result := false;
  errMsg := '';

  if Trim (text) = '' then
     begin
     errMsg := 'There is nothing to paste.';
     exit;
     end;

  csv := TCSV.Create (nil);
  try
    try
      csv.ReadCSVFromString (text);
    except
      on E: Exception do
         begin
         errMsg := 'Could not read the pasted data: ' + E.Message;
         exit;
         end;
    end;

    if csv.cols < 2 then
       begin
       errMsg := 'The pasted data needs at least two columns: the independent ' +
                 'variable followed by one or more measured series.';
       exit;
       end;

    buildFrom (csv, sourceName);
    result := true;
  finally
    csv.Free;
  end;
end;

// ---------------------------------------------------------------------------
// Mapping (FR-6)
// ---------------------------------------------------------------------------

function TFitDataSet.autoMapColumns (symbols : TStrings) : integer;
var
  i, s  : integer;
  key   : string;
begin
  result := 0;
  if symbols = nil then
     exit;

  for i := 0 to FColumns.Count - 1 do
      begin
      key := normaliseSymbol (FColumns[i].Header);
      for s := 0 to symbols.Count - 1 do
          if normaliseSymbol (symbols[s]) = key then
             begin
             FColumns[i].Symbol := symbols[s];
             Inc (result);
             break;
             end;
      end;
end;


function TFitDataSet.mappedColumnCount : integer;
var
  i : integer;
begin
  result := 0;
  for i := 0 to FColumns.Count - 1 do
      if FColumns[i].isMapped then
         Inc (result);
end;

// ---------------------------------------------------------------------------
// Residual support
// ---------------------------------------------------------------------------

procedure TFitDataSet.setObservation (columnIndex, pointIndex : integer; value : double);
begin
  FColumns[columnIndex].FValues[pointIndex] := value;

  { The data-derived scales summarise this column, so editing a cell changes
    them. Cheap: it only marks them stale, and the next fit rebuilds. }
  invalidateWeightScales;
end;


procedure TFitDataSet.setIndependentValue (pointIndex : integer; value : double);
begin
  FIndependent[pointIndex] := value;
end;


function TFitDataSet.isMissing (columnIndex, pointIndex : integer) : boolean;
begin
  result := IsNan (FColumns[columnIndex].Values[pointIndex]) or
            IsNan (FIndependent[pointIndex]);
end;


procedure TFitDataSet.setWeighting (value : TWeightingMode);
begin
  if value = FWeighting then
     exit;
  FWeighting := value;
  invalidateWeightScales;   { the scales are mode-specific }
end;


procedure TFitDataSet.invalidateWeightScales;
begin
  FScalesValid := false;
end;


{ Spec S13.6. One scale per column, from that column's data as a whole.

  All three summaries ignore missing points, and all three fall back to 1 when
  the column gives no usable number - an all-missing column, or a constant column
  under wmStdDev whose deviation is zero. Falling back to 1 rather than to
  something enormous matters: a zero scale would delete the column from the fit
  and an infinite one would let it swamp everything, and neither is what "this
  column carries no scale information" should mean. }
procedure TFitDataSet.refreshWeightScales;
var
  c, r    : integer;
  col     : TObservedColumn;
  n       : integer;
  sum     : double;
  sumSq   : double;
  mean    : double;
  value   : double;
  scale   : double;
begin
  SetLength (FColumnScale, ColumnCount);

  for c := 0 to ColumnCount - 1 do
      begin
      FColumnScale[c] := 1.0;

      if not (FWeighting in [wmMean, wmMeanSquare, wmStdDev]) then
         continue;

      col   := FColumns[c];
      n     := 0;
      sum   := 0;
      sumSq := 0;

      for r := 0 to PointCount - 1 do
          begin
          if isMissing (c, r) then
             continue;
          value := col.Values[r];
          sum   := sum + Abs (value);
          sumSq := sumSq + Sqr (value);
          Inc (n);
          end;

      if n = 0 then
         continue;

      mean  := sum / n;
      scale := 0;

      case FWeighting of
        wmMean       : scale := mean;
        wmMeanSquare : scale := Sqrt (sumSq / n);
        wmStdDev :
          begin
          { Population standard deviation about the mean of the VALUES, not of
            their absolute values, so a column straddling zero is described
            honestly. One point has no spread and falls through to 1. }
          if n < 2 then
             scale := 0
          else
             begin
             sum := 0;
             for r := 0 to PointCount - 1 do
                 if not isMissing (c, r) then
                    sum := sum + col.Values[r];
             mean := sum / n;

             sumSq := 0;
             for r := 0 to PointCount - 1 do
                 if not isMissing (c, r) then
                    sumSq := sumSq + Sqr (col.Values[r] - mean);
             scale := Sqrt (sumSq / n);
             end;
          end;
      end;

      if (scale > 1e-30) and not IsNan (scale) and not IsInfinite (scale) then
         FColumnScale[c] := 1.0 / scale;
      end;

  FScalesValid := true;
end;


function TFitDataSet.columnScale (columnIndex : integer) : double;
begin
  { Lazy rebuild, so a caller that never calls refreshWeightScales still gets a
    correct answer rather than a stale one. }
  if not FScalesValid or (Length (FColumnScale) <> ColumnCount) then
     refreshWeightScales;

  if (columnIndex >= 0) and (columnIndex <= High (FColumnScale)) then
     result := FColumnScale[columnIndex]
  else
     result := 1.0;
end;


function TFitDataSet.weightAt (columnIndex, pointIndex : integer) : double;
var
  sigma : double;
  value : double;
begin
  case FWeighting of
    wmFromDataErrors :
      begin
      sigma := FColumns[columnIndex].Errors[pointIndex];
      { A point with no error term must not dominate the fit, so fall back to
        uniform weight rather than to an infinite one. }
      if (sigma > 0) and not IsNan (sigma) then
         result := 1.0 / sigma
      else
         result := 1.0;
      end;

    wmInverseValue :
      begin
      value := FColumns[columnIndex].Values[pointIndex];
      if IsNan (value) or (Abs (value) < 1e-12) then
         result := 1.0
      else
         result := 1.0 / Abs (value);
      end;

    wmMean, wmMeanSquare, wmStdDev :
      begin
      { Spec S13.6: "where the imported data carries error bars, those take
        precedence". A measured uncertainty is better information about how much
        a point should count than any summary derived from the column, so it wins
        where it exists; the column scale covers the rest. }
      sigma := FColumns[columnIndex].Errors[pointIndex];
      if (sigma > 0) and not IsNan (sigma) then
         result := 1.0 / sigma
      else
         result := columnScale (columnIndex);
      end;
  else
    result := 1.0;
  end;

  { The per-set weight multiplies whatever the weighting mode decided, so the
    two are independent: the mode says how points within this set compare, the
    weight says how this set compares with the others. Guarded because a zero or
    negative weight would silently delete the set from the fit rather than
    down-weight it, and a NaN would poison the whole objective. }
  if (FWeight > 0) and not IsNan (FWeight) then
     result := result * FWeight;
end;


function TFitDataSet.residualCount : integer;
var
  c, r : integer;
begin
  result := 0;
  for c := 0 to FColumns.Count - 1 do
      if FColumns[c].isMapped then
         for r := 0 to PointCount - 1 do
             if not isMissing (c, r) then
                Inc (result);
end;

function TFitDataSet.independentValues : TArray<double>;
begin
  result := Copy (FIndependent);
end;


procedure TFitDataSet.setIndependentData (const header : string;
                                          const values : TArray<double>);
begin
  FColumns.Clear;
  FIndependentHeader := header;
  FIndependent       := Copy (values);
end;


procedure TFitDataSet.addColumnData (const header, symbol : string;
                                     const values, errors : TArray<double>);
var
  column : TObservedColumn;
  n, i   : integer;
begin
  column := TObservedColumn.Create (header);
  column.Symbol := symbol;
  FColumns.Add (column);

  { Every column carries one entry per independent point; a caller that hands
    over a short array has the tail filled with "missing" rather than left to
    trip an out-of-range read during a fit. }
  n := Length (FIndependent);
  SetLength (column.FValues, n);
  SetLength (column.FErrors, n);
  for i := 0 to n - 1 do
      begin
      if i < Length (values) then
         column.FValues[i] := values[i]
      else
         column.FValues[i] := NaN;
      if i < Length (errors) then
         column.FErrors[i] := errors[i]
      else
         column.FErrors[i] := 0;
      end;
end;

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

function TFitDataSet.validate (out errMsg : string) : boolean;
var
  r : integer;
begin
  result := false;
  errMsg := '';

  if isEmpty then
     begin
     errMsg := 'No data has been imported yet.';
     exit;
     end;

  if PointCount < 2 then
     begin
     errMsg := 'At least two data points are needed to fit a model.';
     exit;
     end;

  for r := 0 to PointCount - 1 do
      if IsNan (FIndependent[r]) then
         begin
         errMsg := Format ('Row %d has no value for "%s"; the independent variable ' +
                           'must be present on every row.', [r + 1, FIndependentHeader]);
         exit;
         end;

  { simulateEx walks a forward time grid, and a dose-response sweep is
    presented in increasing dose order, so both kinds need a sorted column. }
  for r := 1 to PointCount - 1 do
      if FIndependent[r] <= FIndependent[r - 1] then
         begin
         errMsg := Format ('"%s" must increase down the rows, but row %d (%g) is not ' +
                           'greater than row %d (%g).',
                           [FIndependentHeader, r + 1, FIndependent[r],
                            r, FIndependent[r - 1]]);
         exit;
         end;

  if (FKind = dsTimeCourse) and (FIndependent[0] < 0) then
     begin
     errMsg := 'A time course cannot start at a negative time.';
     exit;
     end;

  if mappedColumnCount = 0 then
     begin
     errMsg := 'No data column has been mapped to a model symbol yet.';
     exit;
     end;

  if FKind = dsSteadyState then
     begin
     if Trim (FSweptSymbol) = '' then
        begin
        errMsg := 'Choose which boundary species the dose-response data sweeps.';
        exit;
        end;

     if not FSteadyState.validate (errMsg) then
        exit;
     end;

  if residualCount = 0 then
     begin
     errMsg := 'Every mapped data point is missing; there is nothing to fit.';
     exit;
     end;

  result := true;
end;

// ---------------------------------------------------------------------------
// TFitDataSetList
// ---------------------------------------------------------------------------

constructor TFitDataSetList.Create;
begin
  inherited Create (True);
end;

end.
