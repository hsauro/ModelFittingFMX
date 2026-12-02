unit uProfileLikelihood;

{ Profile likelihood (spec S11.2).

  What it is, in one paragraph. Fix one parameter at a value it did not choose,
  re-optimise every other parameter, and record how much worse the fit gets.
  Repeat across a range of values and you have a curve: objective against that
  parameter. The curve is the answer. A sharp valley means the data pins the
  parameter down; a flat floor means the data does not constrain it at all and
  any value in that stretch fits equally well.

  Why it is worth more than a standard error. A standard error comes from the
  curvature at the optimum and assumes the objective is a parabola there, which
  makes it symmetric by construction. Real kinetic parameters are not symmetric -
  a rate constant can often go up by a factor of ten and barely up at all
  downwards - and a covariance estimate cannot say so. Worse, it cannot
  distinguish "well determined" from "the curvature happens to be non-zero at
  this point of an otherwise flat valley". The profile shows both directly.

  This unit holds the data and the arithmetic only. Driving it - fixing a
  parameter, re-running the fit - belongs to TFittingEngine, which owns the
  parameter table and runFit. Keeping the two apart means the threshold rules
  below can be tested without a model. }

interface

Uses
  System.SysUtils, System.Math, System.Generics.Collections;

type
  { One point on a profile: the value the parameter was pinned at, and the best
    objective the remaining parameters could reach with it held there. }
  TProfilePoint = record
    Value     : double;
    Objective : double;

    { False when the inner fit failed at this value - the model would not
      simulate, or the optimizer gave up. The point is kept rather than dropped
      so a gap in the curve is visible instead of being silently interpolated
      over. }
    Usable    : boolean;
  end;

  { Where a profile crosses the confidence threshold on one side. }
  TProfileBound = record
    Value    : double;

    { False when the profile never rose to the threshold on this side before
      running out of range. That is the signature of practical
      non-identifiability: the parameter can go on moving without the fit
      getting meaningfully worse, and the interval is OPEN, not merely wide.
      Reporting an open bound as a number would be the single most misleading
      thing this feature could do. }
    Found    : boolean;
  end;

  TParameterProfile = class (TObject)
    private
      FId          : string;
      FBestValue   : double;   { the fitted value the profile was centred on }
      FBestObjective : double;
      FThreshold   : double;
      FHasThreshold : boolean;
      FPoints      : TList<TProfilePoint>;
      FLower       : TProfileBound;
      FUpper       : TProfileBound;
      FMessage     : string;

      { Set when some point on the profile fitted BETTER than the fit this
        profile was centred on.

        That is not a rounding artefact and it is not a defect in the profiling:
        it means the reference fit was not at a minimum. Pinning the parameter
        somewhere else and re-optimising the rest found a lower objective than
        the original optimizer ever reached.

        It matters because it invalidates the interval. The threshold is computed
        from the reference objective, so if that objective is not the best
        available then the threshold is too low and the interval too narrow.
        Reporting the interval anyway would be reporting a confident answer built
        on a fit that had not converged. }
      FFoundBetter     : boolean;
      FBetterValue     : double;
      FBetterObjective : double;

      { Carried so the report can STATE the confidence level and show where the
        threshold came from, rather than printing a bare number the reader has to
        take on trust. Someone reading "threshold 1.68043" has no way to know it
        means "95%" unless the profile says so. }
      FConfidence       : double;
      FDegreesOfFreedom : integer;

      function getCount : integer;
      function getPoint (index : integer) : TProfilePoint;
    public
      constructor Create (const id : string; bestValue, bestObjective : double);
      destructor  Destroy; override;

      procedure addPoint (value, objective : double; usable : boolean);

      { Sorts the points by value and works out where the curve crosses the
        threshold on each side. Safe to call more than once - the engine calls it
        after the walk to establish a bracket, refines that bracket by adding
        points, then calls it again to re-read the crossing from the finer set. }
      procedure finish;

      { The tightest pair of evaluated points straddling the threshold on one
        side: dir < 0 below the fitted value, dir > 0 above. False when the
        profile never crossed on that side, which is the open-interval case and
        nothing to refine.

        loValue is the one still fitting acceptably, hiValue the one that does
        not; loValue is not necessarily the smaller number, since on the downward
        side it is the larger. }
      function  bracketFor (dir : integer;
                            out loValue, hiValue : double) : boolean;

      { True when the data constrains this parameter on both sides. }
      function  isIdentifiable : boolean;

      { A plain-language verdict, for the report. }
      function  verdict : string;

      property Id             : string  read FId;
      property BestValue      : double  read FBestValue;
      property BestObjective  : double  read FBestObjective;

      { The objective above which the fit is judged significantly worse. }
      property Threshold      : double  read FThreshold  write FThreshold;
      property HasThreshold   : boolean read FHasThreshold write FHasThreshold;

      property Count          : integer read getCount;
      property Points[index : integer] : TProfilePoint read getPoint; default;
      { True when the profile found a better fit than its own reference - see the
        field comment. The interval, if any, should not be trusted. }
      { The confidence level these bounds are for, e.g. 0.95, and the degrees of
        freedom the threshold was computed from. }
      property Confidence       : double  read FConfidence write FConfidence;
      property DegreesOfFreedom : integer read FDegreesOfFreedom
                                          write FDegreesOfFreedom;

      { The chi-square value behind the threshold, so a report can show the
        arithmetic instead of asserting the result. }
      function  chiSquareUsed : double;

      property FoundBetter     : boolean read FFoundBetter;
      property BetterValue     : double  read FBetterValue;
      property BetterObjective : double  read FBetterObjective;

      property LowerBound     : TProfileBound read FLower;
      property UpperBound     : TProfileBound read FUpper;
      property Message        : string read FMessage write FMessage;
  end;

  TProfileOptions = record
    { Points either side of the fitted value. The cost of a profile is
      2 x StepsEachSide inner fits, so this is the main speed control. }
    StepsEachSide : integer;

    { Stop walking outward once the objective has passed the threshold by this
      factor. The interval is already bracketed by then and every further step
      is spent climbing a hill nobody needs mapped. 0 disables the early stop. }
    StopFactor    : double;

    { Confidence level for the threshold, e.g. 0.95. }
    Confidence    : double;

    { Bisection steps used to pin down each crossing once the walk has bracketed
      it. 0 disables refinement, and then the crossing is only as accurate as the
      spacing of the walk's samples happened to be - which made the reported
      interval depend on StepsEachSide, an eightfold difference between 4 and 12
      on TwoStepSteadyState. Each step is one more inner fit, and bisection halves
      the bracket every time, so eight steps narrow it 256-fold. }
    RefineSteps   : integer;

    class function Default : TProfileOptions; static;
  end;

{ The objective above which a fit counts as significantly worse than the best
  one, for a likelihood-ratio test on ONE parameter.

  For a least-squares objective with the residual variance estimated from the
  fit, the standard rule is

      threshold = bestObjective * (1 + chi2(1, alpha) / degreesOfFreedom)

  which is the chi-square approximation to the F test, and is what the
  established profile-likelihood tools use. chi2(1, 0.95) = 3.8415.

  Returns False when there is no threshold to be had: no degrees of freedom
  (more parameters than observations - B2 as published), or a best objective of
  zero. The profile is still worth plotting in that case; it simply cannot be
  turned into an interval, and saying so is better than inventing one. }
function profileThreshold (bestObjective : double; degreesOfFreedom : integer;
                           confidence : double; out threshold : double) : boolean;

{ chi-square quantile for one degree of freedom. Only the handful of confidence
  levels anyone asks for, because a general inverse-chi-square is a lot of
  numerical machinery to carry for three constants. Falls back to the 95% value
  for anything unrecognised. }
function chiSquareOneDF (confidence : double) : double;

implementation

Uses
  System.Generics.Defaults;

// ---------------------------------------------------------------------------

function chiSquareOneDF (confidence : double) : double;
begin
  if SameValue (confidence, 0.68, 1E-6) then
     result := 1.0        { one standard error, for comparison with covariance }
  else if SameValue (confidence, 0.90, 1E-6) then
     result := 2.7055
  else if SameValue (confidence, 0.99, 1E-6) then
     result := 6.6349
  else
     result := 3.8415;    { 95%, the default }
end;


function profileThreshold (bestObjective : double; degreesOfFreedom : integer;
                           confidence : double; out threshold : double) : boolean;
begin
  threshold := 0;
  result    := false;

  if (degreesOfFreedom < 1) or (bestObjective <= 0) or IsNan (bestObjective) then
     exit;

  threshold := bestObjective *
               (1 + chiSquareOneDF (confidence) / degreesOfFreedom);
  result    := true;
end;

// ---------------------------------------------------------------------------

class function TProfileOptions.Default : TProfileOptions;
begin
  result.StepsEachSide := 12;
  result.StopFactor    := 4.0;
  result.Confidence    := 0.95;
  result.RefineSteps   := 8;
end;

// ---------------------------------------------------------------------------

constructor TParameterProfile.Create (const id : string;
                                      bestValue, bestObjective : double);
begin
  inherited Create;
  FId            := id;
  FBestValue     := bestValue;
  FBestObjective := bestObjective;
  FPoints        := TList<TProfilePoint>.Create;
  FHasThreshold  := false;
  FLower.Found   := false;
  FUpper.Found   := false;
  FFoundBetter   := false;
  FConfidence    := 0.95;
  FDegreesOfFreedom := 0;
end;


function TParameterProfile.chiSquareUsed : double;
begin
  result := chiSquareOneDF (FConfidence);
end;


destructor TParameterProfile.Destroy;
begin
  FPoints.Free;
  inherited;
end;


procedure TParameterProfile.addPoint (value, objective : double; usable : boolean);
var
  p : TProfilePoint;
begin
  p.Value     := value;
  p.Objective := objective;
  p.Usable    := usable;
  FPoints.Add (p);
end;


function TParameterProfile.getCount : integer;
begin
  result := FPoints.Count;
end;


function TParameterProfile.getPoint (index : integer) : TProfilePoint;
begin
  result := FPoints[index];
end;


{ Walks outward from the fitted value in each direction looking for the first
  crossing of the threshold, and interpolates linearly between the two points
  that straddle it.

  Linear interpolation between adjacent steps is deliberate. The profile is
  sampled coarsely - a dozen points a side - and fitting a curve through them to
  find a more precise crossing would dress up a sampling artefact as precision.
  The honest answer is "between these two values", and the midpoint of a linear
  interpolation says that without over-claiming. }
procedure TParameterProfile.finish;
var
  i    : integer;
  a, b : TProfilePoint;
  t    : double;
  tol  : double;
begin
  FPoints.Sort (TComparer<TProfilePoint>.Construct (
    function (const l, r : TProfilePoint) : integer
    begin
      result := CompareValue (l.Value, r.Value);
    end));

  { Did any point beat the fit this profile is measured against, by enough to
    matter? Checked before anything else, because it changes how the rest should
    be read.

    "Enough to matter" is measured against the THRESHOLD MARGIN, not by a fixed
    epsilon. What a too-high reference does is shift the threshold, and therefore
    the interval; an improvement worth a small fraction of the margin moves the
    crossing points by a correspondingly small amount and is not worth
    invalidating an answer over. Optimizers routinely stop a few hundredths of a
    per cent short of the true minimum, and on B2 every profile does - calling
    each of those "not at a minimum" would fire the alarm so often it would stop
    being read. }
  if FHasThreshold and (FThreshold > FBestObjective) then
     tol := (FThreshold - FBestObjective) * 0.1
  else
     tol := Abs (FBestObjective) * 1E-3;

  FFoundBetter := false;
  for i := 0 to FPoints.Count - 1 do
      if FPoints[i].Usable and
         (FPoints[i].Objective < FBestObjective - tol) then
         if (not FFoundBetter) or (FPoints[i].Objective < FBetterObjective) then
            begin
            FFoundBetter     := true;
            FBetterValue     := FPoints[i].Value;
            FBetterObjective := FPoints[i].Objective;
            end;

  FLower.Found := false;
  FUpper.Found := false;
  if not FHasThreshold then
     exit;

  { Downward: from the fitted value toward smaller values, the last crossing
    encountered walking left is the interval's lower edge. }
  for i := FPoints.Count - 1 downto 1 do
      begin
      a := FPoints[i - 1];
      b := FPoints[i];
      if (b.Value > FBestValue) or not a.Usable or not b.Usable then
         continue;

      if (a.Objective > FThreshold) and (b.Objective <= FThreshold) then
         begin
         if a.Objective <> b.Objective then
            t := (FThreshold - b.Objective) / (a.Objective - b.Objective)
         else
            t := 0;
         FLower.Value := b.Value + t * (a.Value - b.Value);
         FLower.Found := true;
         Break;
         end;
      end;

  for i := 0 to FPoints.Count - 2 do
      begin
      a := FPoints[i];
      b := FPoints[i + 1];
      if (a.Value < FBestValue) or not a.Usable or not b.Usable then
         continue;

      if (a.Objective <= FThreshold) and (b.Objective > FThreshold) then
         begin
         if b.Objective <> a.Objective then
            t := (FThreshold - a.Objective) / (b.Objective - a.Objective)
         else
            t := 0;
         FUpper.Value := a.Value + t * (b.Value - a.Value);
         FUpper.Found := true;
         Break;
         end;
      end;
end;


function TParameterProfile.bracketFor (dir : integer;
                                       out loValue, hiValue : double) : boolean;
var
  i    : integer;
  a, b : TProfilePoint;
begin
  result   := false;
  loValue  := 0;
  hiValue  := 0;
  if not FHasThreshold then
     exit;

  { Points are in ascending value order after finish. Walking outward from the
    centre, the first pair that straddles the threshold is the tightest bracket
    available - anything further out is beyond the crossing. }
  if dir < 0 then
     begin
     for i := FPoints.Count - 1 downto 1 do
         begin
         a := FPoints[i - 1];
         b := FPoints[i];
         if (b.Value > FBestValue) or not a.Usable or not b.Usable then
            continue;
         if (a.Objective > FThreshold) and (b.Objective <= FThreshold) then
            begin
            loValue := b.Value;    { still acceptable }
            hiValue := a.Value;    { already too poor }
            exit (true);
            end;
         end;
     end
  else
     for i := 0 to FPoints.Count - 2 do
         begin
         a := FPoints[i];
         b := FPoints[i + 1];
         if (a.Value < FBestValue) or not a.Usable or not b.Usable then
            continue;
         if (a.Objective <= FThreshold) and (b.Objective > FThreshold) then
            begin
            loValue := a.Value;
            hiValue := b.Value;
            exit (true);
            end;
         end;
end;


function TParameterProfile.isIdentifiable : boolean;
begin
  { A profile that found a better fit than its reference cannot certify anything:
    its threshold was computed from the wrong objective. }
  result := FHasThreshold and FLower.Found and FUpper.Found and not FFoundBetter;
end;


function TParameterProfile.verdict : string;
begin
  { Leads, because it invalidates everything after it. }
  if FFoundBetter then
     exit (Format ('the fit this profile was measured against was NOT at a ' +
                   'minimum - holding %s at %.6g and re-fitting the rest reached ' +
                   '%.6g, against the reference %.6g. Re-run the fit from there ' +
                   'before reading any interval.',
                   [FId, FBetterValue, FBetterObjective, FBestObjective]));

  if not FHasThreshold then
     exit ('no confidence threshold is available for this fit, so the profile ' +
           'can be read but not turned into an interval');

  if FLower.Found and FUpper.Found then
     exit (Format ('determined by the data. %.0f%% confidence interval %.6g to %.6g',
                   [FConfidence * 100, FLower.Value, FUpper.Value]));

  { The findings that matter most, and the ones a standard error would have
    hidden behind a plausible-looking number. }
  if FUpper.Found then
     exit (Format ('bounded above at %.6g (%.0f%% level) but NOT below - the fit ' +
                   'does not get significantly worse however far this parameter ' +
                   'is reduced, so no lower limit can be given',
                   [FUpper.Value, FConfidence * 100]));

  if FLower.Found then
     exit (Format ('bounded below at %.6g (%.0f%% level) but NOT above - the fit ' +
                   'does not get significantly worse however far this parameter ' +
                   'is raised, so no upper limit can be given',
                   [FLower.Value, FConfidence * 100]));

  result := 'NOT determined by the data - the fit is no worse anywhere in the ' +
            'range searched, so this parameter is practically unidentifiable';
end;

end.
