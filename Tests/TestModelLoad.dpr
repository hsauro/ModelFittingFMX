program TestModelLoad;

{ M1 smoke test: exercises TModelManager without the UI.

  Build/run from the app's output directory so the DLLs resolve the same way
  they do for the real executable:
     Win64\Debug\TestModelLoad.exe }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Math,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uModelManager in '..\uModelManager.pas',
  uFitParameter in '..\uFitParameter.pas',
  uComplex in '..\..\..\CommonCode\libRoadRunner\uComplex.pas',
  uEigenvalues in '..\..\..\CommonCode\libRoadRunner\uEigenvalues.pas',
  uIMSLLib in '..\..\..\CommonCode\libRoadRunner\uIMSLLib.pas',
  uJVector in '..\..\..\CommonCode\libRoadRunner\uJVector.pas',
  uMatrix in '..\..\..\CommonCode\libRoadRunner\uMatrix.pas',
  uRoadRunner.API in '..\..\..\CommonCode\libRoadRunner\uRoadRunner.API.pas',
  uRoadRunner in '..\..\..\CommonCode\libRoadRunner\uRoadRunner.pas',
  uRR2DSimpleMatrix in '..\..\..\CommonCode\libRoadRunner\uRR2DSimpleMatrix.pas',
  uRRList in '..\..\..\CommonCode\libRoadRunner\uRRList.pas',
  uRRTypes in '..\..\..\CommonCode\libRoadRunner\uRRTypes.pas';

const
  SampleModel =
    'J1: $Xo -> S1; k1*Xo;'  + sLineBreak +
    'J2: S1 -> S2;  k2*S1;'  + sLineBreak +
    'J3: S2 -> ;    k3*S2;'  + sLineBreak +
    'Xo = 10; S1 = 0; S2 = 0;' + sLineBreak +
    'k1 = 0.4; k2 = 0.6; k3 = 0.3;';

  BadModel = 'J1: A -> B; kk*';

var
  failures : integer = 0;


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


procedure testGoodModel (model : TModelManager);
var
  i : integer;
begin
  WriteLn ('Antimony -> SBML -> RoadRunner');
  check ('loadFromAntimony succeeds', model.loadFromAntimony (SampleModel));
  if not model.ModelLoaded then
     begin
     WriteLn ('        LastError: ', model.LastError);
     exit;
     end;

  check ('SBML text produced', Pos ('<sbml', model.SBMLText) > 0);
  check ('three global parameters found', model.ParameterCount = 3);

  for i := 0 to model.ParameterCount - 1 do
      WriteLn (Format ('        %s = %g', [model.ParameterIds[i], model.getParameterValue (i)]));

  check ('k1 is present', model.indexOfParameter ('k1') >= 0);
  check ('k2 reads back as 0.6',
         SameValue (model.getParameterValue (model.indexOfParameter ('k2')), 0.6, 1e-12));

  model.setParameterValue (model.indexOfParameter ('k2'), 1.25);
  check ('k2 is writable',
         SameValue (model.getParameterValue (model.indexOfParameter ('k2')), 1.25, 1e-12));
end;


procedure testBadModel (model : TModelManager);
begin
  WriteLn ('Malformed Antimony');
  check ('loadFromAntimony reports failure', not model.loadFromAntimony (BadModel));
  check ('ModelLoaded is cleared', not model.ModelLoaded);
  check ('an error message is available', Trim (model.LastError) <> '');
  WriteLn ('        LastError: ', model.LastError);

  WriteLn ('Empty editor');
  check ('empty text is rejected', not model.loadFromAntimony ('   '));
end;


procedure testParameterSync (model : TModelManager);
var
  params : TFitParameterList;
  k1     : TFitParameter;
begin
  WriteLn ('Parameter table sync');
  params := TFitParameterList.Create;
  try
    model.loadFromAntimony (SampleModel);
    params.syncFromModel (model);
    check ('one row per global parameter', params.Count = model.ParameterCount);

    k1 := params.find ('k1');
    check ('k1 row exists', k1 <> nil);
    if k1 = nil then
       exit;
    check ('initial guess defaults to the model value', SameValue (k1.InitialGuess, 0.4, 1e-12));

    { The user marks k1 for fitting and bounds it, then recompiles the model. }
    k1.Fit := true;
    k1.LowerBound := 0.01;
    params.syncFromModel (model);

    k1 := params.find ('k1');
    check ('fit flag survives a reload', (k1 <> nil) and k1.Fit);
    check ('lower bound survives a reload', (k1 <> nil) and SameValue (k1.LowerBound, 0.01, 1e-12));
    check ('one parameter selected', params.countSelected = 1);
  finally
    params.Free;
  end;
end;


var
  errMsg : string;
  model  : TModelManager;
begin
  try
    WriteLn ('M1 - model load path');
    WriteLn ('--------------------');

    if not TModelManager.initialiseLibraries (errMsg) then
       begin
       WriteLn ('  FAIL  library start-up: ', errMsg);
       Halt (1);
       end;
    WriteLn ('  PASS  Antimony and RoadRunner libraries loaded');

    model := TModelManager.Create;
    try
      testGoodModel (model);
      testBadModel (model);
      testParameterSync (model);
    finally
      model.Free;
    end;

    WriteLn;
    if failures = 0 then
       WriteLn ('All checks passed.')
    else
       WriteLn (failures, ' check(s) FAILED.');
    Halt (failures);
  except
    on E: Exception do
       begin
       WriteLn ('EXCEPTION ', E.ClassName, ': ', E.Message);
       Halt (2);
       end;
  end;
end.
