# Project Name: Model Fitting Application for SBML/Antimony Model

## Overview
- **Goal:** [Write 1 sentence detailing what this Delphi app will actually do]
- **Target OS:** Windows (VCL) / Multi-Device (FMX) [Keep the one you are using]
- **Delphi Version:** [e.g., Delphi 12 Athens, Delphi 11 Alexandria, Community Edition]

## Tech Stack & Architecture
- Object Pascal, Target Windows + macOS; every feature must behave
  identically on both, if it can't, the approach is suspect.
- Framework: FMX
- Architecture Style: Event-driven, UI logic separated from business logic where possible.

## Coding Style & Quirks
- **Naming Conventions:** 
  - Forms start with `Tfrm...` (Instance: `frmMain`)
  - Components use standard prefixes (e.g., `btnSubmit`, `edtInput`, `lblTitle`).
  - Private variables start with `F` (e.g., `FUserId`).
- **Memory Management:** Strictly enforce manual creation and destruction of local objects (`Try...Finally` blocks with `.Free`).
- **Formatting:** 2 or 4-space indentation, clear block structures (`begin`/`end`).

## Build
- **Project file:** `modelFittingProject.dproj` (main source `ModelFittingProject.dpr`).
- **Default config/platform:** `Debug` / `Win64`.
- Delphi 13 = RAD Studio 37.0. Skia enabled (`System.Skia` + `FMX.Skia`). `C:\Program Files (x86)\Embarcadero\Studio\37.0\`
- **Command-line build.** `rsvars.bat` sets up the compiler environment; it lives in the
  RAD Studio 37.0 `bin` directory. From the Bash tool (Git Bash) the working pattern is to
  shell out to `cmd` so the batch file's env vars survive into the `msbuild` call:
  ```
  cmd /c '"C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat" && msbuild IridiumSimulator.dproj /t:Build /p:Config=Debug /p:Platform=Win64'
  ```  
## Verification & Workflow Rules
- Always explain the structural implementation (e.g., changes to `.pas` and `.dfm`/`.fmx`) *before* writing out code blocks.
- Suggest a quick layout checklist for the form designer when creating UI components.

## Dependencies
- You will use the  TSkPlotPaintBox component for plotting purposes. Source can be found in `.\RhodyComponents\PlottingComponent`
- All simulation will be carried out by libroadrunner, source code in (`..\CommonCode\libRoadRunner`, on the dproj search path)
- The libroadrunhner dll is called `roadrunner_c_api.dll` — loaded by `uRoadRunner.loadRoadRunner`. The application teh dll from 
   `libRoadRunner\bin\roadrunner_c_api.dll`.
- Antimony model specification will be handled by the antimomy.dll library and bindings uAntimonyAPI.pas. Use `uAntimonyAPI.loadAntimonyLibrary` to load the DLL.

## Notes when editing
' To allow the user to manually adjust the UI from the IDE, all UI elements should be specified in the '.fmx' files. Unless necessary avoid building UI elements in code if possible.

## Known issues / follow-ups
- **The worker-process pool is WIRED IN and live** (2026-07-28, `specification.md`
  §11.1f/§11.1g). "Use worker processes" in the UI now routes a whole DE/PSO
  generation to 16 separate processes, which is the only arrangement that is
  actually faster - threads measured 1.0x, processes 7.1-7.8x. Pieces:
  `uWorkerProtocol.pas`, `Worker\MFitWorker.dpr`, `uWorkerPool.pas`, the
  `BatchCost` hook in `uGlobalOptimizerTypes`/DE/PSO/`uGlobalAdapter`, and
  `TfrmMain.writeWorkerProject`. Tests: `Tests\WorkerPoolTest.dpr` (the pool
  itself), `Tests\WorkerPoolFitTest.dpr` (a whole fit; `[generations] [all]`).
  **Any change here keeps the bit-identity assertion** - pooled costs and fitted
  values must equal the serial ones exactly. That is what caught both handshake
  bugs; a residual-count check passed straight through them.
  Still open: parallel **bootstrapping** (today it is refused, not slow - a
  replicate's resampled data exists only in memory and a worker would silently
  fit the real data), deleting the now-dead thread path, a dynamic queue, and
  **macOS `posix_spawn`** - the only platform gap.
- **libroadrunner is not thread-safe** (diagnosed 2026-07-28). Two DLL faults
  heap-corrupted the process (`0xC0000374`): concurrent
  `setGlobalParameterByIndex`, and any failing CVODE step. Both are locked around
  via `TModelManager.beginModelWrites`, but the second forces the integration
  itself to be serialised, so in-process parallel fits run at serial speed. That
  path is now off by default (`TFittingEngine.AllowThreadParallel`) and worker
  processes replace it. Reproducer: `Tests\RRErrorRaceProbe.dpr` - small and
  self-contained enough to hand to whoever builds the DLL, which is the fix that
  removes all of this complexity. Full write-up in `specification.md` §11.1e.
  **Do not** re-investigate from scratch - three wrong hypotheses are recorded
  there.
- **Plot styling does not survive a redraw** (deferred, low priority, noted
  2026-07-28). The plot editor is live and edits the current `TPlotSeries`
  objects; `refreshPlot` calls `ClearSeries` and rebuilds them, so a recoloured
  line reverts on the next redraw. Full write-up, including the two open
  decisions (what the settings key is, when to capture), in `specification.md`
  §11.7a. Related rule that IS now honoured: `Series.Name` is identity - the
  legend, the plot editor's list and saved styling all key off it, so every
  series needs a unique non-empty name and legend membership goes through
  `ShowInLegend` alone (`plotting-requirements.md` §1).
- **Fitted curve kinks / degenerate Km under noise (fit-robustness, NOT a
  simulateTimes bug).** Ruled out the simulator: the kink vanishes at zero noise
  even though both fits use the identical 200-point uniform `simulateAtTimes`
  path (`TFittingEngine.timeCoursePreview`, `FPreviewPoints`), so the DLL's
  last-point behaviour is not the cause. What actually happens: with high noise
  and/or a poor initial guess, the local optimizer drives Km of a
  Michaelis-Menten term `k2*B/(Km+B)` toward ~0. At Km~0 the term saturates for
  any non-tiny B but switches sharply as B->0, and that degenerate shape is the
  "kink" - the fitted model drawn faithfully. Tell-tale: Km's std error comes
  back implausibly tiny (~1e-13), the signature of a parameter pinned at a bound
  or a near-singular covariance, not one the data constrains. This is expected
  local-optimizer fragility (see the "local optimizers are a starting point"
  note); the real fix is the planned global optimizers, plus sensible Km bounds.
  Revisit as part of optimizer-robustness work, not the DLL bug. (Noted
  2026-07-25.)

  