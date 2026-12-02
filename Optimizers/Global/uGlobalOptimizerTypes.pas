unit uGlobalOptimizerTypes;

{ The shared contract for the v2 global optimizers (particle swarm, self-adaptive
  differential evolution) and the benchmark harness that validates them.

  This unit is deliberately dependency-free - no RoadRunner, no FMX - so the very
  same optimizer units compile into both the OptimizerBench console project and
  the main application. That is the whole point: what we validate against known
  test functions is byte-for-byte what the fitting engine later runs.

  The objective is a SCALAR cost (lower is better). PSO and DE need nothing more.
  The fitting engine wraps its residual-sum-of-squares as a TCostFunction; a
  benchmark passes Rastrigin, Rosenbrock, etc. Neither the optimizer nor this
  unit knows or cares which.

  Least-squares methods (Levenberg-Marquardt) want a residual vector + Jacobian -
  a different, richer contract - so they are NOT expressed through this interface;
  they are compared in the harness separately, via each benchmark's optional
  residual form (added later). }

interface

uses
  System.SysUtils, uPRNG;

type
  TDoubleArray = TArray<double>;

  { The objective. Returns the cost at x; the optimizer drives it down. }
  TCostFunction = reference to function (const x : TDoubleArray) : double;

  { Least-squares residuals: fills r with the residual vector at x, where the
    cost being minimised is Sum(r_i^2). Levenberg-Marquardt needs this structure
    that a scalar cost throws away; PSO/DE never use it. }
  TResidualFunction = reference to procedure (const x : TDoubleArray; var r : TDoubleArray);

  { Spec S11.1f. A WHOLE GENERATION at once: fills fs[0..n-1] with the costs of
    xs[0..n-1]. False means "I could not do this batch" - not "the vectors were
    bad" - and the optimizer then falls back to calling the scalar cost for every
    member, so a batch evaluator that fails costs time and nothing else.

    This exists because the fastest objective this application has is not a
    function call at all: it is sixteen separate PROCESSES, each holding its own
    RoadRunner instance. libroadrunner shares state across instances within one
    process and two of those shared things corrupt the heap under concurrency
    (S11.1e), so worker THREADS have to serialise the integration and measured a
    1.0x speed-up - nothing. Worker processes share nothing and measured 7.8x.

    But a process cannot be reached one vector at a time: a round trip costs
    about 26 ms whatever it carries, against a 7.7 ms evaluation. The cost has to
    be amortised over a batch, and a generation IS the batch - which is why the
    hook is here, at the population level, rather than being hidden behind
    TCostFunction.

    An implementation must write every one of fs[0..n-1] when it returns True,
    and must not resize fs - the caller owns that array and may be looking at it
    through another reference. }
  TBatchCostFunction = reference to function (const xs : TArray<TDoubleArray>;
                                             var fs : TArray<double>;
                                             n : Integer) : Boolean;

  { Called once per generation with the incumbent best. Return False to ask the
    optimizer to stop early (this is how the app's Cancel button will reach in).
    A nil progress callback means "run to a natural stopping criterion". }
  TOptimizerProgress = reference to function (generation : Integer; bestCost : double;
                                             const best : TDoubleArray) : Boolean;

  { Box constraints: one [Lower, Upper] pair per dimension. Every fittable
    parameter has a range (kinetic constants are non-negative, often log-bounded),
    and every benchmark has a defined search domain, so bounds are mandatory, not
    optional. }
  TBounds = record
    Lower, Upper : TDoubleArray;

    class function Create (const lo, hi : TDoubleArray) : TBounds; static;
    { Same [lo, hi] on every one of dim axes - the common benchmark case. }
    class function Uniform (dim : Integer; lo, hi : double) : TBounds; static;

    function Dim : Integer;
    { Pull an out-of-range component back to the nearest edge. }
    function Clamp (const x : TDoubleArray) : TDoubleArray;
    { Reflect an out-of-range component back inside (keeps search off the walls). }
    function Reflect (const x : TDoubleArray) : TDoubleArray;
    { A uniformly random point inside the box - initial population / restarts. }
    function RandomPoint (var rng : TRandom) : TDoubleArray;
  end;

  TGlobalOptimizerOptions = record
    PopulationSize   : Integer;   { 0 = auto (the optimizer picks from the dimension) }
    MaxGenerations   : Integer;   { 0 = unlimited (rely on the other criteria) }
    MaxEvaluations   : Integer;   { hard budget on cost calls; 0 = unlimited }
    TargetCost       : double;    { stop once best <= TargetCost + TargetTol ... }
    TargetTol        : double;    { ... which the benchmarks set to the known optimum }
    StallGenerations : Integer;   { stop after this many gens with no improvement; 0 = off }
    Seed             : Cardinal;  { reproducibility }
    Parallel         : Boolean;   { evaluate each generation's population across threads }

    { How many evaluations may be IN FLIGHT at once. 0 = one per logical
      processor.

      This exists because it is not optional. A generation is a whole population
      - 200 members on a 144-parameter problem - and launching one task per
      member is what killed the application: the caller's cost function can only
      serve a limited number of concurrent evaluations (the fitting engine holds
      one simulator instance per core), so every task past that number BLOCKS
      inside the cost function. TThreadPool answers blocked threads by creating
      more, and with a 2-instance pool the process reached 48 threads and then
      died with no exception and no dialog.

      So the population is partitioned into exactly this many lanes, each lane
      walking a stride of the population. The number of concurrent cost calls
      then equals the number the caller can actually serve, nothing ever blocks,
      and the thread pool has no reason to grow. Results are unchanged - each
      lane writes only its own slots. }
    MaxParallel      : Integer;

    { Spec S11.1f. When assigned, a generation is handed to this in one piece
      instead of being evaluated member by member. nil - the default - leaves
      every existing caller on exactly the path it was on.

      It takes precedence over Parallel/MaxParallel, which describe in-process
      THREADS: if the batch evaluator answers, the threads are not used at all.
      If it declines, the thread (or serial) path runs as before, so the two are
      a preference order rather than a mode switch. }
    BatchCost        : TBatchCostFunction;

    class function Default : TGlobalOptimizerOptions; static;
  end;

  TOptimizerResult = record
    BestParams  : TDoubleArray;
    BestCost    : double;
    Evaluations : Integer;
    Generations : Integer;
    Converged   : Boolean;   { stopped on a target/stall criterion, not the budget }
    Message     : string;
  end;

  { Every global optimizer implements this. Kept minimal so a caller (harness or
    engine) can hold a list of them and run each the same way. }
  IGlobalOptimizer = interface
    ['{7F3A1C20-9B4E-4C6A-AE1F-2D5B8E0C4411}']
    function Name : string;

    { How many members this optimizer would use on a `dim`-dimensional problem
      when PopulationSize is left at 0 (auto). Minimize itself asks this, so
      there is one copy of the rule.

      A caller needs it to size work it must arrange BEFORE the run starts.
      Spec S11.1f: the fitting engine decides whether a worker-process pool is
      worth its ~10 s start-up by estimating the whole run - population x
      generations x one timed evaluation - and it cannot do that while the
      population size is a private decision made later. }
    function PopulationFor (dim : Integer) : Integer;

    function Minimize (const cost : TCostFunction; const bounds : TBounds;
                       const options : TGlobalOptimizerOptions;
                       const progress : TOptimizerProgress = nil) : TOptimizerResult;
  end;

  { A least-squares optimizer (Levenberg-Marquardt). Separate from
    IGlobalOptimizer because it consumes the residual vector, not a scalar cost.
    residualCount may be 0, meaning "discover it from the first residual call". }
  IResidualOptimizer = interface
    ['{2C8B5D1E-3F4A-4B6C-9D0E-1A2B3C4D5E6F}']
    function Name : string;
    function Minimize (const residuals : TResidualFunction; residualCount : Integer;
                       const bounds : TBounds; const options : TGlobalOptimizerOptions;
                       const progress : TOptimizerProgress = nil) : TOptimizerResult;
  end;

implementation

uses
  System.Math;

// ---------------------------------------------------------------------------
// TBounds
// ---------------------------------------------------------------------------

class function TBounds.Create (const lo, hi : TDoubleArray) : TBounds;
begin
  Result.Lower := Copy (lo);
  Result.Upper := Copy (hi);
end;


class function TBounds.Uniform (dim : Integer; lo, hi : double) : TBounds;
var
  i : Integer;
begin
  SetLength (Result.Lower, dim);
  SetLength (Result.Upper, dim);
  for i := 0 to dim - 1 do
      begin
      Result.Lower[i] := lo;
      Result.Upper[i] := hi;
      end;
end;


function TBounds.Dim : Integer;
begin
  Result := Length (Lower);
end;


function TBounds.Clamp (const x : TDoubleArray) : TDoubleArray;
var
  i : Integer;
begin
  SetLength (Result, Length (x));
  for i := 0 to High (x) do
      Result[i] := EnsureRange (x[i], Lower[i], Upper[i]);
end;


function TBounds.Reflect (const x : TDoubleArray) : TDoubleArray;
var
  i    : Integer;
  v, w : double;
begin
  SetLength (Result, Length (x));
  for i := 0 to High (x) do
      begin
      v := x[i];
      w := Upper[i] - Lower[i];
      if w <= 0 then
         begin Result[i] := Lower[i]; Continue; end;

      { Fold repeatedly until inside - handles a value several widths out. }
      while (v < Lower[i]) or (v > Upper[i]) do
            if v < Lower[i] then
               v := Lower[i] + (Lower[i] - v)
            else
               v := Upper[i] - (v - Upper[i]);
      Result[i] := v;
      end;
end;


function TBounds.RandomPoint (var rng : TRandom) : TDoubleArray;
var
  i : Integer;
begin
  SetLength (Result, Dim);
  for i := 0 to Dim - 1 do
      Result[i] := rng.NextInRange (Lower[i], Upper[i]);
end;

// ---------------------------------------------------------------------------
// TGlobalOptimizerOptions
// ---------------------------------------------------------------------------

class function TGlobalOptimizerOptions.Default : TGlobalOptimizerOptions;
begin
  Result.PopulationSize   := 0;       { auto }
  Result.MaxGenerations   := 1000;
  Result.MaxEvaluations   := 0;       { unlimited unless the caller caps it }
  Result.TargetCost       := 0;
  Result.TargetTol        := 1E-6;
  Result.StallGenerations := 0;       { off }
  Result.Seed             := 1;
  Result.Parallel         := false;
  Result.MaxParallel      := 0;       { one lane per logical processor }
  Result.BatchCost        := nil;     { member-at-a-time, as it always was }
end;

end.
