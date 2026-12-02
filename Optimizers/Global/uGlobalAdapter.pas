unit uGlobalAdapter;

{ Lets the fitting engine drive a global optimizer (particle swarm,
  self-adaptive differential evolution) through the same TOptimizerBase contract
  it already uses for Levenberg-Marquardt and Nelder-Mead.

  Why an adapter rather than a second code path. The two families speak
  different languages. TOptimizerBase is built around a residual vector - it has
  to be, because Levenberg-Marquardt differentiates the individual residuals to
  build its Jacobian. PSO and DE need nothing but a scalar cost, which is what
  IGlobalOptimizer offers (see uGlobalOptimizerTypes). Branching runFit on the
  optimizer kind would have meant two versions of the parameter packing, the
  scale transform, the bounds handling and the result unpacking, and the
  Levenberg-Marquardt path is the one that must not change. So instead the new
  contract is wrapped in the old one: runFit is untouched, and every existing
  optimizer keeps its exact behaviour.

  What is deliberately given up. A global optimizer produces no covariance, so
  HasStandardErrors stays False and the results table shows fitted values
  without error bars - the same as Nelder-Mead has always done. Getting
  uncertainties for a global fit is a separate problem (bootstrap or profile
  likelihood, spec S11.2), not something to fake from a swarm's spread.

  Search space. The bounds and the initial guess arrive already transformed -
  TFittingEngine converts them through FScaleMap before the optimizer is
  created, so a log-scaled parameter is handed to the swarm as log10 of its
  value. This unit therefore does no transforming of its own. That matters more
  here than for Levenberg-Marquardt: PSO and DE scatter uniformly across the
  box, so an untransformed [x, 100x] range would put over nine tenths of the
  population in the top decade (see the header of uParameterScale).

  Parallelism is the CALLER's decision, via the 'parallel' tuning parameter, and
  defaults off. See the comment in execute for why the objective, not this unit,
  is the thing that has to be thread-safe. }

interface

Uses
  System.SysUtils, System.Math, System.SyncObjs,
  uGlobalOptimizerTypes,
  uOptimizerBase;

type
  { Wraps any IGlobalOptimizer. Takes ownership of the interface reference in
    the usual Delphi sense: it is held for the object's lifetime and released
    with it. }
  TGlobalOptimizerAdapter = class (TOptimizerBase)
    private
      FGlobal : IGlobalOptimizer;

      { Spec S11.1f. Supplied by the engine when it has a pool of worker
        processes to hand a generation to; nil otherwise, which is every other
        caller and every previous behaviour. See the BatchCost property. }
      FBatch  : uGlobalOptimizerTypes.TBatchCostFunction;

      { Bounds have to be finite for a population method: the initial
        population is drawn uniformly from the box, and a uniform draw from an
        infinite interval is not a thing. TFittingEngine.readyToFit checks this
        first and explains it in the user's terms; this is the backstop for any
        other caller. }
      function  buildBounds : TBounds;
    public
      { reintroduce, not overload: the inherited two-argument Create is
        deliberately hidden, because an adapter with nothing to delegate to has
        no meaning. Anything that reaches this class through a TOptimizerBase
        reference and calls the virtual constructor still gets an object with
        FGlobal = nil, which execute refuses rather than dereferences. }
      constructor Create (const global : IGlobalOptimizer;
                          residualCount, parameterCount : integer); reintroduce;

      function execute (const initialGuess : TArray<double>) : double; override;

      { The wrapped optimizer's own name, so the results report says
        "Particle Swarm (constriction)" rather than anything this unit invents. }
      function optimizerName : string;

      { Spec S11.1f. What the run will actually cost, in the two numbers a
        caller needs BEFORE it starts: how many members a generation has, and how
        many generations there may be.

        The fitting engine uses these to decide whether a pool of worker
        processes earns its ~10 s start-up on this particular fit. It cannot
        decide that after the fact, and it must not have its own copy of the
        population rule - so the question is asked of the optimizer that will
        answer it. }
      function plannedPopulation : integer;
      function plannedGenerations : integer;

      { Spec S11.1f. A whole generation at a time, when the caller has something
        that can evaluate one - for TFittingEngine, sixteen worker processes.

        The raw function set here deals in search-space vectors and costs and
        nothing else. Everything the scalar path gets from `evaluate` - clamping
        into the bounds, counting the evaluations, turning a NaN into +Inf - is
        added around it in execute, so a batched generation and a member-by-member
        one are guarded identically. That is not a nicety: bit-identical costs
        between the two paths is the assertion that caught both of the handshake
        bugs in S11.1f, and it only holds if the guards match. }
      property BatchCost : uGlobalOptimizerTypes.TBatchCostFunction
                           read FBatch write FBatch;
  end;

implementation

const
  { Generations with no improvement before a run gives up. A global optimizer on
    a real fit will not reach TargetCost, so without this it always spends its
    entire generation budget, and on a simulation-based objective that budget is
    measured in minutes. Chosen to be long enough that DE's slow, stepwise
    progress is not mistaken for a stall. }
  GLOBAL_DEFAULT_STALL_GENERATIONS = 60;

  { Reproducibility. A fixed seed means two runs of the same problem give the
    same answer, which is what makes a regression test on a stochastic method
    possible at all. }
  GLOBAL_DEFAULT_SEED = 1;

  GLOBAL_DEFAULT_MAX_GENERATIONS = 200;


constructor TGlobalOptimizerAdapter.Create (const global : IGlobalOptimizer;
                                            residualCount, parameterCount : integer);
begin
  inherited Create (residualCount, parameterCount);

  if global = nil then
     raise EOptimizerException.Create ('No global optimizer was supplied.');
  FGlobal := global;

  setTuningParameter ('maxIterations', GLOBAL_DEFAULT_MAX_GENERATIONS);
  setTuningParameter ('populationSize', 0);     { 0 = the optimizer picks from the dimension }
  setTuningParameter ('stallGenerations', GLOBAL_DEFAULT_STALL_GENERATIONS);
  setTuningParameter ('seed', GLOBAL_DEFAULT_SEED);

  { Off unless the caller says its objective is thread-safe. See execute. }
  setTuningParameter ('parallel', 0);
end;


function TGlobalOptimizerAdapter.optimizerName : string;
begin
  if FGlobal <> nil then
     result := FGlobal.Name
  else
     result := 'global optimizer';
end;


function TGlobalOptimizerAdapter.plannedPopulation : integer;
begin
  result := getTuningParameterInteger ('populationSize', 0);
  if result <= 0 then
     if FGlobal <> nil then
        result := FGlobal.PopulationFor (FParameterCount)
     else
        result := 0;
end;


function TGlobalOptimizerAdapter.plannedGenerations : integer;
begin
  result := getTuningParameterInteger ('maxIterations', GLOBAL_DEFAULT_MAX_GENERATIONS);
  if result < 0 then
     result := 0;
end;


function TGlobalOptimizerAdapter.buildBounds : TBounds;
var
  i       : integer;
  unbound : string;
begin
  unbound := '';
  for i := 0 to FParameterCount - 1 do
      if IsInfinite (FLowerBounds[i]) or IsNan (FLowerBounds[i]) or
         IsInfinite (FUpperBounds[i]) or IsNan (FUpperBounds[i]) then
         begin
         if unbound <> '' then
            unbound := unbound + ', ';
         unbound := unbound + IntToStr (i + 1);
         end;

  if unbound <> '' then
     raise EOptimizerException.CreateFmt (
       'A population-based optimizer draws its starting population from inside the ' +
       'parameter bounds, so every fitted parameter needs a finite lower and upper ' +
       'bound. These do not have one: %s.', [unbound]);

  result := TBounds.Create (FLowerBounds, FUpperBounds);
end;


function TGlobalOptimizerAdapter.execute (const initialGuess : TArray<double>) : double;
var
  bounds    : TBounds;
  options   : TGlobalOptimizerOptions;
  outcome   : TOptimizerResult;
  cost      : uGlobalOptimizerTypes.TCostFunction;
  batch     : uGlobalOptimizerTypes.TBatchCostFunction;
  report    : uGlobalOptimizerTypes.TOptimizerProgress;
  guess     : TArray<double>;
  guessCost : double;
  cancelled : boolean;
begin
  if FGlobal = nil then
     raise EOptimizerException.Create (
       'TGlobalOptimizerAdapter has no optimizer to run; it must be constructed ' +
       'with the IGlobalOptimizer it wraps.');

  bounds := buildBounds;

  options                  := TGlobalOptimizerOptions.Default;
  options.MaxGenerations   := getTuningParameterInteger ('maxIterations', GLOBAL_DEFAULT_MAX_GENERATIONS);
  options.PopulationSize   := getTuningParameterInteger ('populationSize', 0);
  options.StallGenerations := getTuningParameterInteger ('stallGenerations',
                                                         GLOBAL_DEFAULT_STALL_GENERATIONS);
  options.Seed             := getTuningParameterInteger ('seed', GLOBAL_DEFAULT_SEED);
  options.MaxEvaluations   := 0;    { the generation limit and the stall counter bound the run }

  { The objective is a weighted sum of squares, so zero is the unreachable ideal
    and 'tolerance' is read as "close enough to zero to stop". On real data with
    noise the sum never gets there, and the run ends on the stall counter or the
    generation limit instead - which is the normal case, not a failure. }
  options.TargetCost := 0;
  options.TargetTol  := getTuningParameterDouble ('tolerance', 1E-6);

  { Spec S11.1b. Each generation's population is evaluated across threads, which
    is where the real speed-up for a simulation-based objective lies: a
    generation is tens of independent trial vectors, each costing a simulation.

    The caller decides, because only the caller knows whether its objective can
    take it. TFittingEngine sets this to 1 once it has built a pool of RoadRunner
    instances and the cost function leases one per evaluation; it leaves it at 0
    when there is a single shared instance, which is not thread-safe. Defaulting
    to off means an objective that says nothing gets the safe answer.

    This changes only the wall clock. PSO and DE keep every random draw and every
    position update on the calling thread and parallelise the evaluation step
    alone, so a given seed gives the same result either way. }
  options.Parallel := getTuningParameterInteger ('parallel', 0) <> 0;

  { How many evaluations the caller can actually serve at once - for the fitting
    engine, the number of simulator instances it built.

    This is not a performance knob, it is a correctness one. Launching more
    concurrent evaluations than the cost function can serve makes the surplus
    block INSIDE the cost function, TThreadPool creates threads to compensate,
    and the process dies with no exception: measured at 48 threads against a
    two-instance pool on the 144-parameter B2 fit. 0 means "one per logical
    processor", which is right for a cost function with no such limit, such as
    an analytic benchmark. }
  options.MaxParallel := getTuningParameterInteger ('maxParallel', 0);

  { evaluate() is the base class's guarded objective call: it clamps into the
    bounds, counts the evaluation and turns a NaN into +Inf. Routing the swarm
    through it means the global optimizers get the same protections the existing
    ones have, in the same place. }
  cost := function (const x : TDoubleArray) : double
          begin
            result := self.evaluate (x);
          end;

  { Spec S11.1f. The batch path, wrapped in the SAME guards evaluate() applies to
    a single vector, in the same order:

      1. every vector clamped into the bounds - the optimizers reflect into the
         box already, but Levenberg-Marquardt's path clamps too and the two must
         not differ by a rounding-width at a boundary;
      2. NaN turned into +Inf, or one unusable member poisons every comparison
         the search makes;
      3. the evaluation count advanced by the whole batch. Interlocked for the
         same reason the scalar path is: an in-process thread pool may be running
         alongside if the batch evaluator ever declines mid-run.

    A False return means the batch did not happen at all, and nothing above has
    been applied to fs - so the optimizer re-evaluates the generation the ordinary
    way and the count stays honest. }
  if Assigned (FBatch) then
     batch := function (const xs : TArray<TDoubleArray>;
                        var fs : TArray<double>; n : integer) : boolean
              var
                i       : integer;
                bounded : TArray<TDoubleArray>;
              begin
                SetLength (bounded, n);
                for i := 0 to n - 1 do
                    bounded[i] := clampToBounds (xs[i]);

                result := FBatch (bounded, fs, n);
                if not result then
                   exit;

                for i := 0 to n - 1 do
                    if IsNan (fs[i]) then
                       fs[i] := Infinity;

                TInterlocked.Add (FEvaluations, n);
              end
  else
     batch := nil;

  options.BatchCost := batch;

  cancelled := false;

  { One callback per generation. keepGoing fires the engine's progress event and
    folds in the stop flag, so the Cancel button reaches in here; latency is one
    generation, i.e. one population's worth of simulations. }
  report := function (generation : integer; bestCost : double;
                      const best : TDoubleArray) : boolean
            begin
              result := self.keepGoing (generation, bestCost, best);
              if not result then
                 cancelled := true;
            end;

  { The user's initial guess, evaluated once. PSO and DE seed their populations
    at random inside the box and never look at it, so without this a fit could
    come back worse than the point it started from - which reads as the tool
    having broken something. One extra evaluation buys the guarantee that it
    cannot. }
  guess     := clampToBounds (initialGuess);
  guessCost := evaluate (guess);

  outcome := FGlobal.Minimize (cost, bounds, options, report);

  if guessCost <= outcome.BestCost then
     begin
     FParameters := Copy (guess);
     FBestValue  := guessCost;
     end
  else
     begin
     FParameters := Copy (outcome.BestParams);
     FBestValue  := outcome.BestCost;
     end;

  { A generation is this family's iteration - it is what the progress callback
    counts and what 'maxIterations' limits - so that is what is reported.
    FEvaluations is the base class's own tally from evaluate(), which includes
    the initial-guess call, so it is used in preference to outcome.Evaluations. }
  FIterations := outcome.Generations;

  FHasStandardErrors := false;

  if cancelled then
     begin
     FStatus        := osCancelled;
     FStatusMessage := Format ('Cancelled after %d generations (%d evaluations); ' +
                               'best sum of squares %.6g.',
                               [FIterations, FEvaluations, FBestValue]);
     end
  else if outcome.Converged then
     begin
     FStatus        := osConverged;
     FStatusMessage := Format ('%s reached the target objective after %d generations ' +
                               '(%d evaluations).',
                               [optimizerName, FIterations, FEvaluations]);
     end
  else if outcome.Generations < options.MaxGenerations then
     begin
     { Stopped early, and not because it was cancelled or hit the target - so the
       stall counter ended it: StallGenerations generations in a row produced no
       improvement. For a population method on real data THAT is convergence, and
       it must be reported as such.

       The alternative - treating it as a failure - meant every PSO and DE run on
       real data was flagged "stopped at the iteration limit without converging",
       because outcome.Converged only becomes True when the cost reaches
       TargetCost + TargetTol, i.e. a sum of squares of essentially zero. No fit
       to measured data ever gets there, so that warning fired every single time
       and told the user nothing. }
     FStatus        := osConverged;
     FStatusMessage := Format ('%s stopped improving after %d generations ' +
                               '(%d evaluations); the best sum of squares found ' +
                               'was %.6g.',
                               [optimizerName, FIterations, FEvaluations, FBestValue]);
     end
  else
     begin
     { Genuinely inconclusive: the generation budget ran out while the search was
       still making progress. This one IS worth flagging, because more generations
       would probably help - which is exactly the advice the user needs and the
       reason for keeping the two cases apart. }
     FStatus        := osMaxIterations;
     FStatusMessage := Format ('%s used all %d generations (%d evaluations) and was ' +
                               'still improving when it stopped. The best sum of ' +
                               'squares found was %.6g - try more generations.',
                               [optimizerName, FIterations, FEvaluations, FBestValue]);
     end;

  result := FBestValue;
end;

end.
