program TestParameterScale;

{ Spec S14: parameters estimated in log10 space rather than linear.

  Covers the parameter class only - the scale rule, what survives a model
  recompile, and the arrays handed to the optimizer. The transform itself
  (uParameterScale) is measured against benchmark functions in OptimizerBench;
  what matters here is that the right scale reaches it.

  The rule under test: log10 once the bounds are positive and span 100x or more,
  linear otherwise, unless the user has pinned the scale themselves. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Math,
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
  uFitParameter in '..\uFitParameter.pas';

var
  failures : integer = 0;


procedure heading (const text : string);
begin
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


{ A parameter with the given bounds, built the way the form builds one. }
function param (const id : string; value, lo, hi : double) : TFitParameter;
begin
  result := TFitParameter.Create (id, value);
  result.LowerBound := lo;
  result.UpperBound := hi;
end;


procedure testAutoRule;
var
  p : TFitParameter;
begin
  heading ('Automatic scale rule');

  { 100x is the B2 case - 108 of its 116 fit items are bounded exactly so. }
  p := param ('k100', 0.088, 0.0088, 0.88);
  try
    check ('100x range selects log10', p.Scale = psLog10);
    check ('100x range reports it can log', p.canUseLog10);
  finally
    p.Free;
  end;

  { 12x is B2's other group, and below the threshold. }
  p := param ('k12', 1.0, 0.5, 6.0);
  try
    check ('12x range stays linear', p.Scale = psLinear);
  finally
    p.Free;
  end;

  p := param ('exact', 1.0, 0.01, 1.0);
  try
    check ('exactly 100x selects log10', p.Scale = psLog10);
  finally
    p.Free;
  end;

  { A lower bound of zero has no logarithm. }
  p := param ('zeroLow', 1.0, 0.0, 1000.0);
  try
    check ('zero lower bound cannot log', not p.canUseLog10);
    check ('zero lower bound stays linear', p.Scale = psLinear);
  finally
    p.Free;
  end;

  { A negative range - unusual for a rate constant but legal. }
  p := param ('negative', 0.0, -10.0, 10.0);
  try
    check ('negative lower bound stays linear', p.Scale = psLinear);
  finally
    p.Free;
  end;

  { No bounds given at all: NoLowerBound is NegInfinity. }
  p := TFitParameter.Create ('unbounded', 1.0);
  try
    check ('a new parameter starts linear', p.Scale = psLinear);
    check ('unbounded cannot log', not p.canUseLog10);
  finally
    p.Free;
  end;
end;


procedure testOverride;
var
  p : TFitParameter;
begin
  heading ('User override');

  p := param ('k', 0.088, 0.0088, 0.88);
  try
    check ('starts as log10 by the rule', p.Scale = psLog10);

    { The user picks linear in the grid. }
    p.Scale           := psLinear;
    p.ScaleOverridden := true;

    { Editing a bound must not undo their choice. }
    p.UpperBound := 8.8;
    check ('a pinned scale survives a bound edit', p.Scale = psLinear);

    { An unpinned one does follow the bounds. }
    p.ScaleOverridden := false;
    p.LowerBound := 0.5;      { now only 17.6x, below the threshold }
    check ('an unpinned scale follows the bounds down', p.Scale = psLinear);
    p.LowerBound := 0.0088;   { back to 1000x }
    check ('an unpinned scale follows the bounds up', p.Scale = psLog10);
  finally
    p.Free;
  end;
end;


procedure testEffectiveScale;
var
  p : TFitParameter;
begin
  heading ('Effective scale guards a stale log10');

  p := param ('k', 0.088, 0.0088, 0.88);
  try
    p.ScaleOverridden := true;    { pinned, so the rule will not intervene }
    p.Scale           := psLog10;

    { A later edit makes the logarithm impossible. Scale still reads log10,
      but nothing may act on it. }
    p.LowerBound := 0.0;
    check ('stored scale is still log10', p.Scale = psLog10);
    check ('effective scale falls back to linear', p.effectiveScale = psLinear);
    check ('a message explains the fallback', scaleFallbackMessage (p) <> '');
  finally
    p.Free;
  end;
end;


procedure testListArrays;
var
  list  : TFitParameterList;
  map   : TScaleMap;
  b     : TBounds;
  guess : TArray<double>;
begin
  heading ('Arrays handed to the optimizer');

  list := TFitParameterList.Create;
  try
    list.Add (param ('a', 0.088, 0.0088, 0.88));    { log10, selected }
    list.Add (param ('b', 1.0,   0.5,    6.0));     { linear, NOT selected }
    list.Add (param ('c', 2.0,   0.01,   100.0));   { log10, selected }

    list[0].Fit := true;
    list[1].Fit := false;
    list[2].Fit := true;

    check ('two of three selected', list.countSelected = 2);

    map   := list.buildScaleMap;
    b     := list.buildBounds;
    guess := list.buildInitialGuess;

    check ('scale map covers only the selected', map.Dim = 2);
    check ('bounds cover only the selected',     b.Dim = 2);
    check ('guess covers only the selected',     Length (guess) = 2);

    { Order must follow the list, skipping the unselected entry - every array
      the engine builds relies on this being the same order. }
    check ('selected order is preserved',
           (map.Scales[0] = psLog10) and (map.Scales[1] = psLog10));
    check ('bounds follow the same order',
           SameValue (b.Lower[0], 0.0088) and SameValue (b.Lower[1], 0.01));
    check ('guess follows the same order',
           SameValue (guess[0], 0.088) and SameValue (guess[1], 2.0));

    { And the transform round-trips through those bounds. }
    check ('transformed lower bound is log10 of the model bound',
           SameValue (map.TransformBounds (b).Lower[1], -2.0, 1e-12));
    check ('log10 round-trips a model value',
           SameValue (map.ToModel (map.ToOptimizer (guess))[1], 2.0, 1e-12));
  finally
    list.Free;
  end;
end;


procedure testAllLinearIsIdentity;
var
  list : TFitParameterList;
  map  : TScaleMap;
  b, tb : TBounds;
  i    : integer;
  same : boolean;
begin
  heading ('All-linear must change nothing');

  list := TFitParameterList.Create;
  try
    list.Add (param ('a', 1.0, 0.5, 6.0));      { 12x - below the threshold }
    list.Add (param ('b', 2.0, 1.0, 5.0));      { 5x }
    list[0].Fit := true;
    list[1].Fit := true;

    map := list.buildScaleMap;
    check ('no dimension is logged', not map.HasLog);

    b  := list.buildBounds;
    tb := map.TransformBounds (b);
    same := true;
    for i := 0 to b.Dim - 1 do
        if (tb.Lower[i] <> b.Lower[i]) or (tb.Upper[i] <> b.Upper[i]) then
           same := false;
    check ('bounds pass through unchanged', same);

    same := true;
    for i := 0 to b.Dim - 1 do
        if map.ToModel (map.ToOptimizer (b.Lower))[i] <> b.Lower[i] then
           same := false;
    check ('values pass through unchanged', same);
  finally
    list.Free;
  end;
end;


procedure testStdErrorConversion;
var
  sigma : double;
begin
  heading ('Standard error back to model units');

  { Delta method: sigma_linear = value * ln(10) * sigma_log10. A parameter at
    0.088 with a log10 error of 0.01 is within about 2.3% either way. }
  sigma := StdErrorToLinear (0.088, 0.01);
  check ('delta method converts the error',
         SameValue (sigma, 0.088 * Ln (10) * 0.01, 1e-15));
  check ('the converted error is a sane fraction of the value',
         (sigma > 0) and (sigma < 0.088));
end;


begin
  try
    WriteLn ('=== TestParameterScale (spec S14) ===');
    WriteLn;
    testAutoRule;        WriteLn;
    testOverride;        WriteLn;
    testEffectiveScale;  WriteLn;
    testListArrays;      WriteLn;
    testAllLinearIsIdentity; WriteLn;
    testStdErrorConversion;

    WriteLn;
    if failures = 0 then
       WriteLn ('All checks passed.')
    else
       WriteLn (Format ('%d CHECK(S) FAILED.', [failures]));
  except
    on E: Exception do
       begin
       WriteLn (ErrOutput, 'FATAL: ', E.ClassName, ': ', E.Message);
       Inc (failures);
       end;
  end;

  if failures > 0 then
     ExitCode := 1;
end.
