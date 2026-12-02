program TestBootstrap;

{ Spec S11.2c: the model-free half of bootstrapping.

  Everything here runs without a simulator, which is the point of keeping
  uBootstrap separate: the parts that are easy to get quietly wrong - which
  residuals go into the pool, what a percentile means, when an interval must be
  refused - are the parts that would otherwise only be exercised by a run
  measured in hours.

  What is NOT covered here: that re-fitting a resampled dataset recovers the
  right spread. That needs a model and lives in B2BootstrapTest. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Math,
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uBootstrap in '..\Optimizers\uBootstrap.pas';

var
  failures : integer = 0;


procedure heading (const text : string);
begin
  WriteLn;
  WriteLn (text);
end;


procedure check (const description : string; condition : boolean);
begin
  if condition then
     WriteLn ('  PASS  ', description)
  else
     begin
     WriteLn ('  FAIL  ', description);
     Inc (failures);
     end;
end;


function near (a, b, eps : double) : boolean;
begin
  result := Abs (a - b) <= eps;
end;


// ---------------------------------------------------------------------------

procedure testPercentile;
var
  v : TArray<double>;
begin
  heading ('Percentiles match the standard definition');

  { R type 7 / numpy default. Written out so the expected numbers can be
    checked against either without trusting this implementation. }
  v := TArray<double>.Create (1, 2, 3, 4);

  check ('p=0 is the smallest',  percentileOf (v, 0.0) = 1);
  check ('p=1 is the largest',   percentileOf (v, 1.0) = 4);
  check ('the median interpolates between the middle two',
         near (percentileOf (v, 0.5), 2.5, 1E-12));
  check ('a quarter of the way up', near (percentileOf (v, 0.25), 1.75, 1E-12));

  { The degenerate sizes, because a bootstrap with one usable replicate is not
    hypothetical - it is what a badly conditioned problem produces. }
  SetLength (v, 0);
  check ('an empty sample has no percentile', IsNan (percentileOf (v, 0.5)));

  v := TArray<double>.Create (7);
  check ('one value is its own percentile', percentileOf (v, 0.9) = 7);
end;


procedure testInflation;
begin
  heading ('Residual inflation');

  { 110 observations, 8 parameters: the B2 subset. }
  check ('inflation is sqrt(n/(n-p))',
         near (residualInflation (110, 8), Sqrt (110 / 102), 1E-12));
  check ('and it is a modest widening, not a rescue',
         near (residualInflation (110, 8), 1.0385, 1E-4));

  { B2 as published: 116 parameters against 110 observations. There is no
    residual variance to recover, and pretending otherwise would produce a
    complex number or a negative one. }
  check ('no spare degrees of freedom leaves it alone',
         residualInflation (110, 116) = 1.0);
  check ('exactly saturated leaves it alone',
         residualInflation (110, 110) = 1.0);
end;


{ Every measurement in its own single stratum group 0 - i.e. no stratification.
  Used where the test is about something other than grouping. }
function oneStratum (n : integer) : TArray<integer>;
var
  i : integer;
begin
  SetLength (result, n);
  for i := 0 to n - 1 do
      result[i] := 0;
end;


procedure testWeightedPool;
var
  predicted, weights, observed : TArray<double>;
  pool : TResidualPool;
begin
  heading ('What goes into the residual pool');

  { Two observables on wildly different scales - the situation that makes
    pooling RAW residuals wrong. Weighted, both residuals are 0.5. }
  predicted := TArray<double>.Create (1000.0, 0.20);
  observed  := TArray<double>.Create (1005.0, 0.25);
  weights   := TArray<double>.Create (0.1,    10.0);

  pool := buildResidualPool (predicted, weights, observed, oneStratum (2), 1);
  check ('both points are pooled', pool.Count = 2);
  check ('the large observable weights down to 0.5',
         near (pool.Global[0], 0.5, 1E-12));
  check ('the small one weights up to the same 0.5',
         near (pool.Global[1], 0.5, 1E-12));

  { A zero weight means the point is not in the objective. Pooling it would put
    a 0 into the noise pool and shrink every interval that draws it. }
  predicted := TArray<double>.Create (1.0, 2.0, 3.0);
  observed  := TArray<double>.Create (1.5, 2.5, 3.5);
  weights   := TArray<double>.Create (1.0, 0.0, 1.0);

  pool := buildResidualPool (predicted, weights, observed, oneStratum (3), 1);
  check ('a zero-weight point is not pooled', pool.Count = 2);

  { A missing observation is NaN in the dataset. One NaN in the pool poisons
    every replicate that draws it. }
  observed[1] := NaN;
  weights[1]  := 1.0;
  pool := buildResidualPool (predicted, weights, observed, oneStratum (3), 1);
  check ('a missing observation is not pooled', pool.Count = 2);
end;


procedure testStratification;
var
  predicted, weights, observed : TArray<double>;
  strata : TArray<integer>;
  pool   : TResidualPool;
  synth  : TArray<double>;
  rng    : TRandom;
  i, k, n : integer;
begin
  heading ('Residuals stay with their own observable');

  { Two observables of ten points each. Observable 0 is quiet - residuals of
    +/-0.01 - and observable 1 is noisy, +/-1.0. Weights are 1, so the weighted
    residuals differ by a hundredfold, exactly the case a single pool gets
    wrong. }
  n := 20;
  SetLength (predicted, n);
  SetLength (observed,  n);
  SetLength (weights,   n);
  SetLength (strata,    n);

  for i := 0 to n - 1 do
      begin
      predicted[i] := 5.0;
      weights[i]   := 1.0;
      if i < 10 then
         begin
         strata[i]   := 0;
         if Odd (i) then observed[i] := 5.01 else observed[i] := 4.99;
         end
      else
         begin
         strata[i]   := 1;
         if Odd (i) then observed[i] := 6.0 else observed[i] := 4.0;
         end;
      end;

  pool := buildResidualPool (predicted, weights, observed, strata, 2);
  check ('every residual is in the global pool', pool.Count = 20);
  check ('and split ten and ten between the strata',
         (Length (pool.Pools[0]) = 10) and (Length (pool.Pools[1]) = 10));

  { The decisive one. A quiet point must never be handed the noisy
    observable's residual. Over 20 replicates x 10 quiet points that is 200
    chances for a leak; a global pool would leak about half of them. }
  rng.Seed (5);
  k := 0;
  for i := 1 to 20 do
      begin
      synth := resampleObservations (pool, predicted, weights, observed,
                                     strata, 1.0, rng);
      for var j := 0 to 9 do
          if Abs (synth[j] - 5.0) > 0.02 then
             Inc (k);
      end;
  check ('the quiet observable never draws the noisy one''s scatter', k = 0);

  { And the reverse, which is what actually shrank the intervals: the noisy
    observable being handed near-zero residuals. }
  k := 0;
  for i := 1 to 20 do
      begin
      synth := resampleObservations (pool, predicted, weights, observed,
                                     strata, 1.0, rng);
      for var j := 10 to 19 do
          if Abs (synth[j] - 5.0) < 0.5 then
             Inc (k);
      end;
  check ('and the noisy one is never handed a quiet residual', k = 0);

  { A stratum too small to resample from borrows the global pool instead. Four
    residuals can only make 256 distinct datasets, most of them repeats. }
  for i := 0 to n - 1 do
      if i < 4 then strata[i] := 0 else strata[i] := 1;
  pool := buildResidualPool (predicted, weights, observed, strata, 2);
  check ('a stratum of four is below the minimum',
         Length (pool.Pools[0]) < MinimumStratumPool);

  rng.Seed (5);
  k := 0;
  for i := 1 to 40 do
      begin
      synth := resampleObservations (pool, predicted, weights, observed,
                                     strata, 1.0, rng);
      if Abs (synth[0] - 5.0) > 0.5 then
         Inc (k);
      end;
  check ('so it falls back to the pooled residuals rather than resampling four',
         k > 0);
end;


procedure testResampling;
var
  predicted, weights, observed, synth : TArray<double>;
  pool  : TResidualPool;
  rng   : TRandom;
  i, n  : integer;
  moved : integer;
begin
  heading ('Building a synthetic dataset');

  predicted := TArray<double>.Create (1.0, 2.0, 3.0, 4.0);
  observed  := TArray<double>.Create (1.1, 2.1, 2.9, 3.9);
  weights   := TArray<double>.Create (1.0, 1.0, 1.0, 1.0);
  pool      := buildResidualPool (predicted, weights, observed, oneStratum (4), 1);

  rng.Seed (42);
  synth := resampleObservations (pool, predicted, weights, observed,
                                 oneStratum (4), 1.0, rng);

  check ('one synthetic value per measurement', Length (synth) = Length (observed));

  { Every synthetic point is a prediction plus SOME residual from the pool, and
    the pool here is +0.1, +0.1, -0.1, -0.1. So each value must land on its
    prediction plus or minus 0.1 exactly - nothing else is reachable. }
  n := 0;
  for i := 0 to High (synth) do
      if near (Abs (synth[i] - predicted[i]), 0.1, 1E-12) then
         Inc (n);
  check ('every value is a prediction plus a pooled residual', n = Length (synth));

  { And it must actually shuffle. A resampler that returned the original data
    would produce identical replicates and a zero-width interval, which reads
    as "perfectly determined" - the most dangerous possible failure. }
  moved := 0;
  for i := 1 to 40 do
      begin
      synth := resampleObservations (pool, predicted, weights, observed,
                                     oneStratum (4), 1.0, rng);
      if not near (synth[0], observed[0], 1E-12) then
         Inc (moved);
      end;
  check ('the draws vary between replicates', moved > 0);

  { Reproducibility. The seed is recorded in the project precisely so a
    reported interval can be reproduced, so the same seed must give the same
    synthetic data. }
  rng.Seed (99);
  synth := resampleObservations (pool, predicted, weights, observed,
                                 oneStratum (4), 1.0, rng);
  n := 0;
  rng.Seed (99);
  predicted := resampleObservations (pool, predicted, weights, observed,
                                     oneStratum (4), 1.0, rng);
  for i := 0 to High (synth) do
      if synth[i] = predicted[i] then
         Inc (n);
  check ('the same seed reproduces the same dataset', n = Length (synth));
end;


procedure testZeroWeightPassthrough;
var
  predicted, weights, observed, synth : TArray<double>;
  pool : TResidualPool;
  rng  : TRandom;
begin
  heading ('Points outside the objective are left alone');

  predicted := TArray<double>.Create (1.0, 2.0);
  observed  := TArray<double>.Create (1.5, 99.0);
  weights   := TArray<double>.Create (1.0, 0.0);
  pool      := buildResidualPool (predicted, weights, observed, oneStratum (2), 1);

  rng.Seed (1);
  synth := resampleObservations (pool, predicted, weights, observed,
                                 oneStratum (2), 1.0, rng);
  check ('a zero-weight observation passes through unchanged', synth[1] = 99.0);

  { Nothing at all to draw from. This must degrade to "every replicate is the
    original", not divide by zero. }
  weights := TArray<double>.Create (0.0, 0.0);
  pool    := buildResidualPool (predicted, weights, observed, oneStratum (2), 1);
  synth   := resampleObservations (pool, predicted, weights, observed,
                                   oneStratum (2), 1.0, rng);
  check ('an empty pool returns the observations untouched',
         (synth[0] = 1.5) and (synth[1] = 99.0));
end;


procedure testResultStatistics;
var
  res  : TBootstrapResult;
  opts : TBootstrapOptions;
  ids  : TArray<string>;
  pt, lo, hi : TArray<double>;
  s    : TBootstrapStat;
  i    : integer;
begin
  heading ('Turning draws into an interval');

  ids := TArray<string>.Create ('k1', 'k2');
  pt  := TArray<double>.Create (1.0, 5.0);
  lo  := TArray<double>.Create (0.0, 0.0);
  hi  := TArray<double>.Create (10.0, 10.0);

  opts            := TBootstrapOptions.Default;
  opts.Confidence := 0.95;

  res := TBootstrapResult.Create (ids, pt, lo, hi, opts);
  try
    { 101 replicates whose k1 draws are exactly 0.00, 0.01 .. 1.00, so every
      percentile is known by hand. }
    for i := 0 to 100 do
        res.addReplicate (TArray<double>.Create (i / 100, 5.0));

    check ('all replicates were accepted', res.Succeeded = 101);
    check ('none failed', res.Failed = 0);

    s := res.statFor (0);
    check ('the sample count is the number of draws', s.SampleCount = 101);
    check ('the median is the middle draw', near (s.Median, 0.5, 1E-12));
    check ('the 2.5th percentile is where it should be',
           near (s.Lower, 0.025, 1E-12));
    check ('the 97.5th percentile is where it should be',
           near (s.Upper, 0.975, 1E-12));
    check ('an interval is reported', s.HasInterval);
    check ('the point estimate is carried through', s.PointEstimate = 1.0);

    { The point estimate is 1.0 and the draws average 0.5, so the bootstrap is
      saying the fit sits half a unit above where a repeat experiment would
      land. That is exactly the diagnostic a symmetric standard error cannot
      give, so it must be reported, not absorbed. }
    check ('bias is the mean minus the point estimate',
           near (s.Bias, -0.5, 1E-12));

    { Changing the level must not need a re-fit - that is why the draws are
      kept. }
    res.Confidence := 0.68;
    s := res.statFor (0);
    check ('a different level widens or narrows without re-fitting',
           near (s.Lower, 0.16, 1E-12) and near (s.Upper, 0.84, 1E-12));
    res.Confidence := 0.95;

    { k2 never moved. A zero-width interval is the honest answer here - the
      parameter genuinely did not vary - and must not be dressed up as NaN. }
    s := res.statFor (1);
    check ('a parameter that never moved has zero spread', s.StdDev = 0);
    check ('and a degenerate but real interval',
           (s.Lower = 5.0) and (s.Upper = 5.0));
  finally
    res.Free;
  end;
end;


procedure testRefusals;
var
  res  : TBootstrapResult;
  opts : TBootstrapOptions;
  ids  : TArray<string>;
  pt, lo, hi : TArray<double>;
  s    : TBootstrapStat;
  i    : integer;
begin
  heading ('What must NOT be reported');

  ids := TArray<string>.Create ('k1', 'k2');
  pt  := TArray<double>.Create (1.0, 5.0);
  lo  := TArray<double>.Create (0.5, 0.0);
  hi  := TArray<double>.Create (10.0, 10.0);

  opts := TBootstrapOptions.Default;
  res  := TBootstrapResult.Create (ids, pt, lo, hi, opts);
  try
    { A replicate that did not converge comes back with a NaN. Accepting it
      would poison the mean and, worse, silently shift a percentile. }
    res.addReplicate (TArray<double>.Create (1.0, NaN));
    check ('a NaN replicate is rejected whole', res.Succeeded = 0);
    check ('and counted as a failure', res.Failed = 1);

    res.addReplicate (TArray<double>.Create (1.0, Infinity));
    check ('an infinite replicate is rejected too', res.Failed = 2);

    { Rejecting only the bad parameter would pair k1 from one replicate with k2
      from another, which destroys any joint reading of the draws. }
    s := res.statFor (0);
    check ('the good half of a rejected replicate is discarded as well',
           s.SampleCount = 0);

    res.addReplicate (TArray<double>.Create (1.0));
    check ('a replicate of the wrong length is rejected', res.Failed = 3);

    { Ten good replicates. The 2.5th percentile of ten draws IS the smallest
      draw, so any interval computed from it describes the sample size, not the
      data. Refused. }
    for i := 1 to 10 do
        res.addReplicate (TArray<double>.Create (1.0 + i / 100, 5.0));

    s := res.statFor (0);
    check ('ten replicates give statistics', s.SampleCount = 10);
    check ('but no interval', not s.HasInterval);
    check ('and the bounds are NaN rather than a plausible-looking number',
           IsNan (s.Lower) and IsNan (s.Upper));
    check ('the mean is still reported', not IsNan (s.Mean));

    { Past the threshold it appears. }
    for i := 11 to 25 do
        res.addReplicate (TArray<double>.Create (1.0 + i / 100, 5.0));
    s := res.statFor (0);
    check ('past the minimum, an interval is reported', s.HasInterval);
  finally
    res.Free;
  end;
end;


procedure testAtBound;
var
  res  : TBootstrapResult;
  opts : TBootstrapOptions;
  ids  : TArray<string>;
  pt, lo, hi : TArray<double>;
  s    : TBootstrapStat;
  i    : integer;
begin
  heading ('Replicates that stopped on a bound');

  ids  := TArray<string>.Create ('k1');
  pt   := TArray<double>.Create (1.0);
  lo   := TArray<double>.Create (0.5);
  hi   := TArray<double>.Create (2.0);
  opts := TBootstrapOptions.Default;

  res := TBootstrapResult.Create (ids, pt, lo, hi, opts);
  try
    { Half the replicates pinned at the lower bound. The interval that comes
      out of this describes where the user put the limit, not what the data
      says, and the report has to be able to say so. }
    for i := 1 to 20 do
        res.addReplicate (TArray<double>.Create (0.5));
    for i := 1 to 20 do
        res.addReplicate (TArray<double>.Create (1.0 + i / 100));

    s := res.statFor (0);
    check ('replicates sitting on a bound are counted', s.AtBoundCount = 20);
    check ('and that is half of them', s.AtBoundCount * 2 = s.SampleCount);
  finally
    res.Free;
  end;
end;


procedure testBinning;
var
  v      : TArray<double>;
  edges  : TArray<double>;
  counts : TArray<integer>;
  i, n   : integer;
  total  : integer;
begin
  heading ('Histogram bins');

  { Ten values spread 0..9. Ten bins over 0..10 puts one in each. }
  SetLength (v, 10);
  for i := 0 to 9 do
      v[i] := i;

  edges  := binEdges (0, 10, 10);
  check ('bins+1 edges', Length (edges) = 11);
  check ('the first edge is the low end', edges[0] = 0);
  check ('the last edge is the high end', edges[10] = 10);
  check ('and they are equal width', near (edges[1] - edges[0], 1.0, 1E-12));

  counts := binCounts (v, edges);
  check ('one count per bin', Length (counts) = 10);
  total := 0;
  for i := 0 to High (counts) do
      total := total + counts[i];
  check ('every value was counted', total = 10);

  { The classic off-by-one. A value sitting exactly on the top edge belongs in
    the last bin, not off the end - drop it and the largest draw silently
    disappears from every histogram. }
  v      := TArray<double>.Create (0.0, 5.0, 10.0);
  edges  := binEdges (0, 10, 5);
  counts := binCounts (v, edges);
  total  := 0;
  for i := 0 to High (counts) do
      total := total + counts[i];
  check ('a value on the top edge lands in the last bin', total = 3);
  check ('and it is the LAST bin it lands in', counts[High (counts)] = 1);

  { Out-of-range values are ignored rather than clamped into an end bin, which
    would make a spike out of nothing. }
  v      := TArray<double>.Create (-1.0, 5.0, 99.0, NaN);
  counts := binCounts (v, edges);
  total  := 0;
  for i := 0 to High (counts) do
      total := total + counts[i];
  check ('values outside the range are dropped, not clamped', total = 1);

  { A degenerate range still has to produce a drawable axis. }
  edges := binEdges (3.5, 3.5, 6);
  check ('an empty range is widened', edges[High (edges)] > edges[0]);
  check ('and still has the bins asked for', Length (edges) = 7);
end;


procedure testBinCountRule;
var
  v : TArray<double>;
  i : integer;
begin
  heading ('How many bins to use');

  { 200 draws spread uniformly over 0..1. IQR is 0.5, so the FD width is
    2*0.5/200^(1/3) = 0.171, giving about 6 bins. }
  SetLength (v, 200);
  for i := 0 to 199 do
      v[i] := i / 199;
  check ('a uniform sample of 200 gets a handful of bins',
         (freedmanDiaconisBinCount (v) >= 4) and
         (freedmanDiaconisBinCount (v) <= 12));

  { Noise-free data: every replicate returns the same answer, so the IQR is 0
    and the FD width is a division by zero. This is not hypothetical - it is
    what TestBootstrapFit's zero-noise case produces. }
  for i := 0 to 199 do
      v[i] := 0.4;
  check ('a sample with no spread still gets a usable bin count',
         (freedmanDiaconisBinCount (v) >= 1) and
         (freedmanDiaconisBinCount (v) <= 200));

  { Never more bins than draws - that gives a comb of ones that looks like
    structure and is not. }
  SetLength (v, 5);
  for i := 0 to 4 do
      v[i] := i;
  check ('never more bins than there are draws',
         freedmanDiaconisBinCount (v) <= 5);

  SetLength (v, 0);
  check ('an empty sample asks for one bin', freedmanDiaconisBinCount (v) = 1);
end;


procedure testScaledDraws;
var
  res  : TBootstrapResult;
  opts : TBootstrapOptions;
  d    : TArray<double>;
  ok   : boolean;
  i    : integer;
begin
  heading ('Draws normalised for a shared axis');

  opts := TBootstrapOptions.Default;
  res  := TBootstrapResult.Create (TArray<string>.Create ('big', 'zero'),
                                   TArray<double>.Create (14336.0, 0.0),
                                   TArray<double>.Create (0.0, -1.0),
                                   TArray<double>.Create (1E6, 1.0),
                                   opts);
  try
    for i := 1 to 30 do
        res.addReplicate (TArray<double>.Create (14336.0 * (1 + i / 1000), 0.5));

    d := res.scaledDraws (0, ok);
    check ('a normalised parameter says so', ok);
    check ('and its draws sit around 1.0',
           (d[0] > 0.99) and (d[High (d)] < 1.05));

    { A point estimate of 0 has no ratio. Dividing would give infinity and the
      shared axis would be destroyed for every other parameter on it, so the raw
      draws come back and the caller is told not to label the axis a ratio. }
    d := res.scaledDraws (1, ok);
    check ('a zero point estimate is not normalised', not ok);
    check ('and its raw draws come back', d[0] = 0.5);
  finally
    res.Free;
  end;
end;


begin
  try
    WriteLn ('=== TestBootstrap (spec S11.2c) ===');

    testPercentile;
    testInflation;
    testWeightedPool;
    testStratification;
    testResampling;
    testZeroWeightPassthrough;
    testResultStatistics;
    testRefusals;
    testAtBound;
    testBinning;
    testBinCountRule;
    testScaledDraws;

    WriteLn;
    if failures = 0 then
       WriteLn ('All checks passed.')
    else
       begin
       WriteLn (failures, ' CHECK(S) FAILED.');
       ExitCode := 1;
       end;
  except
    on E: Exception do
       begin
       WriteLn ('EXCEPTION  ', E.ClassName, ': ', E.Message);
       ExitCode := 1;
       end;
  end;
end.
