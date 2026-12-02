unit uLevenbergBaseline;

{ A self-contained Levenberg-Marquardt least-squares optimizer, wrapped in random
  restarts, used purely as a BASELINE in OptimizerBench.

  Why it is here and not the app's uMarquardt: the point is a clean, comparable
  reference, so this is a compact standalone LM with a finite-difference Jacobian
  and its own tiny linear solver - no coupling to the app's optimizer stack.

  Why multi-start: LM is a local method - from one starting point it converges to
  the nearest basin. To compare it fairly against the global optimizers on a
  success-rate basis, it is restarted from fresh random points until the shared
  evaluation budget is spent, keeping the best result. That is also how one would
  actually use LM as a poor-man's global optimizer, so the comparison is honest.

  Evaluation counting matches the global optimizers: one residual-vector call =
  one evaluation (≈ one simulation in the app), including the n perturbations the
  finite-difference Jacobian costs per iteration. This is what makes the eval and
  timing columns comparable across all optimizers - and what shows why LM's
  per-iteration cost grows with the parameter count. }

interface

uses
  uGlobalOptimizerTypes;

type
  TLevenbergMarquardt = class (TInterfacedObject, IResidualOptimizer)
  public
    function Name : string;
    function Minimize (const residuals : TResidualFunction; residualCount : Integer;
                       const bounds : TBounds; const options : TGlobalOptimizerOptions;
                       const progress : TOptimizerProgress = nil) : TOptimizerResult;
  end;

implementation

uses
  System.Math, uPRNG;

const
  MaxLocalIters = 200;
  MaxLambdaTries = 12;

function TLevenbergMarquardt.Name : string;
begin
  Result := 'Levenberg-Marquardt (multi-start, baseline)';
end;


{ Gaussian elimination with partial pivoting; solves A x = b in place, leaving
  the solution in b. Returns False if A is singular. n is small (<= parameter
  count), so this is more than adequate. }
function solveInPlace (var A : TArray<TArray<double>>; var b : TArray<double>; n : Integer) : Boolean;
var
  i, j, k, p : Integer;
  maxv, f, s : double;
  tmpRow     : TArray<double>;
  tmpB       : double;
begin
  Result := true;
  for k := 0 to n - 1 do
      begin
      p    := k;
      maxv := Abs (A[k][k]);
      for i := k + 1 to n - 1 do
          if Abs (A[i][k]) > maxv then
             begin maxv := Abs (A[i][k]); p := i; end;

      if maxv < 1E-300 then
         Exit (false);

      if p <> k then
         begin
         tmpRow := A[p]; A[p] := A[k]; A[k] := tmpRow;
         tmpB   := b[p]; b[p] := b[k]; b[k] := tmpB;
         end;

      for i := k + 1 to n - 1 do
          begin
          f := A[i][k] / A[k][k];
          for j := k to n - 1 do
              A[i][j] := A[i][j] - f * A[k][j];
          b[i] := b[i] - f * b[k];
          end;
      end;

  for i := n - 1 downto 0 do
      begin
      s := b[i];
      for j := i + 1 to n - 1 do
          s := s - A[i][j] * b[j];
      b[i] := s / A[i][i];
      end;
end;


function TLevenbergMarquardt.Minimize (const residuals : TResidualFunction; residualCount : Integer;
                                       const bounds : TBounds; const options : TGlobalOptimizerOptions;
                                       const progress : TOptimizerProgress = nil) : TOptimizerResult;
var
  rng      : TRandom;
  n, m     : Integer;
  budget   : Integer;
  evals    : Integer;
  restarts : Integer;
  i, j, k  : Integer;
  it, tries : Integer;
  x, r, rp, xnew, rnew : TDoubleArray;
  g, delta : TDoubleArray;
  Jac      : TArray<TArray<double>>;
  A        : TArray<TArray<double>>;
  b        : TDoubleArray;
  cost, costnew, lambda, h, v : double;
  best     : double;
  bestX    : TDoubleArray;
  cancelled, accepted : Boolean;

  { Evaluate residuals at xx into rr, return the sum of squares, count the call. }
  function evalR (const xx : TDoubleArray; var rr : TDoubleArray) : double;
  var t : Integer;
  begin
    residuals (xx, rr);
    Result := 0;
    for t := 0 to High (rr) do
        Result := Result + Sqr (rr[t]);
    Inc (evals);
  end;

begin
  rng.Seed (options.Seed);
  n := bounds.Dim;

  budget := options.MaxEvaluations;
  if budget <= 0 then budget := MaxInt;

  evals    := 0;
  restarts := 0;
  best     := Infinity;
  SetLength (bestX, n);
  cancelled := false;

  while (evals < budget) and (best > options.TargetCost + options.TargetTol) do
        begin
        { A fresh random start - this is the "restart" in multi-start. }
        x    := bounds.RandomPoint (rng);
        cost := evalR (x, r);
        m    := Length (r);
        lambda := 1E-3;

        it := 0;
        while (evals < budget) and (it < MaxLocalIters) do
              begin
              { Finite-difference Jacobian, m x n. }
              SetLength (Jac, m, n);
              for j := 0 to n - 1 do
                  begin
                  h := 1E-6 * (1 + Abs (x[j]));
                  xnew := Copy (x);
                  xnew[j] := xnew[j] + h;
                  evalR (xnew, rp);
                  for i := 0 to m - 1 do
                      Jac[i][j] := (rp[i] - r[i]) / h;
                  if evals >= budget then Break;
                  end;

              { Gradient g = J^T r. }
              SetLength (g, n);
              for i := 0 to n - 1 do
                  begin
                  v := 0;
                  for k := 0 to m - 1 do
                      v := v + Jac[k][i] * r[k];
                  g[i] := v;
                  end;

              { Try LM steps, growing lambda until one reduces the cost. }
              costnew  := cost;   { defined even if no step is ever accepted }
              accepted := false;
              tries    := 0;
              SetLength (A, n, n);
              SetLength (b, n);
              repeat
                { A = J^T J + lambda * diag(J^T J);  b = -g. }
                for i := 0 to n - 1 do
                    for j := 0 to n - 1 do
                        begin
                        v := 0;
                        for k := 0 to m - 1 do
                            v := v + Jac[k][i] * Jac[k][j];
                        A[i][j] := v;
                        end;
                for i := 0 to n - 1 do
                    A[i][i] := A[i][i] + lambda * A[i][i];
                for i := 0 to n - 1 do
                    b[i] := -g[i];

                if solveInPlace (A, b, n) then
                   begin
                   delta := b;
                   xnew  := bounds.Clamp (x);
                   for i := 0 to n - 1 do
                       xnew[i] := xnew[i] + delta[i];
                   xnew    := bounds.Clamp (xnew);
                   costnew := evalR (xnew, rnew);
                   if costnew < cost then
                      begin
                      accepted := true;
                      lambda   := Max (lambda * 0.7, 1E-12);
                      end
                   else
                      lambda := lambda * 3;
                   end
                else
                   lambda := lambda * 3;

                Inc (tries);
              until accepted or (tries >= MaxLambdaTries) or (evals >= budget)
                    or (lambda > 1E12);

              if not accepted then
                 Break;   { local run has stalled at a minimum }

              x := xnew;
              r := rnew;
              if cost - costnew <= 1E-14 * (1 + cost) then
                 begin cost := costnew; Break; end;
              cost := costnew;

              Inc (it);
              if cost <= options.TargetCost + options.TargetTol then
                 Break;
              end;

        if cost < best then
           begin best := cost; bestX := Copy (x); end;

        Inc (restarts);
        if Assigned (progress) then
           if not progress (restarts, best, bestX) then
              begin cancelled := true; Break; end;
        end;

  Result.BestParams  := bestX;
  Result.BestCost    := best;
  Result.Evaluations := evals;
  Result.Generations := restarts;
  Result.Converged   := (not cancelled) and
                        (best <= options.TargetCost + options.TargetTol);
  if cancelled then Result.Message := 'cancelled' else Result.Message := '';
end;

end.
