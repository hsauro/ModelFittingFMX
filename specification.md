# Specification - Model Fitting Application for SBML/Antimony Models

**Status:** v1 implemented; spec updated post-release (v0.5)  **Date:** 2026-07-25
**Platform:** Delphi 13 (RAD Studio 37.0), FMX, Win64 primary (macOS parity a goal)
**Project:** `ModelFittingProject.dproj`

---

## 1. Purpose

A desktop application that estimates unknown **global parameters** of a kinetic
model (expressed in SBML or Antimony) by fitting the model's simulated output to
**experimental measurement data**. The user loads/edits a model, imports a dataset,
selects which parameters to fit and their bounds/initial guesses, runs an optimizer,
and inspects the fit (overlaid plots, residuals, fitted values, goodness-of-fit).

**Guiding mission.** Like the sibling Iridium simulator, the goal is an **easy-to-use
fitting application for the wider systems-biology community** — a tool that genuinely does
not exist today. Ease of use for novices is a first-class design constraint, not an
afterthought: existing standards such as **PEtab** are powerful but (by their own
designers' admission) hard for newcomers. After v1 is built we will actively **exercise the
UI layout for usability** before extending it. This ethos also motivates the v2 plan to
draft a friendlier fitting-experiment format (§11.6).

---

## 2. Scope (confirmed decisions)

| Area | Decision |
|------|----------|
| **Fit target** | Both **time-course** data and **steady-state / dose-response** data. For dose-response the swept variable is a **boundary species only** in v1 (global-parameter sweeps deferred to v2). |
| **Fitting parameters** | **Global parameters only** (kinetic constants). Initial concentrations, boundary species, and compartment sizes are *not* adjustable in this version. |
| **Optimizers** | **Both** Levenberg–Marquardt and Nelder–Mead. **Local copies** are pulled into this project from `..\EnzymeFitting\` and may be freely refactored here (see §3.1). The EnzymeFitting originals are left untouched. |
| **Standard errors** | Reported from **Levenberg–Marquardt** only (covariance-based). Nelder–Mead reports fitted values without error estimates. |
| **Model input** | Antimony text editor (converted to SBML), **plus** load SBML/Antimony from file (SBML is back-converted to Antimony for editing), **plus** **export** the current model to SBML. |
| **Data input** | CSV import (`uCSVReader`), **plus** paste / manual entry into a grid. Per-point errors carried inline as `value +/- error`; empty cell = missing. |
| **Session persistence** | **In scope for v1** — save/load a fitting project (model + data + parameter selection + optimizer settings + last fit result). Stored as a **COMBINE/OMEX archive** (`.omex`): a ZIP holding `manifest.xml`, a `project.json` metadata file, and one CSV per dataset (§6.6). |

### Out of scope for v1 (see §11 — v2)
- Fitting initial conditions, boundary species, or compartment volumes.
- Global/stochastic optimizers (particle swarm, differential evolution, simulated annealing, genetic).
- Multi-experiment / multi-condition simultaneous fitting (single dataset per run).
- Bootstrap / profile-likelihood confidence intervals.
- Global-parameter (non-boundary-species) dose-response sweeps.
- Parameter identifiability analysis.

---

## 3. Reused / existing components

| Component | Location | Role |
|-----------|----------|------|
| `uRoadRunner.pas` | `..\..\CommonCode\libRoadRunner\` | Simulation engine. Key calls: `loadSBMLFromString`, `getGlobalParameterIds`, `getGlobalParameterByIndex`/`setGlobalParameterByIndex`, `setValue`/`getValue`, `simulateEx(t0,t1,n): T2DMatrix`, `steadyState`, `reset`. |
| `roadrunner_c_api.dll` | `libRoadRunner\bin\` | Loaded by `uRoadRunner.loadRoadRunner`. |
| `uAntimonyAPI.pas` | project root | Antimony ⇄ SBML: `loadAntimonyLibrary`, `getSBMLFromAntimony` (used for SBML export), `getAntimonyFromSBML` (used to back-convert imported SBML for the editor). |
| `libantimony.dll` | alongside exe | Loaded by `uAntimonyAPI.loadAntimonyLibrary`. |
| `uOptimizerBase.pas`, `uNelderMead.pas`, `uMarquard.pas` | **Local copy** in this project (see §3.1) | Optimizers. `TOptimizerBase` holds `Ffit` (params), `FFitErr`, `Weights`, `tuningParameters`; `execute(x, ydata, yerr: TVector): double` returns final chi-square. **Refactorable here.** |
| `uMatrix.pas`, `uVector.pas`, `uCSVReader.pas` | `..\EnzymeFitting\` (reused as-is, or copied if refactoring is needed) | Linear algebra + CSV. `T2DMatrix`/`TVector` are the lingua franca. `TCSV` reads inline `value +/- error` (ASCII `+/-`, also U+00B1) with empty cell = missing. |
| `uCSVWriter.pas` | project (new) | Write side of `TCSV`: serialises a `TFitDataSet` back to the same CSV dialect (inline `value +/- error`, empty = missing, shortest-round-trip doubles). Used to write each dataset into the project archive. |
| `System.Zip` (`TZipFile`) | Delphi RTL | Reads/writes the COMBINE/OMEX project archive. Built in — no new dependency. |
| `TSkPlotPaintBox` | `RhodyComponents\PlottingComponent` (**added to the `.dproj` search path — confirmed**) | Skia-based plotting of data + fitted curves + residuals. Supports Y error bars, per-point drop-lines (residual stems), a double-click styling editor, and legend click-to-toggle series visibility. |

### 3.1 Vendored optimizer copies (refactoring policy)

The optimizers (`uOptimizerBase`, `uNelderMead`, `uMarquard`) and any math units they
require are **copied into this project** rather than referenced in place. Rationale:

- The reused optimizers assume a scalar curve-fit signature (§4); adapting them to a
  simulation-based residual will likely require **changing their interfaces** (e.g. a
  parameter-vector objective, weighting, bounds handling). We must be free to do so.
- **Do not edit the EnzymeFitting originals.** They remain the reference/working version
  for that project. Our copies are independent and may diverge freely.
- Copies live under this project (suggested `.\Optimizers\`) and on the `.dproj` search
  path ahead of EnzymeFitting so our versions win.

---

## 4. Key architectural challenge — the objective adapter

The reused optimizers assume a **scalar curve-fit**:

```pascal
TObjectiveFunction = function (x : double; fit : TVector) : double;   // y = f(x, params)
```

and `execute(x, ydata, yerr)` iterates **one data point → one scalar model evaluation**
(`uNelderMead.computeChisq` calls the objective once per point with a scalar `x`).

Model fitting does **not** fit this shape: one `simulateEx` call produces a *matrix*
(rows = time points, columns = selected species/fluxes), and a dataset may contain
several observed columns. The core new work is a **residual adapter** that bridges the
two worlds. Because we hold **our own refactorable copies** of the optimizers (§3.1),
both designs below are open — **Design B is now preferred** since we are free to change
the optimizer interfaces:

- **Design A — Flattened residual vector (keeps the scalar interface).**
  Flatten all observed (row, column) measurements into a single 1-D sequence of length
  `N = Σ(points × observed columns)`. The objective, evaluated for a trial parameter
  vector, runs **one** simulation, caches the result, and returns the model value for the
  flattened index. Feed `x = flattened index`, `ydata = observed values`, `yerr = weights`.
  A per-parameter-vector cache ensures the simulation runs once per trial, not once per
  point. *Pros:* least churn in the optimizer code. *Cons:* index/cache mapping is fiddly;
  Levenberg's finite-difference derivative re-evaluates the objective, which the cache
  must key per trial-vector.

- **Design B — Refactor optimizers to a vector objective (preferred).**
  Change the objective contract to take a **parameter vector** and return the **residual
  vector / SSR** over the whole simulation directly (e.g.
  `TResidualFunction = function (params : TVector; out residuals : TVector) : double`).
  One simulation per evaluation, no flattening/caching gymnastics, and the same contract
  serves both LM (needs residual vector + Jacobian by finite differences) and Nelder–Mead
  (needs scalar SSR). This is cleaner and sets up the v2 global optimizers (§11), which
  also want a parameter-vector objective. Requires editing our optimizer copies — which
  §3.1 explicitly permits.

The engine module (§5, `uFittingEngine`) owns this adapter and hides it from the UI.
The final choice (A vs B) is a v1 implementation decision; the spec assumes **Design B**.

---

## 5. Module breakdown (new units)

All UI in `.fmx`; logic separated into non-visual units per project rules.

| Unit | Kind | Responsibility |
|------|------|----------------|
| `ufMain.pas` / `.fmx` | Form | Shell: menu/toolbar, tabs/panels for Model, Data, Parameters, Results. Wires UI events to the engine. No numerical logic. |
| `uModelManager.pas` | Logic | Load/hold the active model. Antimony↔SBML conversion, load-from-file, feed SBML to RoadRunner, expose global-parameter list + current values. Also converts the editor's Antimony to SBML for export (`antimonyToSBML`). |
| `uFitDataSet.pas` | Data | In-memory experimental dataset: independent variable (time or dose), one-or-more observed columns each mapped to a model selection symbol, optional per-point weights. Built from CSV / paste / manual grid. Knows its kind (time-course vs steady-state). |
| `uFittingEngine.pas` | Logic | The orchestrator. Holds model + dataset + parameter selection. Builds the **residual adapter** (§4), configures the chosen optimizer, runs it, reports progress, returns fitted values + errors + goodness-of-fit. Simulation-vs-steady-state chosen by dataset kind. |
| `uFitParameter.pas` | Data | Record/list describing each fittable parameter: id, initial guess, lower/upper bound, fit-or-fix flag, fitted value, standard error. |
| `uFitResult.pas` | Data | Result bundle: final chi-square/SSR, RMSE, R², **AIC / AICc**, per-parameter values+errors, residual matrix, iteration count, converged flag, elapsed time, and (LM only) the **correlation matrix** (covariance recoverable as `corr[i,j]·σᵢ·σⱼ`) for the fitted parameters. |
| `uCSVWriter.pas` | Data | Serialises a `TFitDataSet` to CSV (see §3) for the project archive. |
| `uFitProject.pas` | Persistence | Save/load a fitting project as a **COMBINE/OMEX archive** (ZIP via `System.Zip`): `manifest.xml`, `project.json` (model text, dataset metadata + column→symbol mapping + weights, parameter selection, optimizer choice + tuning, and the saved fit result), and one `data/datasetN.csv` per dataset (the numeric arrays, inline `+/-` errors). `project.json` stays human-readable. **Clean break** — no legacy single-JSON `.mfit` loader. |

---

## 6. Functional requirements

### 6.1 Model
- **FR-1** Load a model from an SBML or Antimony file (`.xml`, `.sbml`, `.ant`, `.txt`); the file kind is sniffed from its content.
- **FR-1a** **SBML import.** A loaded SBML model is back-converted to Antimony (`getAntimonyFromSBML`) and shown in the editor, so a model authored elsewhere can be viewed and edited as Antimony.
- **FR-1b** **SBML export.** Export the current model to an SBML file (`.xml`/`.sbml`). The editor's current Antimony is converted on export (`getSBMLFromAntimony` via `TModelManager.antimonyToSBML`), so the exported SBML matches what is shown even before an Apply/Compile; a conversion error is reported in the model-errors pane and no file is written.
- **FR-2** Editable Antimony text pane; "Apply/Compile" converts to SBML (`getSBMLFromAntimony`) and loads into RoadRunner, surfacing Antimony/SBML errors clearly.
- **FR-3** After load, display the list of global parameters with current values (`getGlobalParameterIds` + `getGlobalParameterByIndex`).

### 6.2 Data
- **FR-4** Import experimental data from CSV (first column = independent variable; remaining columns = observed series).
- **FR-5** Paste tabular data from clipboard and/or hand-edit in a grid.
- **FR-6** Map each observed data column to a model output symbol (species/flux) via dropdowns populated from the model's time-course selection list.
- **FR-7** Choose dataset kind: **time-course** (independent var = time) or **steady-state/dose-response** (independent var = a boundary species or parameter that is swept).
- **FR-8** Optional per-point or per-column weighting (default = uniform / unweighted).

### 6.3 Parameter selection
- **FR-9** Select which global parameters to fit (checkbox per parameter); unchecked = held fixed.
- **FR-10** Per fitted parameter: initial guess (defaults to current model value), optional lower/upper bounds.

### 6.4 Fitting
- **FR-11** Choose optimizer: Levenberg–Marquardt or Nelder–Mead.
- **FR-12** Expose relevant tuning parameters (max iterations, tolerance) via `TOptimizerBase.setTuningParameter`.
- **FR-13** Run the fit on a background thread; keep UI responsive; show iteration/chi-square progress; allow **Cancel** (`TOptimizerBase.stopOptimizer`).
- **FR-14** For time-course fits, the engine runs `simulateEx(t0, t1, nPoints)` matched to the data's independent-variable grid; for steady-state fits it sets the swept input and calls `steadyState`/reads the steady value per dose point.
- **FR-15** On completion, write fitted values back into the parameter table with standard errors (where available) and report final chi-square/SSR, R²/RMSE, iteration count, and converged flag.

### 6.5 Results & visualization
- **FR-16** Overlay plot: experimental points vs. fitted model curve(s) per observed column (`TSkPlotPaintBox`). Imported per-point errors (the CSV `value +/- error` term) are drawn as **Y error bars** on the observed points, and are included in the plot's autoscale so an arm is never clipped.
- **FR-16a** **Plot interaction** (via `TSkPlotPaintBox`): **double-click** a plot to open its styling editor; **click a legend entry** to toggle that series' visibility — a hidden series stays listed, dimmed, so the same click restores it.
- **FR-17** Residual plot (observed − fitted vs. independent variable), each residual drawn as a **vertical stem to the zero line** with a zero reference line.
- **FR-18** Numeric results table (parameter, initial, fitted, std error). The Results text report is copy-pasteable and additionally lists goodness-of-fit (SSR, χ², RMSE, R²), **AIC and AICc**, and — for LM fits — the **correlation and covariance matrices** as monospaced blocks.
- **FR-18a** Residual plot(s): observed − fitted vs. independent variable, per observed column (shown as a toggle over, or a second plot beneath, the fit plot). A "Residuals…" popup persistently selects which columns to show. *(Reinforces FR-17.)*
- **FR-18b** Parameter **correlation matrix** displayed when available — derived from the Levenberg–Marquardt covariance matrix (normalize covariance to correlations). Shown as a grid in the Results tab, and also in the copy-pasteable report alongside the covariance matrix (FR-18). Not available for Nelder–Mead fits (no covariance); show "not available" in that case.
- **FR-18c** **Information criteria.** Report AIC and AICc for model comparison: `AIC = N·ln(SSR/N) + 2K` with `K = #fitted params + 1`; AICc adds the small-sample correction. Suppressed when undefined (zero SSR, or too small a sample for AICc). Persisted with the project (FR-20).
- **FR-19** Reset model parameters to pre-fit values (`reset`/store originals) and re-run.

### 6.6 Session persistence
- **FR-20** Save the current fitting project (model text, dataset(s) + mapping + weights, parameter selection with guesses/bounds/fix flags, optimizer choice + tuning, and the last fit result incl. AIC/AICc and the correlation matrix) as a **COMBINE/OMEX archive** (`.omex`): `manifest.xml` + `project.json` (metadata) + one `data/datasetN.csv` per dataset. Written with Delphi's built-in `System.Zip` (no new dependency).
- **FR-21** Open a previously saved `.omex` project and restore the full UI/engine state, ready to re-run; each dataset is rebuilt from its CSV entry and re-mapped to model symbols from the project JSON. Pre-release single-JSON `.mfit` files are **not** supported (deliberate clean break); a non-archive file fails with a clear message.
- **FR-22** Track a "dirty" flag and prompt to save on close / new / open when there are unsaved changes; show the current project filename in the window title.

---

## 7. Non-functional requirements
- **NFR-1** Windows + macOS parity; no Windows-only APIs in logic units (guard DLL loading as `uAntimonyAPI` already does).
- **NFR-2** Manual object lifetime: `try…finally … .Free` for every locally created object; matrices/vectors freed deterministically.
- **NFR-3** UI defined in `.fmx`; avoid building controls in code unless unavoidable.
- **NFR-4** Naming: forms `Tfrm…`/`frmMain`, controls `btn/edt/lbl/cbo…`, fields `F…`.
- **NFR-5** A fit run must not freeze the UI (background thread, marshalled progress updates).
- **NFR-6** A single fit evaluation must run the simulation at most once per trial parameter vector (caching per §4).

---

## 8. UI layout (v1) — Hybrid: persistent plot + fixed parameters + tabs

Single main form. A horizontal `TSplitter` divides a **left work area** from a
**persistent plot panel on the right** (mirrors the Iridium simulator's always-visible
plot). The left work area is itself split vertically: a **tabbed upper region**
(Model / Data / Results) over a **fixed lower region** (Parameter grid + optimizer/Run
controls) that stays visible at all times, because it is the panel the user drives during
fitting.

```
+--------------------------------------------------------------+
| Toolbar: New  Open  Save  Save As   |   (project title)      |
+----------------------------+---------------------------------+
| TabControl (upper-left)    |                                 |
|  [ Model ][ Data ][Results]|                                 |
|  <active tab content>      |    Persistent plot panel        |
|                            |    (TSkPlotPaintBox)            |
+----------------------------+    - data points + fitted curve |
| Parameters grid (fixed)    |    - residuals (toggle/second)  |
|  checkbox|id|init|lo|hi|... |                                 |
| Optimizer: [LM v] tol[  ]  |                                 |
| [ Run ] [ Cancel ]  status |                                 |
+----------------------------+---------------------------------+
        ^ vertical splitter          ^ horizontal splitter
```

### Component tree (FMX, defined in `ufMain.fmx`)

- **`tbMain: TToolBar`** (top) — `btnNew`, `btnOpen`, `btnSave`, `btnSaveAs`. Window title shows the project filename + dirty marker (FR-22).
- **`splMain: TSplitter`** — separates left work area and right plot.
- **Right — `pnlPlot: TLayout`** (persistent)
  - `plotFit: TSkPlotPaintBox` — experimental points + fitted model curve(s) per observed column, with **Y error bars** on the observed points from imported errors (FR-16); `plotResiduals: TSkPlotPaintBox` below it (via `splPlots`) shows residuals as **stems to the zero line** (FR-17). Both support **double-click to edit** and **legend click-to-toggle** (FR-16a); `btnEditFit` opens the same editor and `btnSelectResiduals` chooses which residual columns to show.
- **Left — `pnlWork: TLayout`**, split by `splWork: TSplitter` into:
  - **Upper — `tabWork: TTabControl`**
    1. **`tbModel: TTabItem`** — `memAntimony: TMemo` (Antimony editor) · `btnLoadModel` (open SBML/Antimony file, SBML shown as Antimony) · `btnApplyModel` (Antimony→SBML→RoadRunner) · `btnExportSBML` (export current model to SBML, FR-1b) · `memModelErrors: TMemo` (Antimony/SBML errors) · read-only global-parameter list.
    2. **`tbData: TTabItem`** — `grdData: TStringGrid` · `btnImportCSV` / `btnPasteData` / `btnClearData` · `cboDatasetKind` (time-course / dose-response) · a mapping row of `TComboBox`es (data column → model symbol) · weighting option.
    3. **`tbResults: TTabItem`** — copy-pasteable goodness-of-fit report (final χ²/SSR, R²/RMSE, **AIC/AICc**, iterations, converged) · fitted-values table with **LM standard errors** · **correlation and covariance matrices** in the report, plus a **correlation-matrix grid** when available (LM only, FR-18/FR-18b) · `btnResetParams` (restore pre-fit values, FR-19).
  - **Lower — `pnlParams: TLayout`** (fixed, always visible)
    - `grdParams: TStringGrid` — one row per global parameter: **fit** checkbox, id, initial guess, lower bound, upper bound, fitted value, ±error. Master-detail editing as agreed (grid + inline edit).
    - `cboOptimizer: TComboBox` (Levenberg–Marquardt / Nelder–Mead) · tuning fields (`edtMaxIter`, `edtTolerance`) · `btnRun` · `btnCancel` · `lblProgress` (iteration / current χ²).

### Layout checklist for the designer
- Use `Align = Client/Left/Right/Top/Bottom` + splitters, not absolute positions, so the form is resizable and behaves on macOS.
- Give the fixed `pnlParams` a sensible minimum height; let `tabWork` take the remaining space.
- Right plot panel `Align = Client` within its container so it grows with the window.
- Keep all controls in `ufMain.fmx` (NFR-3); wire events to engine units, no numeric logic in the form.

---

## 9. Resolved decisions
- **Q1** ~~Project persistence.~~ **Resolved: in scope for v1.** Save/load a fitting project (model + data + parameter selection + optimizer settings) to a file — see §6.6 and `uFitProject.pas`.
- **Q2** ~~Standard-error reporting.~~ **Resolved:** v1 reports the covariance-based standard error from **Levenberg–Marquardt** only. Nelder–Mead fits report fitted values without error estimates. Bootstrapping / profile likelihood → v2 (§11).
- **Q3** ~~Dose-response swept variable.~~ **Resolved:** v1 supports **boundary species** sweeps only; global-parameter sweeps → v2 (§11).
- **Q4** ~~Plotting component path.~~ **Resolved:** `RhodyComponents\PlottingComponent` (for `TSkPlotPaintBox`) has been added to the `.dproj` search path.
- **Q5** ~~GUI structure.~~ **Resolved:** v1 uses the **hybrid layout** — persistent right-hand plot, tabbed upper-left (Model / Data / Results), and a fixed lower-left parameter grid + optimizer/Run controls. Fully specified in §8.
- **Q6** ~~Project file format.~~ **Resolved:** projects are stored as a **COMBINE/OMEX archive** (`.omex`) — `manifest.xml` + `project.json` + one CSV per dataset — via `System.Zip`. No backward compatibility with the pre-release single-JSON `.mfit` (clean break). See §6.6.
- **Q7** ~~CSV representation of per-point errors and missing values.~~ **Resolved:** errors inline as `value +/- error` (ASCII `+/-`, U+00B1 also accepted); empty cell = missing; one column per series. The column→symbol mapping lives in the project JSON, not the CSV, so the CSV stays a plain data table.
- **Q8** ~~SBML export.~~ **Resolved:** in scope for v1 — export the current model to SBML (FR-1b). SBML *import* was already supported through the load path (FR-1a).

---

## 10. Suggested build order (milestones)
1. **M1 — Model load path.** Wire Antimony editor + file load → SBML → RoadRunner; list global parameters. Verify with a small model.
2. **M2 — Data ingestion.** CSV import + grid + column→symbol mapping (time-course first).
3. **M3 — Simulation preview.** Plot model output vs. data with current (unfitted) parameters using `TSkPlotPaintBox`.
4. **M4 — Fitting engine (Design B).** Vendor + refactor optimizers to a vector objective; Nelder–Mead first (no derivatives), single time-course dataset, background thread + cancel.
5. **M5 — Levenberg–Marquardt** path + covariance standard errors.
6. **M6 — Steady-state / dose-response** fitting (boundary-species sweep).
7. **M7 — Session persistence.** Save/load fitting project (`uFitProject`), dirty tracking, window-title filename.
8. **M8 — Results polish.** Residual plot, goodness-of-fit metrics, **parameter correlation matrix** (from LM covariance), reset/re-run.
9. **M9 — Post-v1 refinements (shipped).** Plot enhancements — observed **error bars**, residual **stems**, **double-click** styling editor, **legend click-to-toggle** (§6.5); **AIC/AICc** and copy-pasteable **correlation + covariance** in the report (FR-18/18c); project storage migrated to a **COMBINE/OMEX archive** (§6.6); **SBML export** (FR-1b).

---

## 11. v2 — planned enhancements (out of scope for v1)

Deliberately deferred; recorded so v1 architecture leaves room for them.

### 11.1 New global optimizers (parallelized)
Add population-based **global** optimizers that avoid the local-minimum traps of LM /
Nelder–Mead and are naturally parallel across cores:
- **Particle Swarm Optimization (PSO).**
- **Differential Evolution (DE).**

Both evaluate a *population* of parameter vectors per generation, each requiring an
independent simulation — an embarrassingly parallel workload well suited to Delphi's
`TParallel.For` / thread pool on a multicore machine. *Architectural implication for v1:*
the fitting engine's residual/objective must be **thread-safe or cleanly replicable per
worker** (each worker needs its own RoadRunner instance / model state), and the objective
should already take a **parameter vector** (Design B, §4). Building v1 this way makes the
v2 optimizers a mostly additive change.

**DE variant — self-adaptive (jDE).** Plain DE needs the user to tune the
differential weight *F* and crossover rate *CR*, which is exactly the kind of
friction the ease-of-use mission (§1) rejects. v2 therefore uses a **self-adaptive
DE (jDE)** that evolves *F* and *CR* internally, so a novice has nothing to set.
PSO uses standard **Clerc constriction** coefficients (χ, c₁=c₂=1.49618) as
non-tunable defaults for the same reason.

**Development approach — a standalone benchmark harness (`OptimizerBench`).**
The optimizers are developed and validated in a separate command-line project
*before* they are wired into the app, so their correctness is assessed against
**standard benchmark functions with known optima** (Sphere, Rosenbrock, Rastrigin,
Ackley, Griewank, Schwefel, plus 2-D classics — per the Surjanovic & Bingham
library / CEC suites) rather than tangled up with simulation, weighting, and UI
noise. Key pieces (already scaffolded):
- A **dependency-free** shared contract, `uGlobalOptimizerTypes` (`Optimizers\Global\`):
  a scalar `TCostFunction`, box `TBounds`, options/result records, a
  progress+cancel callback, and the `IGlobalOptimizer` interface. No RoadRunner /
  FMX references, so the *same units* compile into both the harness and the app —
  what is validated is what ships. The fitting engine will supply its
  residual-sum-of-squares as the `TCostFunction`.
- A reproducible seeded PRNG (`uPRNG`, splitmix64) so stochastic runs are
  identical across seeds and platforms.
- The `OptimizerBench` console project: benchmark suite, and a multi-seed runner
  reporting **success rate, best/median/mean/worst cost, and mean evaluations**
  under a shared evaluation budget (single runs of a stochastic method prove
  nothing).
- A **random-search baseline** (the floor a real optimizer must beat); a stronger
  Levenberg-Marquardt / Nelder-Mead baseline will be added via each benchmark's
  optional residual form (LM is least-squares, a different contract than the
  scalar-cost interface, so it is not forced through `IGlobalOptimizer`).
- **Order of work:** prove each optimizer **serial** on the benchmarks first, then
  parallelise the population evaluation with `TParallel.For` and confirm the
  parallel version reaches the same success rates.

#### 11.1a Integration into the app — DONE (serial), 2026-07-26

`TOptimizerKind` gained `okParticleSwarm` and `okDifferentialEvolution`, appended
so nothing that persisted an ordinal changes meaning. They reach the engine
through **`TGlobalOptimizerAdapter`** (`Optimizers\Global\uGlobalAdapter.pas`), a
`TOptimizerBase` descendant that presents `IGlobalOptimizer`'s scalar cost as the
residual-vector contract `runFit` drives. `runFit` itself is untouched, which is
what guarantees Levenberg-Marquardt could not change: its B2 numbers are
identical either side of this work (SSR 27.1354, 6 iterations, 118 evaluations).

Decisions worth keeping:

- **Bounds are mandatory** for a population method, because the starting
  population is drawn uniformly from the box and there is no uniform draw from an
  infinite interval. A parameter's bounds default to `±Infinity`, so
  `readyToFit` checks this and names the offending parameters. This is the exact
  mirror of Levenberg-Marquardt's "at least as many observations as parameters".
- **The `N ≥ K` check moved out of `TOptimizerBase.Create` into
  `TMarquardt.Create`**, where it belongs — it is a least-squares requirement.
  `readyToFit` had always documented it as LM-only, so an under-determined
  Nelder-Mead run passed the readiness check and then raised in the constructor.
  That latent bug would have blocked B2's 116-parameters-against-110-observations
  case, which is the whole point of having global optimizers.
- **The initial guess is evaluated once** and kept if the swarm never beats it.
  PSO and DE seed at random inside the box and otherwise ignore the guess, so
  without this a fit could return something worse than the point the user started
  from. One evaluation buys the guarantee that it cannot.
- **No standard errors.** A population method produces no covariance, so
  `HasStandardErrors` stays False, as it does for Nelder-Mead. Reporting a
  swarm's spread as a standard error would be an invented number; uncertainties
  for a global fit are §11.2's problem.
- **`maxIterations` means generations**, and the run normally ends on the
  generation limit or the stall counter (60 generations without improvement), not
  on convergence. The status message says so rather than claiming convergence.
- **Parallel is off and not switchable from the UI.** See below.

`Tests\B2GlobalTest.dpr` is the integration test: readiness both ways, all four
optimizers on the same problem from the same start, the never-worse-than-start
guarantee, bit-identical repeatability under a fixed seed, and fitted values
inside their bounds. At twelve generations DE already reached SSR 26.97 against
Levenberg-Marquardt's 27.14 on the same eight parameters.

#### 11.1b Parallel population evaluation — DONE, 2026-07-26

A generation is tens of independent trial vectors, each costing a simulation, so
this is where the real speed-up lives. On B2, 20 logical processors:

| | serial | parallel | pool build | speed-up |
|---|---|---|---|---|
| Particle swarm | 3347 ms | 1022 ms | 520 ms | ×3.3 end to end, ×6.7 on the fitting |
| Differential evolution | 7071 ms | 1406 ms | 523 ms | ×5.0 end to end, ×8.0 on the fitting |

**It is on by default** (`TFittingEngine.Parallel`, the "Use all processor cores"
box, saved in the project as `optimizer.parallel`). Defaulting it on is only
defensible because the answer does not change, which is the property
`Tests\B2ParallelTest.dpr` exists to hold: for a fixed seed the parallel result is
**bit-identical** to the serial one, for both optimizers, in the SSR and in every
fitted value. That works because PSO and DE keep every random draw and every
position update on the calling thread and parallelise only the objective calls,
so the sequence of trial vectors is the same either way.

**Design.** `TSimWorker` owns one `TModelManager`; the engine holds a pool and the
objective leases one per evaluation. Worker 0 borrows the engine's own model, so a
serial run is byte-for-byte what it was and the engine's model still holds the
solution at the end. Copies are loaded with `loadFromSBML (sbml, needAntimony :=
False)` — skipping the SBML→Antimony back-conversion, which nobody reads on a
worker and which was most of the pool's cost (~3 s down to ~0.5 s for 20
instances). Everything on the objective path (`applyTrialParameters`,
`modelValues*`, `sweepOverDoses`, `reachSteadyState`, `simulateOverGrid`) now takes
an explicit `model` parameter rather than reaching for `FModel`.

**The condition, established by `Tests\ParallelProbe.dpr`:** instances may
simulate concurrently — bit-identical to serial, no cross-talk — *provided every
instance is LOADED serially first*. Loading compiles through LLVM, which is the
part with global state. `buildWorkerPool` therefore builds the whole pool on the
calling thread before any worker runs.

**Three bugs this shook out, all worth remembering:**

1. **`leaseWorker` must block, never share.** The first version handed back
   worker 0 when the pool was empty, reasoning that a pool sized to the processor
   count could not run dry. Wrong: `TParallel.For` uses the default `TThreadPool`,
   which *grows* past the processor count, and two threads then drove one
   RoadRunner instance — `STATUS_HEAP_CORRUPTION` within seconds. There is now a
   semaphore and no fallback.
2. **Every shared counter needs interlocking.** `FSimulationCount` was interlocked
   from the start; `TOptimizerBase.FEvaluations` was not, and B2ParallelTest caught
   it precisely — 1280 evaluations against the serial run's 1281, while the
   interlocked simulation count matched exactly.
3. **A pool copy needs the *identical* selection list.** `FSetColumns` holds
   positions in that list, so a copy left on the model default reads different
   species entirely. The first attempt freed `FSelection` without ever assigning
   it; the fits then differed by 8–77%, with matching evaluation counts, which is
   the signature of a correct search over a wrong objective.

**Known and accepted:** `libGetLastError` takes no `rrHandle` — it is
process-global. `simulateAtTimes` gained a `quiet` flag so the objective's hot
path does not consult it (a failed trial vector is ordinary and its message is
never read); the preview and observation paths still get the full text.
`ParallelFailProbe.dpr` ran 320 concurrent *failing* simulations without incident,
so this is a diagnostics concern rather than a stability one.

#### 11.1c Levenberg-Marquardt polish after a global run — DONE, 2026-07-26

A global search gets into the right basin and then crawls, and it produces no
standard errors at all. `runFitWithPolish` chases it with Levenberg-Marquardt
started from wherever it finished — refining the answer and yielding the
covariance a swarm cannot. Exposed as **"Then polish with Levenberg-Marquardt"**
next to the optimizer controls; ignored when Levenberg-Marquardt is itself the
choice.

Three decisions worth keeping:

- **The checkbox is never greyed out.** A disabled control cannot explain itself,
  and a hover tip is only found by someone who already suspects there is
  something to find. When the polish cannot run it runs the global fit anyway and
  says why, at the top of the Results pane, with the user's own numbers and the
  steps that would make it possible. B2 as published is exactly this case: 116
  parameters against 110 observations leaves seven directions unconstrained.
- **The user's guesses are restored.** The polish must start from stage one's
  solution and `runFit` reads its start from the parameter table, so the guesses
  are borrowed and put back in a `finally`. A two-stage run must not quietly
  overwrite what a one-stage run leaves alone.
- **A failed polish leaves the global result standing** rather than replacing a
  good answer with a bad one, and `TFitResult.PolishedFrom` names the first stage
  so a polished result never presents itself as a single fit.

#### 11.1d Correctness and reporting fixes found by GUI testing, 2026-07-26

All found by driving the real application, none by the test suite:

- **splitmix64 vs `$Q+`.** `uPRNG` wraps modulo 2^64 by design; the app's Debug
  config enables overflow checking, so *every* PSO and DE run died with "Integer
  overflow" on its first random number while the whole test suite passed. The
  tests were built by a bare `dcc64` command line, which defaults overflow and
  range checking OFF. `Tests
un_tests.bat` now passes `-$Q+ -$R+`; see
  [tests-must-match-app-compiler-switches] in the project memory.
- **A UI/worker race on the engine's own model.** `lstDataSets`, `cboPlotView`
  and `chkShowAllSets` are not disabled during a fit, and each reaches
  `buildPreviewCurve` → a simulation on `FModel`, which *is* worker 0's instance.
  Guarded in `readyToSimulate` rather than by disabling more controls, since every
  simulate path funnels through that one function whereas the UI has many routes
  to it.
- **Convergence was never reported for a global run.** `Converged` required the
  cost to reach `TargetCost + TargetTol`, i.e. an SSR of ~0, which no fit to real
  data reaches — so every PSO/DE run was flagged "stopped at the iteration limit
  without converging". A run that ends on the stall counter is now reported as
  converged; only exhausting the generation budget while still improving is
  flagged, where "try more generations" is real advice.
- **The parameter filter ignored ticked rows,** so the search box stopped working
  entirely once everything was ticked — precisely when it is most needed. The
  filter now applies uniformly; a **count of ticked parameters under the grid**
  replaces the safety it was providing.
- **Chi-square and AIC were reported for under-determined fits.**
  `DegreesOfFreedom` is clamped to 1 to avoid dividing by zero, which turned
  "weighted SSR / 1" into something that reads like a reduced chi-square and is
  not one. `HasDegreesOfFreedom` now gates both, and R² carries a note that a high
  value means little when parameters outnumber data points.
- **Wording.** "The fitted model explains little of the data" at R² = 0.88 is
  false — that is 88% of the variance. The quality note now states the figure and
  the benchmark and lets the user judge, mentions when weighting is depressing it,
  and the banner reads "WORTH CHECKING" rather than "THIS FIT LOOKS UNRELIABLE".
- **A `Cores` box**, defaulting to the processor count, because a fit taking every
  core makes the machine unusable. And **`Set bounds...`**, which bounds every
  ticked parameter at a factor either side of its guess — the factor-10 case
  reproduces B2's published bounds for 108 of its 116 parameters exactly.

#### 11.1e libroadrunner is not thread-safe — diagnosed 2026-07-28, worked around, speed-up still owed

**The symptom.** A full B2 fit (144 fittable parameters, differential evolution,
parallel on) killed the process outright: no exception, no dialog, no Delphi error
code. Exit code `0xC0000374` `STATUS_HEAP_CORRUPTION`, sometimes `0xC0000409`.
Windows fail-fasts the process, which is why nothing was reported.

**It was not GUI threading**, which had been the working theory since an earlier
session. It reproduces in a console harness with no UI at all.

**Two independent faults, both in the DLL.** `Tests\RRErrorRaceProbe.dpr` is the
reproducer: N threads, each with its own instance, all loaded serially beforehand,
one switch between simulations that succeed and simulations that fail. Eight
threads, 150 iterations each:

| what the threads do | result |
|---|---|
| reset + simulate only | 1200 simulations, exit 0 |
| + 144 parameter **reads** per iteration | exit 0 |
| + 144 parameter **writes** per iteration | corrupted |
| simulations that **fail**, unserialised | corrupted, every run |
| simulations that fail, **serialised** | 1200 simulations, exit 0, twice |

1. **`libSetGlobalParameterByIndex` is unsafe across instances.** Reads are fine,
   simulation is fine; concurrent writes corrupt the heap. This is exactly what
   `applyTrialParameters` does — 144 writes per evaluation, per worker.
2. **A failing CVODE step reaches shared state.** The probe passes `quiet` and
   never reads roadrunner's error string, so the damage is done while the DLL
   *records* the failure, before control returns. `setLogLevel` does not prevent
   it and does not even silence sundials' own messages, which are written directly
   rather than through roadrunner's logger; this build exposes no error-handler
   setting among its twelve integrator parameters.

**The workaround.** One process-wide recursive lock,
`TModelManager.beginModelWrites` / `endModelWrites` — process-wide because the
state the DLL shares is process-wide, so a per-instance lock would guard nothing.
Held around parameter writes, around `reset`, and around the integration itself
whenever `FWorkerCount > 1`.

**The cost, measured, and it is the whole point of this section.** Fault 1's lock
is free: 144 trivial calls against a multi-dataset ODE solve. Fault 2's is not.
With condition grouping (§13 step 3) an evaluation *is* one integration, so
serialising it removes the entire benefit.

Benchmarked properly — four runs, serial and parallel alternating so machine drift
cannot bias one side, 25 generations of B2 each, nothing else running:

| | run 1 | run 2 | mean | per generation |
|---|---|---|---|---|
| serial, 1 instance | 109.5 s | 111.1 s | 110.3 s | **4.41 s** |
| parallel, 20 instances | 121.2 s | 121.7 s | 121.5 s | 4.47 s (excl. pool build) |

All four finished at cost 37.0506, so the "same answer either way" guarantee still
holds. But **parallel is now a net LOSS**: marginally slower per generation from
lock contention and cache pressure, and about 10% slower end to end because of the
9.7 s pool build, for which it also spends 90 MB more memory.

(An earlier version of this section quoted "4.4 against 4.5 seconds" from two
single samples taken while other heavy runs were competing for cores. The table
above replaces it.)

**Consequence for the UI — RESOLVED in §11.1g.** This section originally said
`chkParallel` defaults ON and therefore made every global fit pay a pool build and
the memory for a guaranteed loss, and that the honest default was OFF. What
happened instead is better: the box now means *worker processes*, which do go
faster, and the in-process thread path moved behind
`TFittingEngine.AllowThreadParallel`, which defaults to False. So the box stays on
and now earns it. The thread path is kept only against the day the DLL is fixed.

**Getting the speed back — open, and a real decision.**

1. **A libroadrunner whose integrator failure path is thread-safe.** The right
   fix, and the only one that keeps the architecture as it is. `RRErrorRaceProbe`
   is small and self-contained enough to hand to whoever builds the DLL.
2. **Worker processes instead of worker threads.** Each process gets its own copy
   of the DLL and its own globals, so both faults disappear and the speed-up
   returns in full. Costs process lifecycle management and marshalling parameter
   vectors out and costs back — but it is immune to any further DLL thread-safety
   surprise, which given two found in one afternoon is worth weighing.

**Three hypotheses tested and killed**, recorded so nobody repeats them:
`TThreadPool` growth from tasks blocking inside the cost function (real, fixed —
see `MaxParallel` — but not the cause; it died at 6 threads); a fixed-size buffer
overflowing near generation 150 (no such buffer exists); and the error string
alone (fault 1 masked fault 2, so an earlier retraction of the error-string theory
was itself premature).

#### 11.1f Worker PROCESSES — pool built and measured, GUI integration outstanding, 2026-07-28

**Why.** §11.1e leaves parallel fits correct but exactly as fast as serial, because
the integration has to be serialised around libroadrunner's shared state. Fixing
the library needs another group. Separate processes share nothing, so both faults
stop applying and no locks are needed at all.

**Measured, and this is the headline.** A 200-vector B2 generation (144 parameters)
against the same generation evaluated serially in-process. Every run also compares
its costs against the serial ones:

| workers | pool time | speed-up | costs match serial |
|---|---|---|---|
| 8 | 366 ms | 4.34x | exactly |
| 12 | 235 ms | 6.54x | exactly |
| 16 | 199 ms | **7.80x** | exactly |
| 20 | 196 ms | 7.75x | exactly |

Serial was ~1550 ms (7.8 ms per evaluation). **16 workers is the sweet spot**; 20
buys nothing measurable while costing four more processes and four more model
loads, the same flattening the in-process thread scaling showed at 16 (§11.1e),
consistent with hyperthreading rather than more real cores.

Against the 11x ceiling for concurrent integration, 7.8x is what is left after
round-trip cost and barrier imbalance.

**The pieces.**

- `uWorkerProtocol.pas` — the wire format. Fixed-width binary, no negotiation:
  parent and worker are built together, so a mismatch should be a build error.
- `Worker\MFitWorker.dpr` — the worker. Loads a project file, then answers
  batches of vectors with costs. Single-threaded by construction, so it never
  builds a pool and never pays §11.1e's locks.
- `uWorkerPool.pas` — spawn, batch, collect. Knows nothing about fitting; it moves
  doubles. Keeps process handling out of `uFittingEngine`.
- `Tests\WorkerPoolTest.dpr` — the measurement above, plus the correctness checks.

**The project file is the handoff.** A worker needs the model, datasets, column
mapping, weighting, parameter selection, bounds, scales and tolerances. Rather
than a message per item, the parent writes a temp `.omex` and the worker loads it
through the sequence in `uFitProject`'s header. Anything the app can save, a
worker can reproduce.

**Batching is not optional.** A round trip costs about 26 ms regardless of payload
size — not bandwidth (1.2 KB is microseconds) and not scheduler granularity, which
was tested with `timeBeginPeriod(1)` and made no difference. Whatever it is, it is
FIXED per exchange, so a batch amortises it:

| batch | overhead per evaluation |
|---|---|
| 1 | 26.4 ms |
| 5 | 5.1 ms |
| 10 | 2.5 ms |
| 20 | 1.3 ms |

**TWO BUGS WORTH REMEMBERING, both mine, both the same mistake.** I assumed the two
sides would independently agree on something arbitrary. Each produced a *plausible*
disaster: every cost came back `MaxDouble` instantly and the timing read as a 53x
speed-up.

1. **Parameter ORDER.** `FFittedIndices` is built by walking the parameter list, so
   a vector's meaning depends on list order — which comes from the model and does
   not survive a project round trip. Both sides had 144 parameters and 110
   residuals, permuted.
2. **Parameter SCALE.** The rule is log10 once `Upper/Lower >= spanRatio`, and for
   the usual `nominal/10 .. nominal*10` bounds that quotient sits exactly on 100
   to within floating-point rounding. Each side can decide differently per
   parameter, and then the same entry means a different number.

Both now travel explicitly in the handshake (`TWorkerIdHeader`): the parent sends
its ordered ids each with a scale, the worker permutes into its own order, FORCES
the scale rather than re-deriving it, and re-runs `prepareObjective`. A worker that
cannot match every id is dropped.

*The residual-count check passed straight through both.* What caught them was
comparing pool costs against serial costs and requiring them to be bit-identical.
Any future change here keeps that assertion.

#### 11.1g Wiring the pool into the application — DONE, 2026-07-28

The pool now runs real fits. Re-verified before any of this was changed:
`WorkerPoolTest 16 200` reproduced **7.11x** (against 7.80x recorded) with costs
still bit-identical to serial, so the machine and the build were in the state
§11.1f assumed.

**The seam is a batch hook at the POPULATION level, not behind the cost
function.** `TGlobalOptimizerOptions` gained `BatchCost : TBatchCostFunction` —
a whole generation in, its costs out, `False` for "I could not do this batch".
`TDifferentialEvolution.evaluate` and `TParticleSwarm.evaluate` try it first and
fall back on the existing serial or lane path if it declines, so a worker dying
mid-fit slows a run down instead of ending it.

It had to be at this level rather than hidden inside `TCostFunction`, because a
round trip costs ~26 ms against a 7.7 ms evaluation — a per-vector hook would be
slower than serial. The generation *is* the batch.

`BatchCost` takes precedence over `Parallel`/`MaxParallel`, which describe
in-process threads: a preference order, not a mode switch.

**Guards match the scalar path exactly, and that is load-bearing.**
`TGlobalOptimizerAdapter` wraps the engine's raw batch evaluator in the same
three things `evaluate` applies to one vector, in the same order: clamp into the
bounds, NaN to +Inf, advance the evaluation count (interlocked). Bit-identity
between the two paths is the assertion that caught both of §11.1f's bugs, and it
only holds if the guards match.

**Who decides, and on what evidence.** The engine builds the pool from `runFit`,
*after* the optimizer exists, because the decision needs to know how big the run
is. `IGlobalOptimizer` gained `PopulationFor (dim)` so the population rule lives
in one place and a caller can ask; the adapter exposes `plannedPopulation` and
`plannedGenerations`. The engine then times **one evaluation at the initial
guess** and estimates `members × generations × msPerEval`. Below
`WorkerPoolMinSeconds` (default **20 s**) it declines and says so.

One timed evaluation rather than a rule of thumb, because nothing about the model
or the data predicts the cost: B2 evaluations range from 7 ms to over 100 ms
depending on how stiff the parameters are. The estimate is an upper bound, since
most runs stop on the stall counter long before the generation budget — that bias
is deliberate and in the right direction: over-estimating wastes ten seconds on a
fit that turned out short, under-estimating wastes minutes on one that turned out
long.

**The caller writes the project file, as designed.** `TfrmMain.writeWorkerProject`
writes a GUID-named temp `.omex` before a population run and deletes it in
`fitComplete`. It differs from Save in two ways that matter: it captures the
**compiled** model, never the Antimony editor's unapplied text (a worker handed
unapplied edits would fit a different model, silently, with every handshake check
passing), and it carries no fit result (a worker never reads one).

**`chkParallel` now means worker processes.** Its old meaning — in-process
threads — is a measured net loss (§11.1e), so `TFittingEngine.AllowThreadParallel`
is a separate property defaulting to **False**. The thread path is kept and still
tested (`B2ParallelTest` sets it) because a thread-safe DLL would make it right
again overnight, but no user reaches it. `edtCores` is labelled **Workers** and
defaults to `min(16, ProcessorCount)` rather than `ProcessorCount`.

**A bootstrap replicate must never use the pool, and this is the dangerous one.**
A replicate fits resampled observations that exist only in the parent's memory
(`FResampledObserved`); a worker would load the project file, rebuild against the
**real** data, and return costs for a different problem. Every check in the
handshake — parameter count, ids, scales, residual count — passes, because none
of them looks at observed values. Refused in two places: `processPoolWanted`, and
`btnBootstrapClick`. See "Still to do" for how to parallelise bootstrapping
properly.

**Every failure is a fallback, never an error.** No project file, no worker
program, a pool that will not start, a worker that stops answering, a residual
count that disagrees with the parent's — each drops to one process and reports
why in the results pane ("Parallel : ..."). A fit that cannot have a pool runs at
serial speed and returns the same answer.

**What a REAL fit gets, and it is not 7.8x.** Measured through `runFit` on the
full B2 problem — 144 parameters, 12 generations of 200, everything else equal:

| | evaluations | wall clock | per evaluation |
|---|---|---|---|
| one process | 2601 | 38.21 s | 14.7 ms |
| 16 worker processes | 2601 | 21.87 s (incl. 10.8 s start-up) | 4.26 ms on the fitting |

That is **3.45x on the fitting** and **1.75x end to end** at twelve generations,
against the 7.1-7.8x §11.1f measured. Both numbers are real; they measure
different things, and the gap is worth understanding rather than averaging away.

Two causes, and neither is overhead:

1. **A real generation is not a uniform workload.** `WorkerPoolTest` evaluates the
   initial guess jittered by ±0.15, so every vector costs about the same — 7.74 ms.
   A real DE generation costs 14.7 ms a vector and varies enormously within itself,
   because the search proposes genuinely awkward parameter sets. The split is
   STATIC, so the worker handed the stiff vectors holds the barrier while the other
   fifteen idle. This is the imbalance §11.1f flagged as theoretical; it turns out
   to cost about half the available speed-up, which promotes the **dynamic queue**
   from "obvious next step" to the single biggest remaining win.
2. **The 10.8 s start-up is amortised over only twelve generations here.** At the
   default 200 generations it would be under 2% of the run, and end-to-end would
   approach the 3.45x figure.

The lesson for the next measurement: a synthetic generation of similar-cost
vectors measures the *transport*, not the *fit*. Both are worth knowing, but only
the second is what a user experiences.

`Tests\WorkerPoolFitTest.dpr` is the integration test: the same DE fit run twice,
serial and pooled, asserting the sum of squares, the weighted sum, the evaluation
count, the generation count and **every fitted value** are bit-identical; that the
size rule declines a small fit and says so; and that Levenberg-Marquardt never
gets a pool. `WorkerPoolFitTest [generations] [all]` — the default eight
parameters over eight generations is the wiring check, `all` ticks all 144 and is
how the end-to-end figure is measured.

**Still to do.**

- **Bootstrapping in parallel.** Today it is only made *safe*, not fast. Two ways,
  and the second is better: (1) send the resampled observations — one double per
  measurement, 110 for B2, in measurement-plan order, which is already a hard
  contract both sides derive from the same project — and have the worker overwrite
  its plan's `Observed`; or (2) give each worker a whole **replicate**, since a
  replicate is an independent fit. (2) has no per-generation barrier and no
  imbalance from stiff vectors, so it should scale better than the 7.1x a single
  fit gets, and it builds one pool for the whole bootstrap rather than one per
  replicate. It needs `MFitWorker` to run an optimizer rather than answer costs.
- **Delete the thread path, or fix the DLL.** Carrying both mechanisms is the real
  cost of §11.1e. `TSimWorker`, the free list, the semaphore, `beginModelWrites`/
  `endModelWrites` and the `MaxParallel` lanes are now dead weight, kept on the bet
  that libroadrunner gets fixed. `RRErrorRaceProbe.dpr` is small and self-contained
  enough to hand to whoever builds the DLL; that is the fix that removes all of it.
- **Dynamic queue — now the biggest remaining win, not a nicety.** The split is
  static, so one worker handed stiff vectors holds the barrier while others idle.
  The full-fit measurement above puts the cost of that at roughly half the
  available speed-up (3.45x achieved against 7.1x transport-limited), which is far
  more than the theoretical framing in §11.1f suggested. Handing out the next chunk
  as each worker reports back needs a parent thread per worker, which is safe
  because those threads only move bytes.
- **macOS.** `CLAUDE.md` requires parity, and this is the outstanding gap.
  `uWorkerPool`'s interface is platform-free and everything above it — the batch
  hook, the size rule, the project handoff, the UI — is already portable; the
  private half is Windows `CreateProcess` and anonymous pipes and needs
  `posix_spawn` with the same redirection.

### 11.2 Advanced uncertainty quantification
Beyond LM covariance standard errors:
- **Bootstrapping** — resample residuals (or data points), re-fit many times, derive
  empirical confidence intervals / parameter distributions. Works with *any* optimizer, so
  it also gives Nelder–Mead / PSO / DE fits proper uncertainty estimates. Naturally
  parallelizable and reuses the fitting engine per resample.
- **Profile likelihood** — step each parameter across a range, re-optimizing the others at
  each step, to map likelihood-based confidence intervals and expose practical
  non-identifiability. The gold standard for kinetic-model parameter CIs.

*Architectural note:* `uFittingEngine` should expose a "run one fit → `TFitResult`" entry
point that both bootstrapping and profile likelihood can call repeatedly, so adding them
later does not require touching the optimizer internals.

#### 11.2a Profile likelihood — DONE, 2026-07-27

Hold one parameter fixed at a value it did not choose, re-optimise every other
parameter, record how much worse the fit gets, and repeat across a range. The
resulting curve is the answer: a sharp valley means the data pins the parameter
down, a flat floor means it does not constrain it at all.

**Why it beats a standard error.** A standard error comes from the curvature at
the optimum, so it is symmetric by construction and cannot represent a lopsided
interval — and real rate constants are lopsided. It also cannot tell "well
determined" from "flat valley that happens to be curved at this one point". The
profile shows both directly, and because the other parameters are re-optimised at
every step it already accounts for correlation between them, which a covariance
diagonal does not.

**Where the code lives.**

- `Optimizers\uProfileLikelihood.pas` — `TProfilePoint`, `TProfileBound`,
  `TParameterProfile`, `TProfileOptions`, and the threshold arithmetic. Model-free
  on purpose, so the threshold rules are testable without a simulator.
- `TFittingEngine.profileParameter` — drives it. Pins the parameter (`Fit := False`),
  walks outward in each direction, calls `runFit` at each step, restores every tick
  and guess afterwards. A profile is a measurement, not an edit; `B2ProfileTest`
  section `[4]` asserts the parameter table is unchanged afterwards.
- `uProfileRunner.pas` — background thread, since a profile is roughly
  `2 x StepsEachSide` inner fits per parameter (~13 s each on B2). Reports each
  verdict as it lands rather than at the end.
- `ufMain` — the **`Profile likelihood...`** button on the Results tab, and the
  lower plot.

**The threshold.** For a least-squares objective with the residual variance
estimated from the fit:

```
threshold = bestObjective x (1 + chi2(1, alpha) / degreesOfFreedom)
```

`chi2(1, 0.95) = 3.8415`. `profileThreshold` returns False when there are no
degrees of freedom — B2 as published, 116 parameters against 110 observations —
in which case the curve is still worth plotting but cannot be turned into an
interval, and the report says so rather than inventing one.

**Adaptive step sizing, and the bug that forced it.** The first version divided
the distance to the parameter's *bound* into equal steps. That does not work: the
bound is wherever the user happened to put it and the objective can climb far
faster. On `TwoStepSteadyState` the very first step overshot the threshold
ninefold, so each side stopped after one step, the profile had three points, and
the interval came out at ±0.2% — interpolated between the optimum and a point
nine times too far out. **Not merely coarse: wrong, and confidently so.**

Steps now aim to raise the objective by about a third of the threshold margin,
growing over flat ground and shrinking near a crossing. Widths on
`TwoStepSteadyState` went up 3.7–3.9x (k3 from ±0.80% to ±3.08%), and B2 went
from 1 of 8 identifiable to 2 of 8.

**Detecting a reference fit that was not at a minimum.** If any profile point
fits *better* than the fit the profile was centred on, that fit was not at a
minimum — and the threshold, computed from it, is then too low and the interval
too narrow. `FoundBetter` reports it and the profile refuses to certify an
interval.

The tolerance for "better" is measured against the **threshold margin**, not by a
fixed epsilon. A first attempt used a relative epsilon and flagged seven of B2's
eight parameters, including improvements of 0.03% — optimizers routinely stop that
short, and an alarm that fires every time stops being read. At 10% of the margin
one genuine case survives (`rmaxPFK`, 10.5321 against 10.5976).

**Validated against the covariance.** `Tests\B2ProfileTest.dpr`, 27 checks,
developed against the eight-parameter B2 subset precisely because
Levenberg-Marquardt is admissible there and therefore supplies an independent
standard error to check against. For `rmaxPTS`, the one parameter B2's data really
constrains, the profile half-width and 1.96 sigma agree to within 1–4%
(ratio 0.96–0.99).

The disagreements are the interesting part and the reason the feature exists.
`KPFKf6ps` profiles to a half-width of 0.119 against 1.96 sigma of 1.068 — the
covariance overstates its uncertainty about ninefold. Four of the eight have at
least one **open** side, where no finite error bar is honest at all, and
Levenberg-Marquardt reported a symmetric ± for every one of them.

**Reporting.** The numbers are meaningless without the surrounding text —
"threshold 1.68043" tells a reader nothing, and a bare range does not say it is a
confidence interval, at what level, or of what kind. The report therefore states,
once at the top: what was done, that the ranges are confidence intervals, the
threshold with its arithmetic spelled out, and what a 95% confidence interval does
and does not mean (it is not a 95% probability that this particular interval
contains the value). Per parameter it prints the two sides separately and flags a
lopsided interval in words. The footer covers the four caveats: one parameter at a
time so it is not a box; correlation already accounted for; data-derived weighting
makes the threshold approximate; and the interval depends on sampling density, so
re-run with more points to check it has settled.

`TParameterProfile` carries `Confidence` and `DegreesOfFreedom` so every message
states the level rather than hard-coding "95%". `chiSquareOneDF` holds constants
for 68%, 90%, 95% and 99%; only 95% is reachable from the UI so far, and 68% would
be the useful one to expose, being the ~1 sigma equivalent that compares directly
with a standard error.

**Two bugs found by GUI testing, both mine:**

1. **Silent failure.** `TProfileRunner` had `if prof <> nil then add` with no
   else, so a parameter that could not be profiled vanished — no message, no
   count. Combined with `showProfileReport` giving up on an empty list, a run in
   which nothing profiled produced a plot captioned "Profile likelihood" with
   nothing in it and no explanation whatsoever. Skips are now collected with their
   reason and always reported.
2. **`OriginOnAxis`.** `plotResiduals` forces the axes to include (0,0), which is
   right for residuals — zero is the reference — and wrong for profiles, which
   cluster around a ratio of 1.0 and were being squeezed into a sliver at the
   right-hand edge. Switched off for the profile view and restored for residuals.

**The plot.** All profiles share one pair of axes, with x as the parameter divided
by its fitted value. Without that normalisation parameters spanning 0.29 to 14336
cannot share an axis at all. As ratios they centre on 1.0 and become directly
comparable, which is also how the profile-likelihood literature presents them; y
is the objective, shared by every profile, so the threshold is a single horizontal
line and a flat curve under it reads as unidentifiable at a glance.

**Still to do in §11.2:** bootstrapping — now built at the engine level; see
§11.2c below for what landed and what is left.

#### 11.2b Preferences, and the settings a project has to carry — DONE, 2026-07-27

The tuning constants had accumulated as literals scattered through the code: the
profile's confidence level and step counts, the optimizer's seed and stall limit,
the number of preview points, the R-squared below which the results pane calls a
fit unreliable. None were reachable from the UI, and several of them change the
answer.

**The rule that decides where a setting is stored.** *If it can change a fitted
number, it travels with the project. If it changes only speed or presentation, it
belongs to this machine.* Two people opening the same `.omex` must get the same
answer, so anything the answer depends on is in the file; nothing else is.

- **Project half** (`uFitProject`) — optimizer seed, idle-generation limit,
  population size; profile confidence, points either side, refinement steps, stop
  factor; and the four numerics below.
- **Machine half** (`uAppPreferences`, JSON under the user's home directory) —
  parallel on/off, core count, preview point counts, the R-squared display floor.
  Parallelism qualifies because `B2ParallelTest` shows the results are identical
  to the bit; only the wall clock and the fan noise change.

`ufPreferences` shows the two groups under headings that say where each is
stored — "This project — saved in the .omex file" and "This computer — remembered
between sessions". A flat anonymous list would leave someone reasonably assuming
that changing the seed here affects every project they open.

**Project format version 5: the four numerics.** Version 4 added the optimizer and
profile settings above. Version 5 adds the four that had been silently inherited:

| Field | Default | Why it matters |
|---|---|---|
| `relativeTolerance` | 0 | CVODE's per-step relative error. |
| `absoluteTolerance` | 0 | The floor, for species approaching zero. |
| `spanRatio` | 100 | Bounds spanning at least this factor are estimated in log10. Changes the space the search happens in. |
| `derivativeStep` | 1E-4 | The finite difference LM builds its Jacobian from. On an ill-conditioned problem this decides the path the fit takes. |

A tolerance of **0 means "whatever the simulator is using"**, and the dialog shows
it as an empty box rather than the digit 0, which would read as a tolerance of
zero. On save, `captureIntegratorTolerances` asks the DLL what is actually in
force (`TFittingEngine.readIntegratorTolerances`) and pins that number into the
project, so a file records the tolerances that produced the fit rather than the
fact that nobody chose any. It only fills a field still holding 0; an explicit
choice is never overwritten.

**Deliberately not done.** The tolerances are *applied* only on the steady-state
sweep path. Setting them explicitly on the time-course path would change every
number this project has produced so far, and slow every fit. Recording them costs
nothing and is strictly better than the previous state, in which the value was
neither chosen nor written down; applying them is a separate decision.

`uFitParameter.setSpanRatio` exists because the bound setters call
`applyAutoScale` with no argument and cannot be handed the value any other way;
`applyAutoScale (spanRatio : double = 0)` treats 0 as "use the unit-level
`GSpanRatio`".

**Tested.** `Tests\TestProject.dpr` round-trips all four with values chosen unlike
the defaults (3.5E-9, 7.25E-13, 250, 2.5E-5), asserted as exact doubles, so a
copier that drops one shows up as the default. That test exists because three
separate copiers — writer, reader and `cloneFitResult` — had each independently
lost `weightedSumOfSquares`, and a round trip is the only check that catches all
three at once.

#### 11.2c Bootstrapping — DONE, 2026-07-27

Fit the data, keep the fitted curve, shuffle the leftover scatter around it to
make a new dataset that is statistically like the real one, re-fit that, and
repeat. The spread of the answers is the confidence interval. No assumption that
the objective is a parabola, no forced symmetry, and — the reason it matters
here — it works for **any optimizer**. Nelder-Mead, PSO and DE produce no
covariance matrix at all, so for those it is the only uncertainty estimate that
exists.

**Where the code lives.**

- `Optimizers\uBootstrap.pas` — the resampling and the interval arithmetic.
  Model-free on purpose, so the parts that are easy to get quietly wrong can be
  tested without a 468-second fit.
- `TFittingEngine.runBootstrap` — the driving loop, and
  `modelValuesAtMeasurements`, which evaluates the model at the fitted values
  across the measurement plan.
- `Tests\TestBootstrap.dpr` (48 checks, no simulator) and
  `Tests\TestBootstrapFit.dpr` (real model in the loop).

**How the synthetic data is made.** For each measurement the fit leaves a
weighted residual `e = (observed − model) × weight`. Those are drawn with
replacement and pasted onto the fitted curve: `observed* = model + e*/weight`.
The *weighted* residual is what gets pooled because a raw residual on a
metabolite running to 14000 is not interchangeable with one on a metabolite
running to 0.3, and the weights are exactly what puts the columns on a common
scale.

The pool is kept separate per observable. Weighting only makes columns
commensurate if it happens to match the real noise structure, and it often does
not. Measured honestly: stratifying moved the answer by 0–4% on the test model,
so it is insurance against a case that model does not exhibit rather than a fix
for a measured problem.

**The engine never touches the user's data.** The synthetic observations live in
`FResampledObserved` and are applied at the end of `prepareRun`, after the
measurement plan has been rebuilt from the real data — so a replicate inherits
the real weights and the real missing-value pattern, and only the values change.
Two things are restored in a `finally`: the resample is cleared, and the user's
initial guesses are put back. A left-behind resample would make the *next*
ordinary fit silently fit synthetic data and report a plausible, wrong sum of
squares; `TestBootstrapFit` asserts the SSR before and after a bootstrap is
identical to ten significant figures.

**Every replicate warm-starts from the point estimate.** That is what makes it
affordable — each replicate is a short refinement rather than a fresh search —
and it is standard, but it means a bootstrap cannot discover a better optimum
elsewhere and does not claim to.

**How accurate is it?** Measured rather than argued, by actually repeating the
experiment: 300 fresh noisy datasets from known parameters, each fitted, the
spread of the 300 answers taken as truth (`Tests\BootstrapProbe.dpr`, 25 points,
3 parameters).

| parameter | true sd | LM covariance | this bootstrap |
|---|---|---|---|
| k1 | 0.003817 | × 1.090 | × 0.914 |
| k2 | 0.006577 | × 1.077 | × 0.916 |
| k3 | 0.004692 | × 1.137 | × 0.937 |

The bootstrap runs 6–9% narrow, the covariance 8–14% wide, and the two therefore
disagree with **each other** by about 20% — which is what the test output looks
like at first glance, and is not a bug in either. The bootstrap is the closer of
the two. Both close as observations grow: the bootstrap-to-covariance ratio goes
from 0.79 at 50 observations to 0.94 at 200, and is insensitive to the noise
level and to the replicate count, so it is a small-sample property rather than a
scaling error.

That investigation also killed a wrong hypothesis of mine. The 20% gap looked
like the residual pool mixing observables of different scale; stratifying by
observable barely moved it. The probe exists so the next person does not repeat
the guess.

**What is refused rather than fudged.**

- Fewer than `MinimumUsableReplicates` = 20 usable replicates → statistics are
  reported but no interval, with `Lower`/`Upper` as NaN rather than a
  plausible-looking number. At 20 replicates the 2.5th percentile *is* the
  smallest draw.
- A replicate with any non-finite parameter is discarded **whole**. Keeping its
  good half would pair parameter 1 from replicate 7 with parameter 2 from
  replicate 8 and destroy any joint reading of the draws.
- Replicates that stopped on a bound are counted (`AtBoundCount`), because an
  interval built from them describes where the user put the limit.
- Bias is reported, not absorbed. A bias comparable with the spread means the
  percentile interval is in the wrong *place*, not merely the wrong width.

**The UI.** `uBootstrapRunner`, a background thread on the `uProfileRunner`
pattern, plus a **Bootstrap…** button on the Results tab with a **Replicates**
box beside it.

*Where the settings live, and why.* Replicates sits next to the button because it
is the one a user changes run to run; seed, confidence level and the
degrees-of-freedom correction are in the preferences dialog's **project** half,
because they are reproducibility settings changed rarely. All four are saved in
the `.omex` (format version 6). A tab control in `pnlRunControls` was considered
and rejected for now: Run, Cancel and the progress label have to stay visible
whatever tab is showing, so they would sit outside it anyway, and tab headers
cost about 30 px of an 80 px strip permanently. It becomes the right answer once
there are three or four post-fit methods with several settings each — §11.3
sensitivity analysis — and at that point the tab strip belongs on the **Results
tab**, next to the buttons that consume the settings, not in the run strip.

*The cost is MEASURED, not predicted — corrected 2026-07-28.* The prompt used to
multiply the replicate count by how long the fit just took, and quote minutes or
hours. That was wrong, and wrong by a large factor in the ordinary case, because
it contradicted the design two paragraphs above: a replicate warm-starts from the
point estimate and runs Levenberg-Marquardt or Nelder-Mead, so it is a short
refinement, not a repeat of a fit that may have been a full global search. A
38-second differential-evolution fit announced "2.1 hours" for two hundred short
local refinements.

Nothing available before the run fixes that — the per-replicate cost depends on
how many refinement steps each resampled dataset needs, which is a property of the
resampling. So the estimate moved to where it can be measured: the progress line
shows **"about N min left"** computed from the replicates already finished
(`bootstrapTimeLeft`), blank until two are in, because extrapolating a whole run
from one sample swings wildly enough to read as the tool not knowing what it is
doing — which, at that point, it does not.

The pre-flight prompt keeps a confirmation for large runs
(`ReplicatesWorthWarningAbout` = 200, the default, so the default itself prompts
once) but states the *shape* of the work rather than a number it cannot know:
that each replicate starts from the values just fitted and is usually much quicker
than the fit just run, and that a measured figure will appear shortly. Asking for
fewer than 20 replicates still warns that no interval will be reported and says
why.

The general rule this is the second instance of: **estimate from a measurement,
not from a proxy that merely correlates.** §11.1g times one evaluation to size the
worker pool for the same reason.

*Cancel keeps what it has.* Unlike a cancelled profile — where a half-walked
parameter would report a wrong answer for the side it never reached — a bootstrap
stopped at replicate 60 of 200 simply has a smaller sample. Whether 60 is enough
to quote an interval from is `TBootstrapResult`'s decision, not the button's.

*The plot* is a step outline per parameter, in the lower pane alongside residuals
and profiles, and there are **two views** because the same draws answer two
different questions.

**Bootstrap: all (relative)** overlays every parameter with x as the value
divided by its own fitted value — the same normalisation the profile view uses,
and the only way parameters spanning 0.29 to 14336 can share an axis. This says
which parameters the data pins down relative to each other. Bin edges are
computed once over the pooled normalised draws and shared by every parameter,
because different bin widths per curve would make one distribution look narrower
than another for reasons unrelated to the data. One black vertical at x = 1.

**Bootstrap: \<parameter\>** draws one parameter in its own units, so a value
fitted at 35 appears around 35 and reads as "35 give or take 4" instead of "1.0
give or take 0.11". That is the form a result gets quoted in and it is not
recoverable by eye from a ratio axis. The fitted value is drawn as a black
vertical and the interval bounds as grey dashed ones — possible here and not in
the overlaid view, where eight parameters' bounds would be a thicket — and the
numbers are printed on the status line so nobody has to read an interval off an
axis.

y is the fraction of replicates in both, so the picture does not change when the
replicate count does.

*Why the view combo grew a dynamic list.* Selecting one parameter needs a
chooser, and the plot toolbar had no room for one (624 of its 655 design pixels
were already spent). `cboPlotView` already answers exactly this question — what
is the lower pane showing — so its items are now built in code: Residuals,
Profile likelihood, then the bootstrap entries.

*And why that is not the whole answer.* One entry per parameter is a single
click while there are few of them, and a scroll bar once there are not — B2 fits
116. Past `ChooserThreshold` (25) the combo carries one **Bootstrap: choose
parameter…** entry that opens `ufPickParameter`: a filter box and a list showing
each parameter's fitted value and its interval half-width as a percentage,
because with a hundred parameters the question is almost never "show me this
named one", it is "show me the badly determined ones". The chosen parameter is
then appended to the combo in its own right, so switching back to it is a click
again rather than another trip through the dialog. Selecting the picker entry and
cancelling returns the combo to the overlaid view — leaving it sitting on
"choose parameter…" would have the list claiming one thing while the pane showed
another. Two parallel arrays
(`FPlotViewKind`, `FPlotViewParam`) carry the meaning, and `currentLowerView` is
the only supported way to read the selection; nothing compares `ItemIndex` to a
literal any more, because the list is no longer fixed. `selectLowerView` picks by
meaning and falls back to the nearest surviving entry, so a parameter that
disappears between one bootstrap and the next cannot leave the combo pointing at
someone else's distribution.

*Why not overlay everything in model units and let the legend isolate one.* That
was the natural suggestion and it does not work today: the component's
`CalculateDataBounds` ignores `Series.Visible`, so hiding a series removes it from
the picture but leaves it stretching the axis, and the isolated parameter
collapses to a spike at the edge. Written up as `plotting-requirements.md` §3.1a
— it reads as a one-line defect rather than a feature request, and fixing it
would make the legend version work.

Outlines rather than filled bars: the plotting component has no fill primitive.
That is written up as a request, with everything else the app wants from it, in
**`plotting-requirements.md`** — the one item worth building is a filled-area
series, because it is also what the confidence envelopes of §11.5 need.

### 11.3 Sensitivity analysis of fitted models
After a fit, analyze how model outputs respond to the fitted parameters — local
sensitivities (RoadRunner already exposes scaled/unscaled control-coefficient and
elasticity matrices; see `uRoadRunner.getScaled*ControlCoefficientMatrix`,
`getScaledElasticityMatrix`) and optionally global/variance-based sensitivity. Presented
as tables/heatmaps and tied into the plot panel. Helps interpret which parameters actually
drive the fitted behaviour and complements the identifiability work.

### 11.4 Multi-dataset support (high priority for v2)
Fit a model **simultaneously against multiple datasets** (e.g. several experimental
conditions or replicates), combining their residuals into one objective. This is expected
to be a major v2 feature. Architectural implications to keep in mind for v1:
- `uFitDataSet` should be shaped so a **collection** of datasets is a natural extension
  (v1 uses a single dataset, but avoid hard-coding "one dataset" assumptions in the engine).
- The residual adapter (§4, Design B) should be able to concatenate residuals across
  datasets; per-dataset simulation settings (time grid, sweep variable) travel with each set.
- The project-persistence format (`uFitProject`) should allow more than one dataset entry.

All three held up in v1. **The full design now lives in §13**, which supersedes this
sketch; what remains here is the original v1-era statement of intent.

### 11.5 Plotting component enhancements
Adding **confidence envelopes / bands** to the fit plot (shaded regions from bootstrap or
covariance-propagated uncertainty) will likely require **extending `TSkPlotPaintBox`** to
render filled bands behind curves. Flagged now because it affects the plotting component,
not just this app. *(Y **error bars** on observed points already landed in v1 — §6.5,
FR-16; confidence **bands** remain v2.)*

### 11.6 A novice-friendly fitting-experiment format (+ PEtab interop)
Once multi-dataset support (§11.4) is pinned down, draft a **new, deliberately simple
format for representing fitting experiments** — model reference, datasets, observable
mappings, parameters to estimate with bounds/priors, and optimizer settings — designed to
be approachable for novices (the audience PEtab struggles with). Deliverables:
- A specified schema (human-readable, e.g. a single well-documented file), aligned with the
  in-app project model (`uFitProject`, §5) so the app reads/writes it natively.
- A **bidirectional converter to/from PEtab**, so users can interoperate with the existing
  ecosystem without being forced to author PEtab by hand.
*Rationale:* directly serves the ease-of-use mission (§1); the multi-dataset data model must
exist first so the format covers real multi-source experiments.

### 11.7 Other v2 candidates
- Fitting initial concentrations / boundary species / compartment sizes.
- Dose-response sweeps over **global parameters** (not just boundary species).
- Parameter identifiability analysis (pairs naturally with §11.2 profile likelihood and §11.3 sensitivity).
- GUI enhancements building on the agreed v1 layout (§8).

#### 11.7a Plot styling does not survive a redraw — deferred, noted 2026-07-28

**The symptom.** Restyle a series in the plot editor — recolour a line, change a
marker — and the change holds until the next redraw, then reverts. Found while
making the bootstrap interval bounds addressable in the editor (§11.2c): the user
recoloured one and it did not stick.

**The cause.** The editor is modeless and live, so it edits the `TPlotSeries`
objects that are currently on the chart. `refreshPlot` calls
`plotResiduals.ClearSeries` and rebuilds every series from scratch, which frees
those objects and the styling with them. Almost any interaction triggers a
redraw — switching the lower-pane view, re-fitting, enabling a dataset — so in
practice the styling lasts seconds.

**What a fix needs.** The component already has the machinery:
`SaveSettings (key)` / `RestoreSettings (key)` / `HasSettings (key)`, plus
`CaptureStylingJson` / `ApplyStylingJson`. Styling is stored **per series name**
(`SeriesMap.AddPair (S.Name, S.SaveStyleToJson)`), which is why every series the
app creates must carry a unique, stable name — an unnamed one files its styling
under `""` and collides with any other unnamed series. That rule is now honoured;
it was not before, and it is the same defect that hid the upper interval bound
from the editor entirely.

So the remaining work is not plumbing but two decisions:

1. **What the key is.** One key per lower-pane view is the obvious answer
   (`residuals`, `profile`, `bootstrap`), because a user restyling the residual
   view does not mean the same for a profile. Whether it should also be per
   project — saved in the `.omex` — or per machine is open; per machine is
   probably right, since it is presentation, which is the §11.2b rule.
2. **When to capture.** Saving on every editor change is simplest but writes
   constantly; saving when the editor closes needs a notification the component
   may not expose.

**Priority: low.** It is an annoyance, not a wrong answer, and nothing about it
affects a fitted number. Recorded so it is not rediscovered from scratch.

---

## 12. v3 — exploratory / longer-term

- **Bayesian inference for parameter estimation.** Rather than point estimates + covariance
  errors, infer full **posterior distributions** over parameters given the data and priors —
  e.g. via **MCMC** (Metropolis–Hastings, adaptive/ensemble samplers) or approximate methods.
  Delivers principled credible intervals, naturally handles parameter correlations and
  non-identifiability, and lets users encode prior knowledge. Computationally heavy (many
  simulations), so it builds on the v2 parallel-evaluation and multi-dataset infrastructure.
  Recorded here so the idea isn't lost; design deferred.

---

## 13. v2 design — fitting against many measurements

Replaces §11.4 and two earlier drafts of this section. Written before any code.

### 13.1 The governing principle

The internal model described here is close to PEtab's. PEtab is capable and
well thought out, and it is also — by the admission of its own designers, and by
the argument in §1 — hard for newcomers. Its difficulty is not in what it can
express. It is in what it makes a user confront in order to express anything at
all: four linked tables, cross-referenced by identifiers the user has to invent
and keep consistent.

So the rule for this work, which outranks everything else in this section:

> **Complexity lives in the engine, not on the screen. A user with a simple
> problem must see a simple program. Every piece of interface beyond that
> appears only when the user's own data has made it necessary.**

Concretely, this means the program has no "advanced mode" switch and no setup
wizard. It infers what the user needs from what they have loaded. Someone who
loads one model and one data file must see the application exactly as it looks
today — one grid, one mapping row, the parameter table. They should never learn
that conditions or observables exist.

The rest of this section is written to that rule. §13.4 is the test of whether
it has been met, and is the part most worth arguing about.

### 13.2 Why the internal model changes

The current storage is a spreadsheet: one independent column, several value
columns beside it. Everything else follows from that, including the limitation
that started this work — species measured at different times cannot share a
dataset, because there is only one time column.

The B2 benchmark shows it. Five files, no shared columns, different row counts:

| file | measured | rows |
|---|---|---|
| `chass_exp_1.csv` | cpep, cg6p, cpyr, cf6p | 14 |
| `chass_exp_2.csv` | cglcex | 11 |
| `chass_exp_3.csv` | cg1p | 8 |
| `chass_exp_4.csv` | cpg | 15 |
| `chass_exp_5.csv` | cfdp, cgap | 10 |

`B2/AMIGO/b2_amigo.m` (around line 517) explains that these came from **one**
experiment; the species were simply sampled at different times, and their tool
required one time grid per experiment, so the data had to be split.

The important observation is that **the raggedness is a property of the storage
format, not of the data.** Nine species were measured on one occasion. It is
only the insistence on rectangular tables that makes that awkward.

So internally, stop storing rectangles. A measurement becomes an individual
thing:

```pascal
TMeasurement = record
    ObservableIndex : integer;   { what was measured }
    ConditionIndex  : integer;   { under what circumstances }
    Time            : double;    { or dose, for a steady-state fit }
    Value           : double;
    Error           : double;    { NaN when not supplied }
    DataSetIndex    : integer;   { where it came from - for plots and reports }
end;
```

Different species at different times is then not a special case at all. It is
just a list.

Alongside it, two small tables:

- **Conditions** — what was set differently for a group of measurements. A list
  of symbol/value pairs, where a value may be a number *or* a reference to a
  parameter being estimated (§13.3, item 4).
- **Observables** — what each measured quantity is. Normally just a model
  species. Optionally a formula over model quantities, which is what lets a
  scaling factor or an offset be fitted later (§13.8).

This is PEtab's shape, and the resemblance is deliberate: §11.6 commits to a
PEtab converter, which is nearly free if the internal model matches and fiddly
if it does not.

**A concrete payoff.** Grouping by condition rather than by file means one
simulation serves every measurement that shares a condition. All five B2 files
share initial conditions, so the engine runs **one** simulation per objective
evaluation — over the union of all the time points, reading all nine species —
rather than five. That is a five-fold saving on the benchmark, and it gets
better, not worse, as more data is loaded.

### 13.3 Turning PEtab's ideas into things a user can drive

Five translations. Each takes something PEtab expresses through identifiers and
cross-references, and expresses it instead through direct manipulation.

**1. Wide at the edges, long in the middle.** Users import spreadsheets and edit
in grids, and nobody wants to hand-edit a long-format measurement table. So
`TFitDataSet` survives essentially unchanged as the unit of import, editing and
plotting. The flat measurement list is built from the datasets when a fit runs.
The user continues to see the tables they imported.

**2. No identifiers, ever.** PEtab requires the user to invent `conditionId`
values and reference them from measurement rows. This is the single largest
source of its difficulty and the app must not reproduce it. Instead, conditions
are edited *on the dataset that has them*, as a short list of "what was
different". The program deduplicates identical condition lists internally and
assigns whatever identifiers it needs. **The user never types or sees a
condition ID.** Where two datasets turn out to share conditions, the program
says so in plain words — "same conditions as run 1" — rather than asking the
user to maintain that relationship.

**3. One question, not a table.** When a second dataset is added, the program
asks one thing: *was anything different about this run?* The default answer is
no, and answering no is the end of it. Only "yes" reveals a two-column list
(quantity, value) with the quantity picked from a drop-down of model symbols.

**4. Unknown values are ticked, not declared.** PEtab's mechanism for "this
differed between runs and I don't know what it was" is to write a parameter name
in the condition cell and declare that parameter elsewhere. The mechanism is
excellent and the ergonomics are not. In the UI, the value field takes a number,
**or** the user ticks "unknown — estimate it". The program then creates the
parameter itself, names it (`glucose_run2`), and adds it to the parameter grid
where it can be given bounds like any other. The user has expressed a real
statistical idea without meeting the word "parameter reference".

**5. Advanced things stay invisible until asked for.** A column maps to a
species, as it does today. That a mapping is *internally* a formula is not
surfaced; an "edit expression" affordance on the mapping row reveals it, and
nothing else advertises it.

**Vocabulary.** PEtab's terms are precise and off-putting. The interface should
say **data set**, **conditions**, **measured species**, **parameters** — words a
biologist already owns. "Observable", "simulation condition" and
"preequilibration" stay in the code and out of the window.

### 13.4 What the user actually sees

This is the test of §13.1. Five levels, each appearing only because the user's
data required it.

**Level 0 — one model, one data file.** Identical to the application today. No
dataset list, no conditions, nothing new. This is most users, most of the time,
and it must not regress by so much as a control.

```
+-- Data tab --------------------------------------------------+
| [Import CSV] [Paste] [Clear]        14 rows, 4 mapped         |
| Kind: (Time course) Weighting: [ ... ]                        |
| t | cpep | cg6p | cpyr | cf6p                                 |
| ...                                                            |
+---------------------------------------------------------------+
```

**Level 1 — several data files, same experimental setup.** This is B2. A dataset
list appears down the left because there is now more than one thing to choose
between. Nothing else changes; there are still no conditions anywhere, because
nothing differed.

```
+-- Data tab --------------------------------------------------+
| Data sets        | [Import CSV] [Paste] [Clear]               |
| [x] exp_1  4sp   +--------------------------------------------+
| [x] exp_2  1sp   | Kind: (Time course)  Weighting: [ ... ]    |
| [x] exp_3  1sp   | t | cpep | cg6p | cpyr | cf6p              |
| [x] exp_4  1sp   | ...                                        |
| [x] exp_5  2sp   |                                            |
| [+] [-]          | Conditions: same as the model  [Change...] |
+------------------+--------------------------------------------+
```

The single line "Conditions: same as the model — [Change...]" is the whole of
the conditions interface until someone clicks it. It is one line because at this
level the honest answer is one line.

**Level 2 — data files from different setups.** Clicking Change reveals a small
two-column list on the selected dataset. Still one main grid; the conditions
list is a panel, not a second grid competing for attention.

```
| Conditions for 'high glucose'                                 |
|   Quantity          Value                                     |
|   [cglcex      v]   [10.0    ]                                |
|   [+ add]                                                     |
```

The dataset list now shows a short summary per row ("glucose 10.0") so the
difference between runs is visible without clicking through them.

**Level 3 — something differed but is unknown.** The value field gains a tick
box:

```
|   [cglcex      v]   [        ] [x] unknown - estimate it      |
```

Ticking it adds a row to the parameter grid, already named and selected for
fitting. The parameter grid is where the user already manages bounds and
guesses, so nothing new has to be learned.

**Level 4 — observables that are not plain species.** Scaling factors, offsets,
fitted noise levels. Reached only through an explicit affordance on a mapping
row. Deferred well past the first release of this work (§13.8) and mentioned
here only to show it has a home that does not disturb the levels above.

**Rules that keep this honest:**

- The dataset list appears at two datasets and not before.
- The conditions line appears at two datasets, reading "same as the model" until
  changed. It never appears for a single dataset — there is nothing to contrast
  with.
- A one-line problem summary sits somewhere visible: *"5 data sets · 110
  measurements · 9 species · 1 condition · 12 parameters to fit."* One line
  standing in for what PEtab spreads across four files.
- No new tab, no new window, no wizard. Everything above lives inside the
  existing Data tab.

### 13.5 The engine

The objective function changes shape. Currently it simulates one dataset. It
becomes:

1. Build the measurement list from the enabled datasets (once per run, not per
   evaluation).
2. Group the measurements by condition.
3. For each condition: reset the model, apply the parameters being estimated,
   apply that condition's overrides, then run **one** simulation over the union
   of the time points that condition needs, selecting all the species its
   observables require.
4. Read each measurement's model value out of that result and form its residual.
5. Concatenate. One vector, in a fixed order recorded once so residuals can be
   attributed back to datasets for the plots and the per-dataset report.

Most of the per-dataset machinery already in `uFittingEngine` transfers:
`prepareSelectionList` already builds a species selection from a dataset,
`simulateAtTimes` already handles a non-uniform time grid, and
`accumulateResiduals` already knows how to weight and skip missing points. What
disappears is the assumption that one dataset means one simulation.

`runFit` and `readyToFit` lose their dataset argument. Preview and plotting keep
theirs — previewing is always about one dataset at a time.

**Order of application matters** and should be fixed: reset, then estimated
parameters, then condition overrides. A condition is a known experimental fact
and must win over a fitted value. Where a condition sets a quantity that is also
being estimated globally, warn — it is occasionally intended and usually a
mistake.

### 13.6 Weighting

Adding residuals from different sources into one number makes them compete, and
the competition is not fair by default. Two separate imbalances, both real in B2:

**Point count.** Dataset 1 contributes 4 species × 14 points = 56 residuals.
Dataset 3 contributes 8. Seven times the influence, purely from having been
measured more often.

**Magnitude.** A species sitting near 4.0 produces larger absolute errors than
one near 0.2, so the abundant species dominates even when both were measured
equally well.

Untreated, the program reports a good total while fitting the small and sparse
data badly, and the user has no way to see it.

COPASI's approach is worth copying because it is known to work and because users
arriving from COPASI will expect it: a weight computed **from the data itself**
per measured quantity — scaling by that quantity's mean, mean square or standard
deviation — plus a per-dataset multiplier the user can set. Where the imported
data carries error bars, those take precedence.

The default should therefore be relative rather than absolute error. `wmUniform`
stays available but is the wrong default once there is more than one data source.

And, most useful for the least work: **after a fit, show each dataset's share of
the total error as a percentage in the dataset list.** If one dataset is 94% of
the fit, that should be visible rather than deduced.

### 13.7 Parameter scale

Moved out of this section and **sequenced ahead of it** — see §14. It is not
multi-dataset work, it is needed sooner than multi-dataset work, and holding it
here would have implied otherwise.

### 13.8 What is deliberately not in the first pass

Recorded so the shape is known, and so nothing above blocks them:

- **Observable formulas** — a measurement being `scaling * species + offset`
  rather than a species. The mapping is stored as a string expression from the
  start (§13.3 item 5) so this needs no schema change when it arrives.
- **Fitted noise levels** — PEtab allows the noise magnitude itself to be an
  estimated parameter. Follows naturally once conditions can reference
  parameters (§13.3 item 4).
- **Pre-equilibration** — settle the model to steady state under one condition,
  then apply another and simulate. A real experimental pattern, and a small
  addition to the engine's per-condition step once conditions exist.

### 13.9 Saving projects

`ProjectFormatVersion` goes 1 → 2:

- Dataset entries gain `enabled`, `weight`, and a `conditions` array of
  `{symbol, value}` or `{symbol, parameter}`.
- Column mappings become expressions rather than bare symbol names (a string
  either way; a bare symbol stays a valid expression).
- Parameters gain `scale`, and a flag marking those the program generated for a
  condition rather than the user selecting them from the model.
- The result gains a per-dataset breakdown, and residuals become one entry per
  dataset under a new key (`residualsByDataset`), leaving the old `residuals`
  key alone so a v1 file is recognisable by shape as well as version.

A v1 archive loads unchanged: one dataset, enabled, weight 1, no conditions,
linear parameter scales. A v2 file will not open in a v1 build, which is correct
and needs no work.

### 13.10 Order of work

**Step 0 — parameter scale (§14), before any of the below.** It is independent
of this work, it is needed for the PSO and DE optimizers that are being
validated now, and doing it first means those optimizers are integrated and
tuned once rather than twice.

1. **Internal restructure, no visible change. — DONE.** `TMeasurement` plus a
   flat measurement list built once per run (`buildMeasurementPlan`), with
   `FSetOffset`/`FSetLength` recording where each dataset's residuals sit.
   `residualsFor` became a loop over `FActiveSets` — one entry today — that
   simulates each set and then differences every measurement in
   `fillResiduals`. The old `accumulateResiduals` walk over the rectangular
   table is gone. `runFit` still takes a single dataset; step 2 changes what
   goes into `FActiveSets`, not how the objective works.

   *Verified:* every fit summary in the test suite — SSR, chi-square, RMSE, R²,
   fitted values, standard errors, **and the iteration and evaluation counts** —
   is byte-identical to the pre-restructure run. Matching evaluation counts mean
   the optimizer followed the same path, not merely reached the same answer.
2. **Several datasets. — DONE.** `TFitDataSet.Enabled` / `Weight`;
   `FActiveSets` holds every enabled non-empty set; `runFit` / `readyToFit` /
   `TFitRunner.Create` lost their dataset argument; one combined time-course
   selection list per run; `TFitResult.DataSetStats` with shares; the dataset
   list on the Data tab (hidden until there are two sets); import adds a set
   rather than replacing; per-dataset table on the Results tab; project format
   version 3 (`enabled`, `weight` per dataset).

   *Verified:* `Tests/B2MultiSetTest.dpr` fits all five B2 CSVs together —
   110 residuals, nine species, shares that decompose the reported SSR exactly.
   Single-dataset results remain byte-identical to the pre-step-1 baseline.

   Two bugs worth remembering, both invisible to the single-dataset tests:
   `runFit` sized the optimizer from a *removed parameter* that still compiled
   as an uninitialised local of the same name; and `computeStatistics` was fed
   only set 0, so the headline SSR and R² described one fifth of the data.
3. **Condition grouping. — DONE.** One simulation per condition over the union
   of the time points its sets need, rather than one per dataset. `FCourseGrid`
   is the sorted, de-duplicated union of every active time-course set's
   observation times; `FSetGridRow[i][r]` says which row set *i*'s point *r*
   reads. `modelValuesTimeCourseGrouped` replaces the per-set
   `modelValuesTimeCourse`, and `applyTrialParameters` moved out of the per-set
   loop in `residualsFor`, where it had been rewriting the same values before
   each of five simulations. Dose-response sets are still solved one at a time:
   each sweeps a boundary species the others hold fixed, so each is its own
   condition by construction.

   Also added, because the whole change is invisible in the results and only
   visible in the cost: `TFittingEngine.SimulationCount` (counted in
   `simulateOverGrid`, the single place a time course is run) plus
   `prepareObjective` / `evaluateObjective`, which let a test evaluate the
   objective exactly once outside a fit. `runFit`'s setup was extracted unchanged
   into `prepareRun` so both share one copy of it.

   *Verified* by `Tests\B2GroupingTest.dpr`: one simulation per evaluation where
   there were five, three evaluations costing three simulations rather than
   fifteen, and the same 1:1 ratio inside a real fit (582 evaluations, 587
   simulations). B2GlobalTest shows it in the optimizer path too — PSO 521
   evaluations, 526 simulations — and the wall clock fell about 4.6x: PSO 13.4 s
   to 2.9 s, DE 27.2 s to 5.9 s.

   The SSR is checked against an independent reference rather than a recorded
   constant: `evaluateAtObservations` still simulates one set at a time on its
   own grid, so it *is* the pre-grouping path, and the test forms the ungrouped
   sum of squares from it. **With one dataset the two agree to the bit.** With
   five, in linear parameter space, they agree to 5.0e-7 relative — the union
   grid asks the integrator for output at more times, so its internal step
   boundaries can differ.

   Two findings worth keeping:

   - **The log10 round trip, not grouping, is the larger source of small
     differences.** The objective receives parameters in search space and
     `applyTrialParameters` converts back with `10^x`, which is not exactly the
     identity in floating point, whereas `evaluateAtObservations` uses the typed
     values. The two therefore evaluate a ULP or so apart. This pre-dates step 3
     and is why B2GroupingTest makes its main comparison with the scales pinned
     linear, and measures the log10 case separately (`[3b]`).
   - **Levenberg-Marquardt's path changed; nothing else's did.** LM went from 6
     iterations to 34, landing at SSR 26.8708 against the pre-grouping 27.1354 —
     better, but by a different route. Nelder-Mead, PSO and DE returned
     *identical* results either side of the change. That asymmetry is the
     expected one: LM finite-differences the residual vector, which amplifies a
     seventh-digit shift in the objective, while the others only ever compare
     costs and a shift that small never flips a comparison. On a problem as
     ill-conditioned as B2 this is local-optimizer fragility, not a grouping
     bug — the same story as the note on fitted-curve kinks in CLAUDE.md.
4. **Plot and Results, multi-dataset. — DONE.** *(Missing from an earlier draft
   of this list. It cited §13.7, which by then held the parameter-scale work that
   moved to §14; the plotting requirement is specified here instead.)*

   **Per-dataset residual storage.** `TFitResult.Residuals` always held every
   active set's columns concatenated, set 0 first — that is how the headline
   statistics come to cover the whole problem. What was missing was the
   *boundaries*, so a caller could only read from the start and had to assume the
   dataset it wanted was the first. `FSetNames` / `FSetColumnBase` record them,
   `residualColumn (setIndex, column)` is the accessor, and `runFit` fills the
   layout for every fit including a single-set one. A result with no layout — one
   read back from a project file, since the file stores the matrix but not the
   boundaries — falls back to treating the matrix as set 0's, exactly as it read
   before.

   *This was a live bug, not just a gap:* with B2's five sets loaded the residual
   pane drew set 0's residuals whichever dataset was selected, so four of the five
   showed another set's numbers under their own name.

   **The plot.** `drawFitOverlay` / `drawResiduals` take a list of
   `TPlottedSet` (dataset + its residual-block index) rather than one dataset, so
   one set and several are the same code path. `chkShowAllSets` on the plot
   toolbar is the show-all / show-selected toggle, hidden until there are two
   sets to choose between — the same rule the Data tab's dataset list follows.

   Colour has to mean two different things, because there is one colour axis and
   two things wanting it: with **one** set a colour per column, as before, so data
   and model for an observable pair up; with **several**, a colour per *dataset*
   and the marker shape carrying the column, because "which set is this point
   from?" is the question when five are overlaid. Series names gain a `setName: `
   prefix so the legend still resolves the rest. The residual pane colours
   identically to the fit pane, so a scatter reads against the curve it came from.

   The hidden-residual keys used by the `Residuals...` popup are now qualified by
   dataset name; an unqualified header would hide the same species in every set at
   once, which is the normal case for B2. Renaming a set orphans its hidden
   entries and those series reappear — cosmetic, and the alternative is a synthetic
   id the popup would have to translate back.

   *Verified:* `Tests\B2ResidualsTest.dpr` — every dataset's block is reachable
   and has *that* dataset's shape (B2's sets have 4/1/1/1/2 columns and 14/11/8/15/10
   rows, so a block from the wrong set is detectable by shape alone); each block
   re-derives its own reported sum of squares exactly; a column past a set's block
   is refused rather than answered with the neighbour's; the flat array still
   starts with set 0; and the no-layout fallback resolves set 0 only.

   **Not verified by test: the drawing itself.** There is no UI automation harness
   for an FMX Windows GUI here, so the colour-per-set overlay and the toggle were
   checked only by launching the app — which does confirm the `.fmx` wiring loads
   (FMX validates every property against the form class) and that the toggle is
   correctly hidden with one dataset. Someone should look at a five-set B2 fit with
   the toggle on before this is trusted.
5. **Weighting (§13.6) and the error-share display. — DONE.**

   Three data-derived modes in the COPASI scheme — `wmMean`, `wmMeanSquare`,
   `wmStdDev` — scaling by one number per *measured quantity*, computed from the
   column as a whole. That is the point of difference from the existing
   `wmInverseValue`, which scales per point and so lets a single near-zero
   observation acquire enormous leverage. Imported error bars take precedence
   over a derived scale where a column has them, as §13.6 requires. Scales are
   cached and rebuilt once per run (`refreshWeightScales`), invalidated by a mode
   or data change.

   **The default is now `wmMeanSquare`.** §13.6 argues relative error is the right
   default once a fit spans more than one source; it is arguably right even for
   one, since species in a model routinely differ by orders of magnitude.
   `wmUniform` remains available.

   **The weighted-versus-unweighted question, resolved.** It turned out to be
   wider than the share. `computeStatistics` overwrote the optimizer's *weighted*
   best value with an *unweighted* SSR, so every reported figure — SSR, RMSE, R²,
   chi-square, AIC and the shares — described something other than what was
   minimised. Invisible while `wmUniform` was the default and the two coincided;
   guaranteed to bite the moment weighting became meaningful. The split now is:

   - `SumOfSquares`, `RMSE`, `R²` — **unweighted, in data units**. A weighted RMSE
     is in no unit at all, so these stay comparable against the measurements.
   - `WeightedSumOfSquares` — **what the optimizer actually minimised**. Recomputed
     from the residuals at the solution rather than taken from the optimizer's
     best value, so that under uniform weights it agrees with the unweighted sum
     instead of differing by the last few bits of a different summation order.
   - `ChiSquare` — **weighted**, which is what reduced chi-square means. It was
     already wrong for `wmFromDataErrors` before this.
   - `TDataSetFitStats.Share` — **weighted**. "Which dataset dominates the fit?" is
     a question about the objective. (`SumOfSquares` per set stays unweighted so
     its `RMSE` remains in data units; `WeightedSumOfSquares` is alongside it.)

   `weightingChangedTheObjective` gates the extra reporting on a tolerance rather
   than exact equality, because the weighted and unweighted totals are accumulated
   in different orders and can differ by one ULP even when every weight is 1.

   **Error share in the dataset list**, per §13.6's "most useful for the least
   work" — visible where the sets are, not only in the results text.

   *Verified:* `Tests\B2WeightingTest.dpr`, 18 checks. Scales matched against
   arithmetic done independently in the test, not against recorded constants; a
   per-column scale confirmed constant down a column where `wmInverseValue` varies;
   every reported figure checked for which sum it derives from; and under
   `wmUniform` nothing changed, which is what makes the new default safe for
   existing projects.

   The effect on B2 is exactly what §13.6 predicted: **the dominant dataset moves
   from `chass_exp_1` at 74.7% to `chass_exp_5` at 49.0%**, and the unweighted SSR
   rises from 26.87 to 30.13 — the weighted fit deliberately giving up accuracy on
   the abundant species to buy it on the small and sparse ones.
6. **Conditions.** The one-line summary, the two-column editor, deduplication.
7. **Unknown condition values** creating parameters automatically.
8. **PEtab import and export** (§11.6).

Step 1 is deliberately invisible. It is the largest change and the one most
likely to break something, and doing it with the UI held still means any
difference in results is unambiguously a bug in the restructuring.

### 13.11 Testing with B2

`Tests/B2SmokeTest.dpr` already loads one B2 file headlessly. Extended to all
five it becomes the test for steps 1 and 2:

- All five datasets fit together, with a combined residual vector of the
  expected length (56 + 11 + 8 + 15 + 20 = 110).
- Exactly **one** simulation per objective evaluation, since all five share a
  condition. Worth asserting explicitly with a counter — it is the clearest
  evidence the condition grouping works rather than accidentally degenerating
  into one simulation per dataset.
- Parameters recover sensibly from a perturbed start using all nine species,
  where only four were usable at a time before.
- A single-dataset project gives the same numbers as the current code.

`b2.cps` already contains all five experiments configured for COPASI, so it is
available as an independent check on the fitted values.

B2's known non-identifiability is not a criterion here. B2 is being used because
it has exactly the awkward, differently-shaped data this work is about.

### 13.12 Open questions

1. **Where the problem summary line lives** — the Data tab, or the main status
   bar where it is visible from every tab. Leaning toward the status bar.
2. **How condition deduplication is presented.** Saying "same conditions as run
   1" is friendly but implies a link the user cannot see or edit. It may be
   better to leave the duplication visible and merge silently underneath.
3. **Whether the dataset kind should stay per dataset.** It is today
   (`TFitDataSet.Kind`), which permits mixing a time course with a dose-response
   in one fit. Probably right, never exercised, should be tested rather than
   assumed.
4. **Naming for auto-generated parameters** (`glucose_run2`). Needs to survive a
   dataset being renamed, which argues for generating from something stable
   rather than from the display name.

---

## 14. Parameter scale — estimating in log10 space

**Sequenced first**, ahead of the multi-dataset work in §13. The reasoning for
that ordering is in §14.2 and rests on measurements taken from B2, not on
general principle.

### 14.1 The problem

Biological rate constants span orders of magnitude, and bounds on them are
usually written as a multiple rather than a range — "somewhere between a tenth
and ten times the published value". An optimizer that samples uniformly between
those bounds does not sample uniformly across the plausible values.

The B2 benchmark gives exact numbers. Reading the 116 fit items configured in
`B2/COPASI/b2.cps`:

| | |
|---|---|
| parameters with a 100x bound range | **108 of 116** |
| parameters with a 12x range | 8 |
| smallest lower bound across all of them | 1.04e-06 |
| largest upper bound across all of them | 5.63e+07 |
| total span covered | **13.7 orders of magnitude** |

For a parameter bounded at [x, 100x], the lower decade [x, 10x] occupies 9.1% of
the interval. So **90.9% of uniform linear draws land in the top decade**, for
108 of B2's 116 parameters.

In log10 space the same interval splits evenly: half the draws below 10x, half
above.

This is not a subtle inefficiency. If the true value sits in the lower decade —
which for a rate constant is exactly as likely as the upper — a linear sampler
spends over 90% of its budget looking in the wrong place.

### 14.2 Why now rather than later

Three reasons, in order of weight.

**The optimizers are being tuned right now, against the wrong shape of problem.**
PSO and differential evolution both start by sampling uniformly across the
bounds, so this hits them far harder than it hit Levenberg-Marquardt, which
steps from a starting point rather than scattering across the range. They are
currently being validated in `OptimizerBench` against standard test functions —
Rosenbrock, Rastrigin and the like — which use symmetric linear ranges such as
[-5, 5]. **Those benchmarks cannot reveal this problem, and tuning against them
will produce settings chosen for a search space the real problems do not have.**
Adding the transform first means the optimizers are integrated and tuned once.

**It is independent of the multi-dataset work.** Different files (`uFitParameter`,
the optimizer adapter, the parameter grid), no overlap with the measurement-list
restructure in §13. Nothing is gained by interleaving them, and running both
through the results and persistence code at once makes any regression harder to
attribute.

**Retrofitting is worse than fitting.** Once saved projects and stored results
exist that assume linear parameters, adding a scale means migrating them.

### 14.3 Design

**On the parameter.**

```pascal
TParameterScale = (psLinear, psLog10);
```

added to `TFitParameter` as `property Scale`.

**Where the transform lives: the optimizer adapter, not the optimizers.** The
engine already builds the parameter vector handed to whichever optimizer is
running. That is the one place the transform belongs. The optimizer works
entirely in transformed space and knows nothing about it; the adapter converts
back before values reach RoadRunner. One implementation, and PSO, DE,
Levenberg-Marquardt and Nelder-Mead all get it without being touched.

What gets transformed: the value, the initial guess, and both bounds
(`log10(lower)`, `log10(upper)`).

**Log10 requires a positive lower bound.** A parameter with a lower bound of
zero or below cannot be log-scaled. The scale must fall back to linear in that
case, and the interface must say why rather than silently changing it. Note that
`NoLowerBound` is currently `NegInfinity` (`uFitParameter.pas`), so "no bound
given" also means linear — a parameter must have a real positive lower bound
before log10 is available.

**Choosing the scale.** Default to log10 automatically when the bounds are
positive and span 100x or more, and show the scale as a column in the parameter
grid so it is visible and can be changed. Automatic because the audience is
novices and this is exactly the sort of numerical decision they should not have
to know about; visible because a silent transformation of the user's numbers
would be dishonest. Everything else defaults to linear.

**Standard errors need care.** Levenberg-Marquardt forms its covariance matrix
in whatever space it is working in, so for a log-scaled parameter the raw
standard error is an error in log10 units, which is not what the results table
means. Convert with the delta method before display:

```
sigma_linear  ~=  value * ln(10) * sigma_log10
```

The results table then stays in model units and remains comparable across
parameters. Worth noting in the report that the underlying interval is
asymmetric — a log-scaled parameter's confidence interval is genuinely
multiplicative — but reporting a single symmetric error keeps the table readable
and matches what users expect. The correlation matrix is reported in fit space
and needs no conversion.

**A side benefit.** Levenberg-Marquardt's finite-difference Jacobian takes a
fixed step per parameter. In log space a fixed step is a *relative* step in
model units, which is better behaved for a parameter whose magnitude is unknown
in advance — the same absolute step that is sensible for a parameter near 1 is
useless for one near 1e-6.

### 14.4 Interface

One new column in the parameter grid, reading "linear" or "log10", editable as a
drop-down. Nothing else changes: guesses, bounds and fitted values are all
displayed and typed in model units, exactly as now. The user is never asked to
enter a logarithm.

When a bound edit makes log10 impossible (lower bound set to zero or below), the
scale reverts to linear and the status line says so once, plainly: *"lower bound
must be above zero for log10 — scale set to linear"*.

### 14.5 Persistence

**Implemented.** `ProjectFormatVersion` goes 1 → 2, with **two** fields added to
each parameter entry — `scale` and `scaleOverridden`.

Two rather than one, because they carry different weight:

- `scale` is strictly redundant for a parameter the user has not touched.
  Restoring the bounds re-runs the automatic rule and reaches the same answer,
  because `applyParametersTo` assigns the bounds through the property setters.
  It is written anyway so the file states plainly what the fit will do instead of
  leaving it to be re-derived.
- `scaleOverridden` is **not** redundant, and is the reason persistence had to
  land before the parameter grid's scale column rather than after it. It records
  that the user chose the scale themselves. Without it, someone who sets a
  parameter to linear against the rule's advice would save, reopen, and find it
  silently back on log10 — data loss with nothing on screen to indicate it.

On load the order is: bounds first (the rule runs), then the stored scale only
if `scaleOverridden` is set. So a stored scale can never outlive the bounds that
justified it.

Both keys are optional. A version 1 archive has neither, and loads as
not-overridden with the scale derived from its bounds — so an old project with
100x bounds gains log10 automatically rather than being pinned to linear.
`TestProject.testVersionOneHasNoScale` builds exactly such an archive and checks
this.

The multi-dataset work in §13 will bump it again to 3. Two bumps rather than
one is the right trade: every change here is additive and the readers already
tolerate absent keys, so the cost of an extra version number is a constant, and
it is not worth deferring a needed feature to save one.

### 14.6 Testing

**In `OptimizerBench`, first.** Add a test function whose parameters span
decades — the natural one being an existing benchmark function reparameterised
so each dimension is bounded at [x, 100x] with the optimum placed in the *lower*
decade, which is precisely the case linear sampling handles badly. Run PSO and
DE against it with and without the transform. The expected result is a large gap;
if there is no gap, the transform is not wired in where it is believed to be.
This must happen before PSO and DE tuning is finalised, which is the whole
argument for doing this work now.

**In the application.** `Tests/B2SmokeTest.dpr` already fits B2 from a perturbed
start with bounds taken from the benchmark. Running it with log10 enabled and
disabled gives a direct comparison on a real problem with real bounds, and B2's
108-out-of-116 parameters at 100x range make it close to a worst case.

**Regression.** A model whose parameters are all linear must produce results
identical to the current code, since the transform is then the identity.
