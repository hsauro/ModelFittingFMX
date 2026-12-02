program ModelFittingProject;

uses
  System.StartUpCopy,
  FMX.Skia,
  FMX.Forms,
  ufMain in 'ufMain.pas' {frmMain},
  uCommonTypes in 'uCommonTypes.pas',
  uAntimonyAPI in 'uAntimonyAPI.pas',
  uModelManager in 'uModelManager.pas',
  uFitParameter in 'uFitParameter.pas',
  uCSVReader in 'uCSVReader.pas',
  uFitDataSet in 'uFitDataSet.pas',
  uSimulateTimes in 'uSimulateTimes.pas',
  uFitResult in 'uFitResult.pas',
  uOptimizerBase in 'Optimizers\uOptimizerBase.pas',
  uLinearAlgebra in 'Optimizers\uLinearAlgebra.pas',
  uNelderMead in 'Optimizers\uNelderMead.pas',
  uMarquardt in 'Optimizers\uMarquardt.pas',
  uProfileLikelihood in 'Optimizers\uProfileLikelihood.pas',
  uBootstrap in 'Optimizers\uBootstrap.pas',
  uPRNG in 'Optimizers\Global\uPRNG.pas',
  uGlobalOptimizerTypes in 'Optimizers\Global\uGlobalOptimizerTypes.pas',
  uParameterScale in 'Optimizers\Global\uParameterScale.pas',
  uParticleSwarm in 'Optimizers\Global\uParticleSwarm.pas',
  uDifferentialEvolution in 'Optimizers\Global\uDifferentialEvolution.pas',
  uGlobalAdapter in 'Optimizers\Global\uGlobalAdapter.pas',
  uFittingEngine in 'uFittingEngine.pas',
  uFitRunner in 'uFitRunner.pas',
  uProfileRunner in 'uProfileRunner.pas',
  uBootstrapRunner in 'uBootstrapRunner.pas',
  uFitProject in 'uFitProject.pas',
  uAppPreferences in 'uAppPreferences.pas',
  ufPreferences in 'ufPreferences.pas' {frmPreferences},
  ufPickParameter in 'ufPickParameter.pas' {frmPickParameter},
  uComplex in '..\..\CommonCode\libRoadRunner\uComplex.pas',
  uEigenvalues in '..\..\CommonCode\libRoadRunner\uEigenvalues.pas',
  uIMSLLib in '..\..\CommonCode\libRoadRunner\uIMSLLib.pas',
  uJVector in '..\..\CommonCode\libRoadRunner\uJVector.pas',
  uMatrix in '..\..\CommonCode\libRoadRunner\uMatrix.pas',
  uRoadRunner.API in '..\..\CommonCode\libRoadRunner\uRoadRunner.API.pas',
  uRoadRunner in '..\..\CommonCode\libRoadRunner\uRoadRunner.pas',
  uRR2DSimpleMatrix in '..\..\CommonCode\libRoadRunner\uRR2DSimpleMatrix.pas',
  uRRList in '..\..\CommonCode\libRoadRunner\uRRList.pas',
  uRRTypes in '..\..\CommonCode\libRoadRunner\uRRTypes.pas',
  SkPlotPaintBox in '..\RhodyComponents\PlottingComponent\Source\SkPlotPaintBox.pas',
  uColorManager in '..\RhodyComponents\PlottingComponent\Source\uColorManager.pas',
  uCSVReaderForPlotter in '..\RhodyComponents\PlottingComponent\Source\uCSVReaderForPlotter.pas',
  uMathParser in '..\RhodyComponents\PlottingComponent\Source\uMathParser.pas',
  uPlotAnnotation in '..\RhodyComponents\PlottingComponent\Source\uPlotAnnotation.pas',
  uPlotDefaults in '..\RhodyComponents\PlottingComponent\Source\uPlotDefaults.pas',
  uPlotJsonUtils in '..\RhodyComponents\PlottingComponent\Source\uPlotJsonUtils.pas',
  uPlotMapper in '..\RhodyComponents\PlottingComponent\Source\uPlotMapper.pas',
  uPlotSeries in '..\RhodyComponents\PlottingComponent\Source\uPlotSeries.pas';

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TfrmMain, frmMain);
  Application.Run;
end.
