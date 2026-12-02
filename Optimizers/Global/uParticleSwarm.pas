unit uParticleSwarm;

{ Particle Swarm Optimization with Clerc's constriction factor and a global-best
  (gbest) topology.

  Each particle carries a position and a velocity. Every step the velocity is
  pulled toward the particle's own best-so-far (cognitive term) and the swarm's
  best-so-far (social term), scaled by the constriction factor χ that guarantees
  convergence without ad-hoc inertia tuning. Positions are clamped to the box and
  velocities capped at half the range per axis so the swarm cannot fling itself
  out of bounds.

  The constriction coefficients (χ = 0.72984 from φ = c1 + c2 = 4.1, c1 = c2 =
  2.05) are the standard published values, so - like jDE - there is nothing for a
  novice to tune (spec §11.1).

  Dependency-free (only uGlobalOptimizerTypes + uPRNG), so it compiles unchanged
  into both OptimizerBench and the app. }

interface

uses
  uGlobalOptimizerTypes;

type
  TParticleSwarm = class (TInterfacedObject, IGlobalOptimizer)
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
  Chi = 0.72984;   { Clerc constriction factor }
  Cc  = 2.05;      { cognitive and social coefficients (c1 = c2); φ = 4.1 }
  VMaxFraction = 0.5;   { velocity cap as a fraction of each axis' range }

function TParticleSwarm.Name : string;
begin
  Result := 'Particle Swarm (constriction)';
end;


{ A swarm is smaller than a DE population - it carries per-particle memory
  (personal best and velocity) and gains less from sheer numbers - so five per
  dimension, capped at 50. Two is the structural floor: a swarm of one has
  nothing social to be attracted to. }
function TParticleSwarm.PopulationFor (dim : Integer) : Integer;
begin
  Result := EnsureRange (5 * dim, 20, 50);
  if Result < 2 then
     Result := 2;
end;


function TParticleSwarm.Minimize (const cost : TCostFunction; const bounds : TBounds;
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
  pos, vel, pbest : TArray<TDoubleArray>;
  pbestCost : TArray<double>;
  curCost : TArray<double>;
  gbest  : TDoubleArray;
  gbestCost : double;
  range  : TDoubleArray;
  prevBest : double;
  vmax, r1, r2 : double;
  cancelled : Boolean;

  { Evaluate every particle's current position - the parallelisable step. All
    RNG use (position updates) happens serially outside this, so serial and
    parallel runs are identical for a given seed and differ only in time. }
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

    { Spec S11.1f. The whole generation in one piece when the caller can take it
      that way - the same hook and the same reason as TDifferentialEvolution.
      evaluate. Tried first, fallen back on if it declines. }
    if Assigned (options.BatchCost) then
       if options.BatchCost (src, dst, n) then
          exit;

    if not options.Parallel then
       begin
       for k := 0 to n - 1 do
           dst[k] := fn (src[k]);
       exit;
       end;

    { LANES, not one task per particle - the same change and the same reason as
      TDifferentialEvolution.evaluate; see TGlobalOptimizerOptions.MaxParallel.
      A swarm's population is smaller (5 x dim clamped to 50) so it was less
      likely to reach the failure, but the pathology is identical and so is the
      remedy. }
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
  if NP < 2 then
     NP := 2;

  budget := options.MaxEvaluations;
  if budget <= 0 then budget := MaxInt;
  maxGen := options.MaxGenerations;
  if maxGen <= 0 then maxGen := MaxInt;

  SetLength (range, dim);
  for j := 0 to dim - 1 do
      range[j] := bounds.Upper[j] - bounds.Lower[j];

  SetLength (pos, NP);
  SetLength (vel, NP);
  SetLength (pbest, NP);
  SetLength (pbestCost, NP);
  SetLength (curCost, NP);

  { Initialise: random positions and small random velocities, evaluated as one
    batch; then personal bests and the global best. }
  for i := 0 to NP - 1 do
      begin
      pos[i] := bounds.RandomPoint (rng);
      SetLength (vel[i], dim);
      for j := 0 to dim - 1 do
          vel[i][j] := rng.NextInRange (-0.1, 0.1) * range[j];
      end;
  evaluate (pos, curCost, NP);
  evals := NP;

  gbestCost := Infinity;
  SetLength (gbest, dim);
  for i := 0 to NP - 1 do
      begin
      pbest[i]     := Copy (pos[i]);
      pbestCost[i] := curCost[i];
      if curCost[i] < gbestCost then
         begin
         gbestCost := curCost[i];
         gbest     := Copy (pos[i]);
         end;
      end;

  cancelled := false;
  stall     := 0;
  gen       := 0;

  while (evals < budget) and (gen < maxGen)
        and (gbestCost > options.TargetCost + options.TargetTol) do
        begin
        prevBest := gbestCost;

        { Move every particle serially (all RNG here), using the generation-start
          gbest - the synchronous PSO update. }
        for i := 0 to NP - 1 do
            for j := 0 to dim - 1 do
                begin
                r1 := rng.NextFloat;
                r2 := rng.NextFloat;
                vel[i][j] := Chi * (vel[i][j]
                             + Cc * r1 * (pbest[i][j] - pos[i][j])
                             + Cc * r2 * (gbest[j]    - pos[i][j]));

                vmax := VMaxFraction * range[j];
                vel[i][j] := EnsureRange (vel[i][j], -vmax, vmax);

                pos[i][j] := pos[i][j] + vel[i][j];

                { Clamp to the box; kill the velocity component that hit a wall so
                  the particle does not press against it. }
                if pos[i][j] < bounds.Lower[j] then
                   begin pos[i][j] := bounds.Lower[j]; vel[i][j] := 0; end
                else if pos[i][j] > bounds.Upper[j] then
                   begin pos[i][j] := bounds.Upper[j]; vel[i][j] := 0; end;
                end;

        { The one parallelisable step. }
        evaluate (pos, curCost, NP);
        Inc (evals, NP);

        for i := 0 to NP - 1 do
            if curCost[i] < pbestCost[i] then
               begin
               pbest[i]     := Copy (pos[i]);
               pbestCost[i] := curCost[i];
               if curCost[i] < gbestCost then
                  begin
                  gbestCost := curCost[i];
                  gbest     := Copy (pos[i]);
                  end;
               end;

        Inc (gen);

        if prevBest - gbestCost <= 1E-12 then Inc (stall) else stall := 0;
        if (options.StallGenerations > 0) and (stall >= options.StallGenerations) then
           Break;

        if Assigned (progress) then
           if not progress (gen, gbestCost, gbest) then
              begin cancelled := true; Break; end;
        end;

  Result.BestParams  := Copy (gbest);
  Result.BestCost    := gbestCost;
  Result.Evaluations := evals;
  Result.Generations := gen;
  Result.Converged   := (not cancelled) and
                        (gbestCost <= options.TargetCost + options.TargetTol);
  if cancelled then Result.Message := 'cancelled' else Result.Message := '';
end;

end.
