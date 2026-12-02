unit uRandomSearchBaseline;

{ A uniform random-search "optimizer": sample points uniformly in the box, keep
  the best. It optimizes nothing intelligently - that is the point. It exists to

    1. exercise the whole IGlobalOptimizer contract and the reporting harness
       before any real algorithm is written, and
    2. serve as the floor baseline: a real global optimizer must comfortably beat
       random search, and the harness will show by how much.

  A stronger local baseline (Levenberg-Marquardt / Nelder-Mead) is added later
  via each benchmark's residual form; until then this proves the plumbing. }

interface

uses
  uGlobalOptimizerTypes;

type
  TRandomSearch = class (TInterfacedObject, IGlobalOptimizer)
  public
    function Name : string;
    function PopulationFor (dim : Integer) : Integer;
    function Minimize (const cost : TCostFunction; const bounds : TBounds;
                       const options : TGlobalOptimizerOptions;
                       const progress : TOptimizerProgress = nil) : TOptimizerResult;
  end;

implementation

uses
  uPRNG;

function TRandomSearch.Name : string;
begin
  Result := 'Random search (baseline)';
end;


{ Random search has no population - it samples one point at a time - so there is
  no generation to batch and nothing for a caller to size work against. }
function TRandomSearch.PopulationFor (dim : Integer) : Integer;
begin
  Result := 1;
end;


function TRandomSearch.Minimize (const cost : TCostFunction; const bounds : TBounds;
                                 const options : TGlobalOptimizerOptions;
                                 const progress : TOptimizerProgress = nil) : TOptimizerResult;
var
  rng    : TRandom;
  budget : Integer;
  x      : TDoubleArray;
  c      : double;
  i      : Integer;
begin
  rng.Seed (options.Seed);

  budget := options.MaxEvaluations;
  if budget <= 0 then
     budget := 10000;

  Result.BestParams  := bounds.RandomPoint (rng);
  Result.BestCost    := cost (Result.BestParams);
  Result.Evaluations := 1;
  Result.Converged   := false;

  i := 1;
  while i < budget do
        begin
        x := bounds.RandomPoint (rng);
        c := cost (x);
        Inc (i);

        if c < Result.BestCost then
           begin
           Result.BestCost   := c;
           Result.BestParams := x;
           end;

        if Result.BestCost <= options.TargetCost + options.TargetTol then
           begin
           Result.Converged := true;
           Break;
           end;

        { One "generation" per sample here; report every 500 so a caller-supplied
          progress callback can still cancel. }
        if Assigned (progress) and (i mod 500 = 0) then
           if not progress (i, Result.BestCost, Result.BestParams) then
              Break;
        end;

  Result.Evaluations := i;
  Result.Generations := i;
  Result.Message     := '';
end;

end.
