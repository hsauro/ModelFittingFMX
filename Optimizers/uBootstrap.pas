unit uBootstrap;

{ Bootstrap confidence intervals (spec S11.2c).

  The idea in one paragraph. A fit gives one number per parameter, and the
  standard error next to it comes from the curvature of the objective at that one
  point - so it is symmetric by construction and assumes the objective is a
  parabola near the optimum. The bootstrap answers the question directly instead:
  if the experiment were repeated, how much would the fitted value move? It
  manufactures new datasets that are statistically like the real one, re-fits each
  of them, and reports the spread of the answers. No parabola, no symmetry, and it
  works for any optimizer - Nelder-Mead, PSO and DE produce no covariance matrix
  at all, so for those it is the ONLY uncertainty estimate available.

  How the synthetic datasets are made. Residual resampling: keep the fitted curve,
  and shuffle the observed scatter around it. For each measurement i the fit
  leaves a weighted residual

      e_i = (observed_i - model_i) * weight_i

  Those are drawn with replacement, and the draw is pasted onto a new point:

      observed*_j = model_j + e*_j / weight_j

  Why the WEIGHTED residual is what gets pooled. A raw residual on a metabolite
  running to 14000 is not interchangeable with one on a metabolite running to 0.3.
  The weights are precisely what puts the columns on a common scale (S13.6), so
  weighted residuals are the swappable ones; dividing by the target point's own
  weight puts the draw back into that point's units.

  Why the pool is nevertheless kept SEPARATE PER OBSERVABLE. Weighting only makes
  the columns commensurate if it happens to match the real noise structure, and
  often it does not - noise that is constant in raw units, weighted by column mean
  square, comes out with different weighted scatter in each column, and a single
  pool would then hand one column's scatter to the other. Stratifying costs
  nothing and removes the question. Honesty about how much it bought: on the
  three-parameter test model it moved the answer by 0 to 4%, so it is insurance
  against a case that model does not exhibit, not a fix for a measured problem.
  See TResidualPool.

  What is still assumed: that the scatter is the same at every point WITHIN an
  observable. A single observable whose noise grows with its value will get
  intervals too wide at the quiet end and too narrow at the loud end. Said plainly
  in the report rather than hidden.

  HOW ACCURATE IS ANY OF THIS. Measured directly, by repeating the experiment
  rather than reasoning about it: 300 fresh noisy datasets generated from known
  parameters, each one fitted, and the spread of the 300 answers taken as the
  truth. Against that (Tests\BootstrapProbe.dpr, 25 points, 3 parameters):

      parameter    true sd     LM covariance    this bootstrap
      k1           0.003817       x 1.090          x 0.914
      k2           0.006577       x 1.077          x 0.916
      k3           0.004692       x 1.137          x 0.937

  So the bootstrap runs about 6-9% narrow and the covariance about 8-14% wide, and
  the two disagree with EACH OTHER by around 20% - which is what a first reading
  of the test output looks like, and it is not a bug in either. The bootstrap is
  the closer of the two here. Both shortfalls close as the number of observations
  grows: the bootstrap-to-covariance ratio goes from 0.79 at 50 observations to
  0.94 at 200. It is insensitive to the noise level and to the number of
  replicates, so it is a small-sample property, not a scaling error.

  This unit is deliberately model-free: pooling, resampling and the interval
  arithmetic are all here, and none of it needs a simulator. That is what lets
  the awkward parts be tested without a 468-second fit. }

interface

Uses
  System.SysUtils, System.Math, System.Generics.Collections,
  System.Generics.Defaults,
  uPRNG;

type
  TBootstrapOptions = record
    { How many synthetic datasets to fit. Each one is a complete fit, so this
      multiplies the cost of the original run directly: 200 replicates of a
      468 s fit is about 26 hours. The default is the smallest number at which a
      95% percentile interval is not being read off its own extremes. }
    Replicates : integer;

    { The interval level. 0.95 is conventional; 0.68 is the one that compares
      directly with a +/- standard error. }
    Confidence : double;

    { Seed for the resampling draws. Recorded with the project, so a reported
      interval can be reproduced exactly rather than approximately. }
    Seed : integer;

    { Residuals from a fit are systematically too small: the fit has already
      absorbed p of the n degrees of freedom, so the scatter left over
      understates the real noise by roughly sqrt(1 - p/n). Multiplying by
      sqrt(n / (n - p)) puts it back. On B2's eight-parameter subset that is a
      4% widening; on a fit with 116 parameters and 110 observations it is not
      defined at all, and is skipped. }
    InflateResiduals : boolean;

    class function Default : TBootstrapOptions; static;
  end;

  { One parameter's answer. Everything a report needs, so the report does no
    arithmetic of its own. }
  TBootstrapStat = record
    Id            : string;

    { What the original fit said. The bootstrap does not replace it - it
      describes how firmly it is pinned down. }
    PointEstimate : double;

    Mean          : double;
    Median        : double;
    StdDev        : double;

    { Mean of the replicates minus the point estimate. A bias comparable with
      the standard deviation means the percentile interval below is in the wrong
      place, not merely the wrong width - see HasInterval. }
    Bias          : double;

    Lower         : double;
    Upper         : double;
    Confidence    : double;

    { False when too few replicates succeeded for percentiles to mean anything.
      The other fields are still filled in; only the interval is withheld. }
    HasInterval   : boolean;

    { Replicates that produced a usable value for this parameter. }
    SampleCount   : integer;

    { True when the replicates piled up against a bound. A parameter that hits
      its limit in a quarter of the replicates has an interval that describes
      the bound rather than the data. }
    AtBoundCount  : integer;
  end;

  { The draws themselves, kept so a histogram can be plotted and so a caller can
    recompute an interval at a different confidence without re-fitting. }
  TBootstrapResult = class (TObject)
    private
      FIds        : TArray<string>;
      FPoint      : TArray<double>;
      FLower      : TArray<double>;
      FUpper      : TArray<double>;

      { [parameter][replicate]. Ragged only in the sense that failed replicates
        are never added, so every row has the same length. }
      FDraws      : TArray<TArray<double>>;

      FRequested  : integer;
      FSucceeded  : integer;
      FFailed     : integer;
      FConfidence : double;
      FSeed       : integer;
      FInflation  : double;
      FCancelled  : boolean;

      function  getParameterCount : integer;
    public
      { ids, the point estimates from the original fit, and the parameter bounds
        (used only to notice replicates that stopped on a limit). }
      constructor Create (const ids : TArray<string>;
                          const pointEstimates : TArray<double>;
                          const lower, upper : TArray<double>;
                          const options : TBootstrapOptions);

      { One replicate's fitted values, in the same order as ids. Ignored, and
        counted as a failure, if the length is wrong or any value is not
        finite - a half-converged replicate must not be allowed to widen an
        interval it never really visited. }
      procedure addReplicate (const values : TArray<double>);
      procedure noteFailure;

      { Everything the report needs about parameter i. Computed on demand rather
        than stored, so a caller may change Confidence and ask again. }
      function statFor (index : integer) : TBootstrapStat;

      { The draws for one parameter, sorted. For a histogram. }
      function sortedDraws (index : integer) : TArray<double>;

      { The same, divided by the point estimate, so parameters spanning 0.29 to
        14336 can share one axis - the normalisation the profile view already
        uses. Every distribution then centres near 1.0.

        A point estimate of 0 has no ratio, so the raw draws come back unchanged
        and `normalised` says so; the caller must not label that axis as a
        ratio. }
      function scaledDraws (index : integer; out normalised : boolean) : TArray<double>;

      property ParameterCount : integer read getParameterCount;
      property Ids            : TArray<string> read FIds;
      property Requested      : integer read FRequested;
      property Succeeded      : integer read FSucceeded;
      property Failed         : integer read FFailed;
      property Confidence     : double  read FConfidence write FConfidence;
      property Seed           : integer read FSeed;

      { sqrt(n/(n-p)), or 1 when it was not applied. Reported so the reader can
        see whether it was. }
      property Inflation      : double read FInflation write FInflation;

      property Cancelled      : boolean read FCancelled write FCancelled;
  end;

{ Below this many usable replicates no percentile interval is reported. At 20
  replicates the 2.5th percentile IS the smallest draw, so the interval is
  reading its own extreme value and any number it produces is an artefact of the
  sample size rather than a property of the data. }
const
  MinimumUsableReplicates = 20;

{ Linear-interpolated percentile of an ALREADY SORTED array, p in 0..1. The
  definition used by R's type 7 and by numpy's default, so a number printed here
  matches what a reader gets checking it elsewhere. }
function percentileOf (const sorted : TArray<double>; p : double) : double;

{ sqrt(n / (n - p)), or 1 when there are no spare degrees of freedom - which is
  not an error, just a fit that cannot say how big its own noise is. }
function residualInflation (observations, parameters : integer) : double;

{ A stratum smaller than this borrows the pooled-everything set instead of its
  own. Resampling four residuals can only ever produce 4^4 = 256 distinct
  datasets, most of them repeats, so the interval would describe the sampling
  grid rather than the noise. }
const
  MinimumStratumPool = 8;

type
  { The residuals a fit left behind, grouped by observable.

    Why grouped. Pooling every residual together assumes the weighted scatter is
    the same for every observable, and that is only true when the weighting
    happens to match the real noise structure. Generate homoscedastic noise in
    raw units and weight by column mean square - the ordinary case - and the two
    columns end up with genuinely different weighted scatter. A global pool then
    sprinkles the quiet column's residuals over the noisy one and back, which
    averages the two and understates the spread of both.

    How much it actually bought, on the three-parameter test model: between 0 and
    4%. The 15-25% gap against Levenberg-Marquardt's covariance that prompted this
    turned out to be something else entirely - see the unit header - and
    stratifying did not close it. Kept anyway, because the argument above holds
    for datasets that model does not represent and it costs nothing.

    Each measurement carries a stratum id - in practice (dataset, column) - and
    draws only from residuals with the same id. }
  TResidualPool = record
    { Per stratum, the weighted residuals belonging to it. }
    Pools : TArray<TArray<double>>;

    { Every residual regardless of stratum, for a stratum too small to stand on
      its own. }
    Global : TArray<double>;

    { Residuals actually collected, across all strata. }
    function Count : integer;
  end;

{ Groups the weighted residuals a fit left behind. strata[i] is the group
  measurement i belongs to; ids must be 0-based and contiguous. Separate from the
  resampling so a test can look at what went into the pool. }
function buildResidualPool (const predicted, weights, observed : TArray<double>;
                            const strata : TArray<integer>;
                            strataCount : integer) : TResidualPool;

{ --- Histogram binning (plotting-requirements.md S4) ----------------------- }

{ How many bins a sample of this shape deserves, by the Freedman-Diaconis rule:
  bin width = 2 x IQR / n^(1/3). It adapts to the sample rather than fixing an
  arbitrary number, and it is resistant to outliers in a way that a
  range-over-count rule is not - one replicate that landed on a bound would
  otherwise flatten every other bin.

  Falls back to Sturges when the IQR is zero, which is not hypothetical: on
  noise-free data every replicate returns the same answer. Clamped to a sane
  range at both ends - one bin says nothing, and more bins than replicates gives
  a comb of ones. `sorted` must be sorted. }
function freedmanDiaconisBinCount (const sorted : TArray<double>) : integer;

{ `bins` equal-width edges spanning lo..hi, so Length (result) = bins + 1. A
  degenerate range (every draw identical) is widened slightly, because a
  zero-width axis cannot be drawn. }
function binEdges (lo, hi : double; bins : integer) : TArray<double>;

{ How many values fall in each bin. Half-open bins [edge[i], edge[i+1]) with the
  LAST bin closed at both ends, which is the usual convention and the only one
  that does not silently drop the largest value. }
function binCounts (const values, edges : TArray<double>) : TArray<integer>;

{ Draws one synthetic set of observations from the pool.

  predicted, weights and observed are parallel arrays over the measurement plan;
  the result is a new observed vector the engine can be run against. A weight of
  0 means the point does not take part in the objective at all, so its value is
  passed through untouched rather than invented. }
function resampleObservations (const pool : TResidualPool;
                               const predicted, weights, observed : TArray<double>;
                               const strata : TArray<integer>;
                               inflation : double;
                               var rng : TRandom) : TArray<double>;

implementation

class function TBootstrapOptions.Default : TBootstrapOptions;
begin
  result.Replicates       := 200;
  result.Confidence       := 0.95;
  result.Seed             := 12345;
  result.InflateResiduals := true;
end;


function percentileOf (const sorted : TArray<double>; p : double) : double;
var
  pos  : double;
  lo   : integer;
  frac : double;
begin
  if Length (sorted) = 0 then
     exit (NaN);
  if Length (sorted) = 1 then
     exit (sorted[0]);

  p := EnsureRange (p, 0, 1);

  { Rank in 0-based positions: p=0 is the first element, p=1 the last. }
  pos  := p * (Length (sorted) - 1);
  lo   := Floor (pos);
  frac := pos - lo;

  if lo >= High (sorted) then
     exit (sorted[High (sorted)]);

  result := sorted[lo] + frac * (sorted[lo + 1] - sorted[lo]);
end;


function residualInflation (observations, parameters : integer) : double;
begin
  if (observations <= parameters) or (observations <= 0) then
     exit (1.0);
  result := Sqrt (observations / (observations - parameters));
end;


function freedmanDiaconisBinCount (const sorted : TArray<double>) : integer;
var
  n     : integer;
  iqr   : double;
  width : double;
  span  : double;
begin
  n := Length (sorted);
  if n < 4 then
     exit (Max (n, 1));

  iqr  := percentileOf (sorted, 0.75) - percentileOf (sorted, 0.25);
  span := sorted[High (sorted)] - sorted[0];

  if (iqr <= 0) or (span <= 0) then
     { Sturges. Also the right answer for a sample with no spread at all, where
       it yields a handful of bins and the histogram is one tall spike - which is
       the honest picture. }
     exit (EnsureRange (Ceil (Log2 (n) + 1), 1, n));

  width  := 2 * iqr / Power (n, 1 / 3);
  result := EnsureRange (Ceil (span / width), 1, n);
end;


function binEdges (lo, hi : double; bins : integer) : TArray<double>;
var
  i    : integer;
  pad  : double;
begin
  if bins < 1 then
     bins := 1;

  { Every draw identical. The axis still has to have a width, or the plot has
    nothing to map onto. Widened by 1% of the value, or by 1 when the value is
    zero. }
  if hi <= lo then
     begin
     pad := Max (Abs (lo) * 0.01, 1E-12);
     if pad = 0 then
        pad := 1;
     lo := lo - pad;
     hi := hi + pad;
     end;

  SetLength (result, bins + 1);
  for i := 0 to bins do
      result[i] := lo + (hi - lo) * i / bins;
end;


function binCounts (const values, edges : TArray<double>) : TArray<integer>;
var
  i, b, bins : integer;
  lo, hi, w  : double;
begin
  bins := Length (edges) - 1;
  SetLength (result, Max (bins, 0));
  if bins < 1 then
     exit;

  for i := 0 to bins - 1 do
      result[i] := 0;

  lo := edges[0];
  hi := edges[bins];
  w  := hi - lo;
  if w <= 0 then
     exit;

  for i := 0 to High (values) do
      begin
      if IsNan (values[i]) or (values[i] < lo) or (values[i] > hi) then
         continue;

      { Computed rather than searched - the edges are equal width by
        construction. The last bin is closed at the top, so the maximum value
        lands in it instead of falling off the end. }
      b := Floor ((values[i] - lo) / w * bins);
      if b >= bins then
         b := bins - 1;
      if b < 0 then
         b := 0;
      Inc (result[b]);
      end;
end;


function TResidualPool.Count : integer;
begin
  result := Length (Global);
end;


function buildResidualPool (const predicted, weights, observed : TArray<double>;
                            const strata : TArray<integer>;
                            strataCount : integer) : TResidualPool;
var
  i, n, s : integer;
  e       : double;
begin
  n := Min (Length (predicted), Min (Length (weights), Length (observed)));

  SetLength (result.Pools, Max (strataCount, 0));
  for i := 0 to High (result.Pools) do
      SetLength (result.Pools[i], 0);
  SetLength (result.Global, 0);

  for i := 0 to n - 1 do
      begin
      { A zero-weight point contributes nothing to the objective, so it carries
        no information about the noise either and must not be pooled - a run of
        them would dilute the pool with zeros and shrink every interval. }
      if weights[i] = 0 then
         continue;
      if IsNan (observed[i]) or IsNan (predicted[i]) then
         continue;

      e := (observed[i] - predicted[i]) * weights[i];

      SetLength (result.Global, Length (result.Global) + 1);
      result.Global[High (result.Global)] := e;

      if i > High (strata) then
         continue;
      s := strata[i];
      if (s < 0) or (s > High (result.Pools)) then
         continue;

      SetLength (result.Pools[s], Length (result.Pools[s]) + 1);
      result.Pools[s][High (result.Pools[s])] := e;
      end;
end;


function resampleObservations (const pool : TResidualPool;
                               const predicted, weights, observed : TArray<double>;
                               const strata : TArray<integer>;
                               inflation : double;
                               var rng : TRandom) : TArray<double>;
var
  i, n, s : integer;
  from    : TArray<double>;
  draw    : double;
begin
  n := Length (observed);
  SetLength (result, n);

  { Nothing to resample from - every point was missing or zero-weighted. The
    original observations come back unchanged, which makes every replicate
    identical and shows up as a zero-width interval rather than as a crash. }
  if pool.Count = 0 then
     begin
     for i := 0 to n - 1 do
         result[i] := observed[i];
     exit;
     end;

  for i := 0 to n - 1 do
      begin
      if (i > High (weights)) or (weights[i] = 0) or (i > High (predicted))
         or IsNan (observed[i]) then
         begin
         result[i] := observed[i];
         continue;
         end;

      { The point's own observable, unless too few of its residuals survived to
        resample from - see MinimumStratumPool. }
      from := pool.Global;
      if i <= High (strata) then
         begin
         s := strata[i];
         if (s >= 0) and (s <= High (pool.Pools))
            and (Length (pool.Pools[s]) >= MinimumStratumPool) then
            from := pool.Pools[s];
         end;

      draw      := from[rng.NextInt (Length (from))] * inflation;
      result[i] := predicted[i] + draw / weights[i];
      end;
end;


// ---------------------------------------------------------------------------
// TBootstrapResult
// ---------------------------------------------------------------------------

constructor TBootstrapResult.Create (const ids : TArray<string>;
                                     const pointEstimates : TArray<double>;
                                     const lower, upper : TArray<double>;
                                     const options : TBootstrapOptions);
var
  i : integer;
begin
  inherited Create;
  FIds        := Copy (ids);
  FPoint      := Copy (pointEstimates);
  FLower      := Copy (lower);
  FUpper      := Copy (upper);
  FRequested  := options.Replicates;
  FConfidence := options.Confidence;
  FSeed       := options.Seed;
  FInflation  := 1.0;
  FSucceeded  := 0;
  FFailed     := 0;
  FCancelled  := false;

  SetLength (FDraws, Length (FIds));
  for i := 0 to High (FDraws) do
      SetLength (FDraws[i], 0);
end;


function TBootstrapResult.getParameterCount : integer;
begin
  result := Length (FIds);
end;


procedure TBootstrapResult.addReplicate (const values : TArray<double>);
var
  i : integer;
begin
  { All or nothing. Adding the finite half of a replicate would pair parameter 1
    from replicate 7 with parameter 2 from replicate 8, which quietly destroys
    any joint reading of the draws. }
  if Length (values) <> Length (FIds) then
     begin
     noteFailure;
     exit;
     end;

  for i := 0 to High (values) do
      if IsNan (values[i]) or IsInfinite (values[i]) then
         begin
         noteFailure;
         exit;
         end;

  for i := 0 to High (values) do
      begin
      SetLength (FDraws[i], Length (FDraws[i]) + 1);
      FDraws[i][High (FDraws[i])] := values[i];
      end;

  Inc (FSucceeded);
end;


procedure TBootstrapResult.noteFailure;
begin
  Inc (FFailed);
end;


function TBootstrapResult.sortedDraws (index : integer) : TArray<double>;
begin
  SetLength (result, 0);
  if (index < 0) or (index > High (FDraws)) then
     exit;

  result := Copy (FDraws[index]);
  TArray.Sort<double> (result);
end;


function TBootstrapResult.scaledDraws (index : integer;
                                       out normalised : boolean) : TArray<double>;
var
  i     : integer;
  point : double;
begin
  normalised := false;
  result     := sortedDraws (index);

  if (index < 0) or (index > High (FPoint)) then
     exit;

  point := FPoint[index];
  if (point = 0) or IsNan (point) then
     exit;

  for i := 0 to High (result) do
      result[i] := result[i] / point;
  normalised := true;
end;


function TBootstrapResult.statFor (index : integer) : TBootstrapStat;
var
  sorted : TArray<double>;
  i      : integer;
  alpha  : double;
  atBnd  : integer;
  tol    : double;
begin
  result := System.Default (TBootstrapStat);
  result.Confidence  := FConfidence;
  result.HasInterval := false;
  result.Lower       := NaN;
  result.Upper       := NaN;
  result.Mean        := NaN;
  result.Median      := NaN;
  result.StdDev      := NaN;
  result.Bias        := NaN;

  if (index < 0) or (index > High (FIds)) then
     exit;

  result.Id := FIds[index];
  if index <= High (FPoint) then
     result.PointEstimate := FPoint[index];

  sorted := sortedDraws (index);
  result.SampleCount := Length (sorted);
  if Length (sorted) = 0 then
     exit;

  result.Mean   := System.Math.Mean (sorted);
  result.Median := percentileOf (sorted, 0.5);
  result.Bias   := result.Mean - result.PointEstimate;

  { StdDev needs two points; one replicate has no spread, and asking for it
    would divide by zero. }
  if Length (sorted) >= 2 then
     result.StdDev := System.Math.StdDev (sorted)
  else
     result.StdDev := 0;

  { How many replicates stopped on a bound. Compared with a relative tolerance
    because an optimizer lands ON the limit only to within its own convergence
    tolerance. }
  atBnd := 0;
  for i := 0 to High (sorted) do
      begin
      tol := Max (Abs (sorted[i]), 1.0) * 1E-6;
      if (index <= High (FLower)) and (Abs (sorted[i] - FLower[index]) <= tol) then
         Inc (atBnd)
      else if (index <= High (FUpper)) and (Abs (sorted[i] - FUpper[index]) <= tol) then
         Inc (atBnd);
      end;
  result.AtBoundCount := atBnd;

  if Length (sorted) < MinimumUsableReplicates then
     exit;

  alpha := 1 - EnsureRange (FConfidence, 0.5, 0.9999);
  result.Lower       := percentileOf (sorted, alpha / 2);
  result.Upper       := percentileOf (sorted, 1 - alpha / 2);
  result.HasInterval := true;
end;

end.
