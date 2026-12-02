unit uFitResult;

{ The bundle a completed fit hands back (spec S5).

  Deliberately a plain data object with no reference to the model, the dataset
  or the optimizer: spec S11.2 wants bootstrapping and profile likelihood to be
  able to call "run one fit -> TFitResult" many times over and keep the results,
  which only works if a result outlives the run that produced it. }

interface

Uses
  System.SysUtils, System.Math, System.Generics.Collections;

type
  TParameterEstimate = class (TObject)
    private
      FId           : string;
      FInitialGuess : double;
      FFittedValue  : double;
      FStandardError : double;
      FHasStandardError : boolean;
    public
      constructor Create (const id : string; initialGuess, fittedValue : double);

      property Id               : string  read FId;
      property InitialGuess     : double  read FInitialGuess;
      property FittedValue      : double  read FFittedValue;
      { Levenberg-Marquardt only (spec Q2); Nelder-Mead leaves this unset. }
      property StandardError    : double  read FStandardError    write FStandardError;
      property HasStandardError : boolean read FHasStandardError write FHasStandardError;
  end;

  { Spec S13.5. What one dataset contributed to a fit spanning several.

    Share is the point of it. Adding residuals from different sources makes them
    compete, and the competition is not fair by default: in BioPreDyn's B2, one
    dataset brings 4 species x 14 points = 56 residuals and another brings 8, so
    the first has seven times the influence purely from having been measured more
    often. Without this figure on screen the program reports a healthy total
    while fitting the small and sparse data badly, and the user has no way to
    see it happening. }
  TDataSetFitStats = record
    Name         : string;
    PointCount   : integer;   { usable observations this set contributed }

    { UNWEIGHTED, in data units, this set alone - which is what makes RMSE below
      a number the user can compare against their own measurements. (The comment
      here used to say "weighted"; it never was.) }
    SumOfSquares : double;
    RMSE         : double;

    { Spec S13.6. The same sum with each residual scaled by its weight - the
      contribution this set actually made to the quantity the optimizer
      minimised. }
    WeightedSumOfSquares : double;

    { Per cent of the WEIGHTED total. "Which dataset dominates the fit?" is a
      question about the objective, and the objective is weighted, so an
      unweighted share would answer a question nobody asked - and would answer it
      differently as soon as the weighting mode stopped being uniform. Under
      uniform weights the two coincide. }
    Share        : double;
  end;

  TFitResult = class (TObject)
    private
      FSucceeded      : boolean;
      FConverged      : boolean;
      FStatusMessage  : string;
      FOptimizerName  : string;

      FSumOfSquares   : double;

      { Spec S13.6. What the optimizer actually minimised. FSumOfSquares is the
        unweighted sum in data units, which is what RMSE and R-squared are built
        from and what a user compares against their measurements; this is the
        weighted one, which is what the fit was steered by. They are equal under
        uniform weighting, and reporting only one of them was safe only while
        that was the default. }
      FWeightedSumOfSquares : double;   { weighted SSR at the solution }

      { Whether the weighted sum was ever actually set.

        The fallback below used to trigger on "is it zero?", which made the
        property non-idempotent: writing 0 and reading it back gave the UNWEIGHTED
        sum. runFit accumulates the weighted total by adding each dataset's share
        to the running property value, so it started from the unweighted sum
        instead of from nothing and every fit came out at exactly twice the right
        figure. A flag instead of a magic value, so writing 0 means 0. }
      FHasWeightedSum : boolean;
      FChiSquare      : double;   { SSR / degrees of freedom }
      FRMSE           : double;
      FRSquared       : double;

      { Akaike information criterion and its small-sample correction, for model
        comparison (a lower value is the better-supported model). Both are set
        by computeStatistics; HasInformationCriteria is False when they cannot
        be formed (no observations, or a zero SSR, which sends ln(SSR) to minus
        infinity). AICc additionally reads NaN when the sample is too small for
        the correction (N - K - 1 <= 0). }
      FAIC            : double;
      FAICc           : double;
      FHasInformationCriteria : boolean;

      FIterations     : integer;
      FEvaluations    : integer;
      FObservationCount : integer;
      FElapsedMs      : Int64;

      FEstimates      : TObjectList<TParameterEstimate>;

      { Observed minus fitted, indexed by dataset column then point, matching
        TModelCurve. An unmapped column has an empty row. Feeds M8's residual
        plot (FR-17). }
      FResiduals      : TArray<TArray<double>>;

      { Spec S13.5. One entry per dataset in a multi-dataset fit; empty for a
        single-dataset one. }
      FDataSetStats   : TArray<TDataSetFitStats>;

      { Spec S13 step 4. Where each dataset's columns sit in FResiduals, and what
        that dataset is called.

        FResiduals has always held EVERY active set's columns, concatenated with
        set 0's first - that is how the headline statistics come out right. What
        was missing is the boundaries, so a caller could only ever read set 0's
        columns and had to assume the active dataset was that one. The plot
        therefore showed the first set's residuals whichever set was selected.

        One entry per active set. FSetColumnBase[s] is the flat column index set s
        starts at; its column c is FResiduals[FSetColumnBase[s] + c]. }
      FSetNames       : TArray<string>;
      FSetColumnBase  : TArray<integer>;

      { Spec S11.1c. A two-stage run: a global search, then Levenberg-Marquardt
        started from where it finished.

        PolishedFrom describes the first stage when there was one, so the result
        does not silently present itself as a single fit. PolishSkippedReason is
        set when polishing was asked for and could not be done - in the user's
        words and with the numbers, never a bare "skipped". }
      FPolishedFrom        : string;
      FPolishSkippedReason : string;

      { Parameter correlation matrix (FR-18b), LM only. Rows and columns follow
        the fitted-parameter order - the same order as Estimates - so entry
        [i][j] correlates Estimates[i] with Estimates[j]. Empty for Nelder-Mead. }
      FCorrelation    : TArray<TArray<double>>;

      function getDegreesOfFreedom : integer;
      function getHasDegreesOfFreedom : boolean;
      function getWeightedSumOfSquares : double;
      procedure setWeightedSumOfSquares (value : double);
      function getHasCorrelation : boolean;
      function getEstimate (index : integer) : TParameterEstimate;
      function getEstimateCount : integer;
      function getDataSetCount : integer;
    public
      constructor Create;
      destructor  Destroy; override;

      function addEstimate (const id : string;
                            initialGuess, fittedValue : double) : TParameterEstimate;
      function findEstimate (const id : string) : TParameterEstimate;

      procedure setResiduals (const value : TArray<TArray<double>>);

      { Spec S13.5. The per-dataset breakdown, one entry per set that took part,
        in the order they were fitted. Shares are worked out here so the caller
        does not have to, and are left at zero when the total is zero. }
      procedure setDataSetStats (const value : TArray<TDataSetFitStats>);

      { Spec S13 step 4. Records which dataset each block of residual columns came
        from. Always called, unlike setDataSetStats, because the plot needs the
        boundaries even for a single set - where the answer is the trivial one and
        residualColumn then behaves exactly as reading Residuals directly did. }
      procedure setDataSetLayout (const names : TArray<string>;
                                  const columnBase : TArray<integer>);

      { Residuals for one column of one dataset, empty when there are none (an
        unmapped column, or an index outside the layout). Every caller that wants
        residuals for a particular dataset should come through here rather than
        indexing Residuals, which is the flat concatenation. }
      function residualColumn (setIndex, column : integer) : TArray<double>;

      { Stores the correlation matrix (a copy). An empty or wrong-sized matrix
        leaves HasCorrelation False, so the UI shows "not available". }
      procedure setCorrelation (const value : TArray<TArray<double>>);

      { Fills SSR / chi-square / RMSE / R-squared from the residuals and the
        observed values handed in. }
      procedure computeStatistics (const observed : TArray<TArray<double>>);

      { Restores AIC / AICc read back from a saved project - they are otherwise
        only produced by computeStatistics, which needs the observations a load
        does not have. HasInformationCriteria follows from AIC: a NaN aic (an
        unavailable criterion) leaves it False; AICc may be NaN on its own when
        the sample was too small for the correction. }
      procedure setInformationCriteria (aic, aicc : double);

      { Spec S13.6. True when the weighting mode actually changed the objective,
        i.e. when the weighted and unweighted sums are meaningfully different.

        Deliberately a tolerance rather than an exact comparison. Under uniform
        weights every weight is 1.0 and the two sums are the same quantity, but
        they are accumulated in different orders - the unweighted one column by
        column across the flat residual array, the weighted one per dataset and
        then totalled - and floating-point addition is not associative, so they
        can disagree in the last bit. Reporting "weighted" on the strength of one
        ULP of summation noise would be worse than not reporting it at all. }
      function weightingChangedTheObjective : boolean;

      { A one-line summary for the status bar. }
      function summary : string;

      { Empty when the fit looks trustworthy; otherwise a plain-language reason
        it should be treated with suspicion (did not converge, or explains
        little of the data). The UI raises this so a poor fit cannot be missed. }
      function qualityConcern : string;

      property Succeeded        : boolean read FSucceeded       write FSucceeded;
      property Converged        : boolean read FConverged       write FConverged;
      property StatusMessage    : string  read FStatusMessage   write FStatusMessage;
      property OptimizerName    : string  read FOptimizerName   write FOptimizerName;

      property SumOfSquares     : double  read FSumOfSquares    write FSumOfSquares;
      { Reads back the unweighted sum when the weighted one was never set.

        This field is newer than the three places that copy a TFitResult - the
        JSON writer, the JSON reader and cloneFitResult - and it was added to the
        engine and the reporting without being added to any of them. The result
        was a saved project whose weighted sum came back as zero, which profile
        likelihood then used as the value every point is measured against.

        Guarding in the GETTER fixes it once instead of three times, and keeps
        fixing it if a fourth copier appears. The fallback is not a guess: any
        file predating the field was written when weighting defaulted to uniform,
        which makes the two sums identical. And a genuinely zero weighted sum
        means a perfect fit, where the unweighted sum is zero too - so the
        fallback returns the same answer anyway. }
      property WeightedSumOfSquares : double read getWeightedSumOfSquares
                                             write setWeightedSumOfSquares;
      property ChiSquare        : double  read FChiSquare       write FChiSquare;
      property RMSE             : double  read FRMSE            write FRMSE;
      property RSquared         : double  read FRSquared        write FRSquared;

      property AIC              : double  read FAIC;
      property AICc             : double  read FAICc;
      property HasInformationCriteria : boolean read FHasInformationCriteria;

      property Iterations       : integer read FIterations      write FIterations;
      property Evaluations      : integer read FEvaluations     write FEvaluations;
      property ObservationCount : integer read FObservationCount write FObservationCount;
      property ElapsedMs        : Int64   read FElapsedMs       write FElapsedMs;

      property DegreesOfFreedom : integer read getDegreesOfFreedom;

      { False for an under-determined fit (parameters >= observations), where
        chi-square and AIC are not meaningful however plausible they look. }
      property HasDegreesOfFreedom : boolean read getHasDegreesOfFreedom;
      property EstimateCount    : integer read getEstimateCount;
      property Estimates[index : integer] : TParameterEstimate read getEstimate; default;
      property Residuals        : TArray<TArray<double>> read FResiduals;

      { Empty for a single-dataset fit, where the breakdown would only repeat
        the headline figures. }
      property DataSetStats     : TArray<TDataSetFitStats> read FDataSetStats;

      { Spec S13 step 4. How many datasets the residuals cover, and their names.
        Unlike DataSetStats this is populated for a single-set fit too. }
      property DataSetCount     : integer read getDataSetCount;
      property DataSetNames     : TArray<string> read FSetNames;
      property DataSetColumnBase : TArray<integer> read FSetColumnBase;

      { Spec S11.1c. Empty unless this result came from a polish stage. }
      property PolishedFrom        : string read FPolishedFrom write FPolishedFrom;
      { Empty unless a polish was requested and declined; says why. }
      property PolishSkippedReason : string read FPolishSkippedReason
                                            write FPolishSkippedReason;

      { FR-18b. True when a correlation matrix is available (LM only). }
      property HasCorrelation   : boolean read getHasCorrelation;
      property Correlation      : TArray<TArray<double>> read FCorrelation;
  end;

{ Spec S11.2a. Sets the R-squared below which qualityConcern adds a note. A
  display threshold; it changes which fits are flagged, never any number. }
procedure setRSquaredFloor (value : double);

implementation

var
  { Spec S11.2a. Below this, the results pane adds a "worth checking" note.

    A unit variable rather than a constant because it is a DISPLAY threshold, not
    a calculation: it changes which fits get a note, never any number. 0.90 suits
    the clean synthetic models in the test suite, while real, noisy biological
    data legitimately sits under it - BioPreDyn B2 comes in at 0.88 to 0.89 - so
    a fixed value flags good fits as suspect. Global rather than a parameter
    because every caller would otherwise have to thread a presentation setting
    through code that has nothing to do with presentation. }
  GRSquaredFloor : double = 0.90;


procedure setRSquaredFloor (value : double);
begin
  { Clamped: 1.0 would flag every fit and 0 would flag none, and either makes the
    note useless rather than merely badly tuned. }
  if IsNan (value) then
     exit;
  GRSquaredFloor := EnsureRange (value, 0.0, 0.9999);
end;

// ---------------------------------------------------------------------------

constructor TParameterEstimate.Create (const id : string;
                                       initialGuess, fittedValue : double);
begin
  inherited Create;
  FId               := id;
  FInitialGuess     := initialGuess;
  FFittedValue      := fittedValue;
  FStandardError    := 0;
  FHasStandardError := false;
end;

// ---------------------------------------------------------------------------

constructor TFitResult.Create;
begin
  inherited Create;
  FEstimates := TObjectList<TParameterEstimate>.Create (True);
  FSucceeded := false;
  FConverged := false;
end;


destructor TFitResult.Destroy;
begin
  FEstimates.Free;
  inherited;
end;


function TFitResult.addEstimate (const id : string;
                                 initialGuess, fittedValue : double) : TParameterEstimate;
begin
  result := TParameterEstimate.Create (id, initialGuess, fittedValue);
  FEstimates.Add (result);
end;


function TFitResult.findEstimate (const id : string) : TParameterEstimate;
var
  i : integer;
begin
  for i := 0 to FEstimates.Count - 1 do
      if FEstimates[i].Id = id then
         exit (FEstimates[i]);
  result := nil;
end;


function TFitResult.getEstimate (index : integer) : TParameterEstimate;
begin
  result := FEstimates[index];
end;


function TFitResult.getEstimateCount : integer;
begin
  result := FEstimates.Count;
end;


{ Clamped at 1 so nothing divides by zero. The clamp is a guard, NOT a fact - see
  HasDegreesOfFreedom, which callers must consult before presenting anything
  derived from this as a statistic. }
function TFitResult.getDegreesOfFreedom : integer;
begin
  result := FObservationCount - FEstimates.Count;
  if result < 1 then
     result := 1;
end;


{ False when the fit estimated at least as many parameters as it had
  observations, so there are no real degrees of freedom left.

  This is not a corner case here: BioPreDyn B2 as published estimates 116
  parameters against 110 observations, which is exactly the problem the global
  optimizers exist to attempt. With DegreesOfFreedom clamped to 1, chi-square
  came out as "weighted SSR / 1" - a number that looks like a reduced chi-square,
  reads like one, and means nothing. AIC is in the same position once the
  parameter count reaches the sample size. Reporting them unqualified invites a
  conclusion the data cannot support. }
function TFitResult.getWeightedSumOfSquares : double;
begin
  if FHasWeightedSum then
     result := FWeightedSumOfSquares
  else
     result := FSumOfSquares;
end;


procedure TFitResult.setWeightedSumOfSquares (value : double);
begin
  FWeightedSumOfSquares := value;
  FHasWeightedSum       := true;
end;


function TFitResult.getHasDegreesOfFreedom : boolean;
begin
  result := (FObservationCount - FEstimates.Count) >= 1;
end;


procedure TFitResult.setDataSetStats (const value : TArray<TDataSetFitStats>);
var
  i     : integer;
  total : double;
begin
  FDataSetStats := Copy (value);

  { Spec S13.6. Shares decompose the WEIGHTED total, because that is the quantity
    the optimizer was steered by and therefore the one whose breakdown answers
    "which dataset is driving this fit". Under uniform weighting the weighted and
    unweighted sums are identical, so this changes no existing number. }
  total := 0;
  for i := 0 to High (FDataSetStats) do
      total := total + FDataSetStats[i].WeightedSumOfSquares;

  for i := 0 to High (FDataSetStats) do
      if (total > 0) and not IsNan (total) then
         FDataSetStats[i].Share := 100.0 * FDataSetStats[i].WeightedSumOfSquares / total
      else
         FDataSetStats[i].Share := 0;
end;


procedure TFitResult.setResiduals (const value : TArray<TArray<double>>);
var
  c : integer;
begin
  SetLength (FResiduals, Length (value));
  for c := 0 to High (value) do
      FResiduals[c] := Copy (value[c]);
end;


procedure TFitResult.setDataSetLayout (const names : TArray<string>;
                                       const columnBase : TArray<integer>);
begin
  FSetNames      := Copy (names);
  FSetColumnBase := Copy (columnBase);
end;


function TFitResult.getDataSetCount : integer;
begin
  result := Length (FSetColumnBase);
end;


function TFitResult.residualColumn (setIndex, column : integer) : TArray<double>;
var
  flat : integer;
begin
  SetLength (result, 0);
  if column < 0 then
     exit;

  { No layout recorded. A result read back from a saved project is the case that
    matters: the file stores the residual matrix but not the dataset boundaries,
    so there is nothing to slice by. Treat the whole matrix as set 0's, which is
    exactly how it was read before the layout existed, and answer nothing for any
    other set rather than guessing. }
  if Length (FSetColumnBase) = 0 then
     begin
     if (setIndex = 0) and (column <= High (FResiduals)) then
        result := FResiduals[column];
     exit;
     end;

  if (setIndex < 0) or (setIndex > High (FSetColumnBase)) then
     exit;

  flat := FSetColumnBase[setIndex] + column;

  { The next set's base is where this one's columns stop. Guards against a column
    index beyond this set's block being answered with the neighbour's residuals,
    which would draw one dataset's numbers under another's name. }
  if setIndex < High (FSetColumnBase) then
     if flat >= FSetColumnBase[setIndex + 1] then
        exit;

  if flat > High (FResiduals) then
     exit;

  result := FResiduals[flat];
end;


procedure TFitResult.setCorrelation (const value : TArray<TArray<double>>);
var
  i : integer;
begin
  SetLength (FCorrelation, Length (value));
  for i := 0 to High (value) do
      FCorrelation[i] := Copy (value[i]);
end;


function TFitResult.getHasCorrelation : boolean;
begin
  { Well-formed means square and matching the estimate count. }
  result := (Length (FCorrelation) > 0) and
            (Length (FCorrelation) = FEstimates.Count) and
            (Length (FCorrelation[0]) = FEstimates.Count);
end;


{ R-squared is computed against the mean of every observation that took part in
  the fit, pooled across columns. }
procedure TFitResult.computeStatistics (const observed : TArray<TArray<double>>);
var
  c, r        : integer;
  n           : integer;
  ssr         : double;
  total       : double;
  mean        : double;
  sumSquares  : double;

  procedure computeInformationCriteria (nObs : integer; residualSS : double);
  var
    k : integer;   { free parameters plus the variance estimate }
  begin
    FAIC  := NaN;
    FAICc := NaN;
    FHasInformationCriteria := false;

    { ln(SSR/N) needs both a sample and a non-zero residual; a perfect fit
      (SSR = 0, as a noise-free synthetic dataset can give) has no finite AIC. }
    if (nObs <= 0) or (residualSS <= 0) then
       exit;

    k := FEstimates.Count + 1;
    FAIC := nObs * Ln (residualSS / nObs) + 2 * k;

    { The correction needs N - K - 1 > 0; below that it is left as NaN and only
      the plain AIC is reported. }
    if (nObs - k - 1) > 0 then
       FAICc := FAIC + (2 * k * (k + 1)) / (nObs - k - 1);

    FHasInformationCriteria := true;
  end;

begin
  ssr   := 0;
  n     := 0;
  total := 0;

  for c := 0 to High (FResiduals) do
      for r := 0 to High (FResiduals[c]) do
          begin
          if IsNan (FResiduals[c][r]) then
             continue;
          ssr := ssr + Sqr (FResiduals[c][r]);
          Inc (n);
          if (c <= High (observed)) and (r <= High (observed[c])) then
             total := total + observed[c][r];
          end;

  FObservationCount := n;
  FSumOfSquares     := ssr;

  if n = 0 then
     begin
     FChiSquare := 0; FRMSE := 0; FRSquared := 0;
     computeInformationCriteria (0, 0);   { leaves them unavailable }
     exit;
     end;

  FRMSE      := Sqrt (ssr / n);

  { Spec S13.6. Reduced chi-square is by definition the WEIGHTED sum over the
    degrees of freedom - with weights of 1/sigma it is the statistic whose
    expected value is 1 for a good fit. Forming it from the unweighted sum made
    it meaningless even for wmFromDataErrors, which was already available.

    RMSE and R-squared above stay unweighted on purpose: they are in data units,
    and a weighted RMSE is in no unit at all. }
  if DegreesOfFreedom > 0 then
     FChiSquare := FWeightedSumOfSquares / DegreesOfFreedom
  else
     FChiSquare := 0;

  mean       := total / n;
  sumSquares := 0;
  for c := 0 to High (observed) do
      for r := 0 to High (observed[c]) do
          begin
          if (c > High (FResiduals)) or (r > High (FResiduals[c])) then
             continue;
          if IsNan (FResiduals[c][r]) then
             continue;
          sumSquares := sumSquares + Sqr (observed[c][r] - mean);
          end;

  { A flat observed series has no variance to explain, so R-squared is
    undefined rather than zero; report 0 and let the caller's other metrics
    carry the story. }
  if sumSquares > 0 then
     FRSquared := 1.0 - (ssr / sumSquares)
  else
     FRSquared := 0;

  computeInformationCriteria (n, ssr);
end;


procedure TFitResult.setInformationCriteria (aic, aicc : double);
begin
  FAIC  := aic;
  FAICc := aicc;
  FHasInformationCriteria := not IsNan (aic);
end;


function TFitResult.weightingChangedTheObjective : boolean;
begin
  result := Abs (FWeightedSumOfSquares - FSumOfSquares) >
            1E-9 * Max (1.0, Abs (FSumOfSquares));
end;


function TFitResult.summary : string;
begin
  if not FSucceeded then
     exit ('Fit failed: ' + FStatusMessage);

  result := Format ('%s: SSR %.6g, chi-square %.6g, RMSE %.4g, R2 %.4f, ' +
                    '%d iteration(s), %d evaluation(s), %.2f s',
                    [FOptimizerName, FSumOfSquares, FChiSquare, FRMSE, FRSquared,
                     FIterations, FEvaluations, FElapsedMs / 1000]);

  { Spec S13.6. The SSR quoted above is the unweighted one, in data units, which
    is the figure worth comparing against the data. Under a weighting mode it is
    NOT what the fit minimised, so the weighted value is appended rather than
    left to be assumed. Identical under uniform weights, where it is omitted. }
  if weightingChangedTheObjective then
     result := result + Format (' [weighted SSR %.6g]', [FWeightedSumOfSquares]);
end;


function TFitResult.qualityConcern : string;
var
  RSquaredFloor : double;
begin
  RSquaredFloor := GRSquaredFloor;
  result := '';
  if not FSucceeded then
     exit;   { an outright failure is reported through StatusMessage instead }

  if not FConverged then
     result := 'The optimizer stopped at the iteration limit without converging.';

  if FRSquared < RSquaredFloor then
     begin
     if result <> '' then
        result := result + sLineBreak;

     { Say what R-squared actually is rather than editorialising. The old wording,
       "explains little of the data", is plainly false at 0.88 - that is 88% of
       the variance accounted for - and it made a perfectly ordinary fit to real,
       noisy data read like a failure. The number and the benchmark are enough;
       the user can judge. }
     result := result +
       Format ('The model accounts for %.1f%% of the variation in the data ' +
               '(R2 = %.4f). A well-determined fit usually exceeds %.2f, though ' +
               'noisy or hard-to-identify data can sit below it legitimately.',
               [100 * FRSquared, FRSquared, RSquaredFloor]);

     { R-squared is computed from the UNWEIGHTED residuals, in data units. A
       weighted fit deliberately trades accuracy on the abundant, large-valued
       observations for accuracy on the small and sparse ones, which lowers the
       unweighted R-squared even as the fit gets better balanced. Flagging that
       without saying so would be blaming the fit for doing what it was asked. }
     if weightingChangedTheObjective then
        result := result + sLineBreak +
          'Note that weighting is in use, and R-squared is measured without it - ' +
          'a weighted fit gives up some accuracy on the largest measurements on ' +
          'purpose, so this figure understates it.';
     end;
end;

end.
