unit uMarquardt;

{ Levenberg-Marquardt for the vector objective (spec S3.1 / S4 Design B, M5).

  Provenance: the EnzymeFitting optimizer this vendors from (..\..\EnzymeFitting\
  uMarquard.pas, left untouched) is the classic scalar curve-fit LM - it walks
  the data points calling a y = f(x, params) objective once per point and
  accumulates the alpha/beta normal-equation matrices by hand. That shape does
  not fit a simulation-based residual, where one objective call is a whole
  simulation. This is a fresh implementation on the Design B contract:

    - The objective returns the residual vector for the whole dataset in one
      call. LM builds its Jacobian by finite-differencing that vector, so a
      single iteration costs 1 + (differencing) simulations, not one per point.
    - Damped Gauss-Newton step: (JtJ + lambda diag(JtJ)) delta = -Jt r, with the
      standard accept/reject lambda schedule.
    - Covariance-based standard errors (spec Q2), the reason LM exists in v1:
      at the solution, cov = (SSR / dof) * (JtJ)^-1 and the standard error of
      each parameter is sqrt of its diagonal. This matches the default
      convention of gnuplot and scipy.optimize.curve_fit (absolute_sigma=False):
      the covariance is scaled by the reduced chi-square, so the errors are
      meaningful even when the data carried no explicit error bars.

    - Bounds (FR-10) are honoured by clamping the accepted step and by choosing
      finite-difference directions that stay inside the box.

  Jacobian note: central differences are used in the interior (markedly better
  Hessian, hence better error bars) and one-sided differences at a bound. }

interface

Uses
  System.SysUtils, System.Math,
  uOptimizerBase, uLinearAlgebra;

const
  LM_DEFAULT_MAX_ITERATIONS = 200;
  LM_DEFAULT_TOLERANCE      = 1E-8;

  { Fractional step for the finite-difference Jacobian. }
  LM_DEFAULT_DERIV_STEP     = 1E-4;

  LM_INITIAL_LAMBDA         = 1E-3;
  LM_LAMBDA_UP              = 10.0;
  LM_LAMBDA_DOWN            = 10.0;
  LM_LAMBDA_MAX             = 1E12;
  LM_LAMBDA_MIN             = 1E-12;

type
  TMarquardt = class (TOptimizerBase)
    private
      FResiduals : TArray<double>;   { residuals at the current FParameters }

      { Column k of the Jacobian d(residual)/d(param k), bound-aware. }
      procedure jacobianColumn (const params, baseResiduals : TArray<double>;
                                k : integer; var column : TArray<double>);
      function  buildJacobian (const params, baseResiduals : TArray<double>) : TMatrix2;

      { JtJ (n x n) and the gradient Jt*r (n). }
      procedure normalEquations (const jacobian : TMatrix2; const residuals : TArray<double>;
                                 out jtj : TMatrix2; out gradient : TArray<double>);

      procedure computeStandardErrors (finalSSR : double);
      function  vectorAdd (const a, b : TArray<double>) : TArray<double>;
    public
      constructor Create (residualCount, parameterCount : integer); override;

      function execute (const initialGuess : TArray<double>) : double; override;
  end;

implementation

constructor TMarquardt.Create (residualCount, parameterCount : integer);
begin
  inherited Create (residualCount, parameterCount);

  { Least-squares only, which is why it lives here and not in TOptimizerBase.
    With fewer observations than parameters the normal equations this method
    solves are rank-deficient, and the covariance behind the standard errors is
    meaningless. A scalar-objective method (Nelder-Mead, PSO, DE) has no such
    requirement and must not be blocked by one. }
  if residualCount < parameterCount then
     raise EOptimizerException.CreateFmt (
       'There are %d observation(s) but %d parameter(s) to fit; Levenberg-Marquardt ' +
       'needs at least as many observations as parameters.',
       [residualCount, parameterCount]);

  setTuningParameter ('maxIterations', LM_DEFAULT_MAX_ITERATIONS);
  setTuningParameter ('tolerance', LM_DEFAULT_TOLERANCE);
  setTuningParameter ('derivativeStep', LM_DEFAULT_DERIV_STEP);
end;


function TMarquardt.vectorAdd (const a, b : TArray<double>) : TArray<double>;
var
  i : integer;
begin
  SetLength (result, Length (a));
  for i := 0 to High (a) do
      result[i] := a[i] + b[i];
end;


procedure TMarquardt.jacobianColumn (const params, baseResiduals : TArray<double>;
                                     k : integer; var column : TArray<double>);
var
  frac      : double;
  h         : double;
  plus      : TArray<double>;
  minus     : TArray<double>;
  resPlus   : TArray<double>;
  resMinus  : TArray<double>;
  canUp     : boolean;
  canDown   : boolean;
  i         : integer;
  denom     : double;
  okPlus    : double;
  okMinus   : double;
begin
  frac := getTuningParameterDouble ('derivativeStep', LM_DEFAULT_DERIV_STEP);

  h := Abs (params[k]) * frac;
  if h < frac then
     h := frac;   { absolute floor for a (near-)zero parameter }

  SetLength (column, FResidualCount);

  { A finite-difference point is only usable if it stays in the box AND the
    model can be simulated there (a failed simulation comes back as MaxDouble). }
  canUp   := params[k] + h <= FUpperBounds[k];
  canDown := params[k] - h >= FLowerBounds[k];

  plus  := Copy (params);
  minus := Copy (params);

  if canUp and canDown then
     begin
     { Central difference in the interior - the accurate case. }
     plus[k]  := params[k] + h;
     minus[k] := params[k] - h;
     SetLength (resPlus, FResidualCount);
     SetLength (resMinus, FResidualCount);
     okPlus  := evaluateResiduals (plus, resPlus);
     okMinus := evaluateResiduals (minus, resMinus);

     if (okPlus < MaxDouble) and (okMinus < MaxDouble) then
        begin
        denom := 2 * h;
        for i := 0 to FResidualCount - 1 do
            column[i] := (resPlus[i] - resMinus[i]) / denom;
        exit;
        end;

     { One side failed to simulate; fall back to whichever side worked. }
     if okPlus < MaxDouble then
        begin
        for i := 0 to FResidualCount - 1 do
            column[i] := (resPlus[i] - baseResiduals[i]) / h;
        exit;
        end;
     if okMinus < MaxDouble then
        begin
        for i := 0 to FResidualCount - 1 do
            column[i] := (baseResiduals[i] - resMinus[i]) / h;
        exit;
        end;

     { Neither side simulable - treat the column as locally flat. The damping
       floor in execute keeps the normal-equation matrix non-singular. }
     for i := 0 to FResidualCount - 1 do
         column[i] := 0;
     exit;
     end;

  { At (or near) a bound: one-sided in the feasible direction. }
  if canUp then
     begin
     plus[k] := params[k] + h;
     SetLength (resPlus, FResidualCount);
     okPlus := evaluateResiduals (plus, resPlus);
     if okPlus < MaxDouble then
        for i := 0 to FResidualCount - 1 do
            column[i] := (resPlus[i] - baseResiduals[i]) / h
     else
        for i := 0 to FResidualCount - 1 do column[i] := 0;
     end
  else if canDown then
     begin
     minus[k] := params[k] - h;
     SetLength (resMinus, FResidualCount);
     okMinus := evaluateResiduals (minus, resMinus);
     if okMinus < MaxDouble then
        for i := 0 to FResidualCount - 1 do
            column[i] := (baseResiduals[i] - resMinus[i]) / h
     else
        for i := 0 to FResidualCount - 1 do column[i] := 0;
     end
  else
     { The box is narrower than one step - the parameter is effectively pinned. }
     for i := 0 to FResidualCount - 1 do
         column[i] := 0;
end;


function TMarquardt.buildJacobian (const params, baseResiduals : TArray<double>) : TMatrix2;
var
  k, i   : integer;
  column : TArray<double>;
begin
  { Stored transposed-in as rows = residuals, cols = parameters. }
  SetLength (result, FResidualCount);
  for i := 0 to FResidualCount - 1 do
      SetLength (result[i], FParameterCount);

  for k := 0 to FParameterCount - 1 do
      begin
      jacobianColumn (params, baseResiduals, k, column);
      for i := 0 to FResidualCount - 1 do
          result[i][k] := column[i];
      end;
end;


procedure TMarquardt.normalEquations (const jacobian : TMatrix2; const residuals : TArray<double>;
                                      out jtj : TMatrix2; out gradient : TArray<double>);
var
  i, j, r : integer;
  sum     : double;
begin
  jtj := zeroMatrix (FParameterCount);
  SetLength (gradient, FParameterCount);

  for j := 0 to FParameterCount - 1 do
      begin
      { gradient[j] = sum_r J[r][j] * residual[r] }
      sum := 0;
      for r := 0 to FResidualCount - 1 do
          sum := sum + jacobian[r][j] * residuals[r];
      gradient[j] := sum;

      { symmetric JtJ }
      for i := 0 to j do
          begin
          sum := 0;
          for r := 0 to FResidualCount - 1 do
              sum := sum + jacobian[r][i] * jacobian[r][j];
          jtj[i][j] := sum;
          jtj[j][i] := sum;
          end;
      end;
end;


{ cov = (SSR / dof) * (JtJ)^-1 ; standard error k = sqrt(cov[k][k]). See the
  unit header for why the reduced-chi-square scaling is applied. }
procedure TMarquardt.computeStandardErrors (finalSSR : double);
var
  jacobian : TMatrix2;
  jtj      : TMatrix2;
  gradient : TArray<double>;
  cov      : TMatrix2;
  dof      : integer;
  sigma2   : double;
  variance : double;
  k, j     : integer;
  denom    : double;
begin
  FHasStandardErrors := false;
  SetLength (FCorrelation, 0);
  for k := 0 to FParameterCount - 1 do
      FStandardErrors[k] := 0;

  jacobian := buildJacobian (FParameters, FResiduals);
  normalEquations (jacobian, FResiduals, jtj, gradient);

  if not invertMatrix (jtj, cov) then
     { Singular normal equations mean the data does not constrain the
       parameters (practical non-identifiability); report no errors rather
       than a bogus number. }
     exit;

  dof := FResidualCount - FParameterCount;
  if dof < 1 then
     dof := 1;
  sigma2 := finalSSR / dof;

  for k := 0 to FParameterCount - 1 do
      begin
      variance := sigma2 * cov[k][k];
      if (variance < 0) or IsNan (variance) or IsInfinite (variance) then
         begin
         { A negative diagonal means the inverse is numerically unreliable. }
         exit;
         end;
      FStandardErrors[k] := Sqrt (variance);
      end;

  { The parameter correlation matrix (FR-18b). corr[i][j] = cov[i][j] /
    sqrt(cov[i][i]*cov[j][j]); the sigma2 scaling cancels, so it is read
    straight off the covariance. Diagonal is 1 by construction; off-diagonals
    near +/-1 flag two parameters the data cannot tell apart. }
  SetLength (FCorrelation, FParameterCount);
  for k := 0 to FParameterCount - 1 do
      begin
      SetLength (FCorrelation[k], FParameterCount);
      for j := 0 to FParameterCount - 1 do
          begin
          denom := Sqrt (cov[k][k] * cov[j][j]);
          if (denom > 0) and not IsNan (denom) and not IsInfinite (denom) then
             FCorrelation[k][j] := cov[k][j] / denom
          else if k = j then
             FCorrelation[k][j] := 1.0
          else
             FCorrelation[k][j] := 0.0;
          end;
      end;

  FHasStandardErrors := true;
end;


function TMarquardt.execute (const initialGuess : TArray<double>) : double;
var
  maxIterations : integer;
  tolerance     : double;
  lambda        : double;
  ssr           : double;
  trialSSR      : double;
  jacobian      : TMatrix2;
  jtj           : TMatrix2;
  gradient      : TArray<double>;
  damped        : TMatrix2;
  negGradient   : TArray<double>;
  step          : TArray<double>;
  trial         : TArray<double>;
  trialResiduals : TArray<double>;
  iter          : integer;
  j             : integer;
  accepted      : boolean;
  reduced       : boolean;
  diagFloor     : double;
  gradientNorm  : double;
begin
  if Length (initialGuess) <> FParameterCount then
     raise EOptimizerException.CreateFmt (
       'The initial guess has %d value(s) but %d parameter(s) are being fitted.',
       [Length (initialGuess), FParameterCount]);

  maxIterations := getTuningParameterInteger ('maxIterations', LM_DEFAULT_MAX_ITERATIONS);
  tolerance     := getTuningParameterDouble ('tolerance', LM_DEFAULT_TOLERANCE);

  FStop        := false;
  FIterations  := 0;
  FEvaluations := 0;
  FStatus      := osNotRun;
  FHasStandardErrors := false;

  FParameters := clampToBounds (initialGuess);
  SetLength (FResiduals, FResidualCount);
  ssr := evaluateResiduals (FParameters, FResiduals);
  FBestValue := ssr;

  if IsInfinite (ssr) or (ssr >= MaxDouble) then
     begin
     FStatus        := osFailed;
     FStatusMessage := 'The model could not be simulated at the initial guess.';
     exit (FBestValue);
     end;

  lambda  := LM_INITIAL_LAMBDA;
  FStatus := osMaxIterations;

  SetLength (trialResiduals, FResidualCount);

  while FIterations < maxIterations do
        begin
        jacobian := buildJacobian (FParameters, FResiduals);
        normalEquations (jacobian, FResiduals, jtj, gradient);

        { A vanishing gradient is the true stationarity test: LM has nowhere to
          go. Scale-free enough for a small problem. }
        gradientNorm := 0;
        for j := 0 to FParameterCount - 1 do
            gradientNorm := Max (gradientNorm, Abs (gradient[j]));
        if gradientNorm <= tolerance then
           begin
           FStatus := osConverged;
           break;
           end;

        SetLength (negGradient, FParameterCount);
        for j := 0 to FParameterCount - 1 do
            negGradient[j] := -gradient[j];

        { Inner loop: raise lambda until a step reduces the SSR (or we give up). }
        accepted := false;
        reduced  := false;
        repeat
          damped := copyMatrix (jtj);
          for j := 0 to FParameterCount - 1 do
              begin
              { Marquardt diagonal scaling with an absolute floor so a flat
                direction (zero diagonal) still yields an invertible matrix. }
              diagFloor := Max (jtj[j][j], 1e-12);
              damped[j][j] := jtj[j][j] + lambda * diagFloor;
              end;

          if solveLinearSystem (damped, negGradient, step) then
             begin
             trial    := clampToBounds (vectorAdd (FParameters, step));
             trialSSR := evaluateResiduals (trial, trialResiduals);

             if trialSSR < ssr then
                begin
                { The relative decrease is the convergence measure. }
                reduced  := (ssr - trialSSR) <= tolerance * (ssr + tolerance);
                FParameters := trial;
                FResiduals  := Copy (trialResiduals);
                ssr         := trialSSR;
                FBestValue  := ssr;
                lambda := lambda / LM_LAMBDA_DOWN;
                if lambda < LM_LAMBDA_MIN then
                   lambda := LM_LAMBDA_MIN;
                accepted := true;
                end
             else
                lambda := lambda * LM_LAMBDA_UP;
             end
          else
             lambda := lambda * LM_LAMBDA_UP;   { singular even damped - push harder }

          if lambda > LM_LAMBDA_MAX then
             break;

          if FStop then
             break;
        until accepted;

        Inc (FIterations);

        if not accepted then
           begin
           { No downhill step exists within the damping range: a (local)
             minimum. The gradient test above would catch a true stationary
             point; getting here means the step is below what the objective can
             resolve, which is convergence for practical purposes. }
           FStatus := osConverged;
           break;
           end;

        if reduced then
           begin
           FStatus := osConverged;
           break;
           end;

        if not keepGoing (FIterations, ssr, FParameters) then
           begin
           FStatus := osCancelled;
           break;
           end;
        end;

  { Standard errors at the solution the model is now holding. }
  computeStandardErrors (ssr);

  case FStatus of
    osConverged :
      FStatusMessage := Format ('Converged after %d iterations.', [FIterations]);
    osCancelled :
      FStatusMessage := Format ('Cancelled after %d iterations.', [FIterations]);
    osMaxIterations :
      FStatusMessage := Format ('Reached the iteration limit (%d) without converging.',
                                [maxIterations]);
  end;

  result := FBestValue;
end;

end.
