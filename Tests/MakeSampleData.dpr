program MakeSampleData;

{ Writes sample_timecourse.csv next to the project: a real simulation of the
  model prefilled in the Antimony editor, with a little Gaussian noise added.

  Having genuinely simulated data (rather than invented numbers) matters from
  M3 onwards - the overlay plot and the fit have to converge on parameters we
  already know the answer to. The true values are recorded in the file header. }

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
    'J1: $Xo -> S1; k1*Xo;'  + sLineBreak +
    'J2: S1 -> S2;  k2*S1;'  + sLineBreak +
    'J3: S2 -> ;    k3*S2;'  + sLineBreak +
    'Xo = 10; S1 = 0; S2 = 0;' + sLineBreak +
    'k1 = 0.4; k2 = 0.6; k3 = 0.3;';

  NoiseSD    = 0.25;
  NumPoints  = 21;
  TimeEnd    = 10.0;
  OutputName = 'sample_timecourse.csv';

var
  errMsg  : string;
  model   : TModelManager;
  results : T2DMatrix;
  lines   : TStringList;
  r       : integer;
  outPath : string;
  fmt     : TFormatSettings;

{ Box-Muller. RandSeed is fixed below so the file is reproducible. }
function gaussianNoise : double;
begin
  result := Sqrt (-2 * Ln (Random)) * Cos (2 * Pi * Random) * NoiseSD;
end;

begin
  try
    fmt := TFormatSettings.Invariant;
    RandSeed := 20260723;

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

      results := model.RoadRunner.simulateEx (0, TimeEnd, NumPoints);
      try
        lines := TStringList.Create;
        try
          lines.Add ('# Simulated from the three-step chain with Gaussian noise (sd=' +
                     FloatToStr (NoiseSD, fmt) + ')');
          lines.Add ('# True values: k1=0.4, k2=0.6, k3=0.3');
          lines.Add ('time,S1,S2');

          for r := 0 to results.r - 1 do
              lines.Add (Format ('%.4f,%.4f,%.4f',
                         [results[r, 0],
                          results[r, 1] + gaussianNoise,
                          results[r, 2] + gaussianNoise], fmt));

          { ParamStr(0) is Win64\Debug\...; step up twice to the project root. }
          outPath := TPath.Combine (
                       TPath.GetFullPath (TPath.Combine (
                         TPath.GetDirectoryName (ParamStr (0)), '..\..')),
                       OutputName);

          lines.SaveToFile (outPath);
          WriteLn ('Wrote ', results.r, ' rows to ', outPath);
        finally
          lines.Free;
        end;
      finally
        results.Free;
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
