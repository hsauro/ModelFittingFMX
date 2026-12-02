unit uFittingEngine;

{ The orchestrator (spec S5).

  Holds references to - but does not own - the model, the datasets and the
  parameter table, and is the only place that drives RoadRunner on their
  behalf. The UI never touches the simulator directly.

  Milestone status: M3 (preview curve), M4 (residual adapter + Nelder-Mead),
  M5 (Levenberg-Marquardt + covariance standard errors) and M6 (steady-state /
  dose-response) are live.

  Two evaluation paths meet at one residual vector. A time-course dataset is
  integrated once over the observation times; a dose-response dataset is swept
  dose by dose, solving for steady state at each. Both hand back model values in
  the same [column][point] shape, and both end in fillResiduals, so the
  weighting and missing-point rules exist in exactly one place and the
  optimizers never learn which kind they are fitting.

  The residual vector is a flat list of TMeasurement (spec S13 step 1) rather
  than a walk over a rectangular table. That is what will let a fit span several
  datasets whose columns and time points do not line up - the shape BioPreDyn's
  B2 data actually has. Today there is one active set and the loops run once.

  runFit is deliberately synchronous and self-contained, per spec S11.2: it is
  the "run one fit -> TFitResult" entry point that bootstrapping and profile
  likelihood will later call repeatedly. The background thread lives outside, in
  uFitRunner. }

interface

Uses
  System.Classes, System.SysUtils, System.Math, System.Diagnostics,
  System.Generics.Collections, System.SyncObjs,
  uRR2DSimpleMatrix,
  uModelManager, uFitDataSet, uFitParameter, uSimulateTimes, uFitResult,
  uParameterScale, uProfileLikelihood, uBootstrap, uPRNG,
  uOptimizerBase, uNelderMead, uMarquardt,
  uGlobalOptimizerTypes, uGlobalAdapter, uParticleSwarm, uDifferentialEvolution,
  uWorkerPool;

type
  { Appended to, never re-ordered: TFitProject stores the kind as a word, but
    anything that persisted an ordinal would silently mean something else.

    The first two minimise from a starting point and are only as good as that
    point. The last two are population methods that search the whole box - they
    need finite bounds (readyToFit enforces it), they produce no standard
    errors, and they cost a population of simulations per generation. They are
    what spec S11.1 exists for and what BioPreDyn-Bench B2 needs, its 116
    parameters being more numerous than its 110 observations. }
  TOptimizerKind = (okLevenbergMarquardt, okNelderMead,
                    okParticleSwarm, okDifferentialEvolution);

const
  { The population methods, so the several places that need to ask "is this a
    global optimizer?" all ask it the same way. }
  GlobalOptimizerKinds = [okParticleSwarm, okDifferentialEvolution];

  { Spec S11.1f. Worker PROCESSES, not threads. See WorkerProcesses. }

  { Sixteen, not the processor count. Measured on B2, a 200-vector generation
    against a 1550 ms serial one: 8 workers 4.34x, 12 workers 6.54x, 16 workers
    7.80x, 20 workers 7.75x. Past sixteen the curve is flat - the same place the
    in-process thread scaling flattened - so the extra processes buy nothing
    while costing four more model loads and four more copies of the model in
    memory. A machine with fewer than sixteen logical processors gets fewer; see
    chosenProcessCount. }
  DefaultWorkerProcesses = 16;

  { Spec S11.1f. How much estimated SERIAL work a fit must be worth before the
    pool is built at all.

    Starting the pool costs every worker a model load and a JIT compile - 5.5 s
    on an idle machine, 10.9 s measured while the parent was also busy. That is
    noise on a fit that would take four minutes and it is the entire run on a fit
    that would take eight seconds. At an estimated twenty seconds of serial work
    the pool turns roughly 20 s into roughly 10 s + 3 s, which is still clearly
    worth having; below that the start-up eats the gain and the honest thing is
    not to pay it. }
  DefaultWorkerPoolMinSeconds = 20.0;

type

  { Raised by the UI thread's progress relay; see uFitRunner. }
  TFitProgressEvent = procedure (iteration : integer; currentValue : double)
                      of object;

  { Spec S11.2c. One bootstrap replicate has finished. `succeeded` is false for a
    replicate that was discarded - it is reported rather than swallowed, because
    a run in which most replicates fail produces an interval computed from the
    handful that happened to work, and the user has to be able to see that
    happening rather than read the answer as if all 200 had counted.

    Returning False cancels the run. }
  TBootstrapReplicateEvent = function (replicate, total : integer;
                                       succeeded : boolean) : boolean of object;
  { A simulated curve laid out to match a dataset: X is the independent grid,
    and Y is indexed by *dataset column*, so Y[i] pairs with ds.Columns[i].
    An unmapped column has an empty Y[i]. }
  TModelCurve = class (TObject)
    private
      FX : TArray<double>;
      FY : TArray<TArray<double>>;
      function getPointCount : integer;
      function getSeriesCount : integer;
    public
      constructor Create (pointCount, seriesCount : integer);

      function hasSeries (columnIndex : integer) : boolean;

      property X : TArray<double> read FX;
      property Y : TArray<TArray<double>> read FY;
      property PointCount  : integer read getPointCount;
      property SeriesCount : integer read getSeriesCount;
  end;

  { Spec S13.2. One observation the model has to reproduce.

    The engine used to work directly from the dataset's rectangular table: loop
    the columns, loop the points. That works only while every measurement in a
    fit shares one time grid, which is exactly the limitation multi-dataset
    fitting exists to remove - BioPreDyn-Bench B2 measures nine species at five
    different sets of times, and no rectangle holds that.

    So a measurement becomes an individual thing, and the residual vector
    becomes a list of them. Where each one came from is recorded rather than
    re-derived, which is what lets residuals be attributed back to a dataset for
    the plot and the per-dataset report.

    Observed and Weight are copied in when the plan is built, not read back from
    the dataset on every evaluation: neither changes during a run, and the
    objective is the hot path. }
  TMeasurement = record
    DataSet  : integer;   { index into the engine's active sets }
    Column   : integer;   { column within that dataset }
    Point    : integer;   { row within that dataset }
    Observed : double;
    Weight   : double;    { multiplies the residual before it is squared }
  end;

  { Spec S11.1b. One model instance a worker thread may drive without touching
    any other thread's.

    A RoadRunner instance is a mutable thing: the objective writes parameters
    into it, resets it and integrates it. One shared instance across several
    threads produces silently wrong numbers rather than a crash, which is the
    worst possible failure for a fitting tool. So each worker gets its own.

    Worker 0 always borrows the engine's own model rather than owning a copy.
    That is what keeps a serial fit byte-for-byte what it was, and it leaves the
    engine's model holding the solution at the end, which the preview and the
    plot depend on. Workers 1..n-1 own theirs and free them with the pool.

    Tests\ParallelProbe.dpr establishes that this is safe for THIS DLL: eight
    instances simulating concurrently gave bit-identical results to the same work
    done serially, with no cross-talk between instances. It also establishes the
    condition - every instance is LOADED serially, before any thread starts,
    because model loading goes through LLVM and that is the part with global
    state. buildWorkerPool honours that. }
  TSimWorker = class (TObject)
    private
      FModel : TModelManager;
      FOwned : boolean;
    public
      constructor Create (model : TModelManager; owned : boolean);
      destructor  Destroy; override;
      property Model : TModelManager read FModel;
  end;

  TFittingEngine = class (TObject)
    private
      FModel      : TModelManager;
      FDataSets   : TFitDataSetList;
      FParameters : TFitParameterList;
      FLastError  : string;

      { Points in a preview curve. Enough that the line looks smooth without
        making an interactive redraw feel sluggish. }
      FPreviewPoints : integer;

      { The same, for a dose-response preview. Lower, because each point is a
        steady-state solve rather than one row of a single integration - and a
        dose-response curve is a far simpler shape, so it needs fewer. }
      FPreviewDosePoints : integer;

      { --- fit run state, valid only for the duration of runFit --- }

      FOptimizer     : TOptimizerBase;
      FFitDataSet    : TFitDataSet;
      FFitColumns    : TArray<integer>;   { model column per dataset column }

      { Spec S13, step 1. The datasets this run is fitting against, and the flat
        list of measurements built from them.

        There is exactly one active set today - the loops below run once - and
        the point of building them now is that enabling more is then a change to
        what goes in, not to how the objective works.

        FSetOffset/FSetLength say where each set's residuals sit in the vector,
        so they can be sliced apart again for the plot and for a per-dataset
        report without recomputing anything. }
      FActiveSets    : TArray<TFitDataSet>;
      FMeasurements  : TArray<TMeasurement>;
      FSetOffset     : TArray<integer>;
      FSetLength     : TArray<integer>;

      { Per active set, the model result column each dataset column reads from
        (time-course sets) or the model symbol to read after each solve
        (steady-state sets). One entry per active set, in FActiveSets order.

        The time-course selection list is built ONCE for the whole run, over the
        union of every set's mapped symbols, so no set's simulation has to
        change it. Several sets measuring the same species share a result
        column, which costs nothing and keeps the list distinct. }
      FSetColumns    : TArray<TArray<integer>>;
      FSetSweep      : TArray<TArray<string>>;

      { Spec S13 step 3, condition grouping. Every active time-course set shares
        one condition today - same model, same initial conditions, same trial
        parameters - so simulating them separately integrated the same equations
        five times over for B2 and threw four of the answers away.

        FCourseGrid is the sorted, de-duplicated union of every time-course set's
        observation times, and FSetGridRow[i][r] says which row of the result a
        given set's point r reads. One integration serves them all.

        This is what makes the global optimizers affordable: they evaluate a
        whole population per generation, so the number of simulations per
        objective evaluation is the binding constraint on a run. }
      FCourseGrid    : TArray<double>;
      FSetGridRow    : TArray<TArray<integer>>;

      { Integrations performed, counted in simulateOverGrid - the one place a
        time course is actually run. Exposed so a test can assert how many
        simulations an objective evaluation costs, which is the only direct
        evidence that condition grouping works rather than quietly degenerating
        back into one simulation per dataset. }
      FSimulationCount : Int64;

      { The search-space guess prepareObjective left behind, so evaluateObjective
        has something to evaluate at. Only meaningful between those two calls. }
      FPreparedGuess : TArray<double>;

      { Spec S11.2c. A synthetic set of observations to fit INSTEAD of the real
        ones, one per entry of the measurement plan. Empty for every ordinary
        fit, which is the whole of its effect then.

        It has to live here rather than being written into the datasets because
        a bootstrap replicate must not touch the user's data: an interrupted run
        would otherwise leave resampled numbers in the grid, and a fit started
        afterwards would silently be fitting noise. Applied at the end of
        prepareRun, after buildMeasurementPlan has rebuilt the plan from the real
        data - so the real weights and the real missing-value pattern are what
        the replicate inherits, and only the values change. }
      FResampledObserved : TArray<double>;

      { Spec S11.1b. The worker pool, its free list, and the lock guarding both.

        A free list rather than "worker i for thread i": TParallel.For hands out
        population indices, not worker slots, and one pool thread serves many
        indices, so there is no index to key on. Leasing is the honest model of
        what is actually happening - a thread needs A model for a while.

        The lock is held only to move an integer on and off the stack, never
        across a simulation, so contention is nil next to the milliseconds an
        integration takes. }
      FWorkers     : TObjectList<TSimWorker>;
      FFreeWorkers : TStack<integer>;
      FPoolLock    : TCriticalSection;

      { Counts free instances, so a thread that arrives when they are all busy
        WAITS instead of proceeding without one. Not redundant with the lock: the
        lock makes the stack safe to touch, this makes running out safe. }
      FWorkerAvailable : TSemaphore;

      { Whether this run may evaluate its population across threads, and how many
        instances to build for it. Only the population methods can use it - a
        Levenberg-Marquardt or Nelder-Mead step is inherently sequential. }
      FParallel    : boolean;
      FWorkerCount : integer;

      { True only while the optimizer is running, which is exactly the window in
        which worker threads may be inside the objective. readyToSimulate refuses
        during it. }
      FFitInProgress : boolean;

      { What the caller asked for, as opposed to what this run can use. Kept
        separate so that selecting Levenberg-Marquardt does not silently clear
        the user's preference for the next population run. }
      FParallelRequested : boolean;
      FMaxWorkers        : integer;   { 0 = decide from the processor count }

      { Spec S11.1e. Whether the in-process THREAD pool above may be used at all.
        Default False, and that default is the measurement, not a preference:
        libroadrunner's failing-integration path is not thread-safe, the lock
        that makes it safe covers the integration itself, and a 25-generation B2
        run measured 121.5 s parallel against 110.3 s serial - a net loss, plus
        90 MB and a 9.7 s pool build. The path is kept and still tested
        (B2ParallelTest sets this) because a thread-safe DLL would make it the
        right answer again overnight. }
      FAllowThreadParallel : boolean;

      { --- Spec S11.1f: the worker PROCESS pool ---------------------------------

        Separate processes share none of libroadrunner's global state, so neither
        fault of S11.1e applies and no locks are needed. That is what turns 1.0x
        into 7.1-7.8x.

        The project file is written by the CALLER, not here: a worker rebuilds
        the whole objective from an .omex, and uFitProject already uses this unit,
        so this unit cannot use uFitProject back. Empty means "no pool this run",
        which is every caller that has not opted in. }
      FWorkerProgram     : string;
      FWorkerProjectFile : string;
      FWorkerProcesses   : integer;   { 0 = DefaultWorkerProcesses }
      FWorkerPoolMinSeconds : double;

      FProcessPool       : TWorkerPool;
      FProcessPoolMs     : Int64;
      FProcessesUsed     : integer;

      { Why the pool was or was not used, in the user's terms. Surfaced by the UI
        rather than logged: "this fit ran on 16 worker processes" and "this fit
        was too short to be worth starting them" are both things the person
        waiting deserves to be told. }
      FProcessPoolNote   : string;

      { Instances the LAST run used. Separate from FWorkerCount, which the pool
        teardown at the end of runFit resets to zero. }
      FWorkersUsed       : integer;

      { Spec S11.2a. The population methods' tuning values, carried here so they
        can come from the project file rather than from constants in the adapter.
        The seed in particular decides the entire search path, so a fit is not
        reproducible without recording it. }
      FSeed             : integer;
      FStallGenerations : integer;
      FPopulationSize   : integer;

      { Spec S11.2b. Numerical settings a project can pin.

        The tolerances are 0 for "leave the simulator's own alone", which is what
        a time-course fit always did - tightenIntegratorTolerances is reached only
        from the ssmIntegrate sweep, so most fits silently inherited an undeclared
        DLL default. Setting them here makes that explicit and recordable. }
      FRelativeTolerance : double;
      FAbsoluteTolerance : double;
      FDerivativeStep    : double;

      { Milliseconds spent creating the last pool - a fixed per-run cost. }
      FPoolBuildMs       : Int64;

      { The selection list prepareCombinedSelection built, kept so every worker
        can be given the identical one: the per-set column indices are positions
        in this list and are shared across workers, so a worker whose list is
        ordered differently would read the wrong species entirely. }
      FSelection   : TStringList;

      { The dose-response counterpart of FFitColumns: the model symbol to read
        after each steady-state solve, per dataset column, '' when unmapped.
        A sweep reads symbols by name instead of by result-matrix column, so
        the time-course selection list is never touched on this path. }
      FSweepSymbols  : TArray<string>;

      { Index into FParameters of each parameter being fitted, in the order the
        optimizer sees them. Parameters not ticked are held at their guess. }
      FFittedIndices : TArray<integer>;

      { The space each fitted parameter is searched in - linear or log10 (spec
        S14). Same order and length as FFittedIndices.

        This is the ONLY place the two spaces meet. The optimizer works entirely
        in search space and knows nothing about the transform; every value
        crossing between it and the model passes through here:
          - guess and bounds are converted on the way in (runFit),
          - trial vectors are converted back in applyTrialParameters,
          - fitted values and standard errors are converted back on the way out.
        A parameter whose scale is linear converts by the identity, so an
        all-linear fit runs exactly as it did before this existed. }
      FScaleMap : TScaleMap;

      FCancelRequested : boolean;
      FOnProgress      : TFitProgressEvent;
      FFailedEvaluations : integer;

      { The residual adapter of spec S4, Design B. One call = one evaluation of
        the whole dataset, whatever the optimizer and whichever kind of data. }
      function  residualsFor (const parameters : TArray<double>;
                              var residuals : TArray<double>) : double;

      { The simulation half of that, without the residual arithmetic. }
      function  simulateInto (const parameters : TArray<double>;
                              var perSet : TArray<TArray<TArray<double>>>) : boolean;

      { Model values indexed [set][column][point] - the same shape TModelCurve.Y
        uses per set - with an empty row for a column the fit ignores. False
        means the model could not be simulated at this trial vector, which is an
        ordinary event in a search, not an error.

        These two are where a simulation actually happens. Splitting them out
        from residual formation is what allows the objective to visit several
        sets before differencing anything.

        Spec S13 step 3: the time-course version fills EVERY active time-course
        set from ONE integration over FCourseGrid, because they all share a
        condition. It writes only those sets' slots and leaves the dose-response
        ones alone, which is why it takes the whole array rather than one slot. }
      function  modelValuesTimeCourseGrouped (model : TModelManager;
                                              var values : TArray<TArray<TArray<double>>>) : boolean;
      function  modelValuesSteadyState (model : TModelManager; ds : TFitDataSet;
                                        const sweepSymbols : TArray<string>;
                                        out values : TArray<TArray<double>>) : boolean;

      { Builds FMeasurements/FSetOffset/FSetLength from the active sets. Once
        per run, never per evaluation. }
      procedure buildMeasurementPlan;

      { Spec S13 step 3. Builds FCourseGrid and FSetGridRow: the union of every
        active time-course set's observation times, and where each set's points
        sit in it. Once per run, never per evaluation. }
      procedure buildConditionGrid;

      { Everything runFit must set up before the objective can be evaluated,
        ending with the initial guess and the bounds in search space. Shared with
        prepareObjective so there is one copy of the sequence. }
      function  prepareRun (out guess, lower, upper : TArray<double>;
                            out errMsg : string) : boolean;

      { Spec S11.1b. Builds the pool - serially, on the calling thread, which is
        the condition ParallelProbe established for concurrent simulation being
        safe. Worker 0 borrows FModel; the rest load the same SBML and are given
        the same selection list and the same fixed-parameter values, so any of
        them answers a trial vector identically. False with errMsg set if a copy
        will not load, and the run then falls back to one worker rather than
        failing - a slow fit beats no fit. }
      function  buildWorkerPool (count : integer; out errMsg : string) : boolean;
      procedure freeWorkerPool;

      { Spec S11.1f. The worker-PROCESS pool: where the program lives, how many
        to start, starting them, and tearing them down. }
      function  workerProgramPath : string;
      function  chosenProcessCount : integer;
      function  buildProcessPool (out errMsg : string) : boolean;
      procedure freeProcessPool;

      { The batch hook the population optimizers call: a whole generation of
        search-space vectors out to the pool, their costs back. False means the
        pool could not do it and the optimizer should evaluate the generation
        itself - see TBatchCostFunction. }
      function  evaluateGenerationByProcesses (const xs : TArray<TArray<double>>;
                                               var fs : TArray<double>;
                                               n : integer) : boolean;

      { Whether this run may use worker processes, and - if the caller wants one -
        the estimate of how much serial work the fit is worth, from a single timed
        evaluation. Sets FProcessPoolNote either way. }
      function  processPoolWanted (kind : TOptimizerKind;
                                   const guess : TArray<double>) : boolean;

      { How many instances this machine should run. Capped as well as floored:
        each instance is a full compiled copy of the model, so on a large model
        the memory and the load time both matter, and past the core count extra
        instances only add cost. }
      function  chosenWorkerCount : integer;

      { Take a worker out of the free list, blocking-free: the pool always holds
        at least as many workers as there can be threads in flight, so this never
        waits. Returns worker 0 if the pool is somehow exhausted, which cannot
        happen but must not deadlock if it did. }
      function  leaseWorker : TSimWorker;
      procedure releaseWorker (worker : TSimWorker);

      { Writes FLastError under the pool lock, for the paths that can run on a
        worker thread. Two threads assigning the same string field race on its
        reference count, which corrupts rather than merely confuses. }
      procedure setLastError (const msg : string);

      { Fills FActiveSets from the enabled, non-empty datasets. }
      procedure collectActiveSets;

      { One time-course selection list covering every mapped symbol across every
        active time-course set, plus each set's column mapping into it. Set on
        the model once per run rather than per set per evaluation. }
      function  prepareCombinedSelection : boolean;

      { Differences observed against model for every measurement in the plan.
        Returns the weighted sum of squares. }
      function  fillResiduals (const modelValues : TArray<TArray<TArray<double>>>;
                               var residuals : TArray<double>) : double;

      procedure optimizerProgress (iteration : integer; currentValue : double;
                                   const parameters : TArray<double>;
                                   var cancel : boolean);

      function  createOptimizer (kind : TOptimizerKind;
                                 residualCount, parameterCount : integer) : TOptimizerBase;

      { Writes the vector the optimizer is holding back into the model. }
      procedure applyTrialParameters (model : TModelManager;
                                      const parameters : TArray<double>);

      { Sets RoadRunner's time-course selection list to time plus each distinct
        mapped symbol, and reports where each dataset column landed in it.
        columnToResult[i] is the result-matrix column for dataset column i, or
        -1 when that column is unmapped. }
      function prepareSelectionList (ds : TFitDataSet;
                                     out columnToResult : TArray<integer>) : boolean;

      { M6, the dose-response counterpart of prepareSelectionList. Checks the
        swept variable really is a boundary species of the loaded model (spec
        Q3) and that every mapped column names a symbol the model can report,
        then hands back that symbol per column ('' when unmapped).

        The symbol check matters more here than on the time-course path:
        setTimeCourseSelectionListEx rejects an unknown symbol outright,
        whereas getValue would quietly answer 0 for one. }
      function prepareSweep (ds : TFitDataSet;
                             out columnSymbols : TArray<string>) : boolean;

      { Solves for steady state at each dose in turn and reads the mapped
        symbols back. Returns a curve laid out like any other (X = the doses),
        or nil with LastError set if a solve fails.

        The swept species is put back to the value it held on entry: a fit
        leaves the model at its solution, and leaving it at the last dose of
        the sweep as well would silently change what every later simulation
        means. }
      function sweepOverDoses (model : TModelManager;
                               ds : TFitDataSet; const doses : TArray<double>;
                               const columnSymbols : TArray<string>) : TModelCurve;

      { Brings the model to steady state at whatever dose is currently set,
        by the dataset's chosen method. Raises if it cannot. }
      procedure reachSteadyState (model : TModelManager;
                                  const options : TSteadyStateOptions;
                                  const stepGrid : TArray<double>);

      { Tightens the integrator before an ssmIntegrate sweep. Best effort: an
        older DLL that does not know the parameter names simply keeps its
        defaults, which costs accuracy but not correctness. }
      procedure tightenIntegratorTolerances (model : TModelManager);

      { The two halves of buildPreviewCurve / observationCurve, chosen by kind.
        Each assumes readyToSimulate has passed and the parameter values are
        already in the model. }
      function timeCoursePreview  (ds : TFitDataSet) : TModelCurve;
      function dosePreview        (ds : TFitDataSet) : TModelCurve;
      function timeCourseAtPoints (ds : TFitDataSet) : TModelCurve;
      function doseAtPoints       (ds : TFitDataSet) : TModelCurve;

      { Common guard for every simulate entry point. }
      function readyToSimulate (ds : TFitDataSet) : boolean;

      { Body of evaluateAtObservations. applyParameters is False when the model
        is already holding the values to evaluate at - after a fit, where
        re-applying the working values would silently re-evaluate at the
        initial guesses instead of at the solution. }
      function observationCurve (ds : TFitDataSet; applyParameters : boolean) : TModelCurve;

      { The single simulation path. Runs the model over an explicit ascending
        time grid and returns the raw result matrix (caller frees).

        Everything - preview included - goes through simulateTimes when the DLL
        offers it, because calling simulateEx even once on the same instance
        afterwards fails permanently; see the header of uSimulateTimes. The
        simulateEx fallback is only reachable when simulateTimes is absent
        entirely, so the two never meet on one instance. }
      function simulateOverGrid (model : TModelManager;
                                 const grid : TArray<double>) : T2DMatrix;
    public
      constructor Create (model : TModelManager; dataSets : TFitDataSetList;
                          parameters : TFitParameterList);
      destructor  Destroy; override;

      { Writes every parameter's initial guess into the model, so what is
        simulated is what the user sees in the parameter grid. }
      procedure applyInitialGuesses;

      { The same against an arbitrary instance, for the worker pool. }
      procedure applyInitialGuessesTo (model : TModelManager);

      { What the preview should be drawn from: a parameter's fitted value once
        a run has produced one, otherwise its initial guess. This is why the
        plot switches to the fitted curve after a fit without the guesses being
        rewritten behind the user's back. Editing anything in the parameter
        table clears the results (TFitParameterList.clearResults) and the
        preview falls back to the guesses. }
      procedure applyWorkingValues;

      { FR-19. Puts the model back to the values it was loaded with. }
      procedure restoreOriginalValues;

      { M3 / FR-16. A dense curve over the dataset's independent range, for
        overlaying on the observed points - an integration for a time course,
        a dose sweep for a dose-response set. Caller owns the returned object;
        nil is returned on failure with LastError set. }
      function buildPreviewCurve (ds : TFitDataSet) : TModelCurve;

      { The model evaluated at exactly the dataset's observation points - the
        input to the residual vector. A time course uses roadrunner's
        simulateTimes, so an unevenly sampled dataset needs no interpolation
        and its residuals carry no interpolation bias; a dose-response set
        solves for steady state at each dose. Caller owns the result; nil on
        failure. }
      function evaluateAtObservations (ds : TFitDataSet) : TModelCurve;

      { M4 / FR-11..FR-15. Runs one fit to completion and returns the result.
        Synchronous and blocking - call it on a worker thread (uFitRunner) so
        the UI stays responsive (NFR-5). Never raises; a failure comes back as
        a result with Succeeded = False.

        Caller owns the returned object. Never nil. }
      function runFit (kind : TOptimizerKind;
                       maxIterations : integer; tolerance : double) : TFitResult;

      { Spec S11.1c. The same run, optionally followed by a Levenberg-Marquardt
        polish started from wherever the first stage finished.

        Why it is worth having: a global search gets into the right basin but
        crawls once it is there, and it produces no standard errors at all. A
        short least-squares run from its solution does both jobs - refines the
        answer and yields the covariance the swarm cannot.

        When Levenberg-Marquardt is not admissible - fewer observations than
        parameters, which is BioPreDyn B2 as published - the first stage's result
        is returned with PolishSkippedReason explaining why, in full. The run is
        NOT refused: the global fit is perfectly valid on its own, and the user
        asked for it. }
      { Spec S11.2. Profile likelihood for one parameter.

        Pins the parameter at a series of values either side of its fitted value
        and re-fits everything else at each one, recording how much worse the
        objective gets. The curve that comes back says whether the data actually
        constrains the parameter - which a standard error, being symmetric by
        construction and computed from curvature at a single point, cannot.

        `kind` is the optimizer for the INNER fits. Levenberg-Marquardt is the
        right choice where it is admissible: each step warm-starts from the last,
        so it is a short local refinement, and a profile is 2 x StepsEachSide of
        them. Where it is not admissible the caller must pass something else and
        accept the cost.

        Requires a completed fit for the parameter's centre value, which is what
        `fitResult` supplies. Caller owns the returned profile; nil with LastError
        set if the parameter is not being fitted or has no finite bounds. }
      function profileParameter (const id : string;
                                 fitResult : TFitResult;
                                 kind : TOptimizerKind;
                                 maxIterations : integer; tolerance : double;
                                 const options : TProfileOptions) : TParameterProfile;

      function runFitWithPolish (kind : TOptimizerKind;
                                 maxIterations : integer; tolerance : double;
                                 polish : boolean) : TFitResult;

      { FR-13. Safe to call from another thread while runFit is in flight. }
      procedure cancelFit;

      { True when everything a run needs is in place; errMsg says what is
        missing otherwise. Covers every enabled dataset, not one of them.

        Takes the optimizer because readiness depends on it: only a
        least-squares method requires at least as many observations as
        parameters (see the body). }
      function readyToFit (kind : TOptimizerKind; out errMsg : string) : boolean;

      { Copies the fitted values into the parameter table's FittedValue /
        StdError, leaving the user's guesses and bounds alone. }
      procedure applyResultToParameters (fitResult : TFitResult);

      { Adopts the fitted values as the new starting guesses, so a second run
        continues from where the first stopped. }
      procedure adoptFittedAsGuesses (fitResult : TFitResult);

      { Spec S13 step 3. Integrations performed so far, and a way to zero it.
        The point of counting is that "one simulation per condition instead of
        one per dataset" is otherwise invisible - the SSR is meant to be the
        same, so only the cost shows the difference. Reset, evaluate, read.

        The two below exist for that measurement and for nothing else. They are
        the only supported way to run the objective from outside a fit:
        prepareObjective does everything runFit does up to the point the
        optimizer would start, and evaluateObjective then costs exactly one
        evaluation. False from prepareObjective means readyToFit refused, with
        the reason in errMsg. }
      function  prepareObjective (out errMsg : string) : boolean;
      function  evaluateObjective : double;

      { Spec S11.1e. The objective at an arbitrary trial vector, in SEARCH space.
        For a worker process, whose entire job is vector in, cost out. }
      function  evaluateObjectiveAt (const parameters : TArray<double>) : double;

      { Spec S11.1f. The ids of the fitted parameters, in the ORDER the trial
        vector uses - i.e. FFittedIndices order.

        This exists because that order is not a property of the problem, it is a
        property of whatever order the parameter list happens to be in, which
        comes from the model. A worker process rebuilding the same project from a
        file can end up with the list permuted, and then entry 3 of a vector means
        a different parameter on each side. Both sides had the same 144 parameters
        and the same 110 residuals and still disagreed completely, which is why
        the handshake compares ids rather than counts. }
      function  fittedParameterIds : TArray<string>;

      { Spec S11.1f. The SCALE of each fitted parameter, in the same order.

        Sent to a worker rather than left to it, because the automatic rule
        (log10 once Upper/Lower >= spanRatio) is decided by a floating-point
        quotient that lands exactly ON the threshold for the common
        "nominal/10 .. nominal*10" bounds - so rounding decides it, and two sides
        deriving it independently can disagree per parameter. When they do, a
        trial vector means a different thing on each side and every cost comes
        back unusable. }
      function  fittedParameterScales : TArray<integer>;

      { The initial guess in SEARCH space, as prepareObjective left it. This is
        the vector a worker should be benchmarked against - a realistic one. A
        vector of arbitrary constants is not: on B2, all-ones in search space
        means every parameter at ten times nominal, which is stiff enough to take
        111 ms against a typical 22 ms. }
      property PreparedGuess : TArray<double> read FPreparedGuess;

      { Spec S11.2c. The measurement plan as flat arrays, in the plan's order -
        the contract every residual already follows. Valid after a run or after
        prepareObjective; empty before either. }
      function  measurementCount : integer;
      function  measurementObserved : TArray<double>;
      function  measurementWeights : TArray<double>;

      { Which observable each measurement belongs to - one group per
        (dataset, column) pair that appears in the plan, numbered from 0. The
        bootstrap resamples within a group rather than across them; see
        TResidualPool for what happens when it does not. `count` is one past the
        largest id, which is what buildResidualPool wants. }
      function  measurementStrata (out count : integer) : TArray<integer>;

      { Spec S11.2c. The model evaluated at the values `fitResult` settled on,
        read out at every point of the measurement plan. This is the curve a
        bootstrap resamples around.

        Evaluated at the FITTED values, not the initial guesses, which is why it
        needs the result rather than reading the parameter table: after a fit the
        table still holds the user's guesses, on purpose (the plot switches to
        the fitted curve without rewriting them). False with errMsg set if the
        model cannot be simulated there at all. }
      function  modelValuesAtMeasurements (fitResult : TFitResult;
                                           out predicted : TArray<double>;
                                           out errMsg : string) : boolean;

      { Spec S11.2c. Bootstrap confidence intervals.

        Manufactures `options.Replicates` synthetic datasets by resampling the
        fit's residuals, re-fits each one, and returns the spread of the answers.
        See uBootstrap for what "resampling the residuals" means here and what it
        assumes.

        The cost is the honest headline: this is Replicates complete fits. A
        468-second fit at the default 200 replicates is about 26 hours, and the
        caller is expected to have said so before getting here.

        Every replicate starts from the point estimate rather than from the
        user's original guess. That is what makes it affordable - each replicate
        is then a short refinement rather than a fresh search - and it is the
        standard arrangement, but it does mean the replicates stay in the basin
        the original fit found. A bootstrap cannot discover a better optimum
        somewhere else, and does not claim to.

        Caller owns the result; nil with LastError set if a bootstrap cannot be
        started at all. Never raises. }
      function  runBootstrap (fitResult : TFitResult;
                              kind : TOptimizerKind;
                              maxIterations : integer; tolerance : double;
                              const options : TBootstrapOptions;
                              onReplicate : TBootstrapReplicateEvent) : TBootstrapResult;

      { True while the optimizer is running and worker threads may be using the
        model. The UI can ask, rather than inferring it from its own state. }
      property IsFitting : boolean read FFitInProgress;

      property SimulationCount : Int64 read FSimulationCount;
      procedure resetSimulationCount;

      { Spec S11.1b. Whether a population method may evaluate its generation
        across threads, and how many model instances to allow (0 = one per
        logical processor).

        Results do not depend on this. PSO and DE keep every random draw and
        every population update on the calling thread and parallelise only the
        objective calls, so a run with a given seed produces the same answer
        either way - B2ParallelTest asserts exactly that. It buys wall clock and
        nothing else, which is why it is safe to leave on. }
      { Spec S11.2a. Population-method tuning. Defaults match the adapter's own,
        so leaving them alone changes nothing; they exist so a project can pin
        what it was fitted with. }
      { Spec S11.2b. 0 leaves the simulator's own tolerance in place. }
      property RelativeTolerance : double read FRelativeTolerance
                                          write FRelativeTolerance;
      property AbsoluteTolerance : double read FAbsoluteTolerance
                                          write FAbsoluteTolerance;

      { Levenberg-Marquardt's finite-difference step. }
      property DerivativeStep    : double read FDerivativeStep write FDerivativeStep;

      { Reads back what the simulator is ACTUALLY using, so a project can record
        the value in force rather than an assumption. False when the DLL does not
        recognise the names, which an older build may not. }
      function readIntegratorTolerances (out rel, abs : double) : boolean;

      { Applies RelativeTolerance / AbsoluteTolerance to an instance, skipping
        either that is 0. Called for every worker so a parallel run is not fitted
        under different tolerances from a serial one. }
      procedure applyIntegratorTolerances (model : TModelManager);

      property Seed             : integer read FSeed write FSeed;
      property StallGenerations : integer read FStallGenerations
                                          write FStallGenerations;
      property PopulationSize   : integer read FPopulationSize write FPopulationSize;

      { "The user wants this fit to use more than one core." How that is
        DELIVERED is this unit's decision, not the caller's: worker processes when
        they are available and the fit is long enough to pay for them, and
        otherwise nothing at all - because the in-process thread path costs 9.7 s
        and a tenth of the run for no gain (S11.1e). }
      property Parallel   : boolean read FParallelRequested write FParallelRequested;
      property MaxWorkers : integer read FMaxWorkers write FMaxWorkers;

      { Spec S11.1e. Opt back in to the in-process thread pool. Off by default;
        see FAllowThreadParallel. }
      property AllowThreadParallel : boolean read FAllowThreadParallel
                                             write FAllowThreadParallel;

      { --- Spec S11.1f: worker processes ---------------------------------------

        The .omex the workers load. Written by the CALLER - uFitProject uses this
        unit, so this unit cannot use it back - and set here for the duration of
        one run. Empty (the default) means no process pool, which is what every
        existing caller gets.

        It must describe the fit that is about to run. A BOOTSTRAP replicate is
        the case to watch: it swaps in resampled observations that live only in
        memory, so a worker loading the file would compute costs against the real
        data and every check in the handshake would pass. runFit refuses the pool
        whenever a replicate is in flight. }
      property WorkerProjectFile : string read FWorkerProjectFile
                                          write FWorkerProjectFile;

      { The worker program. Defaults to MFitWorker.exe beside the application,
        which is where the build puts it. }
      property WorkerProgram : string read workerProgramPath write FWorkerProgram;

      { How many worker processes to start. 0 = DefaultWorkerProcesses (16),
        further capped by the logical processor count. }
      property WorkerProcesses : integer read FWorkerProcesses
                                         write FWorkerProcesses;

      { Estimated serial seconds below which the pool is not worth starting.
        See DefaultWorkerPoolMinSeconds. }
      property WorkerPoolMinSeconds : double read FWorkerPoolMinSeconds
                                             write FWorkerPoolMinSeconds;

      { Worker processes the last run actually used - 0 when it ran in-process -
        what starting them cost, and why. Readable after the run, when the pool
        itself is gone. }
      property ProcessesUsed   : integer read FProcessesUsed;
      property ProcessPoolMs   : Int64   read FProcessPoolMs;
      property ProcessPoolNote : string  read FProcessPoolNote;

      { Instances actually built for the last run - fewer than asked for if a
        copy would not load, and 1 for any run that was not parallel. Readable
        after the run, when the pool itself has already been torn down. }
      property WorkerCount : integer read FWorkersUsed;

      { What building that pool cost, in milliseconds. Zero for a serial run,
        which builds nothing. }
      property PoolBuildMs : Int64 read FPoolBuildMs;

      property LastError     : string  read FLastError;
      property PreviewPoints : integer read FPreviewPoints write FPreviewPoints;
      property PreviewDosePoints : integer read FPreviewDosePoints
                                           write FPreviewDosePoints;
      property OnProgress    : TFitProgressEvent read FOnProgress write FOnProgress;
  end;

function optimizerKindToString (kind : TOptimizerKind) : string;

implementation

// ---------------------------------------------------------------------------
// TModelCurve
// ---------------------------------------------------------------------------

constructor TModelCurve.Create (pointCount, seriesCount : integer);
begin
  inherited Create;
  SetLength (FX, pointCount);
  SetLength (FY, seriesCount);
end;


function TModelCurve.getPointCount : integer;
begin
  result := Length (FX);
end;


function TModelCurve.getSeriesCount : integer;
begin
  result := Length (FY);
end;


function TModelCurve.hasSeries (columnIndex : integer) : boolean;
begin
  result := (columnIndex >= 0) and (columnIndex < Length (FY)) and
            (Length (FY[columnIndex]) > 0);
end;

// ---------------------------------------------------------------------------
// TFittingEngine
// ---------------------------------------------------------------------------

constructor TFittingEngine.Create (model : TModelManager; dataSets : TFitDataSetList;
                                   parameters : TFitParameterList);
begin
  inherited Create;
  FModel         := model;
  FDataSets      := dataSets;
  FParameters    := parameters;
  FPreviewPoints := 200;
  FPreviewDosePoints := 50;

  { Created once and for the object's lifetime, not per run: setLastError may be
    called from a failure path before any pool exists. }
  FPoolLock    := TCriticalSection.Create;
  FParallel    := false;
  FWorkerCount := 0;

  { ON by default. A population method is the whole reason the global optimizers
    exist, and evaluating a generation one member at a time wastes most of the
    machine. It is safe to default because the answer does not change - the
    worker processes return costs bit-identical to the serial ones, which is the
    assertion WorkerPoolTest and WorkerPoolFitTest both exist to hold. Anyone who
    needs the single-process path (debugging, or a machine under load) can turn
    it off. }
  FParallelRequested := true;
  FMaxWorkers        := 0;    { one instance per logical processor }

  { Spec S11.1e. The in-process thread pool is a measured net loss until
    libroadrunner's integrator failure path is thread-safe, so it is off unless a
    caller deliberately asks for it. }
  FAllowThreadParallel := false;

  { Spec S11.1f. No pool until a caller writes a project file for the workers to
    load; sixteen of them when it does. }
  FWorkerProgram        := '';
  FWorkerProjectFile    := '';
  FWorkerProcesses      := 0;    { 0 = DefaultWorkerProcesses }
  FWorkerPoolMinSeconds := DefaultWorkerPoolMinSeconds;
  FProcessPool          := nil;
  FProcessPoolMs        := 0;
  FProcessesUsed        := 0;
  FProcessPoolNote      := '';

  { Same values TGlobalOptimizerAdapter would have used on its own, so an engine
    nobody configures behaves exactly as before. }
  FSeed             := 1;
  FStallGenerations := 60;
  FPopulationSize   := 0;

  { 0 = whatever the simulator already uses, which is exactly what happened
    before these existed, so an engine nobody configures behaves as it did. }
  FRelativeTolerance := 0;
  FAbsoluteTolerance := 0;
  FDerivativeStep    := 1E-4;
end;


destructor TFittingEngine.Destroy;
begin
  { The pool owns every model except worker 0's, which belongs to the caller. }
  freeWorkerPool;

  { And the worker processes, which are children of this one: freeing the pool is
    what closes their pipes and lets them exit. An engine destroyed mid-run would
    otherwise leave sixteen orphans holding a compiled model each. }
  freeProcessPool;

  FSelection.Free;
  FPoolLock.Free;
  inherited;
end;


procedure TFittingEngine.applyInitialGuesses;
begin
  applyInitialGuessesTo (FModel);
end;


{ The same, against any instance - a pool copy needs the user's fixed-parameter
  values just as much as the primary does, or a parameter nobody is fitting would
  sit at the model default on the copies and at the user's number on the primary,
  and the objective would then depend on which worker happened to answer. }
procedure TFittingEngine.applyInitialGuessesTo (model : TModelManager);
var
  i     : integer;
  index : integer;
begin
  if (model = nil) or not model.ModelLoaded then
     exit;

  for i := 0 to FParameters.Count - 1 do
      begin
      index := model.indexOfParameter (FParameters[i].Id);
      if index >= 0 then
         model.setParameterValue (index, FParameters[i].InitialGuess);
      end;
end;


procedure TFittingEngine.applyWorkingValues;
var
  i     : integer;
  index : integer;
  value : double;
begin
  if not FModel.ModelLoaded then
     exit;

  for i := 0 to FParameters.Count - 1 do
      begin
      index := FModel.indexOfParameter (FParameters[i].Id);
      if index < 0 then
         continue;

      if FParameters[i].HasResult then
         value := FParameters[i].FittedValue
      else
         value := FParameters[i].InitialGuess;
      FModel.setParameterValue (index, value);
      end;
end;


procedure TFittingEngine.restoreOriginalValues;
var
  i     : integer;
  index : integer;
begin
  if not FModel.ModelLoaded then
     exit;

  for i := 0 to FParameters.Count - 1 do
      begin
      index := FModel.indexOfParameter (FParameters[i].Id);
      if index >= 0 then
         FModel.setParameterValue (index, FParameters[i].OriginalValue);
      end;
end;


function TFittingEngine.readyToSimulate (ds : TFitDataSet) : boolean;
begin
  result := false;
  FLastError := '';

  { Spec S11.1b. Nothing may drive the engine's own RoadRunner instance while a
    parallel fit is in flight: worker 0 IS that instance, and a preview running
    on the UI thread at the same time as an objective evaluation on a pool thread
    is two threads in one integrator - silently wrong numbers at best, a dead
    process at worst.

    Guarded here rather than by disabling controls, because every simulate entry
    point funnels through this one function whereas the UI has many paths to it -
    the dataset list, the plot-view combo, the all-datasets toggle - and missing
    any one of them reopens the hole. The plot simply draws its observed points
    without a model curve until the fit finishes. }
  if FFitInProgress then
     begin
     FLastError := 'a fit is running; the preview resumes when it finishes.';
     exit;
     end;

  if not FModel.ModelLoaded then
     begin
     FLastError := 'No model is loaded.';
     exit;
     end;

  if (ds = nil) or ds.isEmpty then
     begin
     FLastError := 'No data has been imported.';
     exit;
     end;

  if ds.mappedColumnCount = 0 then
     begin
     FLastError := 'No data column has been mapped to a model symbol yet.';
     exit;
     end;

  { A dose-response set with no swept species has nothing to plot against, and
    saying so here means the preview and the fit gate give the same reason. }
  if (ds.Kind = dsSteadyState) and (Trim (ds.SweptSymbol) = '') then
     begin
     FLastError := 'Choose which boundary species the dose-response data sweeps.';
     exit;
     end;

  result := true;
end;


function TFittingEngine.prepareSelectionList (ds : TFitDataSet;
                                              out columnToResult : TArray<integer>) : boolean;
var
  selection : TStringList;
  i, index  : integer;
  symbol    : string;
begin
  result := false;
  SetLength (columnToResult, ds.ColumnCount);

  selection := TStringList.Create;
  try
    { Column 0 of the result is always the independent variable. }
    selection.Add ('time');

    for i := 0 to ds.ColumnCount - 1 do
        begin
        symbol := Trim (ds.Columns[i].Symbol);
        if symbol = '' then
           begin
           columnToResult[i] := -1;
           continue;
           end;

        { Two data columns may name the same symbol - replicate measurements,
          say - so the selection list must stay distinct while both columns
          still resolve to the one result column. }
        index := selection.IndexOf (symbol);
        if index < 0 then
           index := selection.Add (symbol);
        columnToResult[i] := index;
        end;

    try
      FModel.RoadRunner.setTimeCourseSelectionListEx (selection);
    except
      on E: Exception do
         begin
         FLastError := 'The model does not recognise one of the mapped symbols: ' + E.Message;
         exit;
         end;
    end;

    result := true;
  finally
    selection.Free;
  end;
end;


// ---------------------------------------------------------------------------
// M6 - the dose-response sweep
// ---------------------------------------------------------------------------

function TFittingEngine.prepareSweep (ds : TFitDataSet;
                                      out columnSymbols : TArray<string>) : boolean;
var
  swept  : string;
  symbol : string;
  c      : integer;
begin
  result := false;
  SetLength (columnSymbols, ds.ColumnCount);

  swept := Trim (ds.SweptSymbol);
  if swept = '' then
     begin
     FLastError := 'Choose which boundary species the dose-response data sweeps.';
     exit;
     end;

  { v1 sweeps boundary species only (spec Q3). This also catches a dataset
    carried over from a model that has since been replaced. }
  if not FModel.isBoundarySpecies (swept) then
     begin
     FLastError := Format ('"%s" is not a boundary species of the loaded model. ' +
                           'A dose-response sweep can only vary a boundary species.',
                           [swept]);
     exit;
     end;

  { readyToSimulate does not run the dataset's full validate, so the preview
    path would otherwise reach sweepOverDoses with an unusable grid. }
  if not ds.SteadyState.validate (FLastError) then
     exit;

  for c := 0 to ds.ColumnCount - 1 do
      begin
      symbol := Trim (ds.Columns[c].Symbol);
      columnSymbols[c] := '';
      if symbol = '' then
         continue;

      if not FModel.knowsSymbol (symbol) then
         begin
         FLastError := Format ('The model does not recognise the symbol "%s" mapped ' +
                               'to data column "%s".', [symbol, ds.Columns[c].Header]);
         exit;
         end;

      columnSymbols[c] := symbol;
      end;

  result := true;
end;


{ Integration to steady state stops when the rates of change go quiet, so its
  accuracy is bounded by the integrator's. At CVODE's defaults the answer lands
  ~6e-7 from the solver's, which is coarse enough to show up in Levenberg-
  Marquardt's finite-difference Jacobian (its relative step is 1e-4). Tightening
  to 1e-10 / 1e-14 closes the gap to ~3e-11 and costs about 0.1 ms per dose.

  The setting sticks to the instance and so also applies to later time-course
  simulations. That is harmless - they simply become more accurate too. }
function TFittingEngine.readIntegratorTolerances (out rel, abs : double) : boolean;
begin
  rel    := 0;
  abs    := 0;
  result := false;
  if not FModel.ModelLoaded then
     exit;

  try
    rel    := FModel.RoadRunner.getIntegratorParameterDouble ('relative_tolerance');
    abs    := FModel.RoadRunner.getIntegratorParameterDouble ('absolute_tolerance');
    result := (rel > 0) and (abs > 0);
  except
    { An older roadrunner may not know the names. Not an error - it simply means
      the tolerances cannot be recorded, and the project stores 0 for "the
      simulator's own". }
    on E: Exception do
       result := false;
  end;
end;


procedure TFittingEngine.applyIntegratorTolerances (model : TModelManager);
begin
  if model = nil then
     exit;

  try
    if FRelativeTolerance > 0 then
       model.RoadRunner.setIntegratorParameterDouble ('relative_tolerance',
                                                      FRelativeTolerance);
    if FAbsoluteTolerance > 0 then
       model.RoadRunner.setIntegratorParameterDouble ('absolute_tolerance',
                                                      FAbsoluteTolerance);
  except
    { Same reasoning as tightenIntegratorTolerances: an older DLL that does not
      know the names keeps its defaults, which costs accuracy but not
      correctness. }
    on E: Exception do ;
  end;
end;


procedure TFittingEngine.tightenIntegratorTolerances (model : TModelManager);
begin
  try
    model.RoadRunner.setIntegratorParameterDouble ('relative_tolerance', 1E-10);
    model.RoadRunner.setIntegratorParameterDouble ('absolute_tolerance', 1E-14);
  except
    { An older roadrunner may not know these names. Integration still works;
      it is just less accurate, so carry on rather than fail the sweep. }
    on E: Exception do ;
  end;
end;


procedure TFittingEngine.reachSteadyState (model : TModelManager;
                                           const options : TSteadyStateOptions;
                                           const stepGrid : TArray<double>);
var
  rates  : TArray<double>;   { uRRTypes.TDoubleArray is an alias for this }
  sumsqr : double;
  steps  : integer;
  i      : integer;
begin
  if options.Method = ssmSolver then
     begin
     { A Newton solve from the model's initial conditions may be nowhere near
       the steady state's basin; one integration first hands it a much better
       starting point. }
     if options.Presimulate then
        simulateOverGrid (model, stepGrid).Free;

     model.solveSteadyState;
     exit;
     end;

  { ssmIntegrate: step forward until the rates of change go quiet. Much faster
    than the solver, whose per-call cost is fixed and large. }
  steps  := 0;
  sumsqr := Infinity;

  while (sumsqr > options.Tolerance) and (steps < options.MaxSteps) do
        begin
        simulateOverGrid (model, stepGrid).Free;

        rates  := model.RoadRunner.getRatesOfChange;
        sumsqr := 0;
        for i := 0 to High (rates) do
            sumsqr := sumsqr + Sqr (rates[i]);

        { A model that has blown up will never settle, and NaN compares false
          against everything - so the loop would run to MaxSteps and report a
          timeout for what is really a divergence. }
        if IsNan (sumsqr) then
           raise Exception.Create ('the rates of change became undefined, so the ' +
                                   'model has no steady state here');

        Inc (steps);
        end;

  if sumsqr > options.Tolerance then
     { Deliberately does not suggest the Newton solver. It would converge on a
       model that oscillates, but onto the unstable point at the centre of the
       oscillation - a state noise makes unrealisable, so no experiment ever
       samples it and there is nothing to fit. Sending the user there would
       trade an honest failure for a plausible wrong answer. }
     raise Exception.CreateFmt (
       'it did not settle within %d integration step(s) of %g time units ' +
       '(sum of squared rates still %g). Either the step is too short for this ' +
       'model, or it oscillates and so has no steady state - data from an ' +
       'oscillating model is a time course, not a dose response.',
       [options.MaxSteps, options.StepEnd, sumsqr]);
end;


function TFittingEngine.sweepOverDoses (model : TModelManager;
                                        ds : TFitDataSet; const doses : TArray<double>;
                                        const columnSymbols : TArray<string>) : TModelCurve;
var
  curve        : TModelCurve;
  swept        : string;
  originalDose : double;
  currentDose  : double;
  options      : TSteadyStateOptions;
  stepGrid     : TArray<double>;
  c, d         : integer;
begin
  result  := nil;
  swept   := Trim (ds.SweptSymbol);
  options := ds.SteadyState;

  { Built once: the same grid serves every dose and every step within it. }
  if (options.Method = ssmIntegrate) or options.Presimulate then
     begin
     SetLength (stepGrid, options.StepPoints);
     for d := 0 to options.StepPoints - 1 do
         stepGrid[d] := options.StepEnd * d / (options.StepPoints - 1);
     end;

  if options.Method = ssmIntegrate then
     tightenIntegratorTolerances (model);

  { readyToSimulate has already established that a model is loaded, and
    getSymbolValue does not raise, so this needs no guard of its own. }
  originalDose := model.getSymbolValue (swept);
  currentDose  := originalDose;

  try
    curve := TModelCurve.Create (Length (doses), ds.ColumnCount);
    try
      for c := 0 to ds.ColumnCount - 1 do
          if columnSymbols[c] <> '' then
             SetLength (curve.FY[c], Length (doses));

      for d := 0 to High (doses) do
          begin
          curve.FX[d] := doses[d];

          { Held outside the loop variable: Delphi leaves a for-loop counter
            undefined once control leaves the loop, and the handler below needs
            to name the dose that failed. }
          currentDose := doses[d];

          { Each dose is an independent experiment, so the solver starts from
            the model's initial conditions rather than from wherever the
            previous dose left the state - otherwise a sweep would depend on
            the order its doses happened to be listed in. reset restores those
            initial conditions, so the dose has to be applied after it. }
          model.RoadRunner.reset;
          model.setSymbolValue (swept, doses[d]);

          reachSteadyState (model, options, stepGrid);

          for c := 0 to ds.ColumnCount - 1 do
              if columnSymbols[c] <> '' then
                 curve.FY[c][d] := model.getSymbolValue (columnSymbols[c]);
          end;

      result := curve;
    except
      on E: Exception do
         begin
         { Naming the dose is the difference between a user knowing which end
           of their range the model cannot hold a steady state at and a bare
           "steady state failed".

           Through setLastError, not a direct write: during a parallel fit this
           runs on a worker thread, and two threads assigning the same string
           field race on its reference count - a corruption, not merely a
           confused message. }
         setLastError (Format ('The model could not be solved at %s = %g: %s',
                               [swept, currentDose, E.Message]));
         curve.Free;
         result := nil;
         end;
    end;
  finally
    try
      model.setSymbolValue (swept, originalDose);
    except
      { Putting the dose back is a courtesy; failing at it must not mask
        whatever the sweep itself reported. }
      on E: Exception do ;
    end;
  end;
end;


function TFittingEngine.simulateOverGrid (model : TModelManager;
                                          const grid : TArray<double>) : T2DMatrix;
begin
  { Every time course the engine runs comes through here, which is what makes
    this the honest place to count them. Previews are counted too; a test that
    cares about the objective's cost resets the counter immediately before the
    evaluations it is measuring.

    Interlocked because a parallel fit calls this from several worker threads at
    once, and Inc on a shared Int64 is not atomic - the count would drift low and
    the very measurement that proves condition grouping works would be wrong. }
  TInterlocked.Increment (FSimulationCount);

  { QUIET WHENEVER MORE THAN ONE INSTANCE IS IN PLAY. This is the fix for the
    silent process death, and the predicate that was here before is what caused
    it.

    getLastError takes no rrHandle: it reads a PROCESS-GLOBAL error buffer inside
    the DLL. The old test was `model <> FModel` - quiet for a pool copy, talkative
    for the engine's own instance. But worker 0 IS the engine's own instance, so
    on every failed trial vector worker 0 read that global buffer from a worker
    thread while the other workers' failures were causing the DLL to rewrite it.
    Copying a char* out of a buffer another thread is rewriting is what produced
    STATUS_HEAP_CORRUPTION (0xC0000374): the process died instantly, with no
    exception, no dialog and no Delphi error code, which is exactly what was
    reported.

    Measured: every parallel worker count from 2 to 20 died this way on the
    144-parameter B2 fit, usually inside the first population evaluation; serial
    ran to 79 generations untouched. Two workers is enough, because two
    simultaneous failures is all it takes.

    The message is no loss. A trial vector that will not integrate is an ordinary
    event in a search, it becomes a large finite cost, and nobody ever reads the
    text. The preview and observation paths run with no pool at all
    (FWorkerCount = 0, since freeWorkerPool zeroes it), so they keep the full
    message - which is where it actually gets shown to the user. }
  { SERIALISED WHILE A POOL EXISTS. This is the second of the two concurrency
    faults and, unlike the first, it costs real speed - see the note on
    TModelManager.beginModelWrites for the first.

    Measured (Tests\RRErrorRaceProbe.dpr, 8 threads, 8 serially-loaded B2
    instances, 150 iterations each):

      simulations that SUCCEED, unserialised     1200 sims, exit 0
      simulations that FAIL,    unserialised     heap corruption, every time
      simulations that FAIL,    serialised       1200 sims, exit 0, twice

    So concurrent integration is safe until a step fails. A failing CVODE step
    reaches shared state inside the DLL - not the error string this application
    reads, because the probe passes quiet and never reads it; the damage is done
    while the DLL RECORDS the failure, before control returns. setLogLevel does
    not prevent it (it does not even silence sundials' own messages, which are
    written directly rather than through roadrunner's logger), and this build
    exposes no error-handler setting to disable.

    A failing trial vector is not an edge case in a global search - it is most of
    the first generation - so this cannot be left to luck. The lock is therefore
    held across the integration itself whenever more than one instance is in
    play, which makes a parallel fit CORRECT but takes away most of its speed-up:
    with condition grouping an evaluation is one integration, and that is now
    serialised.

    That is a deliberate, temporary trade: a slow fit beats one that vanishes
    without a message. Getting the speed back needs either a libroadrunner whose
    integrator failure path is thread-safe, or worker PROCESSES instead of worker
    threads. Both are recorded in the spec. }
  if uSimulateTimes.simulateTimesAvailable then
     begin
     if FWorkerCount > 1 then
        TModelManager.beginModelWrites;
     try
       result := uSimulateTimes.simulateAtTimes (model.RoadRunner, grid,
                                                 (model <> FModel) or (FWorkerCount > 1));
     finally
       if FWorkerCount > 1 then
          TModelManager.endModelWrites;
     end;
     end
  else
     { Reached only on a DLL with no simulateTimes at all, so nothing has been
       poisoned. Correct for the uniform preview grid; evaluateAtObservations
       refuses to come down this path because an uneven grid would need
       interpolation. }
     result := model.RoadRunner.simulateEx (grid[0], grid[High (grid)], Length (grid));
end;


function TFittingEngine.buildPreviewCurve (ds : TFitDataSet) : TModelCurve;
begin
  result := nil;
  if not readyToSimulate (ds) then
     exit;

  applyWorkingValues;

  if ds.Kind = dsSteadyState then
     result := dosePreview (ds)
  else
     result := timeCoursePreview (ds);
end;


{ A dose-response preview walks the observed dose range rather than starting at
  zero the way a time course does: dose grids are often log-spaced and a dose of
  zero is frequently outside what the model can hold a steady state at. }
function TFittingEngine.dosePreview (ds : TFitDataSet) : TModelCurve;
var
  columnSymbols : TArray<string>;
  grid          : TArray<double>;
  first, last   : double;
  points        : integer;
  d             : integer;
begin
  result := nil;

  if not prepareSweep (ds, columnSymbols) then
     exit;

  first := ds.Independent[0];
  last  := ds.Independent[ds.PointCount - 1];

  { Never fewer points than the data has, so the preview cannot look smoother
    than the evidence behind it. }
  points := Max (FPreviewDosePoints, ds.PointCount);

  SetLength (grid, points);
  for d := 0 to points - 1 do
      grid[d] := first + (last - first) * d / (points - 1);

  result := sweepOverDoses (FModel, ds, grid, columnSymbols);
end;


function TFittingEngine.timeCoursePreview (ds : TFitDataSet) : TModelCurve;
var
  columnToResult : TArray<integer>;
  results        : T2DMatrix;
  grid           : TArray<double>;
  timeEnd        : double;
  points         : integer;
  c, r, src      : integer;
begin
  result := nil;

  if not prepareSelectionList (ds, columnToResult) then
     exit;

  timeEnd := ds.Independent[ds.PointCount - 1];
  if timeEnd <= 0 then
     begin
     FLastError := 'The last time point must be greater than zero to simulate.';
     exit;
     end;

  { Integration always starts from the model's initial conditions, so a repeat
    preview must not inherit the state the previous one left behind. }
  FModel.RoadRunner.reset;

  points := Max (FPreviewPoints, ds.PointCount);

  SetLength (grid, points);
  for r := 0 to points - 1 do
      grid[r] := timeEnd * r / (points - 1);

  try
    results := simulateOverGrid (FModel, grid);
  except
    on E: Exception do
       begin
       FLastError := 'The simulation failed: ' + E.Message;
       exit;
       end;
  end;

  try
    result := TModelCurve.Create (results.r, ds.ColumnCount);

    for r := 0 to results.r - 1 do
        result.FX[r] := results[r, 0];

    for c := 0 to ds.ColumnCount - 1 do
        begin
        src := columnToResult[c];
        if (src < 1) or (src >= results.c) then
           continue;   { unmapped, or the model dropped the selection }

        SetLength (result.FY[c], results.r);
        for r := 0 to results.r - 1 do
            result.FY[c][r] := results[r, src];
        end;
  finally
    results.Free;
  end;
end;


function TFittingEngine.evaluateAtObservations (ds : TFitDataSet) : TModelCurve;
begin
  result := observationCurve (ds, true);
end;


function TFittingEngine.observationCurve (ds : TFitDataSet;
                                          applyParameters : boolean) : TModelCurve;
begin
  result := nil;

  if not readyToSimulate (ds) then
     exit;

  if applyParameters then
     applyWorkingValues;

  if ds.Kind = dsSteadyState then
     result := doseAtPoints (ds)
  else
     result := timeCourseAtPoints (ds);
end;


function TFittingEngine.doseAtPoints (ds : TFitDataSet) : TModelCurve;
var
  columnSymbols : TArray<string>;
begin
  result := nil;
  if not prepareSweep (ds, columnSymbols) then
     exit;

  { No interpolation question here - a sweep visits exactly the doses that were
    measured, so the observed and model values line up by construction. }
  result := sweepOverDoses (FModel, ds, ds.independentValues, columnSymbols);
end;


function TFittingEngine.timeCourseAtPoints (ds : TFitDataSet) : TModelCurve;
var
  columnToResult : TArray<integer>;
  results        : T2DMatrix;
  grid           : TArray<double>;
  skip           : integer;
  c, r, src      : integer;
begin
  result := nil;

  if not uSimulateTimes.simulateTimesAvailable then
     begin
     FLastError := 'This build of roadrunner_c_api does not export simulateTimes, ' +
                   'which is needed to evaluate the model at the observation times.';
     exit;
     end;

  if not prepareSelectionList (ds, columnToResult) then
     exit;

  { Integration begins at the first time in the grid, using whatever state the
    model currently holds. When the data does not start at zero, that state is
    the initial conditions and applying them at t = t0 would be wrong, so
    prepend a zero and discard the row it produces. }
  if ds.Independent[0] > 0 then
     skip := 1
  else
     skip := 0;

  SetLength (grid, ds.PointCount + skip);
  if skip = 1 then
     grid[0] := 0.0;
  for r := 0 to ds.PointCount - 1 do
      grid[r + skip] := ds.Independent[r];

  FModel.RoadRunner.reset;

  try
    results := simulateOverGrid (FModel, grid);
  except
    on E: Exception do
       begin
       FLastError := 'The simulation failed: ' + E.Message;
       exit;
       end;
  end;

  try
    if results.r < ds.PointCount + skip then
       begin
       FLastError := Format ('The simulator returned %d rows for %d requested time points.',
                             [results.r, ds.PointCount + skip]);
       exit;
       end;

    result := TModelCurve.Create (ds.PointCount, ds.ColumnCount);

    for r := 0 to ds.PointCount - 1 do
        result.FX[r] := results[r + skip, 0];

    for c := 0 to ds.ColumnCount - 1 do
        begin
        src := columnToResult[c];
        if (src < 1) or (src >= results.c) then
           continue;

        SetLength (result.FY[c], ds.PointCount);
        for r := 0 to ds.PointCount - 1 do
            result.FY[c][r] := results[r + skip, src];
        end;
  finally
    results.Free;
  end;
end;

// ---------------------------------------------------------------------------
// M4 - the residual adapter and the fit run
// ---------------------------------------------------------------------------

function optimizerKindToString (kind : TOptimizerKind) : string;
begin
  case kind of
    okNelderMead            : result := 'Nelder-Mead';
    okParticleSwarm         : result := 'Particle Swarm';
    okDifferentialEvolution : result := 'Differential Evolution (jDE)';
  else
    result := 'Levenberg-Marquardt';
  end;
end;


procedure TFittingEngine.cancelFit;
begin
  FCancelRequested := true;
  if FOptimizer <> nil then
     FOptimizer.stopOptimizer;
end;


{ Spec S13 step 2. Checks the whole problem rather than one dataset: every
  enabled set has to be usable, and the observation count that must cover the
  parameters is the total across all of them. }
function TFittingEngine.readyToFit (kind : TOptimizerKind;
                                    out errMsg : string) : boolean;
var
  symbols   : TArray<string>;
  i, total  : integer;
  ds        : TFitDataSet;
  active    : TArray<TFitDataSet>;
  unbounded : string;
begin
  result := false;
  errMsg := '';

  if not FModel.ModelLoaded then
     begin
     errMsg := 'Load a model before fitting.';
     exit;
     end;

  { Into a local, not FActiveSets - this is a query the UI runs on every edit
    and it must not reach into run state. }
  SetLength (active, 0);
  if FDataSets <> nil then
     for i := 0 to FDataSets.Count - 1 do
         if FDataSets[i].Enabled and not FDataSets[i].isEmpty then
            begin
            SetLength (active, Length (active) + 1);
            active[High (active)] := FDataSets[i];
            end;

  if Length (active) = 0 then
     begin
     errMsg := 'Import some data, and switch on at least one dataset, before fitting.';
     exit;
     end;

  total := 0;
  for i := 0 to High (active) do
      begin
      ds := active[i];

      if not ds.validate (errMsg) then
         begin
         { With several sets loaded, "which one?" is the first thing the user
           needs to know. }
         if Length (active) > 1 then
            errMsg := Format ('%s: %s', [ds.Name, errMsg]);
         exit;
         end;

      total := total + ds.residualCount;

      { Only the time-course path integrates; a dose-response fit solves for
        steady state at each dose and never asks for simulateTimes at all. }
      if (ds.Kind = dsTimeCourse) and not uSimulateTimes.simulateTimesAvailable then
         begin
         errMsg := 'This build of roadrunner_c_api does not export simulateTimes, ' +
                   'which is needed to evaluate the model at the observation times.';
         exit;
         end;

      if ds.Kind = dsSteadyState then
         begin
         { validate has confirmed a swept symbol was chosen; this confirms the
           loaded model still offers it, and that every mapped symbol is one the
           model can report. }
         if not prepareSweep (ds, symbols) then
            begin
            errMsg := FLastError;
            exit;
            end;
         end;
      end;

  if FParameters.countSelected = 0 then
     begin
     errMsg := 'Tick at least one parameter to fit.';
     exit;
     end;

  { Fewer observations than parameters is fatal only to a least-squares method.
    Levenberg-Marquardt solves the normal equations from the Jacobian, and with
    N < K that system is rank-deficient: the damping term still returns an
    answer, but it is arbitrary along the directions the data says nothing
    about, and the covariance behind the standard errors is meaningless.

    Every other method here minimises a scalar objective and is perfectly
    entitled to run on an under-determined problem. Refusing would block exactly
    the case the global optimizers exist for - BioPreDyn-Bench B2 estimates 116
    parameters against 110 observations, and finding a good objective value in
    that space IS the benchmark. So the check applies to LM alone. }
  if (kind = okLevenbergMarquardt) and (total < FParameters.countSelected) then
     begin
     errMsg := Format ('There are %d usable observation(s) but %d parameter(s) selected. ' +
                       'Levenberg-Marquardt needs at least as many observations as ' +
                       'parameters; a search method such as Nelder-Mead does not.',
                       [total, FParameters.countSelected]);
     exit;
     end;

  { The mirror-image requirement, for the population methods. PSO and DE draw
    their starting population uniformly from inside the bounds, and there is no
    uniform draw from an infinite interval - so where Levenberg-Marquardt needs
    enough data, these need a finite box. A parameter's bounds default to
    +/-Infinity (uFitParameter.NoLowerBound), so this is the common case for a
    user who has ticked a parameter without typing a range, and it is worth
    naming the parameters rather than saying "some bounds are missing".

    The check is done in model units, which is what the user typed. A log-scaled
    parameter needs positive finite bounds to be log-scaled at all
    (TFitParameter.canUseLog10), so finite here means finite in search space. }
  if kind in GlobalOptimizerKinds then
     begin
     unbounded := '';
     for i := 0 to FParameters.Count - 1 do
         if FParameters[i].Fit and
            (IsInfinite (FParameters[i].LowerBound) or
             IsNan (FParameters[i].LowerBound) or
             IsInfinite (FParameters[i].UpperBound) or
             IsNan (FParameters[i].UpperBound)) then
            begin
            if unbounded <> '' then
               unbounded := unbounded + ', ';
            unbounded := unbounded + FParameters[i].Id;
            end;

     if unbounded <> '' then
        begin
        errMsg := Format ('%s searches the whole range you give it, so every fitted ' +
                          'parameter needs both a lower and an upper bound. These have ' +
                          'a bound missing: %s.',
                          [optimizerKindToString (kind), unbounded]);
        exit;
        end;
     end;

  result := true;
end;


{ The parameters arrive in SEARCH space - log10 of the value for a log-scaled
  parameter - and the model only understands model units, so this is where they
  are converted back. Every trial vector and the final solution both come
  through here, so there is one conversion point rather than several. }
procedure TFittingEngine.applyTrialParameters (model : TModelManager;
                                               const parameters : TArray<double>);
var
  i      : integer;
  index  : integer;
  values : TArray<double>;
begin
  { FScaleMap and FFittedIndices are fixed for the whole run and only read here,
    so several workers may pass through this at once. `values` is a local, and
    every write below lands in the caller's own model instance. }
  values := FScaleMap.ToModel (parameters);

  { Spec S11.1b. The batch is bracketed so the process-wide write lock is taken
    ONCE rather than 144 times - see TModelManager.beginModelWrites for what it
    protects and the measurement behind it. setParameterValue takes the same
    recursive lock itself, so this is belt and braces rather than a substitute.

    Holding it across the whole batch also means a trial vector is applied
    atomically, which matters for a reason beyond speed: a half-applied vector is
    a model nobody asked to simulate. }
  TModelManager.beginModelWrites;
  try
    for i := 0 to High (FFittedIndices) do
        begin
        index := model.indexOfParameter (FParameters[FFittedIndices[i]].Id);
        if index >= 0 then
           model.setParameterValue (index, values[i]);
        end;
  finally
    TModelManager.endModelWrites;
  end;
end;


// ---------------------------------------------------------------------------
// Spec S11.1b - the worker pool
// ---------------------------------------------------------------------------

constructor TSimWorker.Create (model : TModelManager; owned : boolean);
begin
  inherited Create;
  FModel := model;
  FOwned := owned;
end;


destructor TSimWorker.Destroy;
begin
  { Worker 0 borrows the engine's model and must not free it. }
  if FOwned then
     FModel.Free;
  inherited;
end;


procedure TFittingEngine.setLastError (const msg : string);
begin
  FPoolLock.Enter;
  try
    FLastError := msg;
  finally
    FPoolLock.Leave;
  end;
end;


{ Loads count-1 further copies of the model, SERIALLY. That is not an
  implementation detail, it is the safety condition: ParallelProbe showed
  concurrent SIMULATION on distinct instances is exact and free of cross-talk,
  but model loading compiles through LLVM and is the part with global state. So
  every instance exists before any thread runs.

  A copy that will not load is not fatal. The pool shrinks to what did load and
  the fit runs slower, which is better than refusing to fit at all - and the
  numbers are identical either way, only the wall clock changes. }
function TFittingEngine.buildWorkerPool (count : integer; out errMsg : string) : boolean;
var
  i     : integer;
  copyM : TModelManager;
  sbml  : string;
  watch : TStopwatch;
begin
  result := true;
  errMsg := '';
  freeWorkerPool;
  watch := TStopwatch.StartNew;

  FWorkers     := TObjectList<TSimWorker>.Create (true);
  FFreeWorkers := TStack<integer>.Create;

  { Worker 0 is always the engine's own model: a serial run then behaves exactly
    as it did, and the engine's model is the one left holding the solution. }
  FWorkers.Add (TSimWorker.Create (FModel, false));

  { Spec S11.2b. Applied to every instance, worker 0 included, so a parallel run
    cannot be fitted under different tolerances from a serial one. }
  applyIntegratorTolerances (FModel);

  sbml := FModel.SBMLText;
  if (count > 1) and (sbml <> '') then
     for i := 1 to count - 1 do
         begin
         copyM := TModelManager.Create;
         try
           { needAntimony = False: a worker never shows its model text, and the
             SBML -> Antimony back-conversion is the expensive half of loading. }
           if not copyM.loadFromSBML (sbml, false) then
              begin
              errMsg := Format ('Only %d model instance(s) could be created (%s); ' +
                                'the fit will use fewer threads.',
                                [FWorkers.Count, copyM.LastError]);
              copyM.Free;
              result := false;
              Break;
              end;
         except
           on E: Exception do
              begin
              errMsg := Format ('Only %d model instance(s) could be created (%s); ' +
                                'the fit will use fewer threads.',
                                [FWorkers.Count, E.Message]);
              copyM.Free;
              result := false;
              Break;
              end;
         end;

         { The identical selection list, so a given column index means the same
           species on every instance, and the same fixed-parameter values, so a
           parameter nobody is fitting is not silently left at the model default
           on the copies while the primary holds the user's number. }
         if FSelection <> nil then
            try
              copyM.RoadRunner.setTimeCourseSelectionListEx (FSelection);
            except
              on E: Exception do ;   { same list the primary accepted; ignore }
            end;

         applyInitialGuessesTo (copyM);
         applyIntegratorTolerances (copyM);
         FWorkers.Add (TSimWorker.Create (copyM, true));
         end;

  { Free list, highest index first so worker 0 is handed out first and a serial
    run keeps using the engine's own model. }
  for i := FWorkers.Count - 1 downto 0 do
      FFreeWorkers.Push (i);

  FWorkerCount  := FWorkers.Count;

  { Survives freeWorkerPool, which runs at the end of every fit. Without it
    WorkerCount always reads 0 by the time a caller asks how many instances the
    run actually used. }
  FWorkersUsed := FWorkers.Count;

  { Sized to what was actually built, not to what was asked for: if a copy failed
    to load, the semaphore has to reflect the smaller pool or a thread would be
    admitted with no instance waiting for it. }
  FWorkerAvailable := TSemaphore.Create (nil, FWorkerCount, FWorkerCount, '');

  { Reported separately from the fit because it is a fixed cost paid once per
    run, while the saving grows with the number of evaluations. Quoting only the
    end-to-end time would understate the speed-up on a short run and overstate
    the overhead on a long one. }
  watch.Stop;
  FPoolBuildMs := watch.ElapsedMilliseconds;
end;


function TFittingEngine.chosenWorkerCount : integer;
begin
  if FMaxWorkers > 0 then
     exit (Max (1, FMaxWorkers));

  { One per logical processor. TParallel's pool will not usefully run more than
    that on a CPU-bound workload, and each extra instance costs load time and
    memory - B2's eight copies took 1.5 s to build. }
  result := EnsureRange (TThread.ProcessorCount, 1, 32);
end;


procedure TFittingEngine.freeWorkerPool;
begin
  FreeAndNil (FWorkerAvailable);
  FreeAndNil (FFreeWorkers);
  FreeAndNil (FWorkers);      { owns its workers, which free their own models }
  FWorkerCount := 0;
end;


// ---------------------------------------------------------------------------
// Spec S11.1f - the worker PROCESS pool
// ---------------------------------------------------------------------------

function TFittingEngine.workerProgramPath : string;
begin
  if FWorkerProgram <> '' then
     exit (FWorkerProgram);

  { Beside the application, which is where the build puts it and where an
    installed copy will sit. Deliberately not searched for on the PATH: picking up
    somebody else's MFitWorker.exe would mean a different build of the objective
    answering, and the whole design rests on the two sides being compiled
    together. }
  result := ExtractFilePath (ParamStr (0)) + 'MFitWorker.exe';
end;


function TFittingEngine.chosenProcessCount : integer;
begin
  result := FWorkerProcesses;
  if result <= 0 then
     result := DefaultWorkerProcesses;

  { Capped by the machine as well as by the constant. Sixteen workers on a
    four-core laptop would be sixteen model loads to share four cores, so the
    start-up cost quadruples for no extra throughput. }
  result := EnsureRange (result, 1, Max (1, TThread.ProcessorCount));
end;


{ Is this run allowed a process pool at all, and is it worth one?

  The first half is eligibility, and every clause is a way a pool would be wrong
  rather than merely slow. The second half is the size judgement, and it costs one
  timed evaluation to make - see the comment on the estimate. }
function TFittingEngine.processPoolWanted (kind : TOptimizerKind;
                                           const guess : TArray<double>) : boolean;
var
  adapter   : TGlobalOptimizerAdapter;
  watch     : TStopwatch;
  msPerEval : double;
  estimate  : double;
  members   : integer;
  gens      : integer;
begin
  FProcessPoolNote := '';
  result := false;

  if not FParallelRequested then
     exit;

  { Only a population method has a generation to hand over. One
    Levenberg-Marquardt or Nelder-Mead step depends on the one before it. }
  if not (kind in GlobalOptimizerKinds) then
     exit;

  if FWorkerProjectFile = '' then
     exit;                       { the caller did not opt in; say nothing }

  if not FileExists (FWorkerProjectFile) then
     begin
     FProcessPoolNote := 'The worker project file was not written, so this fit ' +
                         'ran in one process.';
     exit;
     end;

  if not FileExists (workerProgramPath) then
     begin
     FProcessPoolNote := Format ('The worker program was not found at %s, so this ' +
                                 'fit ran in one process.', [workerProgramPath]);
     exit;
     end;

  { Spec S11.2c. THE one that would fail silently. A bootstrap replicate fits
    resampled observations that exist only in this process's memory; a worker
    would load the project file, rebuild the plan from the REAL data, and return
    costs for a different problem. Every check in the handshake - parameter count,
    parameter ids, scales, residual count - would pass, because none of them looks
    at the observed values. }
  if Length (FResampledObserved) > 0 then
     begin
     FProcessPoolNote := 'A bootstrap replicate fits resampled data that only ' +
                         'exists in memory, so it runs in one process.';
     exit;
     end;

  if not (FOptimizer is TGlobalOptimizerAdapter) then
     exit;
  adapter := TGlobalOptimizerAdapter (FOptimizer);

  members := adapter.plannedPopulation;
  gens    := adapter.plannedGenerations;
  if (members <= 0) or (gens <= 0) then
     exit;

  { ONE evaluation, timed, at the initial guess. That is what makes this a
    measurement rather than a guess about the model: evaluations on B2 range from
    about 7 ms to over 100 ms depending on how stiff the parameters are, and no
    property of the model or the data predicts which.

    It costs one simulation, against a decision about whether to spend ten
    seconds, and the guess is the right place to take it - it is a vector the
    search will actually visit, unlike a vector of constants. }
  watch := TStopwatch.StartNew;
  try
    evaluateObjectiveAt (guess);
  except
    { A guess that cannot even be evaluated is a problem for the fit, not for this
      decision. Leave the pool alone and let runFit report it properly. }
    on E: Exception do
       exit;
  end;
  watch.Stop;

  msPerEval := Max (watch.Elapsed.TotalMilliseconds, 0.001);
  estimate  := members * gens * msPerEval / 1000;

  { The estimate is an upper bound, because most runs stop on the stall counter
    long before the generation budget. That bias is deliberate and in the right
    direction: over-estimating starts the pool for a fit that turns out short,
    which wastes ten seconds, while under-estimating declines it for a fit that
    turns out long, which wastes minutes. }
  if estimate < FWorkerPoolMinSeconds then
     begin
     FProcessPoolNote :=
       Format ('This fit looks like about %.0f seconds of work, which is less ' +
               'than starting the worker processes would cost, so it ran in one ' +
               'process.', [estimate]);
     exit;
     end;

  result := true;
end;


function TFittingEngine.buildProcessPool (out errMsg : string) : boolean;
var
  watch : TStopwatch;
begin
  freeProcessPool;
  errMsg := '';
  result := false;

  watch := TStopwatch.StartNew;
  try
    { The ids and the scales, not just the counts. Both of S11.1f's bugs were two
      sides agreeing on every count and still meaning different things by entry 3
      of a vector, and both looked like a spectacular success - every cost
      MaxDouble, a 53x apparent speed-up. TWorkerPool refuses a worker that cannot
      match the ids, and the worker FORCES the scale it is sent rather than
      re-deriving it. }
    FProcessPool := TWorkerPool.Create (chosenProcessCount,
                                        workerProgramPath,
                                        FWorkerProjectFile,
                                        fittedParameterIds,
                                        fittedParameterScales);
  except
    on E: Exception do
       begin
       FProcessPool := nil;
       errMsg := 'The worker processes could not be started (' + E.Message +
                 '), so this fit ran in one process.';
       exit;
       end;
  end;
  watch.Stop;

  { The measurement plan's length is a hard contract - the residual vector IS the
    plan, in order - so a worker that built a different number of measurements
    rebuilt a different problem from the same file. TWorkerPool checks its workers
    against each other; this is the check against the PARENT, which nothing else
    makes. }
  if FProcessPool.ResidualCount <> Length (FMeasurements) then
     begin
     errMsg := Format ('The worker processes built %d measurements from the ' +
                       'project file and this fit has %d, so this fit ran in one ' +
                       'process.',
                       [FProcessPool.ResidualCount, Length (FMeasurements)]);
     freeProcessPool;
     exit;
     end;

  FProcessPoolMs := watch.ElapsedMilliseconds;
  FProcessesUsed := FProcessPool.WorkerCount;
  result := true;
end;


procedure TFittingEngine.freeProcessPool;
begin
  { Freeing the pool closes each worker's input pipe, which is its cue to exit. }
  FreeAndNil (FProcessPool);
end;


function TFittingEngine.evaluateGenerationByProcesses (const xs : TArray<TArray<double>>;
                                                       var fs : TArray<double>;
                                                       n : integer) : boolean;
var
  dim   : integer;
  i     : integer;
  flat  : TArray<double>;
  costs : TArray<double>;
begin
  result := false;
  if (FProcessPool = nil) or (n <= 0) then
     exit;

  dim := FProcessPool.Dim;
  SetLength (flat, n * dim);
  for i := 0 to n - 1 do
      begin
      { A vector of the wrong width would be read as a different number of
        parameters on the other side and answered with confident nonsense. Refuse
        the batch instead; the optimizer then evaluates it in-process. }
      if Length (xs[i]) <> dim then
         exit;
      Move (xs[i][0], flat[i * dim], dim * SizeOf (double));
      end;

  if not FProcessPool.evaluateBatch (flat, costs, n) then
     begin
     setLastError ('A worker process stopped answering (' + FProcessPool.LastError +
                   '); the rest of this fit ran in one process.');

     { Torn down rather than retried. A pool that failed one batch has a dead
        worker in it, and the next batch would block on the same pipe; dropping it
        makes every later generation fall back cleanly. The fit continues - slower,
        with the same answer. }
     freeProcessPool;
     exit;
     end;

  { Copied element by element rather than swapping the array in. fs belongs to the
    optimizer, which holds another reference to the same storage - reassigning it
    here would leave that reference pointing at the old values. }
  for i := 0 to n - 1 do
      fs[i] := costs[i];

  result := true;
end;


{ WAITS for a free worker. It must, and an earlier version of this that handed
  back worker 0 when the pool was empty is what made B2ParallelTest die with
  STATUS_HEAP_CORRUPTION.

  The reasoning behind that version was that the pool holds one instance per
  logical processor, so it could never run dry. That is wrong: TParallel.For uses
  the default TThreadPool, which GROWS beyond the processor count when it thinks
  threads are blocked. More threads than workers then meant two threads sharing
  one RoadRunner instance - precisely the thing the pool exists to prevent, and
  the corruption was immediate.

  So there is no fallback now. A thread that finds the pool empty waits for
  another to finish, which costs a little parallelism in the worst case and is
  always correct. The semaphore counts free workers; the lock only guards the
  stack itself. }
function TFittingEngine.leaseWorker : TSimWorker;
var
  index : integer;
begin
  FWorkerAvailable.Acquire;      { blocks while every instance is in use }

  FPoolLock.Enter;
  try
    index := FFreeWorkers.Pop;
  finally
    FPoolLock.Leave;
  end;

  result := FWorkers[index];
end;


procedure TFittingEngine.releaseWorker (worker : TSimWorker);
var
  i : integer;
begin
  if worker = nil then
     exit;

  FPoolLock.Enter;
  try
    for i := 0 to FWorkers.Count - 1 do
        if FWorkers[i] = worker then
           begin
           FFreeWorkers.Push (i);
           Break;
           end;
  finally
    FPoolLock.Leave;
  end;

  { After the push, never before: releasing the semaphore first would let a
    waiting thread reach the Pop above while the stack is still empty. }
  FWorkerAvailable.Release;
end;


{ Spec S4 Design B, restructured for S13 step 1.

  One evaluation of the whole problem: visit each active set, simulate it, then
  difference every measurement in the plan against what came back. There is one
  active set today, so this loop runs once and produces exactly the vector the
  column/point loops it replaced produced - which is the property the numerical
  identity test guards.

  The parameters are applied inside the loop, per set, because each set will
  eventually carry its own experimental conditions that have to be laid on top
  of them (spec S13.2) and be undone before the next set is simulated. }
{ Simulates every active set at one trial vector and hands back the model values
  as [set][column][point]. False means the run could not be completed, which the
  caller must treat as "this whole evaluation is unusable" rather than patching
  the sets that did work.

  Split out of residualsFor because a bootstrap needs the model values without
  the residual arithmetic (spec S11.2c) - and a second copy of the leasing and
  grouping logic below would be exactly the kind of drift that produced a
  parallel fit differing from a serial one. }
function TFittingEngine.simulateInto (const parameters : TArray<double>;
                                      var perSet : TArray<TArray<TArray<double>>>) : boolean;
var
  i      : integer;
  ds     : TFitDataSet;
  ok     : boolean;
  worker : TSimWorker;
  model  : TModelManager;
begin
  SetLength (perSet, Length (FActiveSets));

  { Spec S11.1b. THE thread-safety boundary of a parallel fit.

    Everything below touches exactly one model instance, leased for the duration
    of this evaluation and returned at the end. Nothing else in here writes
    engine state except the two interlocked counters, and every other field it
    reads - the measurement plan, the grid, the column mappings, the scale map -
    is fixed for the whole run.

    Serially the pool holds one worker and this is the engine's own model, so the
    single-threaded path is unchanged. }
  worker := leaseWorker;
  try
    model := worker.Model;

    { Once per evaluation, not once per set. Fixed parameters keep whatever the
      table says; only the selected ones move. This used to sit inside the per-set
      loop, where it rewrote the same values before each of five simulations. }
    applyTrialParameters (model, parameters);

    { Spec S13 step 3. Every time-course set is filled from a single integration
      over the union of their observation times, because they share a condition:
      the same model, the same initial conditions and the same trial parameters.
      For B2 that is five integrations per evaluation down to one. }
    ok := modelValuesTimeCourseGrouped (model, perSet);

    { A dose-response set is its own condition by construction - it sweeps a
      boundary species that the others hold fixed - so each is still solved
      separately. Internally a sweep is already one steady-state solve per dose. }
    if ok then
       for i := 0 to High (FActiveSets) do
           begin
           ds := FActiveSets[i];
           if ds.Kind <> dsSteadyState then
              continue;

           ok := modelValuesSteadyState (model, ds, FSetSweep[i], perSet[i]);
           if not ok then
              Break;
           end;
  finally
    releaseWorker (worker);
  end;

  result := ok;
end;


function TFittingEngine.residualsFor (const parameters : TArray<double>;
                                      var residuals : TArray<double>) : double;
var
  perSet : TArray<TArray<TArray<double>>>;
  r      : integer;
begin
  { A trial vector the integrator or the steady-state solver cannot cope with
    comes back as a large finite value, which steers the optimizer away instead
    of aborting the whole run. One set failing condemns the whole evaluation -
    the objective is their sum, so a partial one is not comparable with a
    complete one. }
  if not simulateInto (parameters, perSet) then
     begin
     TInterlocked.Increment (FFailedEvaluations);
     for r := 0 to High (residuals) do
         residuals[r] := 0;
     exit (MaxDouble);
     end;

  result := fillResiduals (perSet, residuals);
end;


procedure TFittingEngine.collectActiveSets;
var
  i : integer;
begin
  SetLength (FActiveSets, 0);
  if FDataSets = nil then
     exit;

  for i := 0 to FDataSets.Count - 1 do
      if FDataSets[i].Enabled and not FDataSets[i].isEmpty then
         begin
         SetLength (FActiveSets, Length (FActiveSets) + 1);
         FActiveSets[High (FActiveSets)] := FDataSets[i];
         end;
end;


function TFittingEngine.prepareCombinedSelection : boolean;
var
  selection : TStringList;
  i, c      : integer;
  index     : integer;
  symbol    : string;
  ds        : TFitDataSet;
  anyCourse : boolean;
begin
  result := false;
  SetLength (FSetColumns, Length (FActiveSets));
  SetLength (FSetSweep,   Length (FActiveSets));

  { Kept for buildWorkerPool, which must give every worker this exact list in
    this exact order. Freed here rather than at the end so a second run cannot
    leak the first one's. }
  FreeAndNil (FSelection);

  selection := TStringList.Create;
  try
    { Column 0 of the result is always the independent variable. }
    selection.Add ('time');
    anyCourse := false;

    for i := 0 to High (FActiveSets) do
        begin
        ds := FActiveSets[i];

        if ds.Kind = dsSteadyState then
           begin
           { A sweep reads symbols back by name after each solve, so it never
             touches the time-course selection list. }
           if not prepareSweep (ds, FSetSweep[i]) then
              exit;
           SetLength (FSetColumns[i], 0);
           continue;
           end;

        anyCourse := true;
        SetLength (FSetColumns[i], ds.ColumnCount);
        for c := 0 to ds.ColumnCount - 1 do
            begin
            symbol := Trim (ds.Columns[c].Symbol);
            if symbol = '' then
               begin
               FSetColumns[i][c] := -1;
               continue;
               end;

            { Two columns may name the same symbol - replicates, or two datasets
              measuring the same species - so the list stays distinct while both
              columns resolve to the one result column. }
            index := selection.IndexOf (symbol);
            if index < 0 then
               index := selection.Add (symbol);
            FSetColumns[i][c] := index;
            end;
        end;

    { Kept for buildWorkerPool BEFORE the try/finally frees the local. Every pool
      copy must be given this exact list: FSetColumns holds positions in it, so a
      copy left on the model's default list would read entirely different species
      and quietly return residuals for the wrong observables. }
    FSelection := TStringList.Create;
    FSelection.Assign (selection);

    if anyCourse then
       try
         FModel.RoadRunner.setTimeCourseSelectionListEx (selection);
       except
         on E: Exception do
            begin
            FLastError := 'The model does not recognise one of the mapped symbols: '
                          + E.Message;
            exit;
            end;
       end;

    result := true;
  finally
    selection.Free;
  end;
end;


{ Spec S13 step 3. The union of every active time-course set's observation times,
  sorted and de-duplicated, plus the row each set's point reads from.

  Duplicates are the normal case, not an edge case: B2's five files come from one
  experiment sampled at different times, and where two of them happen to sample
  the same instant the integrator should be asked for it once. De-duplication is
  by exact equality, which is right because the values come from files rather
  than from arithmetic - two sets naming t = 0.5 hold the identical double.

  t = 0 is prepended when nothing starts there. An integration begins at the
  initial conditions whatever grid it is given, so the first requested output
  point being 0.5 would silently discard the interval [0, 0.5]; the per-set code
  this replaces had the same rule as a `skip` of 1. }
procedure TFittingEngine.buildConditionGrid;
var
  i, r  : integer;
  ds    : TFitDataSet;
  all   : TList<double>;
  rowOf : TDictionary<double, integer>;
begin
  SetLength (FCourseGrid, 0);
  SetLength (FSetGridRow, Length (FActiveSets));

  all   := TList<double>.Create;
  rowOf := TDictionary<double, integer>.Create;
  try
    for i := 0 to High (FActiveSets) do
        begin
        ds := FActiveSets[i];
        SetLength (FSetGridRow[i], 0);
        if ds.Kind = dsSteadyState then
           continue;

        for r := 0 to ds.PointCount - 1 do
            if not rowOf.ContainsKey (ds.Independent[r]) then
               begin
               rowOf.Add (ds.Independent[r], 0);   { the row is assigned below }
               all.Add (ds.Independent[r]);
               end;
        end;

    if all.Count = 0 then
       exit;

    all.Sort;
    if all[0] > 0 then
       all.Insert (0, 0.0);

    { Row numbers are only meaningful once the grid is in its final order, so the
      map is rebuilt rather than filled as the times were collected. }
    rowOf.Clear;
    SetLength (FCourseGrid, all.Count);
    for r := 0 to all.Count - 1 do
        begin
        FCourseGrid[r] := all[r];
        rowOf.AddOrSetValue (all[r], r);
        end;

    for i := 0 to High (FActiveSets) do
        begin
        ds := FActiveSets[i];
        if ds.Kind = dsSteadyState then
           continue;

        SetLength (FSetGridRow[i], ds.PointCount);
        for r := 0 to ds.PointCount - 1 do
            FSetGridRow[i][r] := rowOf[ds.Independent[r]];
        end;
  finally
    rowOf.Free;
    all.Free;
  end;
end;


procedure TFittingEngine.buildMeasurementPlan;
var
  i, c, r : integer;
  ds      : TFitDataSet;
  next    : integer;
  m       : TMeasurement;
begin
  SetLength (FMeasurements, 0);
  SetLength (FSetOffset, Length (FActiveSets));
  SetLength (FSetLength, Length (FActiveSets));
  next := 0;

  for i := 0 to High (FActiveSets) do
      begin
      ds := FActiveSets[i];
      FSetOffset[i] := next;

      { The order here is the contract. Column-major over the mapped,
        non-missing points, sets in turn - the same order the column/point loops
        in accumulateResiduals produced, and the same count TFitDataSet.
        residualCount reports, which is what sizes the optimizer's vector.

        Every caller depends on it: TMarquardt differences this vector to build
        its Jacobian, so a residual that moved position between evaluations
        would corrupt the derivative rather than merely reorder it. }
      for c := 0 to ds.ColumnCount - 1 do
          begin
          if not ds.Columns[c].isMapped then
             continue;
          for r := 0 to ds.PointCount - 1 do
              begin
              if ds.isMissing (c, r) then
                 continue;

              m.DataSet  := i;
              m.Column   := c;
              m.Point    := r;
              m.Observed := ds.Columns[c].Values[r];
              m.Weight   := ds.weightAt (c, r);

              SetLength (FMeasurements, next + 1);
              FMeasurements[next] := m;
              Inc (next);
              end;
          end;

      FSetLength[i] := next - FSetOffset[i];
      end;
end;


function TFittingEngine.fillResiduals (const modelValues : TArray<TArray<TArray<double>>>;
                                       var residuals : TArray<double>) : double;
var
  i    : integer;
  m    : TMeasurement;
  diff : double;
  row  : TArray<double>;
begin
  result := 0;

  for i := 0 to High (FMeasurements) do
      begin
      m := FMeasurements[i];

      { A mapped column always has a row - prepareSelectionList would have
        failed the run otherwise - so this guard should never fire. It is here
        so that a model that silently drops a symbol produces a zero residual
        rather than an access violation in the hot path. }
      if (m.DataSet > High (modelValues))
         or (m.Column > High (modelValues[m.DataSet])) then
         continue;
      row := modelValues[m.DataSet][m.Column];
      if m.Point > High (row) then
         continue;

      diff := (m.Observed - row[m.Point]) * m.Weight;
      if i <= High (residuals) then
         residuals[i] := diff;
      result := result + Sqr (diff);
      end;

  if IsNan (result) then
     result := MaxDouble;
end;


{ A sweep visits each dose in turn, solving for the steady state at each, so it
  is already "one condition per point" internally - which is why the conditions
  work in spec S13 will fold this path into the same machinery rather than
  needing a second one. }
function TFittingEngine.modelValuesSteadyState (model : TModelManager;
                                                ds : TFitDataSet;
                                                const sweepSymbols : TArray<string>;
                                                out values : TArray<TArray<double>>) : boolean;
var
  curve : TModelCurve;
begin
  SetLength (values, 0);

  curve := sweepOverDoses (model, ds, ds.independentValues, sweepSymbols);
  if curve = nil then
     exit (false);

  try
    { TModelCurve.Y is already indexed [column][point]; copy it out so the
      curve can be freed. }
    values := curve.Y;
    result := true;
  finally
    curve.Free;
  end;
end;


{ Spec S13 step 3. One integration over FCourseGrid fills every active
  time-course set.

  Why this is sound rather than merely faster: all these sets describe the same
  experiment. They read from one selection list (prepareCombinedSelection), they
  start from the same initial conditions, and the trial parameters are applied
  once before any of them is touched. Nothing distinguished their five
  integrations except which time points each asked to be told about, and that is
  a question about reading the result, not about running the model.

  What does change slightly. The integrator is now asked for output at the union
  of the time points rather than one set's, so its internal step boundaries
  differ and a value at a given time can move in the last few digits. That is
  ordinary integration tolerance, not a change of meaning; B2GroupingTest pins
  how large it is allowed to be. }
function TFittingEngine.modelValuesTimeCourseGrouped (model : TModelManager;
           var values : TArray<TArray<TArray<double>>>) : boolean;
var
  results : T2DMatrix;
  i, c, r : integer;
  src     : integer;
  ds      : TFitDataSet;
  rows    : TArray<integer>;
begin
  { No time-course set active: every one is a dose response, and there is
    nothing to integrate. Not a failure. }
  if Length (FCourseGrid) = 0 then
     exit (true);

  { The model state has to go back to its initial conditions before each run, or
    one evaluation's end point becomes the next one's start. The parameters are
    applied by the caller, before this: reset restores species, not the global
    parameters being fitted.

    Under the same lock as the integration: reset is a model WRITE, and
    TRoadRunner.reset reads roadrunner's process-global error string when it
    fails ('Error in reset: ' + getLastError). Both are exactly what must not
    happen on two threads at once. }
  if FWorkerCount > 1 then
     TModelManager.beginModelWrites;
  try
    model.RoadRunner.reset;
  finally
    if FWorkerCount > 1 then
       TModelManager.endModelWrites;
  end;

  try
    results := simulateOverGrid (model, FCourseGrid);
  except
    on E: Exception do
       exit (false);
  end;

  try
    { Lift the simulated values into the [column][point] layout the residual step
      works in, so time-course and dose-response hand back the same shape and the
      weighting and missing-point rules are applied in one place. }
    for i := 0 to High (FActiveSets) do
        begin
        ds := FActiveSets[i];
        if ds.Kind = dsSteadyState then
           continue;

        rows := FSetGridRow[i];
        SetLength (values[i], ds.ColumnCount);
        for c := 0 to ds.ColumnCount - 1 do
            begin
            src := FSetColumns[i][c];
            if (src < 1) or (src >= results.c) then
               continue;

            SetLength (values[i][c], ds.PointCount);
            for r := 0 to ds.PointCount - 1 do
                values[i][c][r] := results[rows[r], src];
            end;
        end;

    result := true;
  finally
    results.Free;
  end;
end;


procedure TFittingEngine.optimizerProgress (iteration : integer; currentValue : double;
                                            const parameters : TArray<double>;
                                            var cancel : boolean);
begin
  if FCancelRequested then
     cancel := true;

  if Assigned (FOnProgress) then
     FOnProgress (iteration, currentValue);
end;


{ The two population methods are reached through TGlobalOptimizerAdapter, which
  presents IGlobalOptimizer's scalar-cost contract as the residual-vector one
  runFit drives. See the header of uGlobalAdapter for why it is an adapter and
  not a second path through runFit. }
function TFittingEngine.createOptimizer (kind : TOptimizerKind;
                                         residualCount, parameterCount : integer) : TOptimizerBase;
begin
  case kind of
    okNelderMead :
      result := TNelderMead.Create (residualCount, parameterCount);
    okParticleSwarm :
      result := TGlobalOptimizerAdapter.Create (TParticleSwarm.Create,
                                                residualCount, parameterCount);
    okDifferentialEvolution :
      result := TGlobalOptimizerAdapter.Create (TDifferentialEvolution.Create,
                                                residualCount, parameterCount);
  else
    result := TMarquardt.Create (residualCount, parameterCount);
  end;
end;


{ Everything that has to be true before the objective can be evaluated: which
  datasets take part, how model output maps onto their columns, the time grid
  they share, the measurement plan, which parameters move, and the space they
  move in. Hands back the initial guess and the bounds in SEARCH space.

  Extracted from runFit unchanged so that the objective can also be evaluated
  outside a fit - which is how the simulation count per evaluation is measured -
  without a second copy of this sequence drifting away from the first. runFit
  checks readyToFit before calling this; the failures reported here are the ones
  readyToFit cannot see, because they concern the parameter table rather than the
  data. }
function TFittingEngine.prepareRun (out guess, lower, upper : TArray<double>;
                                    out errMsg : string) : boolean;
var
  i         : integer;
  parameter : TFitParameter;
  workers   : integer;
  poolMsg   : string;
begin
  result := false;
  errMsg := '';

  { Spec S13 step 2. Every enabled dataset takes part; a set switched off
    contributes nothing and is not simulated. }
  collectActiveSets;
  FFitDataSet := FActiveSets[0];   { the preview and plot still work one set at a time }

  { The two paths address model outputs differently: a time course reads them
    out of the result matrix by column, a sweep reads them back by name after
    each solve. Both mappings are worked out once, for every set. }
  if not prepareCombinedSelection then
     begin
     errMsg := FLastError;
     exit;
     end;

  { Spec S13 step 3. The union grid the time-course sets are simulated over
    together, and where each set's points sit in it. Depends on the active sets
    only, so it is built once here rather than per evaluation. }
  buildConditionGrid;

  { Spec S13.6. The data-derived weighting modes summarise each column, so the
    scales are rebuilt from the current data before any weight is read. Once per
    run: buildMeasurementPlan copies each weight into its TMeasurement and the
    objective never asks again. }
  for i := 0 to High (FActiveSets) do
      FActiveSets[i].refreshWeightScales;

  { The flat list of observations to be reproduced, built once. Its length is
    the residual-vector length the optimizer is about to be sized with, and its
    order is the order residuals will arrive in for the rest of the run. }
  buildMeasurementPlan;

  { Spec S11.2c. A bootstrap replicate swaps the observed values for synthetic
    ones here, once the plan is otherwise complete. Length has to match exactly:
    a plan that changed size since the resample was built - a dataset switched
    off between replicates, say - would pair each synthetic value with the wrong
    measurement, and the fit would still succeed and still report an interval.
    Refused rather than trusted. }
  if Length (FResampledObserved) > 0 then
     begin
     if Length (FResampledObserved) <> Length (FMeasurements) then
        begin
        errMsg := Format ('Internal error: the resampled dataset has %d values ' +
                          'but the measurement plan has %d.',
                          [Length (FResampledObserved), Length (FMeasurements)]);
        exit;
        end;
     for i := 0 to High (FMeasurements) do
         FMeasurements[i].Observed := FResampledObserved[i];
     end;

  { The optimizer only ever sees the ticked parameters. }
  SetLength (FFittedIndices, 0);
  for i := 0 to FParameters.Count - 1 do
      if FParameters[i].Fit then
         begin
         SetLength (FFittedIndices, Length (FFittedIndices) + 1);
         FFittedIndices[High (FFittedIndices)] := i;
         end;

  SetLength (guess, Length (FFittedIndices));
  SetLength (lower, Length (FFittedIndices));
  SetLength (upper, Length (FFittedIndices));
  for i := 0 to High (FFittedIndices) do
      begin
      parameter := FParameters[FFittedIndices[i]];
      guess[i]  := parameter.InitialGuess;
      lower[i]  := parameter.LowerBound;
      upper[i]  := parameter.UpperBound;

      { A guess outside its own bounds would be silently clamped and the user
        would never learn why the fit started somewhere else. Checked while
        everything is still in model units, so the message quotes the number the
        user typed rather than its logarithm. }
      if (guess[i] < lower[i]) or (guess[i] > upper[i]) then
         begin
         errMsg := Format ('The initial guess for %s (%g) lies outside its bounds.',
                           [parameter.Id, guess[i]]);
         exit;
         end;
      end;

  { Spec S14. Which space each parameter is searched in. buildScaleMap walks the
    ticked parameters in list order - the same order the loop above just used -
    so entry i of the map describes entry i of guess/lower/upper. The check
    below is cheap insurance against those two ever drifting apart. }
  FScaleMap := FParameters.buildScaleMap;
  if FScaleMap.Dim <> Length (FFittedIndices) then
     begin
     errMsg := 'Internal error: the parameter scale map does not match the ' +
               'fitted parameters.';
     exit;
     end;

  { Everything from here to the end of the run is in search space. For an
    all-linear fit these three calls are the identity. }
  guess := FScaleMap.ToOptimizer (guess);
  lower := FScaleMap.ToOptimizer (lower);
  upper := FScaleMap.ToOptimizer (upper);

  { Parameters held fixed still have to be in the model at their stated value.
    This reads InitialGuess straight from FParameters, in model units, so it is
    unaffected by the transform above. }
  applyInitialGuesses;

  { Spec S11.1b. The pool, built last because it copies the model AFTER the fixed
    parameters and the selection list are settled - each copy has to start life
    identical to the primary. Built here rather than in runFit so that
    prepareObjective gets one too and the objective is never poolless.

    A pool of one when the run is serial: worker 0 borrows FModel, so nothing
    about a serial fit changes. }
  if FParallel then
     workers := FWorkerCount
  else
     workers := 1;

  if not buildWorkerPool (workers, poolMsg) then
     { Not a failure. Fewer instances than asked for means a slower fit, not a
       different one, so the run continues and the reason is left in LastError
       for the caller to surface if it wants to. }
     setLastError (poolMsg);

  result := true;
end;


function TFittingEngine.prepareObjective (out errMsg : string) : boolean;
var
  lower, upper : TArray<double>;
begin
  result := false;
  errMsg := '';

  { The kind is irrelevant to the objective itself, and Nelder-Mead is the
    permissive choice: it imposes neither Levenberg-Marquardt's observation count
    nor a population method's finite bounds, so a caller measuring simulation
    cost is not refused for a reason that has nothing to do with simulating. }
  if not readyToFit (okNelderMead, errMsg) then
     exit;

  FCancelRequested   := false;
  FFailedEvaluations := 0;

  result := prepareRun (FPreparedGuess, lower, upper, errMsg);
end;


function TFittingEngine.evaluateObjective : double;
begin
  result := evaluateObjectiveAt (FPreparedGuess);
end;


{ Spec S11.1e. The objective at an ARBITRARY trial vector, in search space.

  Exists for the worker-process design: a worker's whole job is to be handed a
  vector and answer with a cost, and it has no optimizer of its own to drive
  residualsFor. Also what evaluateObjective is now written in terms of, so the
  simulation-count measurement and a worker evaluation cannot diverge.

  The vector must be in SEARCH space (log10 where the scale map says so), which is
  what the optimizer works in and therefore what crosses the process boundary. }
function TFittingEngine.fittedParameterIds : TArray<string>;
var
  i : integer;
begin
  SetLength (result, Length (FFittedIndices));
  for i := 0 to High (FFittedIndices) do
      result[i] := FParameters[FFittedIndices[i]].Id;
end;


function TFittingEngine.fittedParameterScales : TArray<integer>;
var
  i : integer;
begin
  SetLength (result, Length (FFittedIndices));
  for i := 0 to High (FFittedIndices) do
      result[i] := Ord (FParameters[FFittedIndices[i]].effectiveScale);
end;


function TFittingEngine.evaluateObjectiveAt (const parameters : TArray<double>) : double;
var
  residuals : TArray<double>;
begin
  if Length (FMeasurements) = 0 then
     raise Exception.Create ('evaluateObjectiveAt needs prepareObjective to have ' +
                             'succeeded first.');

  SetLength (residuals, Length (FMeasurements));
  result := residualsFor (parameters, residuals);
end;


procedure TFittingEngine.resetSimulationCount;
begin
  FSimulationCount := 0;
end;


// ---------------------------------------------------------------------------
// Spec S11.2c - bootstrapping
// ---------------------------------------------------------------------------

function TFittingEngine.measurementCount : integer;
begin
  result := Length (FMeasurements);
end;


function TFittingEngine.measurementObserved : TArray<double>;
var
  i : integer;
begin
  SetLength (result, Length (FMeasurements));
  for i := 0 to High (FMeasurements) do
      result[i] := FMeasurements[i].Observed;
end;


function TFittingEngine.measurementWeights : TArray<double>;
var
  i : integer;
begin
  SetLength (result, Length (FMeasurements));
  for i := 0 to High (FMeasurements) do
      result[i] := FMeasurements[i].Weight;
end;


function TFittingEngine.measurementStrata (out count : integer) : TArray<integer>;
var
  i, j  : integer;
  keys  : TArray<Int64>;
  key   : Int64;
  found : integer;
begin
  SetLength (result, Length (FMeasurements));
  SetLength (keys, 0);
  count := 0;

  for i := 0 to High (FMeasurements) do
      begin
      { The plan is column-major within a set, so consecutive measurements
        usually share a group and the linear search below almost always hits on
        its first or last entry. A dataset has tens of columns at most. }
      key   := Int64 (FMeasurements[i].DataSet) * 1000000 + FMeasurements[i].Column;
      found := -1;
      for j := 0 to High (keys) do
          if keys[j] = key then
             begin
             found := j;
             Break;
             end;

      if found < 0 then
         begin
         SetLength (keys, Length (keys) + 1);
         keys[High (keys)] := key;
         found := High (keys);
         end;

      result[i] := found;
      end;

  count := Length (keys);
end;


function TFittingEngine.modelValuesAtMeasurements (fitResult : TFitResult;
                                                   out predicted : TArray<double>;
                                                   out errMsg : string) : boolean;
var
  perSet   : TArray<TArray<TArray<double>>>;
  i        : integer;
  m        : TMeasurement;
  row      : TArray<double>;
  trial    : TArray<double>;
  estimate : TParameterEstimate;
begin
  result := false;
  SetLength (predicted, 0);

  if fitResult = nil then
     begin
     errMsg := 'A completed fit is needed before the model can be evaluated at it.';
     exit;
     end;

  if not prepareObjective (errMsg) then
     exit;

  { The trial vector in SEARCH space, built from the fit rather than from the
    parameter table: after a fit the table still holds the user's guesses. Any
    parameter the result does not mention keeps the prepared guess, which is what
    a parameter held fixed should do. }
  trial := Copy (FPreparedGuess);
  for i := 0 to High (FFittedIndices) do
      begin
      estimate := fitResult.findEstimate (FParameters[FFittedIndices[i]].Id);
      if estimate <> nil then
         trial[i] := estimate.FittedValue;
      end;
  trial := FScaleMap.ToOptimizer (trial);

  if not simulateInto (trial, perSet) then
     begin
     errMsg := 'The model could not be simulated at the fitted values: ' + FLastError;
     exit;
     end;

  { Walked exactly as fillResiduals walks it, so predicted[i] pairs with
    measurement i. A point the model cannot supply comes back NaN rather than 0:
    uBootstrap drops a NaN from the residual pool, whereas a 0 would enter it as
    a perfect fit and shrink every interval. }
  SetLength (predicted, Length (FMeasurements));
  for i := 0 to High (FMeasurements) do
      begin
      predicted[i] := NaN;
      m := FMeasurements[i];
      if (m.DataSet > High (perSet)) or (m.Column > High (perSet[m.DataSet])) then
         continue;
      row := perSet[m.DataSet][m.Column];
      if m.Point > High (row) then
         continue;
      predicted[i] := row[m.Point];
      end;

  result := true;
end;


function TFittingEngine.runBootstrap (fitResult : TFitResult;
                                      kind : TOptimizerKind;
                                      maxIterations : integer; tolerance : double;
                                      const options : TBootstrapOptions;
                                      onReplicate : TBootstrapReplicateEvent) : TBootstrapResult;
var
  predicted, weights, observed : TArray<double>;
  ids           : TArray<string>;
  point, lo, hi : TArray<double>;
  savedGuess    : TArray<double>;
  values        : TArray<double>;
  strata        : TArray<integer>;
  strataCount   : integer;
  pool          : TResidualPool;
  rng           : TRandom;
  errMsg        : string;
  i, rep        : integer;
  inflation     : double;
  parameter     : TFitParameter;
  estimate      : TParameterEstimate;
  replicateFit  : TFitResult;
  ok            : boolean;
  keepGoing     : boolean;
begin
  result := nil;

  if fitResult = nil then
     begin
     FLastError := 'Bootstrapping needs a completed fit to resample around.';
     exit;
     end;

  { The curve the residuals are measured from. Also does the readiness checking
    and builds the measurement plan, so everything below can rely on it. }
  if not modelValuesAtMeasurements (fitResult, predicted, errMsg) then
     begin
     FLastError := errMsg;
     exit;
     end;

  observed := measurementObserved;
  weights  := measurementWeights;
  strata   := measurementStrata (strataCount);

  if Length (observed) = 0 then
     begin
     FLastError := 'There are no observations to resample.';
     exit;
     end;

  { The parameters being bootstrapped are the ones the fit moved, in the plan's
    order. Bounds come along only so the report can notice replicates piling up
    against one. }
  SetLength (ids,   Length (FFittedIndices));
  SetLength (point, Length (FFittedIndices));
  SetLength (lo,    Length (FFittedIndices));
  SetLength (hi,    Length (FFittedIndices));
  for i := 0 to High (FFittedIndices) do
      begin
      parameter := FParameters[FFittedIndices[i]];
      ids[i]    := parameter.Id;
      lo[i]     := parameter.LowerBound;
      hi[i]     := parameter.UpperBound;

      estimate := fitResult.findEstimate (parameter.Id);
      if estimate <> nil then
         point[i] := estimate.FittedValue
      else
         point[i] := parameter.InitialGuess;
      end;

  if Length (ids) = 0 then
     begin
     FLastError := 'No parameters are selected for fitting, so there is nothing ' +
                   'to put a confidence interval on.';
     exit;
     end;

  result := TBootstrapResult.Create (ids, point, lo, hi, options);

  { Residuals left by a fit are too small by roughly sqrt(1 - p/n), because the
    fit has already absorbed p of the n degrees of freedom. Undone here so the
    synthetic scatter matches the real noise rather than the leftovers. }
  if options.InflateResiduals then
     inflation := residualInflation (Length (observed), Length (ids))
  else
     inflation := 1.0;
  result.Inflation := inflation;

  { Built once from the real fit and reused for every replicate. Grouped by
    observable - see TResidualPool for the measurement that made that necessary. }
  pool := buildResidualPool (predicted, weights, observed, strata, strataCount);

  { Every replicate warm-starts from the point estimate - see the declaration
    for why, and for what that costs. The user's guesses are put back at the
    end: a bootstrap is a measurement, not an edit, the same rule profiling
    follows. }
  SetLength (savedGuess, FParameters.Count);
  for i := 0 to FParameters.Count - 1 do
      savedGuess[i] := FParameters[i].InitialGuess;

  rng.Seed (UInt64 (options.Seed));
  FCancelRequested := false;

  try
    for i := 0 to High (FFittedIndices) do
        FParameters[FFittedIndices[i]].InitialGuess := point[i];

    for rep := 1 to options.Replicates do
        begin
        if FCancelRequested then
           begin
           result.Cancelled := true;
           Break;
           end;

        { Built from the REAL observations and the REAL weights every time.
          Resampling a resample would compound the noise replicate by replicate
          and the intervals would grow without limit. }
        FResampledObserved := resampleObservations (pool, predicted, weights,
                                                    observed, strata,
                                                    inflation, rng);

        replicateFit := nil;
        ok           := false;
        SetLength (values, 0);
        try
          try
            replicateFit := runFit (kind, maxIterations, tolerance);
            if (replicateFit <> nil) and replicateFit.Succeeded then
               begin
               SetLength (values, Length (ids));
               ok := true;
               for i := 0 to High (ids) do
                   begin
                   estimate := replicateFit.findEstimate (ids[i]);
                   if estimate = nil then
                      begin
                      ok := false;
                      Break;
                      end;
                   values[i] := estimate.FittedValue;
                   end;
               end;
          except
            { One awkward replicate must not throw away the ones already done.
              Counted as a failure and the run continues. }
            on E: Exception do
               ok := false;
          end;
        finally
          replicateFit.Free;
        end;

        if ok then
           result.addReplicate (values)
        else
           result.noteFailure;

        if Assigned (onReplicate) then
           begin
           keepGoing := onReplicate (rep, options.Replicates, ok);
           if not keepGoing then
              begin
              result.Cancelled := true;
              Break;
              end;
           end;
        end;
  finally
    { Both of these matter more than the answer. A left-behind resample would
      make the NEXT ordinary fit silently fit synthetic data, and left-behind
      guesses would move the user's starting point without being asked. }
    SetLength (FResampledObserved, 0);
    for i := 0 to FParameters.Count - 1 do
        FParameters[i].InitialGuess := savedGuess[i];
  end;
end;


{ Spec S11.2. See the declaration for what a profile is and why it beats a
  standard error. This is the driving loop. }
function TFittingEngine.profileParameter (const id : string;
                                          fitResult : TFitResult;
                                          kind : TOptimizerKind;
                                          maxIterations : integer; tolerance : double;
                                          const options : TProfileOptions) : TParameterProfile;
var
  target0    : TFitParameter;
  estimate  : TParameterEstimate;
  savedFit  : TArray<boolean>;
  savedGuess: TArray<double>;
  i, step   : integer;
  best      : double;
  threshold : double;
  hasThresh : boolean;
  useLog    : boolean;

  { The fitted value the profile is centred on, captured before the walks
    because `estimate` is reused inside them. }
  centre    : double;

  { Pins the parameter at v, re-fits everything else, and reports the objective.
    Shared by the outward walk and the bisection refinement so both cost and
    behave identically - a refinement measured differently from the walk would
    move the crossing rather than locate it. }
  function evalAt (v : double; out ok : boolean) : double;
  var
    inner : TFitResult;
    m     : integer;
    e     : TParameterEstimate;
  begin
    target0.InitialGuess := v;

    inner := runFit (kind, maxIterations, tolerance);
    try
      ok     := inner.Succeeded;
      result := inner.WeightedSumOfSquares;

      { Carry this solution into the next call: every step is a small move from
        the last, which is what keeps a profile affordable. }
      if ok then
         for m := 0 to FParameters.Count - 1 do
             begin
             e := inner.findEstimate (FParameters[m].Id);
             if e <> nil then
                FParameters[m].InitialGuess := e.FittedValue;
             end;
    finally
      inner.Free;
    end;
  end;

  { Bisects the bracket the walk left on one side until the crossing is pinned
    down, adding each probe to the profile as it goes.

    This is what makes the reported interval independent of StepsEachSide. Without
    it the crossing is interpolated between whichever two samples happen to
    straddle it, so on TwoStepSteadyState k1 came out as 0.4094-0.4112 at four
    steps a side and 0.4011-0.4149 at twelve - an eightfold difference in width
    from a setting that should only have affected how long it took. Bisection
    halves the bracket per step, so eight steps settle it to about 1/256 of the
    original gap and the two agree.

    The points are simply added to the profile; finish is then re-run and its
    existing interpolation reads the crossing off the now-fine local sampling.
    No second crossing-location rule to keep consistent with the first. }
  procedure refine (dir : integer);
  var
    lo, hi  : double;
    mid     : double;
    midObj  : double;
    ok      : boolean;
    n       : integer;
  begin
    if (not hasThresh) or (options.RefineSteps <= 0) then
       exit;
    if not result.bracketFor (dir, lo, hi) then
       exit;   { never crossed on this side - an open interval, nothing to pin }

    for n := 1 to options.RefineSteps do
        begin
        if FCancelRequested then
           Break;

        { Close enough: further halving would report precision the inner fits do
          not have. }
        if Abs (hi - lo) <= Abs (centre) * 1E-6 then
           Break;

        { Geometric midpoint for a log-scaled parameter, matching how the walk
          spaced its own steps. }
        if useLog and (lo > 0) and (hi > 0) then
           mid := Exp ((Ln (lo) + Ln (hi)) / 2)
        else
           mid := (lo + hi) / 2;

        midObj := evalAt (mid, ok);
        result.addPoint (mid, midObj, ok);
        if not ok then
           Break;

        { Keep the half that still straddles the threshold. }
        if midObj <= threshold then
           lo := mid
        else
           hi := mid;
        end;
  end;

  { One side of the profile. dir is -1 downward, +1 upward. Walks outward from the
    fitted value toward the parameter's bound, re-fitting at each step.

    The step size ADAPTS to the objective rather than dividing the distance to the
    bound into equal parts. Equal parts was the first attempt and it does not work:
    the bound is wherever the user happened to put it, the objective can climb far
    faster than that, and on TwoStepSteadyState the very first step overshot the
    threshold ninefold - so each side stopped after one step, the profile had three
    points, and the interval came out at plus or minus 0.2% because it was
    interpolated between the centre and a point nine times too far out. The
    interval was not merely coarse, it was wrong, and confidently so.

    What it does instead: aim for each step to raise the objective by about a third
    of the threshold margin, so roughly three points land between the optimum and
    the crossing where they are actually needed. After each step the achieved rise
    is compared with that target and the step is grown or shrunk for the next one.
    Far out, where the objective is flat, the steps grow and cover ground quickly;
    near a sharp crossing they shrink and resolve it.

    Warm start is what keeps this affordable: every step leaves the other
    parameters at the solution the previous step found, so the next step is a small
    move away from it. Restarting from the original guesses would turn a local
    refinement into a fresh fit, and a profile into an afternoon. }
  procedure walk (dir : integer);
  var
    k         : integer;
    v, edge   : double;
    objective : double;
    prevObj   : double;
    ok        : boolean;
    span      : double;    { total distance to the bound, in working units }
    pos       : double;    { how far along that distance we are }
    stepSize  : double;    { in working units }
    targetRise : double;   { objective rise we are aiming for per step }
    rise      : double;
    logCentre : double;
    logEdge   : double;

    { Log units for a log-scaled parameter, plain units otherwise - the same
      distinction the fit itself makes. Even spacing in linear units on a
      parameter spanning two decades puts nearly every point in the top decade. }
    function valueAt (p : double) : double;
    begin
      if useLog then
         result := Exp (logCentre + p)
      else
         result := centre + p;
    end;

  begin
    if dir < 0 then
       edge := target0.LowerBound
    else
       edge := target0.UpperBound;

    if useLog then
       begin
       logCentre := Ln (centre);
       logEdge   := Ln (edge);
       span      := Abs (logEdge - logCentre);
       end
    else
       span := Abs (edge - centre);

    if span <= 0 then
       exit;

    { Put the other parameters back to the full-fit solution before each side, so
      the two directions are independent walks from the same origin rather than one
      continuous sweep carrying the first side's drift into the second. }
    for k := 0 to FParameters.Count - 1 do
        begin
        estimate := fitResult.findEstimate (FParameters[k].Id);
        if (estimate <> nil) and (FParameters[k] <> target0) then
           FParameters[k].InitialGuess := estimate.FittedValue;
        end;

    { A third of the margin per step aims for about three points between the
      optimum and the crossing. Without a threshold there is nothing to aim at, so
      fall back to even spacing. }
    if hasThresh and (threshold > best) then
       targetRise := (threshold - best) / 3
    else
       targetRise := 0;

    { Start small. The first step is the one that overshot before, and it is the
      only one with no measurement to size itself from. }
    stepSize := span / (options.StepsEachSide * 4);
    pos      := 0;
    prevObj  := best;

    for k := 1 to options.StepsEachSide do
        begin
        if FCancelRequested then
           Break;

        pos := pos + stepSize;
        if pos > span then
           pos := span;

        if dir < 0 then
           v := valueAt (-pos)
        else
           v := valueAt (pos);

        objective := evalAt (v, ok);
        result.addPoint (v, objective, ok);

        if Assigned (FOnProgress) then
           FOnProgress (k * dir, objective);

        { Reached the bound - there is nowhere further to go on this side, and the
          profile is legitimately open if it never crossed. }
        if pos >= span then
           Break;

        { Size the next step from what this one achieved. Growth is capped at 3x
          so a flat stretch cannot fling the walk straight past a crossing that
          begins just beyond it. }
        if ok and (targetRise > 0) then
           begin
           rise := objective - prevObj;
           if rise <= 0 then
              stepSize := stepSize * 3
           else if rise > 2 * targetRise then
              stepSize := stepSize * Max (0.25, targetRise / rise)
           else if rise < targetRise / 2 then
              stepSize := stepSize * Min (3.0, targetRise / Max (rise, targetRise * 1E-3));

           { Never so small that the walk stalls, never so large that it clears
             the whole remaining range in one go. }
           stepSize := EnsureRange (stepSize, span / 5000, span);
           prevObj  := objective;
           end;

        { Past the threshold by a comfortable margin: the crossing is bracketed
          and further steps only map a hill nobody needs. }
        if ok and hasThresh and (options.StopFactor > 0) and
           (objective > threshold * options.StopFactor) then
           Break;
        end;
  end;

begin
  result := nil;
  FLastError := '';

  target0 := FParameters.find (id);
  if (target0 = nil) or not target0.Fit then
     begin
     FLastError := Format ('%s is not one of the parameters being fitted.', [id]);
     exit;
     end;

  if IsInfinite (target0.LowerBound) or IsInfinite (target0.UpperBound) or
     IsNan (target0.LowerBound) or IsNan (target0.UpperBound) then
     begin
     FLastError := Format ('%s needs finite bounds - a profile is walked out to ' +
                           'them.', [id]);
     exit;
     end;

  estimate := fitResult.findEstimate (id);
  if estimate = nil then
     begin
     FLastError := Format ('The supplied fit has no estimate for %s.', [id]);
     exit;
     end;

  best      := fitResult.WeightedSumOfSquares;

  { A reference objective of zero or below is not a fit, it is a missing number,
    and a profile measured against it is meaningless - every real point lies above
    it, so the curve rises out of nothing and no threshold can be formed. That is
    precisely what a project saved without weightedSumOfSquares used to produce:
    a plausible-looking curve measured against nothing at all. Refused, with the
    remedy. }
  if (best <= 0) or IsNan (best) then
     begin
     FLastError := Format ('The fit result has no usable objective value for %s ' +
                           '(it reads %g), so there is nothing to measure a profile ' +
                           'against. This happens with a project saved by an older ' +
                           'build. Re-run the fit and profile again.', [id, best]);
     exit;
     end;
  hasThresh := profileThreshold (best, fitResult.DegreesOfFreedom,
                                 options.Confidence, threshold)
               and fitResult.HasDegreesOfFreedom;

  centre := estimate.FittedValue;
  result := TParameterProfile.Create (id, centre, best);
  result.Threshold    := threshold;
  result.HasThreshold := hasThresh;

  { So the report can state the confidence level and show the arithmetic behind
    the threshold instead of printing a bare number. }
  result.Confidence       := options.Confidence;
  result.DegreesOfFreedom := fitResult.DegreesOfFreedom;

  { The best fit is itself a point on the profile, and the one every other point
    is measured against. }
  result.addPoint (centre, best, true);

  useLog := target0.effectiveScale = psLog10;

  { Everything is put back afterwards: a profile is a measurement, not an edit.
    The user's ticks and guesses must look exactly as they did. }
  SetLength (savedFit,   FParameters.Count);
  SetLength (savedGuess, FParameters.Count);
  for i := 0 to FParameters.Count - 1 do
      begin
      savedFit[i]   := FParameters[i].Fit;
      savedGuess[i] := FParameters[i].InitialGuess;
      end;

  FCancelRequested := false;
  try
    { Held fixed at each profile value; everything else re-optimises around it.
      This is what makes it a PROFILE rather than a slice through the objective
      with the other parameters frozen - the difference between asking "how much
      worse is the best achievable fit" and "how much worse is this one fit". }
    target0.Fit := false;

    walk (-1);
    walk (+1);

    { finish twice, on purpose. The first pass sorts the points and establishes
      which pair straddles the threshold on each side; refine then bisects those
      brackets, adding points; the second pass re-reads the crossings from the
      finer sampling. }
    result.finish;
    refine (-1);
    refine (+1);
  finally
    for i := 0 to FParameters.Count - 1 do
        begin
        FParameters[i].Fit          := savedFit[i];
        FParameters[i].InitialGuess := savedGuess[i];
        end;
  end;

  result.finish;
end;


function TFittingEngine.runFitWithPolish (kind : TOptimizerKind;
                                          maxIterations : integer; tolerance : double;
                                          polish : boolean) : TFitResult;
var
  stage1  : TFitResult;
  errMsg  : string;
  summary : string;
  guesses : TArray<double>;
  i       : integer;
begin
  stage1 := runFit (kind, maxIterations, tolerance);

  { Nothing to polish from, or nothing to polish with. Polishing a
    Levenberg-Marquardt run with Levenberg-Marquardt would just repeat it. }
  if (not polish) or (kind = okLevenbergMarquardt) or (not stage1.Succeeded) then
     exit (stage1);

  { Asked BEFORE anything is disturbed, so a refusal costs nothing. }
  if not readyToFit (okLevenbergMarquardt, errMsg) then
     begin
     { Never a bare "skipped". The user ticked a box and did not get what they
       asked for, so this says what did not happen, why the method cannot do it,
       and what would make it possible - with their own numbers in it. The
       common case by far is more parameters than observations, which is worth
       spelling out because it is not obvious that a method can be blocked by
       having too much freedom rather than too little. }
     if FParameters.countSelected >= Length (FMeasurements) then
        stage1.PolishSkippedReason := Format (
          'The Levenberg-Marquardt polish was not run, and the result below is ' +
          'from %s alone.' + sLineBreak + sLineBreak +
          'You fitted %d parameters against %d observations. ' +
          'Levenberg-Marquardt works by solving equations built from the data, ' +
          'one per observation, and with more unknowns than equations at least ' +
          '%d directions are left completely unconstrained - it would return an ' +
          'arbitrary answer along them, and the standard errors would be ' +
          'meaningless rather than merely large.' + sLineBreak + sLineBreak +
          'To polish anyway: press "Use fitted as new guess" to keep the values ' +
          'just found, untick at least %d parameters so they stay fixed at those ' +
          'values, and run Levenberg-Marquardt on the rest.',
          [stage1.OptimizerName, FParameters.countSelected, Length (FMeasurements),
           FParameters.countSelected - Length (FMeasurements) + 1,
           FParameters.countSelected - Length (FMeasurements) + 1])
     else
        stage1.PolishSkippedReason := Format (
          'The Levenberg-Marquardt polish was not run, and the result below is ' +
          'from %s alone. %s',
          [stage1.OptimizerName, errMsg]);

     exit (stage1);
     end;

  summary := Format ('%s: weighted sum of squares %.6g after %d iteration(s), ' +
                     '%d evaluation(s)',
                     [stage1.OptimizerName, stage1.WeightedSumOfSquares,
                      stage1.Iterations, stage1.Evaluations]);

  { The polish has to START from stage one's solution, and runFit reads its
    starting point from the parameter table's guesses - so they are borrowed and
    put back. Without the restore, a two-stage run would quietly overwrite the
    guesses the user typed, which a one-stage run never does. }
  SetLength (guesses, FParameters.Count);
  for i := 0 to FParameters.Count - 1 do
      guesses[i] := FParameters[i].InitialGuess;

  try
    adoptFittedAsGuesses (stage1);
    result := runFit (okLevenbergMarquardt, maxIterations, tolerance);
  finally
    for i := 0 to FParameters.Count - 1 do
        FParameters[i].InitialGuess := guesses[i];
  end;

  { A polish that fails leaves the global result standing rather than replacing a
    good answer with a bad one. }
  if not result.Succeeded then
     begin
     stage1.PolishSkippedReason :=
       'The Levenberg-Marquardt polish did not succeed (' + result.StatusMessage +
       '), so the result below is from ' + stage1.OptimizerName + ' alone.';
     FreeAndNil (result);
     exit (stage1);
     end;

  result.PolishedFrom := summary;
  stage1.Free;
end;


function TFittingEngine.runFit (kind : TOptimizerKind;
                                maxIterations : integer; tolerance : double) : TFitResult;
var
  errMsg     : string;
  i, c, r, s : integer;
  guess      : TArray<double>;
  lower      : TArray<double>;
  upper      : TArray<double>;
  fittedValues : TArray<double>;
  residuals  : TArray<TArray<double>>;
  observed   : TArray<TArray<double>>;
  finalCurve : TModelCurve;
  watch      : TStopwatch;
  parameter  : TFitParameter;
  estimate   : TParameterEstimate;
  ds         : TFitDataSet;
  setStats   : TArray<TDataSetFitStats>;
  setNames   : TArray<string>;
  setBase    : TArray<integer>;
  poolMsg    : string;              { spec S11.1f, why the process pool was refused }

  { Accumulated in a local and assigned once. Adding into the property would read
    it back through a getter that has a fallback, which is how the total came out
    doubled. }
  weightedTotal : double;
  base       : integer;
begin
  result := TFitResult.Create;
  result.OptimizerName := optimizerKindToString (kind);

  if not readyToFit (kind, errMsg) then
     begin
     result.StatusMessage := errMsg;
     exit;
     end;

  FCancelRequested   := false;
  FFailedEvaluations := 0;

  { Spec S11.1b. Only a population method can use more than one instance: it
    evaluates a whole generation of independent trial vectors at once, which is
    the thing that parallelises. Levenberg-Marquardt and Nelder-Mead advance one
    point at a time, so extra instances would cost load time and buy nothing.

    Spec S11.1e. AllowThreadParallel, which is off by default, because the
    in-process thread pool is a measured net loss while libroadrunner's failing
    integration has to be serialised. "Parallel" now reaches the user through
    worker PROCESSES instead - see below - and those are decided after the
    optimizer exists, because the decision needs to know how big the run is.

    Set before prepareRun, which is what builds the thread pool. }
  FParallel    := (kind in GlobalOptimizerKinds) and FParallelRequested
                  and FAllowThreadParallel;
  FWorkerCount := chosenWorkerCount;

  FProcessesUsed   := 0;
  FProcessPoolMs   := 0;
  FProcessPoolNote := '';

  if not prepareRun (guess, lower, upper, errMsg) then
     begin
     result.StatusMessage := errMsg;
     exit;
     end;

  watch := TStopwatch.StartNew;
  try
    { The residual vector is exactly as long as the measurement plan - summed
      over every active set, not one of them. }
    FOptimizer := createOptimizer (kind, Length (FMeasurements), Length (FFittedIndices));

    { Set here and cleared in the matching finally: this is precisely the window
      in which worker threads may be inside the objective. Not from prepareRun,
      even though the pool exists by then - the final residual pass after the
      optimizer returns is single-threaded and legitimately needs to simulate on
      the engine's own model, so it must not be locked out of it. }
    FFitInProgress := true;
    try
      FOptimizer.setResidualFunction (residualsFor);
      FOptimizer.setProgressCallback (optimizerProgress);
      FOptimizer.setBounds (lower, upper);
      FOptimizer.setTuningParameter ('maxIterations', maxIterations);
      FOptimizer.setTuningParameter ('tolerance', tolerance);

      { Spec S11.1b. The adapter turns this into TGlobalOptimizerOptions.Parallel.
        FParallel, not FParallelRequested: it is already false for a method that
        cannot use it, and it reflects the pool that actually got built. Sending 1
        with a pool of one would be harmless but dishonest. }
      if FParallel and (FWorkerCount > 1) then
         FOptimizer.setTuningParameter ('parallel', 1)
      else
         FOptimizer.setTuningParameter ('parallel', 0);

      { THE number that stops the application dying, and the reason it is sent
        rather than left to the optimizer to guess.

        residualsFor leases one simulator instance per evaluation and BLOCKS when
        they are all out. A population method that launches one task per member
        therefore parks (population - instances) threads inside the cost
        function - 198 of them on the 144-parameter B2 fit - and TThreadPool
        answers blocked threads by creating more. Measured: 48 threads against a
        two-instance pool, then the process vanished with no exception, no
        dialog and no Delphi error code.

        FWorkerCount is exactly how many concurrent evaluations this engine can
        serve, so the optimizer partitions the population into that many lanes
        and nothing ever waits on the semaphore. }
      FOptimizer.setTuningParameter ('maxParallel', FWorkerCount);

      { Spec S11.2a. Passed through rather than left to the adapter's constants, so
        a project that recorded them reproduces the same search. Harmless for the
        local methods, which ignore keys they do not read. }
      { Spec S11.2b. Only Levenberg-Marquardt reads this; the others ignore a key
        they do not know. It sets the finite-difference step for the Jacobian,
        which on an ill-conditioned problem decides the whole path the fit
        takes. }
      FOptimizer.setTuningParameter ('derivativeStep', FDerivativeStep);

      FOptimizer.setTuningParameter ('seed', FSeed);
      FOptimizer.setTuningParameter ('stallGenerations', FStallGenerations);
      FOptimizer.setTuningParameter ('populationSize', FPopulationSize);

      { Spec S11.1f. Worker PROCESSES, decided here rather than in prepareRun
        because the decision needs the optimizer: how many members a generation
        has and how many generations there may be are what say whether a ten-second
        pool start-up earns itself back.

        Every failure below is a fallback, never an error. The pool is an
        optimisation; a fit that cannot have one runs in this process at serial
        speed and returns the same answer. }
      if processPoolWanted (kind, guess) then
         if buildProcessPool (poolMsg) then
            begin
            FProcessPoolNote :=
              Format ('Evaluated on %d worker processes (%0.1f s to start them).',
                      [FProcessesUsed, FProcessPoolMs / 1000]);

            { A method reference, wrapped: TBatchCostFunction is an anonymous type
              and a method pointer will not assign to it directly. }
            TGlobalOptimizerAdapter (FOptimizer).BatchCost :=
              function (const xs : TArray<TArray<double>>;
                        var fs : TArray<double>; n : integer) : boolean
              begin
                result := self.evaluateGenerationByProcesses (xs, fs, n);
              end;
            end
         else
            FProcessPoolNote := poolMsg;

      FOptimizer.execute (guess);

      result.Succeeded     := FOptimizer.Status in [osConverged, osMaxIterations, osCancelled];
      result.Converged     := FOptimizer.Converged;
      result.StatusMessage := FOptimizer.StatusMessage;
      result.Iterations    := FOptimizer.Iterations;
      result.Evaluations   := FOptimizer.Evaluations;
      { Spec S13.6. The optimizer minimised the WEIGHTED sum, so that is what its
        best value is. computeStatistics later overwrites SumOfSquares with the
        unweighted sum in data units; the weighted figure has to be kept
        separately or the number the fit was actually steered by is lost. Both
        are set here so a run that exits before computeStatistics still reports
        something sensible. }
      result.WeightedSumOfSquares := FOptimizer.BestValue;
      result.SumOfSquares         := FOptimizer.BestValue;

      { Back to model units. The optimizer reports its solution in the space it
        searched, so a log-scaled parameter comes back as log10 of its value and
        must be converted before anyone sees it. }
      fittedValues := FScaleMap.ToModel (FOptimizer.Parameters);

      for i := 0 to High (FFittedIndices) do
          begin
          parameter := FParameters[FFittedIndices[i]];
          estimate  := result.addEstimate (parameter.Id, parameter.InitialGuess,
                                           fittedValues[i]);
          { LM only (spec Q2); Nelder-Mead leaves HasStandardErrors False. }
          if FOptimizer.HasStandardErrors then
             begin
             { The covariance was formed in search space too, so for a
               log-scaled parameter the raw figure is an error in log10 units.
               Convert by the delta method (spec S14.3) so the results table
               stays in model units and comparable across parameters. The true
               interval is multiplicative and so asymmetric; a single symmetric
               error is what the table shows, as it always has. }
             if FScaleMap.Scales[i] = psLog10 then
                estimate.StandardError := StdErrorToLinear (fittedValues[i],
                                                            FOptimizer.StandardError[i])
             else
                estimate.StandardError := FOptimizer.StandardError[i];
             estimate.HasStandardError := true;
             end;
          end;

      { FR-18b. The correlation matrix follows the fitted-parameter order, which
        is the order estimates were just added in, so it drops straight in.
        Correlations are dimensionless and are left in the space the fit ran in -
        converting them would mean nothing. }
      if FOptimizer.HasStandardErrors then
         result.setCorrelation (FOptimizer.Correlation);

      { Leave the model holding the solution so the plot redraws on it - but
        only if that solution is real. When every trial vector failed to
        simulate, the optimizer's "best" point is whatever nonsense it started
        from, and writing it back would leave the user's model unusable with no
        obvious way back. }
      { FModel explicitly: the solution belongs on the ENGINE's instance, which
        the preview and the plot read, not on whichever pool worker happened to
        evaluate it last. }
      if FOptimizer.BestValue < MaxDouble then
         applyTrialParameters (FModel, FOptimizer.Parameters)
      else
         begin
         applyInitialGuesses;
         result.Succeeded     := false;
         result.StatusMessage := 'The model could not be simulated at any of the ' +
                                 'parameter values tried. Check the initial guesses.';
         end;
    finally
      FFitInProgress := false;

      { Before the optimizer, which holds the closure that reaches back into this
        engine, and inside the same finally as everything else this run owns: the
        workers are child processes and an exception on the way out must not
        strand them. }
      freeProcessPool;
      FreeAndNil (FOptimizer);
    end;
  except
    on E: Exception do
       begin
       result.Succeeded     := false;
       result.StatusMessage := 'The fit failed: ' + E.Message;
       exit;
       end;
  end;
  result.ElapsedMs := watch.ElapsedMilliseconds;

  if not result.Succeeded then
     exit;

  { Residuals at the solution. The model is already holding it (see above), so
    the parameters must not be re-applied - doing so would evaluate at the
    initial guesses and report the wrong SSR entirely.

    Spec S13.5. Every active set is walked, so the per-dataset breakdown can be
    reported. Spec S13 step 4: the residual columns of all of them are kept, and
    setNames/setBase below record where each set's block starts so the plot can
    read any set's residuals rather than assuming the first. }
  SetLength (setStats, Length (FActiveSets));
  SetLength (setNames, Length (FActiveSets));
  SetLength (setBase,  Length (FActiveSets));
  SetLength (residuals, 0);
  SetLength (observed, 0);

  for s := 0 to High (FActiveSets) do
      begin
      ds := FActiveSets[s];

      setStats[s].Name                 := ds.Name;
      setStats[s].PointCount           := 0;
      setStats[s].SumOfSquares         := 0;
      setStats[s].WeightedSumOfSquares := 0;
      setStats[s].RMSE                 := 0;

      { Recorded before the curve is attempted, and before the `continue` below,
        so a set that fails to simulate still has a base and a name. Its block is
        then empty, which residualColumn reports as "no residuals" rather than
        silently sliding every later set's columns up by one place. }
      setNames[s] := ds.Name;
      setBase[s]  := Length (residuals);

      finalCurve := observationCurve (ds, false);
      if finalCurve = nil then
         continue;

      try
        { Every set's columns are appended to one pair of jagged arrays, so the
          headline statistics cover the whole problem rather than whichever set
          happened to be first. computeStatistics walks all columns and knows
          nothing of dataset boundaries, so this needs no change there.

          Set 0's columns come first, which is what keeps the residual plot -
          still one dataset at a time - reading the right ones. Storing them per
          dataset properly waits for the plot work, where there is something to
          draw them on. }
        base := setBase[s];   { the same number, named once above }
        SetLength (residuals, base + ds.ColumnCount);
        SetLength (observed,  base + ds.ColumnCount);

        for c := 0 to ds.ColumnCount - 1 do
            begin
            if not finalCurve.hasSeries (c) then
               continue;
            SetLength (residuals[base + c], ds.PointCount);
            SetLength (observed[base + c], ds.PointCount);
            for r := 0 to ds.PointCount - 1 do
                begin
                observed[base + c][r] := ds.Columns[c].Values[r];
                if ds.isMissing (c, r) then
                   residuals[base + c][r] := NaN
                else
                   begin
                   residuals[base + c][r] :=
                     ds.Columns[c].Values[r] - finalCurve.Y[c][r];

                   { Both sums are kept, because they answer different questions
                     and diverge as soon as the weighting stops being uniform.

                     Unweighted, in data units: feeds RMSE below and matches the
                     headline SumOfSquares that computeStatistics forms the same
                     way, so the per-set figures decompose it exactly.

                     Weighted (spec S13.6): the contribution this set made to
                     what the optimizer actually minimised, and therefore what
                     Share is worked out from. }
                   setStats[s].SumOfSquares := setStats[s].SumOfSquares
                                               + Sqr (residuals[base + c][r]);
                   setStats[s].WeightedSumOfSquares :=
                     setStats[s].WeightedSumOfSquares
                     + Sqr (residuals[base + c][r] * ds.weightAt (c, r));
                   Inc (setStats[s].PointCount);
                   end;
                end;
            end;

        if setStats[s].PointCount > 0 then
           setStats[s].RMSE := Sqrt (setStats[s].SumOfSquares / setStats[s].PointCount);
      finally
        finalCurve.Free;
      end;
      end;

  { Spec S13.6. Recomputed from the residuals at the solution, summing the
    per-set weighted figures, rather than left as the optimizer's best value.

    The two are the same number to about fifteen digits but not bit-identical:
    the optimizer's figure came from whichever trial vector it last evaluated,
    while everything else here is formed from a fresh evaluation at the solution.
    That tiny difference matters because "are the weighted and unweighted sums
    the same?" is the test for whether weighting did anything - and with uniform
    weights the answer has to be an exact yes, or the results pane reports a
    weighted total that is really just rounding noise. }
  weightedTotal := 0;
  for s := 0 to High (setStats) do
      weightedTotal := weightedTotal + setStats[s].WeightedSumOfSquares;
  result.WeightedSumOfSquares := weightedTotal;

  result.setResiduals (residuals);

  { Spec S13 step 4. Always, even for one dataset - the plot needs the boundaries
    in every case, and for a single set they are the trivial ones. }
  result.setDataSetLayout (setNames, setBase);

  result.computeStatistics (observed);

  { Carried whenever there is a set at all. It used to be withheld for a single
    dataset on the grounds that it would only repeat the headline numbers - no
    longer true now that the per-set figures include a weighted sum the headline
    does not, and the dataset list wants a share to show even when there is one
    entry. }
  if Length (FActiveSets) > 0 then
     result.setDataSetStats (setStats);

  if FFailedEvaluations > 0 then
     result.StatusMessage := result.StatusMessage +
       Format (' (%d trial parameter set(s) could not be simulated and were rejected.)',
               [FFailedEvaluations]);

  { Spec S11.1b. The copies are dead weight once the run is over - a full
    compiled model each - and holding them would also leave stale instances
    behind if the user then edits the model. Worker 0 is the engine's own model
    and survives, still holding the solution. }
  freeWorkerPool;
end;


procedure TFittingEngine.applyResultToParameters (fitResult : TFitResult);
var
  i        : integer;
  estimate : TParameterEstimate;
begin
  for i := 0 to FParameters.Count - 1 do
      begin
      estimate := fitResult.findEstimate (FParameters[i].Id);
      if estimate = nil then
         continue;

      FParameters[i].FittedValue := estimate.FittedValue;
      FParameters[i].StdError    := estimate.StandardError;
      FParameters[i].HasResult   := true;
      end;
end;


procedure TFittingEngine.adoptFittedAsGuesses (fitResult : TFitResult);
var
  i        : integer;
  estimate : TParameterEstimate;
begin
  for i := 0 to FParameters.Count - 1 do
      begin
      estimate := fitResult.findEstimate (FParameters[i].Id);
      if estimate <> nil then
         FParameters[i].InitialGuess := estimate.FittedValue;
      end;
end;

end.
