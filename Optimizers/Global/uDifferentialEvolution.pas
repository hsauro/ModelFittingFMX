unit uDifferentialEvolution;

{ Self-adaptive Differential Evolution (jDE, Brest et al. 2006), strategy
  DE/rand/1/bin.

  DE mutates each member by adding a scaled difference of two others to a third
  (rand/1), then binomially crosses that mutant with the member; the trial
  replaces the member only if it is at least as good. Classic DE makes the user
  choose the scale factor F and crossover rate CR - the main reason plain DE is
  fiddly. jDE removes that: each member carries its own F and CR, occasionally
  re-randomised, and a member's values survive only when they produced an
  accepted trial - so good control parameters propagate on their own. Nothing for
  a novice to tune (spec §11.1).

  Dependency-free (only uGlobalOptimizerTypes + uPRNG), so it compiles unchanged
  into both OptimizerBench and the app. }

interface

uses
  uGlobalOptimizerTypes;

type
  TDifferentialEvolution = class (TInterfacedObject, IGlobalOptimizer)
  public
    function Name : string;
    function PopulationFor (dim : Integer) : Integer;
    function Minimize (const cost : TCostFunction; const bounds : TBounds;
                       const options : TGlobalOptimizerOptions;
                       const progress : TOptimizerProgress = nil) : TOptimizerResult;
  end;

implementation

uses
  System.Math, System.SysUtils, System.Threading, uPRNG;

const
  { jDE self-adaptation constants (the paper's recommended values). F is drawn
    into [Fl, Fl+Fu]; CR into [0,1]. Tau1/Tau2 are the per-member re-randomise
    probabilities. }
  Fl   = 0.1;
  Fu   = 0.9;
  Tau1 = 0.1;
  Tau2 = 0.1;

function TDifferentialEvolution.Name : string;
begin
  Result := 'Differential Evolution (jDE)';
end;


{ Ten members per dimension is the usual DE rule of thumb; the floor keeps the
  differential mutation meaningful on a one- or two-parameter problem and the
  ceiling stops a 144-parameter fit from proposing 1440 simulations a
  generation. The 4 is structural, not a preference: DE/rand/1 needs the member
  plus three distinct others. }
function TDifferentialEvolution.PopulationFor (dim : Integer) : Integer;
begin
  Result := EnsureRange (10 * dim, 20, 200);
  if Result < 4 then
     Result := 4;
end;


function TDifferentialEvolution.Minimize (const cost : TCostFunction; const bounds : TBounds;
                                          const options : TGlobalOptimizerOptions;
                                          const progress : TOptimizerProgress = nil) : TOptimizerResult;
var
  rng    : TRandom;
  dim    : Integer;
  NP     : Integer;
  budget : Integer;
  maxGen : Integer;
  evals  : Integer;
  gen    : Integer;
  stall  : Integer;
  i, j   : Integer;
  r1, r2, r3 : Integer;
  jrand  : Integer;
  bestIdx : Integer;
  pop    : TArray<TDoubleArray>;
  fit    : TArray<double>;
  F, CR  : TArray<double>;
  trials    : TArray<TDoubleArray>;   { one trial per member, built this generation }
  trialFit  : TArray<double>;
  trialF, trialCR : TArray<double>;
  tr     : TDoubleArray;
  Fi, CRi : double;
  prevBest : double;
  cancelled : Boolean;

  { A distinct index in [0, NP) that is not `exclude`. NP >= 4 below guarantees
    the three distinct picks the strategy needs exist. }
  function pickOther (exclude : Integer) : Integer;
  begin
    repeat
      Result := rng.NextInt (NP);
    until Result <> exclude;
  end;

  { Evaluate an array of vectors into an array of costs - the parallelisable
    step. Serial and parallel take the SAME path everywhere else (the population
    is built serially with the RNG below), so the two produce identical results
    for a given seed and differ only in time. The cost function must be
    thread-safe, which the analytic benchmarks and a per-worker-cloned simulation
    both are. }
  procedure evaluate (const xs : TArray<TDoubleArray>; var fs : TArray<double>; n : Integer);
  var
    k     : Integer;
    lanes : Integer;
    dst : TArray<double>;         { local aliases: anonymous methods cannot }
    src : TArray<TDoubleArray>;   { capture const/var params, but these are }
    fn  : TCostFunction;          { reference types sharing the same storage }
  begin
    dst := fs;
    src := xs;
    fn  := cost;

    { Spec S11.1f. The whole generation in one piece, if the caller can take it
      that way - for the fitting engine that means handing it to a pool of worker
      PROCESSES, which is the only arrangement that actually goes faster (S11.1e:
      threads measured 1.0x, processes 7.8x).

      Tried FIRST and fallen back on rather than switched between: an evaluator
      that returns False has written nothing, so re-evaluating every member below
      is correct and not merely safe. That fallback is why a worker process dying
      mid-fit slows a run down instead of ending it. }
    if Assigned (options.BatchCost) then
       if options.BatchCost (src, dst, n) then
          exit;

    if not options.Parallel then
       begin
       for k := 0 to n - 1 do
           dst[k] := fn (src[k]);
       exit;
       end;

    { LANES, not one task per population member. See TGlobalOptimizerOptions.
      MaxParallel for why: one task per member launched 200 concurrent calls
      against a cost function that could serve a handful, the rest blocked
      inside it, TThreadPool kept adding threads to compensate, and the process
      died. Here the number of concurrent calls is exactly the number the caller
      said it can serve.

      Each lane walks a stride - lane 0 takes 0, L, 2L... - so every slot is
      written by exactly one lane and the results are identical to the serial
      loop above. A stride rather than a contiguous block because population
      members vary hugely in how long they take to evaluate (an unstable trial
      vector fails fast), and striding spreads that unevenness across lanes
      instead of leaving one lane with all the slow ones. }
    lanes := options.MaxParallel;
    if lanes <= 0 then
       lanes := CPUCount;   { System.CPUCount, so this unit needs no System.Classes }
    lanes := EnsureRange (lanes, 1, n);

    TParallel.For (0, lanes - 1,
      procedure (lane : Integer)
      var
        idx : Integer;
      begin
        idx := lane;
        while idx < n do
              begin
              dst[idx] := fn (src[idx]);
              Inc (idx, lanes);
              end;
      end);
  end;

begin
  rng.Seed (options.Seed);
  dim := bounds.Dim;

  NP := options.PopulationSize;
  if NP <= 0 then
     NP := PopulationFor (dim);
  if NP < 4 then
     NP := 4;   { DE/rand/1 needs the member plus three distinct others }

  budget := options.MaxEvaluations;
  if budget <= 0 then budget := MaxInt;
  maxGen := options.MaxGenerations;
  if maxGen <= 0 then maxGen := MaxInt;

  SetLength (pop, NP);
  SetLength (fit, NP);
  SetLength (F, NP);
  SetLength (CR, NP);
  SetLength (trials, NP);
  SetLength (trialFit, NP);
  SetLength (trialF, NP);
  SetLength (trialCR, NP);

  { Initial population, uniformly in the box; evaluated as one batch. }
  for i := 0 to NP - 1 do
      begin
      pop[i] := bounds.RandomPoint (rng);
      F[i]   := 0.5;   { seed values; self-adaptation takes over immediately }
      CR[i]  := 0.9;
      end;
  evaluate (pop, fit, NP);
  evals := NP;

  bestIdx := 0;
  for i := 1 to NP - 1 do
      if fit[i] < fit[bestIdx] then
         bestIdx := i;

  Result.BestParams := Copy (pop[bestIdx]);
  Result.BestCost   := fit[bestIdx];
  cancelled := false;
  stall     := 0;
  gen       := 0;

  while (evals < budget) and (gen < maxGen)
        and (Result.BestCost > options.TargetCost + options.TargetTol) do
        begin
        prevBest := Result.BestCost;

        { Build the whole generation's trials serially (all RNG use is here, so
          the run stays reproducible regardless of how the evaluation is
          scheduled). Synchronous update: every trial is formed from the
          generation-start population. }
        for i := 0 to NP - 1 do
            begin
            if rng.NextFloat < Tau1 then Fi  := Fl + rng.NextFloat * Fu else Fi  := F[i];
            if rng.NextFloat < Tau2 then CRi := rng.NextFloat           else CRi := CR[i];

            r1 := pickOther (i);
            repeat r2 := pickOther (i) until r2 <> r1;
            repeat r3 := pickOther (i) until (r3 <> r1) and (r3 <> r2);

            SetLength (tr, dim);
            jrand := rng.NextInt (dim);
            for j := 0 to dim - 1 do
                if (rng.NextFloat < CRi) or (j = jrand) then
                   tr[j] := pop[r1][j] + Fi * (pop[r2][j] - pop[r3][j])
                else
                   tr[j] := pop[i][j];

            trials[i]   := bounds.Reflect (tr);
            trialF[i]   := Fi;
            trialCR[i]  := CRi;
            end;

        { The one parallelisable step. }
        evaluate (trials, trialFit, NP);
        Inc (evals, NP);

        { Greedy selection; a successful trial's F/CR are kept. }
        for i := 0 to NP - 1 do
            if trialFit[i] <= fit[i] then
               begin
               pop[i] := Copy (trials[i]);
               fit[i] := trialFit[i];
               F[i]   := trialF[i];
               CR[i]  := trialCR[i];
               if trialFit[i] < Result.BestCost then
                  begin
                  Result.BestCost   := trialFit[i];
                  Result.BestParams := Copy (trials[i]);
                  end;
               end;

        Inc (gen);

        if prevBest - Result.BestCost <= 1E-12 then Inc (stall) else stall := 0;
        if (options.StallGenerations > 0) and (stall >= options.StallGenerations) then
           Break;

        if Assigned (progress) then
           if not progress (gen, Result.BestCost, Result.BestParams) then
              begin cancelled := true; Break; end;
        end;

  Result.Evaluations := evals;
  Result.Generations := gen;
  Result.Converged   := (not cancelled) and
                        (Result.BestCost <= options.TargetCost + options.TargetTol);
  if cancelled then Result.Message := 'cancelled' else Result.Message := '';
end;

end.
