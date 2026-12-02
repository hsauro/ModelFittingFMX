# ModelFittingFMX

A desktop application for fitting kinetic models of biochemical systems to
experimental data. You load a model written in SBML or Antimony, import
measurements, choose which parameters to estimate, and run an optimizer. The
app then shows the fitted curves over the data, the residuals, the fitted
parameter values with their uncertainties, and goodness-of-fit statistics.

The aim is a fitting tool that people new to systems biology can use without
first learning a complex format such as PEtab.

Written in Delphi (Object Pascal) with FireMonkey (FMX). Windows 64-bit is the
primary platform. macOS support is a goal and is not finished yet.

## Features

- **Models:** edit Antimony text directly, load SBML or Antimony files, and
  export the current model to SBML. Simulation is done by
  [libRoadRunner](https://libroadrunner.org/).
- **Data:** time-course data and steady-state / dose-response data. Import
  CSV, paste, or type into a grid. Per-point errors are written inline as
  `value +/- error`, and an empty cell means a missing value.
- **Multiple datasets:** fit several experiments at the same time.
- **Optimizers:**
  - Local: Levenberg-Marquardt and Nelder-Mead.
  - Global: Differential Evolution (self-adaptive, jDE) and Particle Swarm,
    with an optional Levenberg-Marquardt polish at the end.
  - Parameters can be estimated in log10 space.
- **Uncertainty:** standard errors and the correlation matrix from
  Levenberg-Marquardt, profile likelihood, and bootstrapping.
- **Statistics:** SSR / chi-square, RMSE, R-squared, AIC and AICc.
- **Parallel global fits:** a whole Differential Evolution or Particle Swarm
  generation can be split across separate worker processes
  (`Worker/MFitWorker.dpr`). libRoadRunner is not thread-safe, so threads give
  no speed-up; processes do.
- **Projects:** saved as COMBINE/OMEX archives (`.omex`): a zip containing
  `manifest.xml`, a readable `project.json`, and one CSV file per dataset.

## Repository layout

| Path | Contents |
|------|----------|
| `ModelFittingProject.dpr`, `modelFittingProject.dproj` | Main application project |
| `ufMain.*`, `ufPreferences.*`, `ufPickParameter.*` | Forms (all UI is laid out in the `.fmx` files) |
| `u*.pas` (root) | Engine, model manager, datasets, project files, worker pool |
| `Optimizers/` | Levenberg-Marquardt, Nelder-Mead, bootstrap, profile likelihood |
| `Optimizers/Global/` | Differential Evolution, Particle Swarm, parameter scaling |
| `Worker/` | Worker process used for parallel fits |
| `OptimizerBench/` | Command-line benchmark for the global optimizers on standard test functions |
| `Tests/` | Headless test programs and `run_tests.bat` |
| `BioPreDyn-Bench/` | Problems B1-B5 of the BioPreDyn-Bench benchmark suite (used by the `B2*` tests) |
| `CCode/` | libRoadRunner C/C++ sources kept for reference |
| `specification.md` | Full design specification and record of decisions |
| `plotting-requirements.md` | Requirements for the plotting component |
| `*.csv`, `*.omex`, `*.mfit` | Sample data and example projects |

## Building

### Requirements

- Delphi 13 / RAD Studio 37.0, with Skia enabled.
- Three dependencies that are **not in this repository**. The project's search
  path expects them in these locations, relative to the folder that contains
  this repository:

  | Dependency | Expected location |
  |------------|-------------------|
  | libRoadRunner Delphi bindings (`uRoadRunner.pas`) and `bin\roadrunner_c_api.dll` | `..\..\CommonCode\libRoadRunner\` |
  | `TSkPlotPaintBox` plotting component | `..\RhodyComponents\PlottingComponent\Source\` |
  | `libantimony.dll` | next to the built executable |

  The Microsoft Visual C++ runtime DLLs (`msvcp140.dll`, `vcruntime140.dll`,
  `vcruntime140_1.dll`, `concrt140.dll`) must also be next to the executable.

### Command line

```
cmd /c '"C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild modelFittingProject.dproj /t:Build /p:Config=Debug /p:Platform=Win64'
```

The output goes to `Win64\Debug\`. You can also open `modelFittingProject.dproj`
in the IDE and build from there.

## Tests

The tests are console programs with no UI. To build and run the main set:

```
Tests\run_tests.bat
```

The script compiles with `-$Q+ -$R+` (overflow and range checking) so that the
tests run under the same rules as the application's Debug build. The test
executables are written to `Win64\Debug\` so they find the same DLLs as the app.

The `B2*` tests fit problem B2 from BioPreDyn-Bench (E. coli central carbon
metabolism). `WorkerPoolTest` and `WorkerPoolFitTest` check that a parallel fit
gives exactly the same costs and fitted values as a serial one.

## Status

Version 1 is complete. Most of the planned version 2 work is done: global
optimizers, parallel worker processes, profile likelihood, bootstrapping, log10
parameter scaling, and multiple datasets. Still open:

- Bootstrapping in parallel (it currently runs serially).
- Worker processes on macOS.
- Plot styling changes are lost when the plot is redrawn.

`specification.md` has the details and the reasoning behind each decision.

## Acknowledgements

The benchmark problems in `BioPreDyn-Bench/` are from Villaverde et al.,
"BioPreDyn-bench: a suite of benchmark problems for dynamic modelling in
systems biology", *BMC Systems Biology* 9:8 (2015). The original suite is
available from http://www.iim.csic.es/~gingproc/biopredynbench/.

## License

No license has been chosen yet.
