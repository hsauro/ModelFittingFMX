program MakeDoseResponse;

{ Writes sample_doseresponse.csv next to the project: a real steady-state sweep
  of a saturating input model over the boundary species Xo, with a little
  Gaussian noise.

  The model is deliberately saturating -

      J1: $Xo -> S1;  Vm*Xo/(Km + Xo)      (Michaelis-Menten-like input)
      J2: S1  ->   ;  k2*S1                (first-order removal)

  - so the dose-response curve bends over rather than being the straight line a
  linear model would give, which makes a much better fit demo: the plateau
  pins Vm/k2 and the half-saturation point pins Km.

  Data is generated at the true Vm=5, Km=2, k2=0.7 (recorded in the header). The
  companion model file sample_doseresponse_model.txt starts Vm and Km well away
  from these, so loading it and fitting visibly moves the curve onto the data. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.IOUtils,
  uCommonTypes in '..\uCommonTypes.pas',
  uAntimonyAPI in '..\uAntimonyAPI.pas',
  uModelManager in '..\uModelManager.pas',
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
  ModelText =
    'J1: $Xo -> S1; Vm*Xo/(Km + Xo);' + sLineBreak +
    'J2: S1 -> ;    k2*S1;'           + sLineBreak +
    'Xo = 1; S1 = 0;'                 + sLineBreak +
    'Vm = 5; Km = 2; k2 = 0.7;';

  NoiseSD    = 0.05;
  OutputName = 'sample_doseresponse.csv';

  { Doses spanning well below and well above Km = 2, so the curve is pinned on
    both the rising and the plateau side. }
  Doses : array [0..12] of double =
    (0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 16.0, 20.0, 25.0);

var
  errMsg  : string;
  model   : TModelManager;
  lines   : TStringList;
  i       : integer;
  outPath : string;
  fmt     : TFormatSettings;
  s1      : double;

function gaussianNoise : double;
begin
  result := Sqrt (-2 * Ln (Random)) * Cos (2 * Pi * Random) * NoiseSD;
end;

begin
  try
    fmt := TFormatSettings.Invariant;
    RandSeed := 20260724;

    if not TModelManager.initialiseLibraries (errMsg) then
       begin
       WriteLn ('Library start-up failed: ', errMsg);
       Halt (1);
       end;

    model := TModelManager.Create;
    try
      if not model.loadFromAntimony (ModelText) then
         begin
         WriteLn ('Model failed to load: ', model.LastError);
         Halt (1);
         end;

      lines := TStringList.Create;
      try
        lines.Add ('# Steady-state dose-response over Xo, Gaussian noise (sd=' +
                   FloatToStr (NoiseSD, fmt) + ')');
        lines.Add ('# Model: saturating input Vm*Xo/(Km+Xo) feeding first-order removal k2*S1');
        lines.Add ('# True values: Vm=5, Km=2, k2=0.7');
        lines.Add ('Xo,S1');

        for i := 0 to High (Doses) do
            begin
            { One independent experiment per dose: reset to initial conditions,
              set the boundary species, solve for steady state, read S1. }
            model.RoadRunner.reset;
            model.setSymbolValue ('Xo', Doses[i]);
            model.solveSteadyState;
            s1 := model.getSymbolValue ('S1') + gaussianNoise;
            lines.Add (Format ('%.4f,%.4f', [Doses[i], s1], fmt));
            end;

        outPath := TPath.Combine (
                     TPath.GetFullPath (TPath.Combine (
                       TPath.GetDirectoryName (ParamStr (0)), '..\..')),
                     OutputName);

        lines.SaveToFile (outPath);
        WriteLn ('Wrote ', Length (Doses), ' rows to ', outPath);
      finally
        lines.Free;
      end;
    finally
      model.Free;
    end;
  except
    on E: Exception do
       begin
       WriteLn ('EXCEPTION ', E.ClassName, ': ', E.Message);
       Halt (2);
       end;
  end;
end.
