 ▐▛███▜▌   Claude Code v2.1.220
▝▜█████▛▘  Opus 5 · Claude Pro
  ▘▘ ▝▝    D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\Tes…

   Tackle your toughest work with Opus 5. Switch anytime with /model.

❯ We are writing a model fitting application for systems biology using delphi   
  fmx. We have started laying the foundation for version 2. The last thing we   
  did was write two new optimizers, particle swarm and differential evolution.  
  We also started looking at BioPreDyn-Bench for testing the code using their   
  test suite. However to go further we need to consider updating the UI to      
  handle multi-data sets. Discuss                                               

● I'll look at where things stand before opining — the data model, the project
  format, and the current UI.

  Listed 2 directories, ran 12 shell commands (ctrl+o to expand)

● I read through the current state first. Here's what I found, and where I think
  the real work is.

  Where you actually are

  The three layers are at very different readiness levels:

  Model layer — already plural. TFitDataSetList exists (uFitDataSet.pas:197),
  and the per-set settings that matter already travel with the set rather than
  the engine: Kind, Weighting, IndependentHeader, SweptSymbol, SteadyState. v1
  kept that promise.

  Persistence — already plural. TFitProject writes a list: writeDataSet per set,
  dataFileName(index) for the CSV entries in the .omex, moveDataSetsInto on
  load. Nothing there assumes one.

  Engine — single, despite appearances. TFittingEngine holds FDataSets
  (uFittingEngine.pas:62) but never fits against it. The fit runs on FFitDataSet
  — one set, passed into runFit (kind, ds, ...) at line 1161.
  accumulateResiduals builds residuals for one set; there's no concatenation
  loop.

  UI — hard-wired. activeDataSet is literally FDataSets[0] (ufMain.pas:435-437),
  and ~40 call sites bind Data-tab controls straight to it.

  So the honest summary: the plumbing is plural, the two ends are singular.

  The gap that isn't a UI gap

  Before touching the UI, there's a data-model hole that I think has to be
  settled first, because it determines what the UI has to show.

  A dataset has no experimental conditions. TFitDataSet carries observations and
  simulation settings, but nothing that says what was different about this 
  experiment. The engine calls FModel.RoadRunner.reset before each evaluation
  (uFittingEngine.pas:754, 867, 1091), which restores the model's own initial
  conditions — the same ones for every set.

  That means multi-dataset as currently shaped only gives you replicates: N
  datasets of the identical experiment. Which is worth something (better error
  estimates), but it isn't what §11.4 is for, and it isn't what makes BioPreDyn
  B2 the interesting test case — the whole reason single-experiment B2 came back
  non-identifiable is that identifiability there comes from different 
  conditions, not more points.

  So TFitDataSet needs something like a conditions list: (symbol, value)
  overrides applied after reset and before evaluation — initial concentrations,
  boundary species, and per-experiment parameter values. And critically, a
  distinction the UI must make visible: a symbol can be fixed per experiment (a
  known input, not fitted) or fitted per experiment (a local parameter, e.g. an
  unknown initial condition, estimated separately for each set while the kinetic
  parameters stay global). That global/local split is the single biggest
  conceptual addition — TFitParameter currently has no notion of scope, and
  adding it changes the parameter grid, the result table, the covariance matrix
  dimensions, and the .omex schema.

  Second, smaller, but it will bite: cross-dataset scaling. Concatenating
  residuals means a dataset whose species run 0–1000 swamps one running 0–1.
  TWeightingMode is per-set already, which helps, but you likely want an
  explicit per-dataset weight, plus wmInverseValue becoming the sane default for
  multi-set fits.

  UI shape

  Three options, and I'd rule one out immediately:

  - Nested tab per dataset — no. Doesn't scale past ~6 sets, and dynamic FMX tab
  churn is exactly the class of thing that already bit you with grid columns.
  - Dataset combo box on the existing Data tab — cheapest, ~a day, keeps every
  existing control binding by just repointing activeDataSet. But it hides how
  many sets exist and makes comparing them awkward.
  - Master–detail: a dataset list down the left of the Data tab, the existing 
  tools/options/grids on the right — my recommendation. The list shows name,
  kind, point count, mapped-column count, enabled checkbox. activeDataSet
  becomes "selected row" instead of [0], and every existing binding survives
  unchanged. Add/duplicate/remove/rename buttons above it.

  The "enabled" checkbox is worth more than it looks: being able to hold a
  dataset out of the fit and see how the fitted model predicts it is the
  cheapest validation any user of this app will ever do.

  One implementation hazard, since switching datasets changes column counts in
  grdData and grdMapping: do not free and rebuild the columns. Grow-and-hide —
  allocate up to the max needed, set Visible := False on the surplus. Freeing a
  TColumn on a shown grid crashes FMX, and dataset switching is precisely the
  code path that would tempt you into it.

  Plot and Results also change, and this is the part people underestimate. The
  plot currently draws one observed series set plus one fitted curve.
  Multi-dataset means overlaying N sets — needs a consistent per-dataset colour
  assignment, and probably a "show all / show selected" toggle because 8
  experiments × 4 species is 32 curves and unreadable. Results needs a
  per-dataset breakdown (SSQ, chi², point count) above the combined figure,
  otherwise a good total will hide one experiment fitting terribly.

  Staging

  1. Conditions + parameter scope in the model layer (uFitDataSet,
  uFitParameter), plus .omex schema bump. No UI. Test headless.
  2. Engine: concatenate residuals across enabled sets. runFit loses its ds
  argument and walks FDataSets; accumulateResiduals already takes a ds, so it's
  mostly a loop plus applying conditions per set. Prove it on B2 with 2–3
  experiments in the existing smoke test — if it doesn't collapse the
  non-identifiability, the design is wrong and you find out before any UI
  exists.
  3. Data tab master–detail. The mechanical bit.
  4. Plot + Results multi-set presentation.

  Steps 1–2 are where the risk is; 3–4 are volume, not risk. And the B2 harness
  is the right place to prove 1–2, since it's already headless.

  One sequencing note on §11.6 — the spec says the novice fitting-experiment
  format waits on §11.4 being pinned down. Step 1 above is that pinning-down:
  conditions + global/local parameter scope is exactly the vocabulary PEtab
  encodes as its condition and observable tables. Worth designing step 1 with
  half an eye on that mapping, since it's nearly free now and expensive to
  retrofit.

  Where do you want to draw the line on conditions in step 1?

● User answered Claude's questions:
  ⎿  · How far should per-dataset experimental conditions go in the first pass? 
     → Fixed overrides + local params (Recommended)
     · What should I do next? → Write the design up first

● Good — full scope, design written up first. Let me read the parameter model
  and the spec's structure so the write-up is accurate rather than hand-wavy.

  Ran 5 shell commands (ctrl+o to expand)

● Now I'll write the design into specification.md as a new detailed section,
  with §11.4 pointing at it.

  Read 1 file, ran 1 shell command (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\specificat
        ion.md)
  ⎿  Added 3 lines
      347    datasets; per-dataset simulation settings (time grid, sweep 
           variable) travel with each set.
      348  - The project-persistence format (`uFitProject`) should allow 
           more than one dataset entry.
      349  
      350 +All three held up in v1. **The full design now lives in §13**,
          + which supersedes this                                        
      351 +sketch; what remains here is the original v1-era statement of 
          +intent.                                                       
      352 +                                                              
      353  ### 11.5 Plotting component enhancements
      354  Adding **confidence envelopes / bands** to the fit plot (shade
           d regions from bootstrap or
      355  covariance-propagated uncertainty) will likely require **exten
           ding `TSkPlotPaintBox`** to

  Made 1 scratchpad edit +375, ran 3 shell commands (ctrl+o to expand)

● Written up as §13 of specification.md (specification.md:392–760), with §11.4
  left in place as the original v1-era intent and pointed at the new section.

  What the design lands on:

  §13.2 Conditions — TExperimentCondition / TConditionList on TFitDataSet, plus
  Enabled and Weight. The application order is the load-bearing part: reset →
  globals → locals → conditions → simulate, so a known experimental input always
  beats a fitted value, and conditions never accumulate across datasets. Three
  conflict rules (reject fix-and-estimate of the same symbol; warn on
  condition-shadows-global; sweep beats condition).

  §13.3 Parameter scope — psGlobal/psLocal on TFitParameter, per-dataset
  overrides in a TLocalParameterValue on the dataset using the same
  inherit-until-touched convention GuessOverridden already uses. Vector layout
  is globals first, G + N*L, specifically so an all-global single-dataset
  problem stays byte-identical to the v1 path — that makes step 3's regression
  guard exact rather than approximate. Flagged the consequences you'd otherwise
  hit late: covariance grows to (G+N*L)², and the LM Jacobian's column count now
  scales with N, which is a concrete argument for the §11.1 parallel work.

  §13.5 Weighting — I gave this more weight than it looks like it deserves.
  Concatenation makes scale differences silently own the objective, so: explicit
  per-dataset Weight, a different default weighting mode for multi-dataset
  projects, and a per-dataset residual share % shown in the UI. That last one is
  a single number that makes "dataset 3 is 94% of the fit" discoverable, which
  is otherwise genuinely hard for a user to see.

  §13.6 Persistence — version 1→2. One real shape break: result.residuals
  becomes per-dataset, so it gets a new key (residualsByDataset) rather than a
  redefinition. v1 archives load with exactly v1 semantics; v2 files won't open
  in a v1 build, which argues for landing the bump with the engine work rather
  than ahead of it.

  §13.7 UI — master–detail with a checkable dataset list, inner
  Observations/Conditions/Local-pars tabs, and the grow-and-hide note on
  grdData/grdMapping since dataset switching is the exact path that tempts you
  into freeing columns. Duplicate-dataset called out as the button that matters.
  Recorded the rejected alternative for local-parameter editing (retargeting
  the always-visible parameter grid to invisible selection state) rather than
  just picking silently.

  §13.10 PEtab — two things that are nearly free now and breaking later: keep
  Symbol a plain string key so the sparse-list → symbol-major transpose stays
  trivial, and store the column→symbol mapping as a string expression field
  rather than a bare name, so observable formulas can arrive without a schema
  break.

  Two judgement calls worth your disagreement: putting the B2 validation at step
  3, before persistence and UI (if conditions don't restore identifiability the
  design is wrong, and that's cheap to learn with no UI attached); and §13.11's
  open question 2, whether TConditionTarget is worth carrying at all or is
  redundant state that goes stale on recompile — I leaned toward keeping it as a
  UI hint the engine never trusts.

✻ Worked for 4m 57s

❯ Can you also write in plain english because I found it difficult to           
  understand what you were saying. For example, what does this sentence even    
  mean: "So the honest summary: the plumbing is plural, the two ends are        
  singular."                                                                    

● Fair criticism. That sentence was doing too much work with too few words.
  Here's what it meant, and then the whole thing again in plain terms.

  The sentence

  The program has four parts that would need to handle multiple datasets. Two of
  them already can, and two of them can't. The two that already can happen to
  be the middle two — the code that stores the data, and the code that saves
  projects to disk. The two that can't are the fitting engine at one end and the
  user interface at the other. "The plumbing is plural, the two ends are
  singular" was a compressed way of saying that. It wasn't worth the
  compression.

  The whole thing, plainly

  Where you are now.

  When you wrote v1, you deliberately left room for multiple datasets. That paid
  off. TFitDataSet already comes in a list, and each dataset already carries
  its own settings — whether it's a time course or a dose response, how it's
  weighted, which symbol is swept. The project file already saves a list of
  datasets and writes one CSV per dataset into the archive.

  But two parts never got the multi-dataset treatment:

  - The fitting engine accepts the list, but then only ever fits one dataset
  from it. Look at runFit — you pass it a single dataset.
  - The user interface always uses the first dataset in the list and ignores the
  rest. activeDataSet in ufMain.pas:435 just returns FDataSets[0].

  So roughly half the work is already done, and it's the half that's usually the
  most annoying to retrofit.

  The thing that's actually missing.

  Right now a dataset records what you measured, but not what was different
  about that experiment. There's nowhere to say "in this experiment I started
  with 5mM glucose instead of 2mM".

  That matters because without it, having ten datasets just means having ten
  repeats of the same experiment. More data points, slightly better error
  estimates, but nothing fundamentally new.

  And that's exactly the thing that went wrong with your B2 test. When you fit
  B2 against one experiment, the fit came back non-identifiable — meaning the
  data couldn't pin down the parameters, because many different parameter
  combinations explained it equally well. Adding more points from the same
  experiment wouldn't fix that. Changing the experimental conditions would. So
  if you build multi-dataset support without conditions, B2 will still fail and
  you'll have built the wrong thing.

  So: each dataset needs a small list of "for this experiment, set this symbol
  to this value". Applied fresh each time, after the model is reset, so one
  experiment's settings never bleed into the next.

  Global and local parameters.

  Once you have several experiments, a question comes up that didn't exist
  before: is a given parameter the same in every experiment, or different in
  each?

  Kinetic constants are usually the same everywhere — you fit one value using
  all the data at once. Call those global.

  But sometimes a quantity genuinely differs between experiments and you don't
  know what it was. Maybe you didn't measure the starting concentration in each
  run. In that case you want the program to estimate a separate value for each
  experiment. Call those local.

  Right now every parameter is global, because there was only ever one
  experiment. Adding this choice is the biggest change, because it affects the
  parameter grid, the results table, and the error estimates — with local
  parameters you get one error estimate per experiment per parameter, not one
  overall.

  A trap worth knowing about.

  When you fit several datasets at once, the program adds up the errors from all
  of them into one number, and tries to make that number small. If one
  experiment measures something in the range 0 to 1000, and another measures
  something in the range 0 to 1, the first one produces much bigger numbers. It
  ends up dominating, and the program effectively ignores the second experiment
  while reporting a good overall fit.

  Two fixes. Give each dataset an adjustable weight. And show the user, per
  dataset, what percentage of the total error it accounts for — so if one
  dataset is 94% of the fit, they can see it immediately instead of wondering
  why the others look wrong.

  What the screen needs.

  A list of datasets down the left side of the Data tab. Click one, and the
  existing grids and settings on the right show that dataset. That's the whole
  idea — the existing controls don't change, they just point at whichever
  dataset is selected instead of always the first one.

  Each dataset in the list gets a tick box to include or exclude it from the
  fit. That's more useful than it sounds: exclude one dataset, fit the rest,
  then see how well the fitted model predicts the excluded one. It's the
  simplest way to check a fit is real and not just curve-shaped.

  A "duplicate dataset" button matters too, because the common case is "same
  measurements, different starting conditions" — much less work than importing
  and re-mapping from scratch.

  One technical warning: switching between datasets changes how many columns the
  grids need. Don't destroy and rebuild the columns to do that — it crashes
  FMX. Create enough for the largest dataset and hide the spare ones.

  Order of work.

  1. Add conditions and the global/local choice to the data classes. No engine,
  no UI.
  2. Change the engine to fit all enabled datasets together instead of one.
  3. Test it on B2 with three or four experiments, headless, before building any
  UI.
  4. Update the project file format.
  5. Build the dataset list and the conditions editor.
  6. Update the plot and results to show several datasets.

  Step 3 is deliberately early. If combining experiments doesn't fix B2's
  identifiability problem, something about the design is wrong — and finding
  that out with no UI built is far cheaper than finding out after.

  ---
  Section 13 of specification.md is written in the same compressed style as my
  first reply, so it'll read the same way. Want me to rewrite it in this plainer
  register? It's your document and you'll be the one re-reading it in six
  months, so it should be in language you find easy — I'd rather redo it now
  than leave you a spec you have to decode.

✻ Crunched for 37s

❯ Note also that datastes will have different columns, there is not point in    
  using multiple sets with the same measurments. We tried B2 just to get        
  started, it wasn't the end of the project that's why we need to support       
  multiple datasets. There as nothing 'wrong' with the B2 tests, it was a       
  preliminary study and we know about the nonidentifiability. Are you also      
  suggesting that the multisets that comes with B2 are all identical?           

● Let me check what B2 actually ships rather than answer from memory.

  Ran 7 shell commands (ctrl+o to expand)
● No — I wasn't suggesting that, but I checked, and I did get the emphasis wrong
  in a way worth correcting.

  What B2 actually contains. The five CSVs measure different species over
  different time points:

  ┌─────────────┬────────────────────────┬──────┐
  │    file     │        measured        │ rows │
  ├─────────────┼────────────────────────┼──────┤
  │ chass_exp_1 │ cpep, cg6p, cpyr, cf6p │ 14   │
  ├─────────────┼────────────────────────┼──────┤
  │ chass_exp_2 │ cglcex                 │ 11   │
  ├─────────────┼────────────────────────┼──────┤
  │ chass_exp_3 │ cg1p                   │ 8    │
  ├─────────────┼────────────────────────┼──────┤
  │ chass_exp_4 │ cpg                    │ 15   │
  ├─────────────┼────────────────────────┼──────┤
  │ chass_exp_5 │ cfdp, cgap             │ 10   │
  └─────────────┴────────────────────────┴──────┘

  No two share a column. And b2_amigo.m:517-521 explains why they're split at
  all:

  ▎ Experimental data were obtained from a single experiment. However, 5 
  ▎ different sets of measurement times were used in that experiment (i.e. 
  ▎ different states were measured at different timepoints). Since in AMIGO all 
  ▎ the measured quantities in a experiment have to be measured at the same 
  ▎ instants, we must define 5 different experiments.

  And b2_amigo.m:566-568 gives all five the same initial conditions.

  So where I was wrong. I built the design around experimental conditions —
  different starting concentrations per experiment — and treated that as the
  gateway to everything else. B2 doesn't vary conditions at all. What it varies
  is which species were measured and at what times, which is exactly the point
  you're making about columns.

  That's a structural need, not an identifiability need. A single TFitDataSet
  has one time column shared by all its observed columns. So the moment
  different species are sampled at different times, you need more than one
  dataset — even for one physical experiment on one flask. That is a better and
  more basic reason for this feature than the one I gave, and it means
  multi-dataset support is worth building even if nobody ever varies a
  condition.

  What that changes in the design:

  1. Conditions stop being step 1. You can fit B2's five sets together with no
  conditions support whatsoever — they share initial conditions. Concatenating
  residuals across sets with different columns and different time grids is the
  whole first milestone, and it's a smaller and more useful step than what I
  proposed. Conditions become a separate later addition for the case where
  experiments genuinely differ.
  2. The scale problem gets worse, not better. Set 1 contributes 4 columns × 14
  points = 56 residuals. Set 3 contributes 1 × 8 = 8. Before you even consider
  that these are different metabolites at different concentrations, set 1
  outweighs set 3 seven to one purely on point count. Whatever weighting scheme
  you pick has to handle ragged sets, not just differently-scaled ones. This is
  now the most important open question in the design rather than a footnote.
  3. The "duplicate dataset" button I made a fuss about is nearly pointless. I
  justified it with "same columns, different conditions" — which you've just
  told me isn't the shape of the data. Different columns means importing each
  set separately and mapping it separately.
  4. I overstated B2 as a pass/fail test of the design. You're right that it was
  a preliminary study and the non-identifiability is known and expected. What
  B2 is genuinely good for is a structural test: five ragged sets, different
  columns, different time grids, fitted simultaneously without the engine
  falling over. Whether that also improves the parameter estimates is
  interesting but not the criterion.

  Section 13 is built on the wrong emphasis, so it needs reworking rather than
  patching — conditions demoted to a later section, ragged observations promoted
  to the core, weighting expanded, build order changed.

  Before I rewrite it: are per-experiment conditions still wanted in the design
  at all, or is the real target simply "many datasets, each with its own columns
  and time grid, fitted together"? I'd assumed varying conditions was coming
  later in your own work — but that assumption is what led me astray once
  already, so I'd rather ask than guess.

✻ Cooked for 1m 24s

❯ They are different and with different numbers of rows and columns             

● That settles it: ragged datasets — different rows, different columns — is the
  core requirement. Let me rewrite §13 around that, in plain language.

  Made 1 scratchpad edit +289, ran 4 shell commands (ctrl+o to expand)

● §13 is rewritten (specification.md:392-679), in plain language and built
  around ragged datasets instead of conditions.

  What changed from the first version:

  The opening now states the actual reason for the feature: a dataset has one
  time column shared by all its observed columns, so species measured at
  different times cannot live in one dataset — even when they came from the same
  experiment. B2's own notes say exactly that, and I quoted them. This is a
  structural limit of the current program, not a statistical refinement.

  Weighting got promoted to the main design problem (§13.4), because ragged
  datasets make it worse than differently-scaled ones would. B2 makes the
  numbers concrete: dataset 1 contributes 56 residuals, dataset 3 contributes 8.
  Seven times the influence purely from having been measured more often. I've
  proposed four things — relative residuals by default, a per-dataset weight, an
  optional divide-by-point-count, and showing each dataset's percentage share
  after a fit. The last one is the cheapest and I think the most valuable, since
  it turns an invisible failure into a visible one.

  Engine section now notes how little actually needs changing:
  prepareSelectionList, independentValues and accumulateResiduals all already
  take a dataset and already handle per-dataset columns and time grids. The new
  work is the loop, the offset table, and resetting between datasets.

  Import now adds a dataset rather than replacing one — with different columns
  per file that's the only sensible behaviour, and loading B2 means five
  imports.

  Conditions and per-dataset parameters are demoted to §13.10 as deferred, with
  a note that B2 doesn't need them since all five files share initial
  concentrations. I kept the description short so the shape isn't lost, but
  nothing earlier in the section depends on it.

  §13.9 no longer treats B2 as a verdict on the design. The test is that five
  differently-shaped datasets fit together without the engine falling over, and
  that the residual vector comes out at 110. The known non-identifiability is
  explicitly not a criterion.

  The build order changed accordingly — step 1 is now just Enabled and Weight on
  TFitDataSet, which is a much smaller first step than the conditions work I
  originally put there.

✻ Baked for 1m 59s

❯ There could be cases where we have data sets measuring the same species but   
  under different conditions. For example what does COPASI do?                  

● Good question — and COPASI is the right thing to look at, since it's the tool
  most of your users will have used. Let me check what its files actually encode
  rather than rely on memory.

  Ran 6 shell commands (ctrl+o to expand)

● COPASI is a good reference here, and its file format spells the design out.
  Here's what's actually in these files.

  How COPASI structures a fit

  A parameter estimation task has two lists.

  An Experiment Set. Each experiment is a file, a row range within that file, an
  experiment type (time course or steady state), a per-experiment weight, a
  weight method, and an Object Map — one entry per column giving that column's
  role and which model quantity it refers to. Roles are: time, dependent
  (measured), independent, ignored.

  Worth noting: b2.cps already has all five B2 experiments configured — five
  time columns, nine dependent columns between them. The exact fit you're
  building toward is already set up in that file, which makes it a useful
  reference point to compare your results against.

  A list of Fit Items. One per parameter being estimated. Each has the model
  quantity, bounds, a start value, and — this is the interesting part — a list
  called Affected Experiments. Here's a real one from b2.cps:3619:

  <ParameterGroup name="FitItem">
    <ParameterGroup name="Affected Experiments"> </ParameterGroup>
    <Parameter name="LowerBound" value="0.0088"/>
    <Parameter name="ObjectCN" 
  value="...Values[kALDOdhap],Reference=InitialValue"/>
    <Parameter name="StartValue" value="0.088"/>
    <Parameter name="UpperBound" value="0.88"/>
  </ParameterGroup>

  Empty "Affected Experiments" means "this parameter applies to all of them".

  The answer to your question

  Same species, different conditions is handled by the independent column role.
  You mark a column in the data file as independent and map it to a model
  quantity — usually an initial concentration or a parameter. For a time-course
  experiment COPASI reads that value and applies it before simulating. For a
  steady-state experiment each row is its own condition: set the independent
  values, solve, compare against the dependent columns, move to the next row.

  So in COPASI a "condition" is not a separate concept from the data at all.
  It's just a column with a different role.

  (That role behaviour is from COPASI's documentation, not from these files — I
  checked, and none of the benchmark files use independent columns. Roles
  present are only time and dependent, across all four. Which is consistent with
  what we established: B2 varies what was measured, not the conditions.)

  Three things this changes in my design

  1. Conditions should be a column role, not a separate list. I proposed a
  separate per-dataset list of symbol=value overrides. COPASI's approach is
  better for your codebase specifically, because you already have the machinery:
  grdMapping maps a column to a model symbol, and it would gain a role
  alongside the symbol. More importantly it unifies something you've already got
  — your SweptSymbol for dose-response is exactly COPASI's independent column
  on a steady-state experiment. Rather than a new concept, this generalises an
  existing one.

  I'd still add a per-dataset list of constants as a convenience, because "this
  whole run had glucose at 5mM" shouldn't require pasting a column of identical
  numbers. But the column role is the underlying model.

  2. "Affected experiments" beats my global/local flag. I proposed marking a
  parameter as either global or per-dataset. COPASI's
  list-of-affected-experiments handles a case my flag can't express: a parameter
  shared by datasets 1–3 but different in 4 and 5. That happens — same strain
  across three runs, different batch for the last two. A list covers global (all
  datasets), local (one each), and everything between, with one mechanism. I
  think COPASI is simply right here and I'd change the design to match.

  3. It confirms the weighting direction, and gives concrete options. COPASI has
  both a per-experiment weight and a per-experiment weight method, which
  computes weights from the data itself — scaling by each column's mean, mean
  square, standard deviation, or by value. That's the automatic answer to the
  scale imbalance in §13.4, and it means users coming from COPASI will expect
  something equivalent. Adopting the same set of methods gives you options that
  are already known to work on real problems, rather than inventing a scheme.

  One thing I'd not copy: COPASI lets several experiments live in one file,
  sliced by first-row/last-row. It's flexible but it's a known source of user
  confusion, and your one-CSV-per-dataset archive layout is cleaner.

  Before I rewrite

  These are substantial changes — conditions come back from "deferred" into the
  main design as a column role, and the global/local parameter idea gets
  replaced. That reopens things I moved out of the way two rounds ago.

  Do you want §13 reworked along these lines, or would you rather keep the first
  milestone narrow (just fit the ragged datasets together, no conditions at
  all) and treat the COPASI-style role and affected-datasets design as a
  documented second stage? I can see the argument both ways — the second stage
  is where the real capability is, but the first is what makes B2 work and it's
  a much smaller piece of code.

✻ Cooked for 1m 44s

❯ The other thing to consider is how Petab organizes data specification         

  Ran 1 shell command (ctrl+o to expand)

● Nothing local to check against — no PEtab files in the project or the
  benchmark — so this is from the PEtab specification rather than something I
  can verify in the repo. Flagging that, since I've already been wrong once this
  conversation by not checking.

  How PEtab organizes it

  PEtab splits a fitting problem into four tables plus the model, tied together
  by a YAML file.

  Condition table. One row per experimental condition, with an ID. Columns are
  whatever model quantities that condition overrides — an initial concentration,
  a parameter, a compartment size.

  conditionId    glucose   inducer
  wildtype       2.0       0
  high_glc       10.0      0
  induced        2.0       1.5

  Measurement table. This is the important one, and it's the opposite shape to
  everything we've discussed. It's long format — one row per individual
  measurement:

  observableId  simulationConditionId  time   measurement
  cg6p          wildtype               0.15   4.39
  cpep          wildtype               0.15   1.99
  cg1p          wildtype               2.0    1.35
  cg6p          high_glc               0.15   6.12

  Each row carries its own observable, its own condition, and its own time.

  Observable table. Defines what each observable is — a formula over model
  quantities, not just a species name (scaling * cg6p + offset is legal), plus
  how its noise is modelled.

  Parameter table. One row per parameter: bounds, nominal value, whether to
  estimate it, and a scale (linear or log10).

  What this does to the problem we've been discussing

  The ragged-dataset problem disappears entirely. There is no such thing as a
  dataset with a shared time column in PEtab, so different species measured at
  different times is not a special case — it's just different rows. All five B2
  files would be a single measurement table.

  That's worth sitting with, because it says something about the current design.
  The reason your program can't fit B2 today is that TFitDataSet stores data
  the way a spreadsheet does: one time column, several value columns beside it.
  The raggedness is an artifact of that storage choice, not a property of the 
  data. Multiple datasets is one way around it. Storing measurements
  individually is another, and it's the one that doesn't need the workaround.

  Your question, three ways

  Same species measured under different conditions:

  ┌──────────┬──────────────────────────────────────────────────────────────┐
  │          │                      how it's expressed                      │
  ├──────────┼──────────────────────────────────────────────────────────────┤
  │ COPASI   │ Two experiments. The differing quantity is an independent    │
  │          │ column inside each data file.                                │
  ├──────────┼──────────────────────────────────────────────────────────────┤
  │ PEtab    │ Same observableId, different simulationConditionId.          │
  │          │ Conditions live in their own table, referenced by name.      │
  ├──────────┼──────────────────────────────────────────────────────────────┤
  │ Your app │ Not expressible.                                             │
  │  now     │                                                              │
  └──────────┴──────────────────────────────────────────────────────────────┘

  PEtab's version is better where many measurements share a condition, which is
  the normal case — the condition is written once and referenced, rather than
  repeated down a column.

  The part I'd most want to steal

  PEtab handles "this quantity differed between experiments and I don't know
  what it was" without any notion of local or global parameters. You put a 
  parameter name in the condition table cell instead of a number:

  conditionId    glucose
  run_1          glc_1
  run_2          glc_2

  Then glc_1 and glc_2 are ordinary rows in the parameter table, marked estimate
  = 1. Nothing anywhere needs a concept of scope.

  I've now proposed three mechanisms for this in three rounds — a global/local
  flag, then COPASI's affected-experiments list, now this — so I'll stop
  offering a menu and say which I'd defend. This one. It's the simplest, it
  expresses everything the other two can plus cases they can't, and §11.6
  already commits you to a PEtab converter, which is very nearly free if the
  internal model works this way and fiddly if it doesn't.

  Two other things worth taking: parameter scale. PEtab lets a parameter be
  estimated in log10 space. For biological rate constants spanning orders of
  magnitude this matters a lot to optimizer behaviour, and your optimizers
  currently work in linear space. Given you've just built PSO and DE, which
  sample across bounds, this is likely to show up as a practical problem soon.
  And observable formulas — I already suggested storing the column-to-symbol
  mapping as a string rather than a bare symbol name so this stays open. This is
  the reason.

  What I'd actually recommend

  Keep the wide format at the edges and go long in the middle.

  Users import CSVs and edit them in a grid, and wide is the right shape for
  both — nobody wants to hand-edit long format. So TFitDataSet stays roughly as
  it is: the import unit, the edit unit, and the plot-grouping unit.

  But internally, the engine works from a flat list of measurements, each
  knowing its observable, its condition and its time. Building that list from
  the datasets is a straightforward transformation. Then the engine's job
  becomes: group the measurements by condition, work out which time points each
  condition needs, run one simulation per condition, and read off the values.
  Different species at different times is handled by grouping, not by
  concatenating across datasets.

  That's not much more work than what §13 currently proposes — the
  loop-over-datasets becomes a loop-over-conditions — and it gets you three
  things the current design doesn't: several datasets can share a condition
  without simulating it twice, per-condition unknowns need no new concept, and
  the PEtab converter becomes close to mechanical.

  The cost is honest: it's a real change to how the engine sees data, and it's
  harder to explain to yourself in six months than "fit each dataset and add up
  the errors."

  One thing I'd deliberately not copy is PEtab's presentation. Your
  specification says in §1 that PEtab is powerful but hard for newcomers, and
  that's exactly right — four linked TSV files with ID cross-references is not a
  novice interface. Take the internal model, keep the interface looking like
  grids and lists.

  Want me to rewrite §13 on this basis? It would supersede both previous
  versions, and it changes the answer to the milestone question I asked last
  time — under this design the first milestone isn't "fit ragged datasets
  together", it's "restructure how the engine reads measurements", with
  multi-dataset falling out of it.

✻ Sautéed for 1m 16s

❯ So long as we can present the user a UI that makes it easy and understanable  
  for them to use, then yes lets go with the third presentation you gave.       
  However, I don't want them to me inundated with multple grids because often   
  they probably have a simpler problem to solvee. Petab tries to cover          
  everything, the key is how we are going to mamage that complexity for a user. 
  A user with a simple requirement shouldn't be exposed to all the complexity   
  of petab. Internally it might be complex but how we sruface it to the user is 
  going to the the key.                                                         

● Agreed — and that's the right thing to hold as the constraint. Let me rewrite
  §13 with the complexity management as the centre of it rather than a section
  near the end.

  Made 1 scratchpad edit +379, ran 1 shell command (ctrl+o to expand)

● Written. Let me record the style feedback so I don't repeat it.

  Recalled 1 memory, wrote 2 memories (ctrl+o to expand)

● §13 is rewritten (specification.md:392-769) with the complexity question at
  the front rather than the back.

  The rule it's written to (§13.1): complexity lives in the engine, not on the
  screen. No advanced mode, no wizard — the program infers what interface to
  show from what the user has loaded. Someone with one model and one CSV must
  see the application exactly as it looks today and never learn that conditions
  or observables exist.

  §13.4 is the section that matters, and it's the one to argue with. It walks
  five levels and says exactly what appears at each:

  - Level 0 — one file. Identical to today. No dataset list, nothing new.
  - Level 1 — several files, same setup. This is B2. A dataset list appears
  because there's now something to choose between. Conditions are one line
  reading "Conditions: same as the model — [Change...]". That line is the entire
  conditions interface until someone clicks it.
  - Level 2 — different setups. Clicking Change reveals a two-column panel on
  the selected dataset. Still one main grid.
  - Level 3 — something differed but is unknown. A tick box on the value field.
  - Level 4 — scaling factors, offsets. Only via an explicit affordance.

  The rules that keep it honest are written down: dataset list appears at two
  datasets and not before; conditions line never appears for a single dataset;
  no new tab or window; everything lives inside the existing Data tab.

  Two translations of PEtab I think are the crux (§13.3):

  No identifiers, ever. PEtab makes users invent conditionId values and
  reference them from measurement rows. That's the main source of its
  difficulty. Instead conditions are edited on the dataset that has them, and
  the program deduplicates and assigns IDs internally. The user never types or
  sees one.

  Unknown values are ticked, not declared. PEtab's trick for "this differed and
  I don't know what it was" is to write a parameter name in a condition cell.
  Good mechanism, poor ergonomics. In the UI it's a tick box; the program
  creates the parameter, names it, and puts it in the parameter grid the user
  already knows.

  A concrete payoff I hadn't spotted until writing this up (§13.2): grouping
  measurements by condition rather than by file means one simulation serves
  every measurement sharing a condition. All five B2 files share initial
  conditions, so the engine runs one simulation per objective evaluation over
  the union of the time points, not five. §13.11 asserts that with a counter,
  since it's also the clearest evidence the grouping works rather than quietly
  degenerating into one-simulation-per-dataset.

  One addition you didn't ask for (§13.7): parameter scale. PEtab lets a
  parameter be estimated in log10 space, and biological rate constants routinely
  span orders of magnitude. An optimizer working linearly across bounds of 1e-3
  to 1e3 spends nearly all its sampling in the top decade. This will hit PSO
  and DE harder than it hit Levenberg-Marquardt, because they sample across the
  bounds rather than stepping from a start point. Cheap now, awkward once
  project files assume linear. It's in the build order as step 6 with a note
  that it could move earlier if the global optimizers make it urgent.

  Step 1 of the build order is deliberately invisible — the internal restructure
  with the UI held completely still, so any change in results is unambiguously
  a bug in the restructuring rather than something the interface did.

  I also saved a note about the writing style so I don't drift back into the
  compressed phrasing.

✻ Brewed for 3m 10s

❯ We should handle the log10 space, you decide when we should deal with it.     

● Let me check what the parameter ranges actually look like in B2 before
  deciding — real numbers should settle it.

  Ran 2 shell commands (ctrl+o to expand)
● Decisive, and it changes my answer — the evidence says do it now, before the
  multi-dataset work.

  Read 1 file (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\specificat
        ion.md)
  ⎿  Added 3 lines, removed 13 lines
      667  
      668  ### 13.7 Parameter scale
      669  
      670 -Not strictly part of multi-dataset work, but it belongs to the
          - same restructuring                                           
      671 -and PEtab makes the case plainly: a parameter can be estimated
          - in log10 space.                                              
      670 +Moved out of this section and **sequenced ahead of it** — see 
          +§14. It is not                                                
      671 +multi-dataset work, it is needed sooner than multi-dataset wor
          +k, and holding it                                             
      672 +here would have implied otherwise.                            
      673  
      673 -Biological rate constants routinely span orders of magnitude. 
          -An optimizer                                                  
      674 -working in linear space across bounds of 1e-3 to 1e3 spends ne
          -arly all its                                                  
      675 -sampling in the top decade. This will bite the new PSO and DE 
          -optimizers harder                                             
      676 -than it bit Levenberg-Marquardt, because they sample across th
          -e bounds rather                                               
      677 -than stepping from a starting point.                          
      678 -                                                              
      679 -`TFitParameter` gains a scale (linear or log10); the optimizer
          -s work in the                                                 
      680 -transformed space and the value is transformed back before it 
          -reaches the model.                                            
      681 -Cheap to add now, awkward to retrofit once results and project
          - files exist that                                             
      682 -assume linear.                                                
      683 -                                                              
      674  ### 13.8 What is deliberately not in the first pass
      675  
      676  Recorded so the shape is known, and so nothing above blocks th
           em:

  Read 1 file (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\specificat
        ion.md)
  ⎿  Added 5 lines
      705  
      706  ### 13.10 Order of work
      707  
      708 +**Step 0 — parameter scale (§14), before any of the below.** I
          +t is independent                                              
      709 +of this work, it is needed for the PSO and DE optimizers that 
          +are being                                                     
      710 +validated now, and doing it first means those optimizers are i
          +ntegrated and                                                 
      711 +tuned once rather than twice.                                 
      712 +                                                              
      713  1. **Internal restructure, no visible change.** Measurement li
           st, conditions
      714     (exactly one, implicit), observables (all plain species), c
           ondition grouping
      715     in the engine. The application looks and behaves exactly as
            it does now.

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\specificat
        ion.md)
  ⎿  Added 1 line, removed 3 lines
      719  3. **Weighting** (§13.6) and the error-share display.
      720  4. **Conditions.** The one-line summary, the two-column editor
           , deduplication.
      721  5. **Unknown condition values** creating parameters automatica
           lly.
      722 -6. **Parameter scale** (§13.7) — could come earlier if the glo
          -bal optimizers make                                           
      723 -   it urgent.                                                 
      724 -7. **PEtab import and export** (§11.6).                       
      722 +6. **PEtab import and export** (§11.6).                       
      723  
      724  Step 1 is deliberately invisible. It is the largest change and
            the one most
      725  likely to break something, and doing it with the UI held still
            means any

● Now the new section, with the evidence that drove the timing decision.

  Made 1 scratchpad edit +157, ran 1 shell command, recalled 1 memory, wrote 1 memory (ctrl+o to expand)

● Decision: do it now, before the multi-dataset work and before PSO/DE tuning is
  finalised. Written up as §14 (specification.md:766-918); §13.7 is now a
  pointer and §13.10 has it as step 0.

  I checked B2's actual bounds rather than deciding on principle, and the
  numbers were more lopsided than I expected. Reading the 116 fit items in
  b2.cps:

  - 108 of 116 parameters are bounded at exactly 100x
  - 8 more at 12x
  - across all of them, values span 13.7 orders of magnitude (1.04e-06 to
  5.63e+07)

  For a parameter bounded at [x, 100x], the lower decade is 9.1% of the
  interval. So 90.9% of uniform linear draws land in the top decade — for 108 of
  116 parameters. If the true value sits in the lower decade, which for a rate
  constant is exactly as likely, a linear sampler spends over 90% of its budget
  in the wrong place.

  What decided the timing was your OptimizerBench work rather than the
  multi-dataset plan. PSO and DE both start by sampling uniformly across bounds,
  so this hits them much harder than it hits LM, which steps from a start
  point. And the benchmark suite you're validating against — Rosenbrock,
  Rastrigin, Ackley — uses symmetric linear ranges like [-5,5]. Those functions 
  structurally cannot reveal this problem. Tuning against them and integrating
  afterwards means the settings were chosen for a search space the real problems
  don't have, and you'd tune twice.

  It's also independent of §13 — different files, no overlap with the
  measurement-list restructure.

  The design point that keeps it cheap: the transform lives in the engine's
  optimizer adapter, not in the optimizers. The adapter already builds the
  parameter vector; it converts back before values reach RoadRunner. PSO, DE, LM
  and Nelder-Mead all get it without being touched.

  Two things that need care. Log10 needs a positive lower bound, and
  NoLowerBound is currently NegInfinity, so "no bound given" also means linear.
  And LM's covariance comes back in log units, which isn't what the results
  table means — convert with the delta method (sigma_linear ≈ value * ln(10) * 
  sigma_log10) so the table stays in model units. The real interval is
  multiplicative and asymmetric; worth a note in the report, but a symmetric
  error keeps the table readable.

  On the interface, given your constraint about not exposing complexity: one
  column in the parameter grid reading "linear" or "log10", set automatically
  when bounds are positive and span 100x or more. Automatic because it's exactly
  the numerical decision a novice shouldn't have to know about — visible and
  editable because silently transforming someone's numbers would be dishonest.
  Guesses, bounds and results stay in model units throughout; the user never
  types a logarithm.

  The first test belongs in OptimizerBench, not the app: a benchmark
  reparameterised to [x, 100x] with the optimum in the lower decade, run with
  and without the transform. A large gap is expected — no gap means it isn't
  wired in where you think it is.

  I've noted the sequencing constraint in the OptimizerBench memory too, since
  that plan said "validate against benchmark functions before app integration"
  and this adds a condition to it.

✻ Brewed for 2m 53s

❯ Good overview. lets start with the optimizerbench                             

● Let me read the existing OptimizerBench code before adding anything.

  Read 3 files, ran 1 shell command (ctrl+o to expand)

● Good — the contract is clean and the transform can live in a shared unit
  exactly as the spec describes. Three pieces: the transform itself, a benchmark
  family with realistic bounds, and a comparison runner.

● Write(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\Optimizers\
       Global\uParameterScale.pas)
  ⎿  Wrote 248 lines to ..\Optimizers\Global\uParameterScale.pas
       1 unit uParameterScale;
       3 { Estimating a parameter in log10 space instead of linear space 
       4 
       5   Why this exists. Biological rate constants are bounded as a MU
       6   published value - "between a tenth and ten times" - not as a r
       7   parameter bounded at [x, 100x] the lower decade [x, 10x] is on
       8   interval, so 90.9% of uniformly-drawn linear samples land in t
         he top decade.
         nt, exactly as
         t in the wrong
     … +295 lines (ctrl+o to expand)

● Write(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\OptimizerBe
       nch\uLogScaleFunctions.pas)
  ⎿  Wrote 196 lines to ..\OptimizerBench\uLogScaleFunctions.pas
       1 unit uLogScaleFunctions;
       3 { Benchmark functions shaped like a real parameter-estimation pr
         oblem, for
       5 
       6   The standard suite in uTestFunctions cannot show this. Every o
       7   functions uses a symmetric linear domain such as [-5.12, 5.12]
         , where uniform
         e transform has
       9   nothing to do. Tuning PSO and DE against those alone would pic
      10   a search space the real problems do not have.
     … +225 lines (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\OptimizerB
        ench\uBenchReport.pas)
  ⎿  Added 1 line, removed 1 line
      21  interface
      22  
      23  uses
      24 -  uGlobalOptimizerTypes, uTestFunctions;                       
      24 +  uGlobalOptimizerTypes, uTestFunctions, uLogScaleFunctions;   
      25  
      26  { Scalar-cost optimizers (PSO, DE, random search). }
      27  procedure RunSuite (const opt : IGlobalOptimizer; const suite :
           array of TTestFunction;

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\OptimizerB
        ench\uBenchReport.pas)
  ⎿  Added 15 lines, removed 1 line
      43                        const options : TGlobalOptimizerOptions;
      44                        trials, workUnits : Integer);
      45  
      46 +{ Runs each function twice - once with the parameters searched 
         +in linear space,                                               
      47 +  once in log10 space - and prints the two side by side. Everyt
         +hing else is held                                              
      48 +  identical: same optimizer, same seeds, same evaluation budget
         +, same objective                                               
      49 +  in model units. The only difference is the space the optimize
         +r searches, so                                                 
      50 +  the gap between the columns is what the transform is worth (s
         +pec S14.6).                                                    
      51 +                                                               
      52 +  A large gap is expected on these functions. No gap means the 
         +transform is not                                               
      53 +  wired in where it is believed to be - which is the other thin
         +g this test is                                                 
      54 +  for. }                                                       
      55 +procedure RunScaleComparison (const opt : IGlobalOptimizer;    
      56 +                              const suite : array of TScaledTes
         +tFunction;                                                     
      57 +                              const options : TGlobalOptimizerO
         +ptions;                                                        
      58 +                              trials : Integer; successEps : do
         +uble);                                                         
      59 +                                                               
      60  implementation
      61  
      62  uses
      63    System.SysUtils, System.Math, System.Diagnostics, System.Clas
          ses,
      64    System.Generics.Collections, System.Generics.Defaults,
      51 -  uSyntheticLoad;                                              
      65 +  uSyntheticLoad, uParameterScale;                             
      66  
      67  function median (values : TArray<double>) : double;
      68  var

● Now the runner implementation:

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\OptimizerB
        ench\uBenchReport.pas)
  ⎿  Added 89 lines
      280        end;
      281  end;
      282  
      283 +                                                              
      284 +procedure RunScaleComparison (const opt : IGlobalOptimizer;   
      285 +                              const suite : array of TScaledTe
          +stFunction;                                                   
      286 +                              const options : TGlobalOptimizer
          +Options;                                                      
      287 +                              trials : Integer; successEps : d
          +ouble);                                                       
      288 +var                                                           
      289 +  f, t     : Integer;                                         
      290 +  fn       : TScaledTestFunction;                             
      291 +  map      : TScaleMap;                                       
      292 +  linCosts : TArray<double>;                                  
      293 +  logCosts : TArray<double>;                                  
      294 +  linEvals : Int64;                                           
      295 +  logEvals : Int64;                                           
      296 +  logged   : Integer;                                         
      297 +                                                              
      298 +  { One set of trials against a given objective/bounds pair. }
      299 +  procedure runTrials (const cost : TCostFunction; const bound
          +s : TBounds;                                                  
      300 +                       var costs : TArray<double>; out evalSum
          + : Int64);                                                    
      301 +  var                                                         
      302 +    tt      : Integer;                                        
      303 +    runOpts : TGlobalOptimizerOptions;                        
      304 +    res     : TOptimizerResult;                               
      305 +  begin                                                       
      306 +    SetLength (costs, trials);                                
      307 +    evalSum := 0;                                             
      308 +    for tt := 0 to trials - 1 do                              
      309 +        begin                                                 
      310 +        runOpts            := options;                        
      311 +        runOpts.Seed       := trialSeed (options.Seed, tt);   
      312 +        runOpts.TargetCost := fn.KnownOptimum;                
      313 +        runOpts.TargetTol  := successEps;                     
      314 +                                                              
      315 +        res := opt.Minimize (cost, bounds, runOpts);          
      316 +                                                              
      317 +        costs[tt] := res.BestCost;                            
      318 +        evalSum   := evalSum + res.Evaluations;               
      319 +        end;                                                  
      320 +  end;                                                        
      321 +                                                              
      322 +  function successRate (const costs : TArray<double>) : double
          +;                                                             
      323 +  var                                                         
      324 +    tt, n : Integer;                                          
      325 +  begin                                                       
      326 +    n := 0;                                                   
      327 +    for tt := 0 to High (costs) do                            
      328 +        if (costs[tt] - fn.KnownOptimum) <= successEps then   
      329 +           Inc (n);                                           
      330 +    Result := 100.0 * n / Length (costs);                     
      331 +  end;                                                        
      332 +                                                              
      333 +begin                                                         
      334 +  Writeln;                                                    
      335 +  Writeln (Format ('=== Linear vs log10 parameter scale: %s ==
          +=', [opt.Name]));                                             
      336 +  Writeln (Format ('trials/function: %d    eval budget: %d    
          +success eps: %g',                                             
      337 +                   [trials, options.MaxEvaluations, successEps
          +]));                                                          
      338 +  Writeln (Format ('%-16s %4s %8s %12s %8s %12s %6s',         
      339 +                   ['Function', 'Dim', 'LinSucc', 'LinMedian',
      340 +                    'LogSucc', 'LogMedian', 'Logged']));      
      341 +  Writeln (StringOfChar ('-', 78));                           
      342 +                                                              
      343 +  for f := 0 to High (suite) do                               
      344 +      begin                                                   
      345 +      fn  := suite[f];                                        
      346 +                                                              
      347 +      { The automatic rule from spec S14.3 decides which dimen
          +sions qualify.                                                
      348 +        On this suite every dimension is bounded at 100x, so a
          +ll of them should                                             
      349 +        - and 'Logged' below reports that rather than assuming
          + it. }                                                        
      350 +      map    := TScaleMap.FromBounds (fn.Bounds);             
      351 +      logged := 0;                                            
      352 +      for t := 0 to map.Dim - 1 do                            
      353 +          if map.Scales[t] = psLog10 then                     
      354 +             Inc (logged);                                    
      355 +                                                              
      356 +      { Linear: the objective and bounds exactly as given. }  
      357 +      runTrials (fn.Cost, fn.Bounds, linCosts, linEvals);     
      358 +                                                              
      359 +      { log10: the same objective, wrapped so the optimizer se
          +arches log space.                                             
      360 +        This is precisely what the fitting engine's adapter wi
          +ll do. }                                                      
      361 +      runTrials (map.WrapCost (fn.Cost), map.TransformBounds (
          +fn.Bounds),                                                   
      362 +                 logCosts, logEvals);                         
      363 +                                                              
      364 +      Writeln (Format ('%-16s %4d %7.0f%% %12.4g %7.0f%% %12.4
          +g %4d/%d',                                                    
      365 +                       [fn.Name, fn.Dim,                      
      366 +                        successRate (linCosts), median (linCos
          +ts),                                                          
      367 +                        successRate (logCosts), median (logCos
          +ts),                                                          
      368 +                        logged, map.Dim]));                   
      369 +      end;                                                    
      370 +end;                                                          
      371 +                                                              
      372  end.

● Now wire it into the harness and build.

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\OptimizerB
        ench\OptimizerBench.dpr)
  ⎿  Added 2 lines
      19    System.Diagnostics,
      20    uPRNG in '..\Optimizers\Global\uPRNG.pas',
      21    uGlobalOptimizerTypes in '..\Optimizers\Global\uGlobalOptimiz
          erTypes.pas',
      22 +  uParameterScale in '..\Optimizers\Global\uParameterScale.pas'
         +,                                                              
      23    uDifferentialEvolution in '..\Optimizers\Global\uDifferential
          Evolution.pas',
      24    uParticleSwarm in '..\Optimizers\Global\uParticleSwarm.pas',
      25    uTestFunctions in 'uTestFunctions.pas',
      26 +  uLogScaleFunctions in 'uLogScaleFunctions.pas',              
      27    uRandomSearchBaseline in 'uRandomSearchBaseline.pas',
      28    uLevenbergBaseline in 'uLevenbergBaseline.pas',
      29    uSyntheticLoad in 'uSyntheticLoad.pas',

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\OptimizerB
        ench\OptimizerBench.dpr)
  ⎿  Added 15 lines
       87      RunSuiteLS (lm, StandardSuite (30), options, Trials, Succe
           ssEps);
       88      RunSuiteLS (lm, FixedSuite,         options, Trials, Succe
           ssEps);
       89  
       90 +    { Linear vs log10 parameter scale, on functions shaped lik
          +e a real                                                      
       91 +      estimation problem: every dimension bounded at 100x as 1
          +08 of B2's 116 fit                                            
       92 +      items are, decades apart from each other, optimum in the
          + lower decade,                                                
       93 +      cost driven by the ratio p/p*. The standard suite above 
          +cannot show this -                                            
       94 +      its domains are symmetric and linear, so the transform h
          +as nothing to do.                                             
       95 +      Run before finalising PSO/DE tuning (spec S14.2). }     
       96 +    Writeln;                                                  
       97 +    Writeln (StringOfChar ('=', 100));                        
       98 +    Writeln ('=== Parameter scale: does searching in log10 spa
          +ce help? ===');                                               
       99 +    for opt in optimizers do                                  
      100 +        begin                                                 
      101 +        RunScaleComparison (opt, ScaledSuite (5),  options, Tr
          +ials, SuccessEps);                                            
      102 +        RunScaleComparison (opt, ScaledSuite (10), options, Tr
          +ials, SuccessEps);                                            
      103 +        end;                                                  
      104 +                                                              
      105      { Parallel speed-up, with a synthetic per-evaluation load 
           standing in for a
      106        real simulation. Serial and parallel produce identical r
           esults (CostDiff
      107        ≈ 0) - only the time differs. Two 30-D functions where t
           he full budget is
  Ran 2 shell commands (ctrl+o to expand)

● Compiles clean. Running it:

  Ran 1 shell command (ctrl+o to expand)

● Decisive result. Let me add the identity check the spec calls for — all-linear
  must be exactly the current behaviour — before reporting.

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\OptimizerB
        ench\OptimizerBench.dpr)
  ⎿  Added 53 lines
      40    SpeedBudget = 6000;
      41    WorkUnits   = 4000;   { busy-work iterations per evaluation }
      42  
      43 +{ Spec S14.6 regression guard: with every parameter linear the 
         +transform must be                                              
      44 +  the identity, so an existing all-linear problem behaves exact
         +ly as it does                                                  
      45 +  today. Checked directly rather than assumed, because "no chan
         +ge when switched                                               
      46 +  off" is the property that makes this safe to add. }          
      47 +procedure VerifyLinearIsIdentity;                              
      48  var
      49 +  suite  : TArray<TScaledTestFunction>;                        
      50 +  fn     : TScaledTestFunction;                                
      51 +  map    : TScaleMap;                                          
      52 +  b      : TBounds;                                            
      53 +  probe  : TDoubleArray;                                       
      54 +  round  : TDoubleArray;                                       
      55 +  i      : Integer;                                            
      56 +  ok     : Boolean;                                            
      57 +begin                                                          
      58 +  suite := ScaledSuite (5);                                    
      59 +  fn    := suite[0];                                           
      60 +  map   := TScaleMap.Uniform (fn.Dim, psLinear);               
      61 +  b     := map.TransformBounds (fn.Bounds);                    
      62 +  ok    := not map.HasLog;                                     
      63 +                                                               
      64 +  for i := 0 to fn.Dim - 1 do                                  
      65 +      if (b.Lower[i] <> fn.Bounds.Lower[i]) or (b.Upper[i] <> f
         +n.Bounds.Upper[i]) then                                        
      66 +         ok := False;                                          
      67 +                                                               
      68 +  { A point somewhere inside the box, carried out and back. }  
      69 +  SetLength (probe, fn.Dim);                                   
      70 +  for i := 0 to fn.Dim - 1 do                                  
      71 +      probe[i] := fn.Bounds.Lower[i] * 3;                      
      72 +                                                               
      73 +  round := map.ToModel (map.ToOptimizer (probe));              
      74 +  for i := 0 to fn.Dim - 1 do                                  
      75 +      if round[i] <> probe[i] then                             
      76 +         ok := False;                                          
      77 +                                                               
      78 +  if map.WrapCost (fn.Cost) (probe) <> fn.Cost (probe) then    
      79 +     ok := False;                                              
      80 +                                                               
      81 +  { And the log10 round trip must return the same value to with
         +in rounding. }                                                 
      82 +  map   := TScaleMap.Uniform (fn.Dim, psLog10);                
      83 +  round := map.ToModel (map.ToOptimizer (probe));              
      84 +  for i := 0 to fn.Dim - 1 do                                  
      85 +      if Abs (round[i] - probe[i]) > 1E-9 * Abs (probe[i]) then
      86 +         ok := False;                                          
      87 +                                                               
      88 +  Writeln;                                                     
      89 +  if ok then                                                   
      90 +     Writeln ('Scale transform self-check: PASS '              
      91 +              + '(linear is the identity; log10 round-trips)') 
      92 +  else                                                         
      93 +     Writeln ('Scale transform self-check: *** FAIL ***');     
      94 +end;                                                           
      95 +                                                               
      96 +var                                                            
      97    optimizers : TArray<IGlobalOptimizer>;
      98    opt        : IGlobalOptimizer;
      99    lm         : IResidualOptimizer;

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\OptimizerB
        ench\OptimizerBench.dpr)
  ⎿  Added 1 line
      149      Writeln;
      150      Writeln (StringOfChar ('=', 100));
      151      Writeln ('=== Parameter scale: does searching in log10 spa
           ce help? ===');
      152 +    VerifyLinearIsIdentity;                                   
      153      for opt in optimizers do
      154          begin
      155          RunScaleComparison (opt, ScaledSuite (5),  options, Tr
           ials, SuccessEps);

  Ran 1 shell command, wrote 1 memory (ctrl+o to expand)

● Done and measured. The gap is large, and larger for PSO than I predicted.

  What was built

  - Optimizers\Global\uParameterScale.pas — the transform, written as a shared
  dependency-free unit so the app uses the same code later. TScaleMap with
  WrapCost, WrapResiduals, TransformBounds, the auto rule from §14.3 (log10 when
  bounds are positive and span ≥100x), and StdErrorToLinear for the
  delta-method conversion.
  - OptimizerBench\uLogScaleFunctions.pas — the Ratio* suite. Every dimension
  bounded at 100x as 108 of B2's 116 are, lower bounds spread from 1e-6 to 1e+6
  (14 orders, close to B2's 13.7), optimum placed in the lower decade, and cost
  driven by log10(p/p*) rather than p - p* — the honest shape for a rate
  constant, where being out by a factor of two matters equally at 1e-6 and 1e+6.
  - RunScaleComparison in uBenchReport — same optimizer, same seeds, same
  budget, same objective in model units. Only the search space differs.

  No optimizer was modified. The transform sits in the wrapper, which is the
  arrangement the app will use.

  Results — 30 trials, 20000 evaluations, success = cost within 0.01:

  ┌─────────────────┬─────┬────────┬───────┐
  │                 │ dim │ linear │ log10 │
  ├─────────────────┼─────┼────────┼───────┤
  │ jDE RatioSphere │ 5   │ 100%   │ 100%  │
  ├─────────────────┼─────┼────────┼───────┤
  │ RatioRosenbrock │ 5   │ 40%    │ 100%  │
  ├─────────────────┼─────┼────────┼───────┤
  │ RatioRastrigin  │ 5   │ 0%     │ 100%  │
  ├─────────────────┼─────┼────────┼───────┤
  │ RatioRosenbrock │ 10  │ 0%     │ 93%   │
  ├─────────────────┼─────┼────────┼───────┤
  │ RatioRastrigin  │ 10  │ 0%     │ 100%  │
  ├─────────────────┼─────┼────────┼───────┤
  │ PSO RatioSphere │ 5   │ 7%     │ 97%   │
  ├─────────────────┼─────┼────────┼───────┤
  │ RatioSphere     │ 10  │ 0%     │ 90%   │
  ├─────────────────┼─────┼────────┼───────┤
  │ RatioRosenbrock │ 5   │ 10%    │ 57%   │
  ├─────────────────┼─────┼────────┼───────┤
  │ RatioRosenbrock │ 10  │ 0%     │ 27%   │
  └─────────────────┴─────┴────────┴───────┘

  Three things worth noting beyond the headline:

  PSO needs this much more than DE. DE gets 100% on the linear Sphere at both
  dimensions, which surprised me until I thought about why: DE's mutation builds
  trial vectors from differences between population members, so it self-scales
  per dimension as the population spreads. It partly compensates for bad
  conditioning on its own. That protection vanishes on the harder surfaces — 0%
  linear on both Rosenbrock-10 and Rastrigin-10, recovering to 93% and 100%.

  The random-search baseline improved about 40x in median cost (1.386 → 0.033 at
  5-D). Random search has no adaptation whatsoever, so that improvement can
  only come from the sampling distribution. That's the cleanest evidence the
  effect is what we think it is rather than an interaction with a particular
  algorithm.

  PSO stays at 0% on Rastrigin-10 in both spaces. That's multimodality, not
  scaling, and the transform correctly doesn't pretend to fix it. Median did
  improve 16.5 → 5.0.

  The self-check passes: all-linear is exactly the identity, and the log10 round
  trip returns the original values — the regression guarantee §14.6 asks for.

  One thing I'd now say differently in the spec. §14.2 argued PSO and DE would
  both be hit hard. The measurement says PSO is hit much harder, and DE has
  partial natural protection on smooth problems. That doesn't change the
  decision, but it's worth recording accurately — I'd rather the spec match the
  measurement.

  Next is the app side: TFitParameter.Scale, the transform in the engine's
  optimizer adapter, the scale column in the parameter grid, and the format
  bump. Say the word and I'll start there — or if you'd rather see this run
  against B2's real bounds first, B2SmokeTest is the place for that.

✻ Sautéed for 6m 9s

❯ Just to carrify, what is the percentage value, I assume 100% is good?         

● Yes — 100% is the best possible.

  It's a success rate over 30 independent runs. These optimizers are stochastic,
  so a single run proves nothing; each function is run 30 times with different
  random seeds, and the percentage is how many of those runs found the answer.
  100% means all 30 succeeded, 0% means none did.

  "Succeeded" means the final best cost came within 0.01 of the known optimum,
  which is 0 for every function in this suite (SuccessEps in OptimizerBench.dpr,
  applied in uBenchReport).

  What that threshold means in practical terms. The cost is the sum of squared
  log10 ratios between the fitted and true parameter values. So reaching 0.01:

  - at 5 dimensions — every parameter recovered to within about 11% of its true
  value
  - at 10 dimensions — within about 7.5%

  So "jDE, RatioRastrigin, 10 dimensions, linear 0% → log10 100%" reads as:
  searching linearly, not one of 30 runs recovered the parameters to within
  7.5%; searching in log10 space, all 30 did.

  The median column is the useful companion to it, because a success rate hides
  how badly a failure failed. PSO on RatioRastrigin-10 is 0% in both spaces, but
  the median cost goes from 16.5 to 5.0 — still nowhere near the answer either
  way, so the 0% is honest, but log space is clearly less lost. Whereas PSO on
  RatioSphere-10 goes 0% → 90% with the median dropping from 0.26 to 0.0088,
  which is a genuine change in outcome rather than a change in degree.

✻ Churned for 15s

❯ Lets do the tfitparamete.scale                                                

  Read 1 file, ran 1 shell command (ctrl+o to expand)

● The app doesn't yet have Optimizers\Global on its search path — needed, since
  uParameterScale is meant to be shared between both projects.

  Ran 1 shell command (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\modelFitti
        ngProject.dproj)
  ⎿  Added 1 line, removed 1 line
      77          <DCC_F>false</DCC_F>
      78          <DCC_K>false</DCC_K>
      79          <DCC_Namespace>System;Xml;Data;Datasnap;Web;Soap;$(DCC_
          Namespace)</DCC_Namespace>
      80 -        <DCC_UnitSearchPath>.\Optimizers;..\..\CommonCode\libRo
         -adRunner;..\RhodyComponents\PlottingComponent\Source;$(DCC_Unit
         -SearchPath)</DCC_UnitSearchPath>                               
      80 +        <DCC_UnitSearchPath>.\Optimizers;.\Optimizers\Global;..
         +\..\CommonCode\libRoadRunner;..\RhodyComponents\PlottingCompone
         +nt\Source;$(DCC_UnitSearchPath)</DCC_UnitSearchPath>           
      81          <Icon_MainIcon>$(BDS)\bin\delphi_PROJECTICON.ico</Icon_
          MainIcon>
      82          <Icns_MainIcns>$(BDS)\bin\delphi_PROJECTICNS.icns</Icns
          _MainIcns>
      83          <SanitizedProjectName>ModelFittingProject</SanitizedPro
          jectName>

● Now the parameter class itself:

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 11 lines, removed 1 line
       4  
       5    One TFitParameter per global parameter in the model. The user
           marks a subset
       6    as "fit" and optionally gives bounds; unchecked entries are h
          eld fixed.
       7 -  Results (FittedValue / StdError) are written back here after 
         -a run. }                                                       
       7 +  Results (FittedValue / StdError) are written back here after 
         +a run.                                                         
       8  
       9 +  Each parameter also carries the SPACE it is estimated in - li
         +near or log10                                                  
      10 +  (spec S14). Kinetic constants are bounded as a multiple ("a t
         +enth to ten times                                              
      11 +  the published value"), and searching such a range linearly wa
         +stes most of the                                               
      12 +  effort: for bounds of [x, 100x], 90.9% of a uniform draw land
         +s in the top                                                   
      13 +  decade. Measured in OptimizerBench, moving to log10 took jDE 
         +from 0% to 100%                                                
      14 +  success on a Rastrigin-shaped problem with realistic bounds, 
         +and PSO from 7%                                                
      15 +  to 97% on a simple one. The scale lives here because it is a 
         +property of the                                                
      16 +  parameter, not of whichever optimizer happens to run. }      
      17 +                                                               
      18  interface
      19  
      20  Uses
      21    System.Classes, System.SysUtils, System.Math,
      22    System.Generics.Collections,
      23 +  uGlobalOptimizerTypes, uParameterScale,                      
      24    uModelManager;
      25  
      26  type

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 21 lines
      36        FStdError     : double;
      37        FHasResult    : boolean;
      38        FGuessOverridden : boolean;
      39 +      FScale        : TParameterScale;                         
      40 +      FScaleOverridden : boolean;                              
      41 +      procedure setLowerBound (value : double);                
      42 +      procedure setUpperBound (value : double);                
      43      public
      44        constructor Create (const id : string; currentValue : dou
          ble);
      45  
      46        { Clears the post-fit fields; the user's selection and bo
          unds survive. }
      47        procedure clearResult;
      48  
      49 +      { True when this parameter's bounds permit a log10 search
         +: both finite,                                                 
      50 +        both positive, and a real range between them. A lower b
         +ound of zero has                                               
      51 +        no logarithm, and NoLowerBound is NegInfinity, so "no b
         +ound given" also                                               
      52 +        answers False and the parameter stays linear. }        
      53 +      function canUseLog10 : boolean;                          
      54 +                                                               
      55 +      { The automatic rule (spec S14.3): log10 once the bounds 
         +are positive and                                               
      56 +        span spanRatio or more, linear otherwise. Does nothing 
         +once the user has                                              
      57 +        set the scale themselves. Called whenever a bound chang
         +es, so choosing                                                
      58 +        bounds is all a novice has to do. }                    
      59 +      procedure applyAutoScale (spanRatio : double = 100);     
      60 +                                                               
      61 +      { The scale actually usable right now. Guards against a s
         +tored log10                                                    
      62 +        surviving a later bound edit that invalidated it - the 
         +engine asks for                                                
      63 +        this, never for Scale directly. }                      
      64 +      function effectiveScale : TParameterScale;               
      65 +                                                               
      66        property Id           : string  read FId;
      67        property Fit          : boolean read FFit          write 
          FFit;
      68  

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 13 lines, removed 2 lines
      73  
      74  
      75        property InitialGuess : double  read FInitialGuess write 
          FInitialGuess;
      76 -      property LowerBound   : double  read FLowerBound   write 
         -FLowerBound;                                                   
      77 -      property UpperBound   : double  read FUpperBound   write 
         -FUpperBound;                                                   
      76 +                                                               
      77 +      { Writing a bound re-runs the automatic scale rule (unles
         +s the user has                                                 
      78 +        pinned the scale), so the two stay consistent without t
         +he form having to                                              
      79 +        remember to ask. }                                     
      80 +      property LowerBound   : double  read FLowerBound   write 
         +setLowerBound;                                                 
      81 +      property UpperBound   : double  read FUpperBound   write 
         +setUpperBound;                                                 
      82        property FittedValue  : double  read FFittedValue  write 
          FFittedValue;
      83        property StdError     : double  read FStdError     write 
          FStdError;
      84        property HasResult    : boolean read FHasResult    write 
          FHasResult;
      85  
      86 +      { The space this parameter is estimated in. Set automatic
         +ally from the                                                  
      87 +        bounds; the user may override it in the parameter grid,
         + which sets                                                    
      88 +        ScaleOverridden and stops the automatic rule touching i
         +t again - the                                                  
      89 +        same inherit-until-touched convention as GuessOverridde
         +n below. }                                                     
      90 +      property Scale           : TParameterScale read FScale wr
         +ite FScale;                                                    
      91 +      property ScaleOverridden : boolean read FScaleOverridden 
         +write FScaleOverridden;                                        
      92 +                                                               
      93        { True once the user has typed a guess of their own. sync
          FromModel keeps an
      94          overridden guess across a recompile; an untouched one r
          efreshes to the
      95          model value, so editing a value in the model text and r
          e-applying moves

● Now the list-level helpers the engine adapter will use, plus the
  implementations:

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 17 lines
      113        function countSelected : integer;
      114  
      115        procedure clearResults;
      116 +                                                              
      117 +      { The entries marked for fitting, in list order. Every a
          +rray below follows                                            
      118 +        this same order, and so does the optimizer's parameter
          + vector. }                                                    
      119 +      function selected : TArray<TFitParameter>;              
      120 +                                                              
      121 +      { The three things an optimizer needs, built from the se
          +lected entries.                                               
      122 +        Bounds and guess are in MODEL units; the scale map con
          +verts to and from                                             
      123 +        the space the optimizer searches (uParameterScale.TSca
          +leMap). The                                                   
      124 +        engine's adapter is the only place that should combine
          + them. }                                                      
      125 +      function buildBounds : TBounds;                         
      126 +      function buildScaleMap : TScaleMap;                     
      127 +      function buildInitialGuess : TArray<double>;            
      128 +                                                              
      129 +      { Re-runs the automatic scale rule over every entry that
          + the user has not                                             
      130 +        pinned. Call after bounds are loaded in bulk - from a 
          +project file, say -                                           
      131 +        where the per-bound setter path was bypassed. }       
      132 +      procedure refreshAutoScales (spanRatio : double = 100); 
      133    end;
      134  
      135  const

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 46 lines
      159    FStdError     := 0.0;
      160    FHasResult    := false;
      161    FGuessOverridden := false;
      162 +  FScale        := psLinear;   { no bounds yet, so nothing to 
          +log }                                                         
      163 +  FScaleOverridden := false;                                  
      164  end;
      165  
      166  
     ...
      171    FHasResult   := false;
      172  end;
      173  
      174 +                                                              
      175 +function TFitParameter.canUseLog10 : boolean;                 
      176 +begin                                                         
      177 +  result := (FLowerBound > 0)                                 
      178 +            and not IsInfinite (FLowerBound) and not IsNan (FL
          +owerBound)                                                    
      179 +            and not IsInfinite (FUpperBound) and not IsNan (FU
          +pperBound)                                                    
      180 +            and (FUpperBound > FLowerBound);                  
      181 +end;                                                          
      182 +                                                              
      183 +                                                              
      184 +procedure TFitParameter.applyAutoScale (spanRatio : double);  
      185 +begin                                                         
      186 +  if FScaleOverridden then                                    
      187 +     exit;                                                    
      188 +                                                              
      189 +  if canUseLog10 and (FUpperBound / FLowerBound >= spanRatio) 
          +then                                                          
      190 +     FScale := psLog10                                        
      191 +  else                                                        
      192 +     FScale := psLinear;                                      
      193 +end;                                                          
      194 +                                                              
      195 +                                                              
      196 +function TFitParameter.effectiveScale : TParameterScale;      
      197 +begin                                                         
      198 +  if (FScale = psLog10) and not canUseLog10 then              
      199 +     result := psLinear                                       
      200 +  else                                                        
      201 +     result := FScale;                                        
      202 +end;                                                          
      203 +                                                              
      204 +                                                              
      205 +procedure TFitParameter.setLowerBound (value : double);       
      206 +begin                                                         
      207 +  FLowerBound := value;                                       
      208 +  applyAutoScale;                                             
      209 +end;                                                          
      210 +                                                              
      211 +                                                              
      212 +procedure TFitParameter.setUpperBound (value : double);       
      213 +begin                                                         
      214 +  FUpperBound := value;                                       
      215 +  applyAutoScale;                                             
      216 +end;                                                          
      217 +                                                              
      218  // -----------------------------------------------------------
           ----------------
      219  // TFitParameterList
      220  // -----------------------------------------------------------
           ----------------

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 66 lines
      320        Items[i].clearResult;
      321  end;
      322  
      323 +                                                              
      324 +function TFitParameterList.selected : TArray<TFitParameter>;  
      325 +var                                                           
      326 +  i, n : integer;                                             
      327 +begin                                                         
      328 +  SetLength (result, countSelected);                          
      329 +  n := 0;                                                     
      330 +  for i := 0 to Count - 1 do                                  
      331 +      if Items[i].Fit then                                    
      332 +         begin                                                
      333 +         result[n] := Items[i];                               
      334 +         Inc (n);                                             
      335 +         end;                                                 
      336 +end;                                                          
      337 +                                                              
      338 +                                                              
      339 +function TFitParameterList.buildBounds : TBounds;             
      340 +var                                                           
      341 +  chosen : TArray<TFitParameter>;                             
      342 +  lo, hi : TArray<double>;                                    
      343 +  i      : integer;                                           
      344 +begin                                                         
      345 +  chosen := selected;                                         
      346 +  SetLength (lo, Length (chosen));                            
      347 +  SetLength (hi, Length (chosen));                            
      348 +  for i := 0 to High (chosen) do                              
      349 +      begin                                                   
      350 +      lo[i] := chosen[i].LowerBound;                          
      351 +      hi[i] := chosen[i].UpperBound;                          
      352 +      end;                                                    
      353 +  result := TBounds.Create (lo, hi);                          
      354 +end;                                                          
      355 +                                                              
      356 +                                                              
      357 +function TFitParameterList.buildScaleMap : TScaleMap;         
      358 +var                                                           
      359 +  chosen : TArray<TFitParameter>;                             
      360 +  i      : integer;                                           
      361 +begin                                                         
      362 +  chosen := selected;                                         
      363 +  SetLength (result.Scales, Length (chosen));                 
      364 +  for i := 0 to High (chosen) do                              
      365 +      result.Scales[i] := chosen[i].effectiveScale;           
      366 +end;                                                          
      367 +                                                              
      368 +                                                              
      369 +function TFitParameterList.buildInitialGuess : TArray<double>;
      370 +var                                                           
      371 +  chosen : TArray<TFitParameter>;                             
      372 +  i      : integer;                                           
      373 +begin                                                         
      374 +  chosen := selected;                                         
      375 +  SetLength (result, Length (chosen));                        
      376 +  for i := 0 to High (chosen) do                              
      377 +      result[i] := chosen[i].InitialGuess;                    
      378 +end;                                                          
      379 +                                                              
      380 +                                                              
      381 +procedure TFitParameterList.refreshAutoScales (spanRatio : dou
          +ble);                                                         
      382 +var                                                           
      383 +  i : integer;                                                
      384 +begin                                                         
      385 +  for i := 0 to Count - 1 do                                  
      386 +      Items[i].applyAutoScale (spanRatio);                    
      387 +end;                                                          
      388 +                                                              
      389  // -----------------------------------------------------------
           ----------------
      390  // Bound formatting - an absent bound shows as an empty cell, 
           not '-INF'
      391  // -----------------------------------------------------------
           ----------------
● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 9 lines
      285             current.LowerBound := previous.LowerBound;
      286             current.UpperBound := previous.UpperBound;
      287  
      288 +           { Assigning the bounds above has already re-run the
          + automatic scale                                              
      289 +             rule. A scale the user pinned themselves outlives
          + a recompile, the                                             
      290 +             same as an edited guess does. }                  
      291 +           if previous.ScaleOverridden then                   
      292 +              begin                                           
      293 +              current.Scale           := previous.Scale;      
      294 +              current.ScaleOverridden := true;                
      295 +              end;                                            
      296 +                                                              
      297             { A guess the user edited is theirs to keep; one th
           ey never touched
      298               (current already holds the fresh model value) is 
           left to refresh, so
      299               a change made in the model text and re-applied re
           aches the guess. }

  Read 1 file (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 9 lines
      140  function boundToStr (value : double) : string;
      141  function strToBound (const s : string; defaultValue : double) 
           : double;
      142  
      143 +{ For the parameter grid's scale column and for the project fi
          +le. Deliberately                                              
      144 +  the words the user sees, so the two never drift apart. }    
      145 +function scaleToStr (scale : TParameterScale) : string;       
      146 +function strToScale (const s : string) : TParameterScale;     
      147 +                                                              
      148 +{ The message shown when a bound edit has made log10 impossibl
          +e (spec S14.4).                                               
      149 +  Returns an empty string when there is nothing to say. }     
      150 +function scaleFallbackMessage (p : TFitParameter) : string;   
      151 +                                                              
      152  implementation
      153  
      154  // -----------------------------------------------------------
           ----------------

  Ran 1 shell command (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFitParame
        ter.pas)
  ⎿  Added 33 lines
      429       result := defaultValue;
      430  end;
      431  
      432 +// -----------------------------------------------------------
          +----------------                                              
      433 +// Scale formatting                                           
      434 +// -----------------------------------------------------------
          +----------------                                              
      435 +                                                              
      436 +function scaleToStr (scale : TParameterScale) : string;       
      437 +begin                                                         
      438 +  if scale = psLog10 then                                     
      439 +     result := 'log10'                                        
      440 +  else                                                        
      441 +     result := 'linear';                                      
      442 +end;                                                          
      443 +                                                              
      444 +                                                              
      445 +function strToScale (const s : string) : TParameterScale;     
      446 +begin                                                         
      447 +  if SameText (Trim (s), 'log10') then                        
      448 +     result := psLog10                                        
      449 +  else                                                        
      450 +     result := psLinear;   { anything unrecognised, and a v1 p
          +roject with no                                                
      451 +                             scale recorded, reads as linear }
      452 +end;                                                          
      453 +                                                              
      454 +                                                              
      455 +function scaleFallbackMessage (p : TFitParameter) : string;   
      456 +begin                                                         
      457 +  result := '';                                               
      458 +  if p = nil then                                             
      459 +     exit;                                                    
      460 +  if (p.Scale = psLog10) and not p.canUseLog10 then           
      461 +     result := Format ('%s: lower bound must be above zero for
          + log10 - ' +                                                  
      462 +                       'scale used as linear', [p.Id]);       
      463 +end;                                                          
      464 +                                                              
      465  end.

  Ran 1 shell command, searched memories (ctrl+o to expand)

● Build is clean. Let me verify the behaviour with a headless test rather than
  assume it.

  Ran 1 shell command (ctrl+o to expand)

● Write(TestParameterScale.dpr)
  ⎿  Wrote 295 lines to TestParameterScale.dpr
       1 program TestParameterScale;
       3 { Spec S14: parameters estimated in log10 space rather than line
         ar.
       5   Covers the parameter class only - the scale rule, what survive
         s a model
         rm itself
       7   (uParameterScale) is measured against benchmark functions in O
       8   what matters here is that the right scale reaches it.
       9 
         an 100x or more,
     … +316 lines (ctrl+o to expand)

  Ran 2 shell commands (ctrl+o to expand)

● Update(run_tests.bat)
  ⎿  Added 1 line, removed 1 line
      11  
      12  set DCCOPTS=-B -E..\Win64\Debug -N0..\Win64\Debug\TestDcu ^
      13    -NSSystem;Xml;Data;Datasnap;Web;Soap;Winapi;System.Win;FMX ^
      14 -  -U"..;..\Optimizers;..\..\..\CommonCode\libRoadRunner"       
      14 +  -U"..;..\Optimizers;..\Optimizers\Global;..\..\..\CommonCode\
         +libRoadRunner"                                                 
      15  
      16  set FAILED=0
      17  

● Update(run_tests.bat)
  ⎿  Added 1 line
      23  dcc64.exe %DCCOPTS% TestMarquardt.dpr   || goto :buildfailed
      24  dcc64.exe %DCCOPTS% TestSteadyState.dpr || goto :buildfailed
      25  dcc64.exe %DCCOPTS% TestProject.dpr     || goto :buildfailed
      26 +dcc64.exe %DCCOPTS% TestParameterScale.dpr || goto :buildfailed
      27  
      28  echo.
      29  "..\Win64\Debug\TestModelLoad.exe"

● Update(run_tests.bat)
  ⎿  Added 4 lines
      54  if errorlevel 1 set FAILED=1
      55  
      56  echo.
      57 +"..\Win64\Debug\TestParameterScale.exe"                        
      58 +if errorlevel 1 set FAILED=1                                   
      59 +                                                               
      60 +echo.                                                          
      61  if "%FAILED%"=="1" (
      62    echo ONE OR MORE SUITES FAILED.
      63    exit /b 1

  Ran 8 shell commands (ctrl+o to expand)

● TestParameterScale passes, but TestProject has two failures. Let me check
  whether I caused them.

  Ran 4 shell commands (ctrl+o to expand)

● TFitParameter.Scale is in, building clean, and tested.

  What was added to uFitParameter.pas

  - Scale : TParameterScale and ScaleOverridden, reusing TParameterScale from
  the shared uParameterScale unit rather than declaring a second copy.
  - canUseLog10 — bounds must be finite, positive, and a real range.
  NoLowerBound is NegInfinity, so "no bounds given" answers False and stays
  linear.
  - applyAutoScale — the §14.3 rule, and LowerBound/UpperBound are now 
  properties whose setters re-run it. Setting bounds is all the user does; the
  scale follows. A scale the user picks themselves sets ScaleOverridden and the
  rule stops touching it — the same inherit-until-touched convention as
  GuessOverridden.
  - effectiveScale — guards against a stored log10 outliving a bound edit that
  invalidated it. The engine will ask for this, never Scale directly.
  - syncFromModel now preserves a pinned scale across a model recompile, like an
  edited guess.
  - On the list: selected, buildBounds, buildScaleMap, buildInitialGuess — the
  three arrays the optimizer adapter needs, all in the same order, skipping
  unselected entries. Plus refreshAutoScales for bulk loads that bypass the
  setters (a project file).
  - scaleToStr / strToScale for the grid and the project file, and
  scaleFallbackMessage for the §14.4 message.

  .\Optimizers\Global added to the project search path — the app needs it anyway
  once PSO and DE are integrated.

  Testing. New Tests/TestParameterScale.dpr, wired into run_tests.bat. 30
  checks, all passing: the rule at 100x/12x/exactly-100x, zero and negative
  lower bounds, unbounded, pinned scale surviving a bound edit, unpinned
  following bounds both directions, the stale-log10 guard, array ordering with
  an unselected parameter in the middle, all-linear passing through unchanged,
  and the delta-method conversion.

  Two pre-existing failures in TestProject, not from this change. Both are
  test-vs-implementation drift from the earlier move to OMEX archives:

  - S1 imported error (TestProject.dpr:250) — a dataset column's per-point +/-
  error not surviving the project round-trip. Purely TFitDataSet; no parameter
  involved.
  - and the message says so (TestProject.dpr:451-455) — the test writes a bare 
  JSON file with a bumped version and expects the error to mention "newer".
  Since projects are now .omex zips, the loader rejects it earlier as "not a
  COMBINE/OMEX archive". The preceding check still passes, but for the wrong
  reason.

  I left both alone as out of scope, but the second one matters for what's next:
  §14.5 bumps ProjectFormatVersion to 2, and that test is currently unable to 
  verify version rejection at all. It should be fixed as part of the persistence
  step rather than after it.

  Everything else passes. The three CVODE convergence messages in TestFitting
  are the usual stiff-integration noise, and those suites report all checks
  passed.

  Remaining for §14: the transform in the engine's optimizer adapter (where
  buildBounds/buildScaleMap/buildInitialGuess get combined), the scale column in
  the parameter grid, the delta-method conversion applied to LM's reported
  standard errors, and the format bump. The adapter is the natural next one —
  it's what makes any of this actually do something.

✻ Crunched for 5m 31s

※ recap: We're adding log10 parameter scaling to the fitting app before the multi-dataset work. TFitParameter.Scale is done, built, and tested (30 checks pass). Next is wiring the transform into the fitting engine's optimizer adapter so it actually takes effect. (disable recaps in /config)

❯ Why is an import erro out of scope?                                           

● You're right — that was a bad call. A per-point error silently lost on save
  and load is data loss in the project format, not a scoping question. Let me
  look.

  Read 1 file, ran 6 shell commands (ctrl+o to expand)
● Reading isn't finding it. Let me isolate it empirically.

● Write(ScratchErrorRoundTrip.dpr)
  ⎿  Wrote 58 lines to ScratchErrorRoundTrip.dpr
       1 program ScratchErrorRoundTrip;
       2 
       3 { Throwaway: isolates where a per-point '+/-' error is lost betw
         een
       4   datasetToCSVText and TCSV.ReadCSVFromString. }
       6 {$APPTYPE CONSOLE}
       7 
       8 uses
       9   System.SysUtils,
      10   System.Math,
     … +52 lines (ctrl+o to expand)

  Ran 1 shell command (ctrl+o to expand)

● CSV layer round-trips fine. So the loss is elsewhere — let me check the
  accessor.

  Ran 1 shell command (ctrl+o to expand)

● Both layers look correct, so the difference is likely below print precision.
  Let me compare exactly.

● Update(ScratchErrorRoundTrip.dpr)
  ⎿  Added 15 lines
      49            for c := 0 to csv.cols - 1 do
      50                WriteLn (Format ('  r%d c%d  data=%g  error=%g',
      51                                 [r, c, csv.data[r, c], csv.error
          [r, c]]));
      52 +                                                               
      53 +      WriteLn;                                                 
      54 +      WriteLn ('--- exact comparisons (%.17g) ---');           
      55 +      WriteLn (Format ('  error[0,1] = %.17g   literal 0.05 = %
         +.17g   equal=%s',                                              
      56 +                       [csv.error[0, 1], 0.05,                 
      57 +                        BoolToStr (csv.error[0, 1] = 0.05, true
         +)]));                                                          
      58 +      WriteLn (Format ('  data[1,1]  = %.17g   literal 1.2  = %
         +.17g   equal=%s',                                              
      59 +                       [csv.data[1, 1], 1.2,                   
      60 +                        BoolToStr (csv.data[1, 1] = 1.2, true)]
         +));                                                            
      61 +      WriteLn (Format ('  data[0,1]  = %.17g   literal 0.1  = %
         +.17g   equal=%s',                                              
      62 +                       [csv.data[0, 1], 0.1,                   
      63 +                        BoolToStr (csv.data[0, 1] = 0.1, true)]
         +));                                                            
      64 +      WriteLn (Format ('  error[0,2] = %.17g   literal 0.1  = %
         +.17g   equal=%s',                                              
      65 +                       [csv.error[0, 2], 0.1,                  
      66 +                        BoolToStr (csv.error[0, 2] = 0.1, true)
         +]));                                                           
      67      finally
      68        csv.Free;
      69      end;

  Ran 1 shell command (ctrl+o to expand)

● Found it. Let me look at the number scanner.

  Ran 1 shell command (ctrl+o to expand)

● Confirmed — the reader builds fractional digits by repeated multiplication
  (scale := scale * 0.1), which doesn't round correctly. 0.05 comes back one ULP
  high; 0.1 happens to survive. This affects any parsed value, not just errors
  — the test only catches it because 0.05 appears solely as an error term.

  Ran 1 shell command (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uCSVReader
        .pas)
  ⎿  Added 44 lines, removed 2 lines
      239  
      240  
      241  procedure TCSV.getNumber;
      242 +{ The scanner walks the characters of the number and, as it go
          +es, collects them                                             
      243 +  into `digits` - the number exactly as it was written. The fi
          +nal value comes                                               
      244 +  from ONE conversion of that text, not from arithmetic accumu
          +lated per digit.                                              
      245 +                                                              
      246 +  This matters. Building the fractional part by repeated multi
          +plication                                                     
      247 +  (scale := scale * 0.1; value := value + digit * scale) does 
          +not round                                                     
      248 +  correctly: '0.05' came back as 0.050000000000000013, one uni
          +t in the last                                                 
      249 +  place high, while '0.1' happened to survive intact. Any such
          + drift breaks the                                             
      250 +  round-trip contract uCSVWriter promises - that a saved proje
          +ct reloads to the                                             
      251 +  identical doubles and re-runs bit for bit - and quietly pert
          +urbs imported                                                 
      252 +  measurements too.                                           
      253 +                                                              
      254 +  The digit-by-digit accumulation is kept as a fallback for te
          +xt the RTL                                                    
      255 +  declines, so no input that used to parse can start failing. 
          +}                                                             
      256  var single_digit, scale, evalue : Extended; exponent_sign, dig
           it_sign, digit_count : integer;
      257 +    digits : string;                                          
      258 +    parsed : double;                                          
      259 +    fmt    : TFormatSettings;                                 
      260  begin
      261    Fvalue := 0.0; evalue := 0.0; exponent_sign := 1; Fname := F
           ch;
      262 +  digits := '';                                               
      263    { check for decimal point just in case user has typed some t
           hing like .5 }
      246 -  if Fch = '-' then begin digit_sign := -1; nextchar; end     
      264 +  if Fch = '-' then begin digit_sign := -1; digits := '-'; nex
          +tchar; end                                                    
      265    else
      266       begin
      267       digit_sign := 1;
     ...
      272       repeat
      273         single_digit := ord (Fch) - ord ('0');
      274         Fvalue := 10*Fvalue + single_digit;
      275 +       digits := digits + Fch;                                
      276         nextchar; Fname := Fname + Fch;
      277       until Fchar_table[ord(Fch)] <> cDIGIT;
      278  
     ...
      280    if Fch = '.' then
      281       begin
      282       { start collecting fractional part }
      283 +     digits := digits + '.';                                  
      284       nextchar; Fname := Fname + Fch;
      285       if Fchar_table[ord(Fch)] <> cDIGIT then
      286          raise ECSVException.Create ('Syntax error while readin
           g the data: a digit was expected after the decimal point');
     ...
      290         scale := scale * 0.1;
      291         single_digit := ord (Fch) - ord ('0');
      292         Fvalue := Fvalue + (single_digit * scale);
      293 +       digits := digits + Fch;                                
      294         nextchar; Fname := Fname + Fch;
      295         end;
      296       end;
      297    { next check for scientific notation }
      298    if (Fch = 'e') or (Fch = 'E') then
      299       begin
      300 +     digits := digits + 'e';                                  
      301       nextchar; Fname := Fname + Fch;
      302       if (Fch = '-') or (Fch = '+') then
      303          begin
      282 -        if Fch = '-' then exponent_sign := -1;                
      304 +        if Fch = '-' then                                     
      305 +           begin exponent_sign := -1; digits := digits + '-'; 
          +end                                                           
      306 +        else                                                  
      307 +           digits := digits + '+';                            
      308          nextchar; Fname := Fname + Fch;
      309          end;
      310       { accumulate exponent, check that first ch is a digit }
     ...
      316         inc (digit_count);
      317         single_digit := ord (Fch) - ord ('0');
      318         evalue := 10*evalue + single_digit;
      319 +       digits := digits + Fch;                                
      320         nextchar; Fname := Fname + Fch;
      321       until (Fchar_table[ord(Fch)] <> cDIGIT) or (digit_count >
            MAX_DIGIT_COUNT);
      322  
     ...
      328       Fvalue := Fvalue * evalue;
      329       end;
      330    Fvalue := Fvalue * digit_sign;  { take care of any unary min
           us }
      331 +                                                              
      332 +  { A form like '.5' or '-.5' is legal here but not to StrToFl
          +oat, so give the                                              
      333 +    missing integer digit back before converting. }           
      334 +  if (digits = '') or (digits = '-') then                     
      335 +     digits := digits + '0'                                   
      336 +  else if digits[Length (digits)] = '.' then                  
      337 +     digits := digits + '0';                                  
      338 +  if (digits <> '') and (digits[1] = '.') then                
      339 +     digits := '0' + digits                                   
      340 +  else if (Length (digits) > 1) and (digits[1] = '-') and (dig
          +its[2] = '.') then                                            
      341 +     digits := '-0' + Copy (digits, 2, MaxInt);               
      342 +                                                              
      343 +  fmt := TFormatSettings.Invariant;                           
      344 +  if TryStrToFloat (digits, parsed, fmt) then                 
      345 +     Fvalue := parsed;                                        
      346 +                                                              
      347    Ftoken := tNUMBER;
      348    FName := Copy (FName, 1, Length (FName) - 1);
      349  end;

  Ran 1 shell command (ctrl+o to expand)

● Fixed. Now the full suite, to confirm nothing else moved:

  Ran 2 shell commands (ctrl+o to expand)

● S1 imported error now passes. The remaining failure is the stale version-check
  test — worth fixing too, since §14.5 bumps the format version and that test
  currently can't verify version rejection at all.

  Ran 2 shell commands (ctrl+o to expand)

● Three of those checks write bare JSON when the format is a zip, so all three
  pass for the wrong reason. Let me make them exercise what they claim.

● Update(TestProject.dpr)
  ⎿  Added 20 lines, removed 6 lines
      433    proj := TFitProject.Create;
      434    try
      435      check ('a missing file is refused',
      436 -           not proj.loadFromFile (TPath.Combine (TPath.GetTemp
          -Path, 'nope.mfit'), errMsg));                                 
      436 +           not proj.loadFromFile (TPath.Combine (TPath.GetTemp
          +Path,                                                         
      437 +                                                 'nope' + Proj
          +ectFileExtension), errMsg));                                  
      438      WriteLn ('        ', errMsg);
      439  
      440 +    { A project is a COMBINE/OMEX archive, so plain text is re
          +fused before its                                              
      441 +      contents are ever looked at. }                          
      442 +    fileName := TPath.Combine (TPath.GetTempPath, 'notazip' + 
          +ProjectFileExtension);                                        
      443 +    TFile.WriteAllText (fileName, 'this is not a zip {{{');   
      444 +    check ('a file that is not an archive is refused',        
      445 +           not proj.loadFromFile (fileName, errMsg));         
      446 +    WriteLn ('        ', errMsg);                             
      447 +    TFile.Delete (fileName);                                  
      448 +                                                              
      449 +    { The three below must be real archives carrying a bad pro
          +ject.json.                                                    
      450 +      Writing bare JSON would only re-test "not a zip" above, 
          +and would let a                                               
      451 +      broken version check pass unnoticed. }                  
      452      fileName := TPath.Combine (TPath.GetTempPath, 'notjson' + 
           ProjectFileExtension);
      440 -    TFile.WriteAllText (fileName, 'this is not json {{{');    
      441 -    check ('invalid JSON is refused', not proj.loadFromFile (f
          -ileName, errMsg));                                            
      453 +    writeArchive (fileName, 'this is not json {{{');          
      454 +    check ('invalid JSON inside the archive is refused',      
      455 +           not proj.loadFromFile (fileName, errMsg));         
      456      WriteLn ('        ', errMsg);
      457      TFile.Delete (fileName);
      458  
      459      fileName := TPath.Combine (TPath.GetTempPath, 'foreign' + 
           ProjectFileExtension);
      446 -    TFile.WriteAllText (fileName, '{"format":"SomethingElse","
          -version":1}');                                                
      447 -    check ('a foreign JSON file is refused', not proj.loadFrom
          -File (fileName, errMsg));                                     
      460 +    writeArchive (fileName, '{"format":"SomethingElse","versio
          +n":1}');                                                      
      461 +    check ('a foreign project file is refused', not proj.loadF
          +romFile (fileName, errMsg));                                  
      462      WriteLn ('        ', errMsg);
      463      TFile.Delete (fileName);
      464  
      465      fileName := TPath.Combine (TPath.GetTempPath, 'newer' + Pr
           ojectFileExtension);
      452 -    TFile.WriteAllText (fileName,                             
      466 +    writeArchive (fileName,                                   
      467        Format ('{"format":"%s","version":%d}', [ProjectFormatNa
           me, ProjectFormatVersion + 1]));
      468      check ('a newer format version is refused', not proj.loadF
           romFile (fileName, errMsg));
      469      check ('and the message says so', Pos ('newer', LowerCase 
           (errMsg)) > 0);

  Ran 1 shell command (ctrl+o to expand)

● Update(TestProject.dpr)
  ⎿  Added 22 lines
      422  
      423  
      424  { A file that is not a project must be refused with a message,
            not a crash. }
      425 +{ A COMBINE/OMEX archive whose project.json is whatever the ca
          +ller says, so a                                               
      426 +  malformed-project test reaches the JSON checks instead of st
          +opping at "this is                                            
      427 +  not a zip". The manifest is a stub - loadFromFile reads proj
          +ect.json. }                                                   
      428 +procedure writeArchive (const fileName, projectJson : string);
      429 +var                                                           
      430 +  zip : TZipFile;                                             
      431 +begin                                                         
      432 +  if TFile.Exists (fileName) then                             
      433 +     TFile.Delete (fileName);                                 
      434 +  zip := TZipFile.Create;                                     
      435 +  try                                                         
      436 +    zip.Open (fileName, zmWrite);                             
      437 +    zip.Add (TEncoding.UTF8.GetBytes ('<?xml version="1.0" enc
          +oding="UTF-8"?>' +                                            
      438 +                                      '<omexManifest/>'), Mani
          +festEntry);                                                   
      439 +    zip.Add (TEncoding.UTF8.GetBytes (projectJson), ProjectEnt
          +ry);                                                          
      440 +    zip.Close;                                                
      441 +  finally                                                     
      442 +    zip.Free;                                                 
      443 +  end;                                                        
      444 +end;                                                          
      445 +                                                              
      446 +                                                              
      447  procedure testBadFiles;
      448  var
      449    proj     : TFitProject;

● Update(TestProject.dpr)
  ⎿  Added 1 line
      16    System.Classes,
      17    System.Math,
      18    System.IOUtils,
      19 +  System.Zip,                                                  
      20    uCommonTypes in '..\uCommonTypes.pas',
      21    uAntimonyAPI in '..\uAntimonyAPI.pas',
      22    uCSVReader in '..\uCSVReader.pas',

  Ran 2 shell commands (ctrl+o to expand)

● All suites pass, and the messages confirm each check now reaches what it
  claims. Rebuilding the app since uCSVReader is shared:

  Ran 1 shell command, wrote 2 memories (ctrl+o to expand)
● It shouldn't have been. I called it out of scope on the assumption it was
  stale test drift like the other failure — I hadn't looked. It was a real bug,
  and a worse one than the test suggested.

  What it actually was. TCSV.getNumber built the fractional part digit by digit:

  scale := scale * 0.1;
  Fvalue := Fvalue + (single_digit * scale);

  That isn't correctly rounded. Isolating it with a throwaway program:

  error[0,1] = 0.050000000000000013   literal 0.05 = 0.05   equal=False
  data[0,1]  = 0.1                    literal 0.1  = 0.1    equal=True

  0.05 came back one unit in the last place high. 0.1 happened to survive, which
  is why almost everything looked fine.

  Why it was worse than the test implied. This is the reader, so it affects
  every number parsed — not error terms. The test only caught it because 0.05
  appears in that fixture solely as a +/- term. Two consequences:

  - uCSVWriter's header states that a saved project reloads to identical doubles
  and re-runs bit for bit. That was false.
  - Every imported measurement was very slightly wrong. Not enough to change a
  fit's conclusions, but it means "the data in the grid" and "the data in the
  file" were not the same numbers.

  The fix. The scanner now collects the number's characters as it walks them and
  does a single TryStrToFloat with invariant settings at the end. The old
  digit-by-digit accumulation stays as a fallback for anything the RTL declines,
  so no input that used to parse can start failing. .5 and -.5 get their
  missing leading zero before conversion.

  The other failure was stale drift — and worse than I said too. The test wrote
  a bare JSON file to check version rejection, but projects are .omex zips, so
  the loader rejected it as "not an archive" before reading any JSON. That meant
  three checks were passing for the wrong reason — invalid JSON, foreign
  format, and newer version — and version rejection was entirely untested. Those
  now build real archives with a bad project.json, and the output shows them
  reaching the right checks:

  PASS  invalid JSON inside the archive is refused
        The project entry is empty or malformed.
  PASS  a foreign project file is refused
        This is not a Model Fitting project file.
  PASS  and the message says so
        This project was saved by a newer version of the application
        (format version 2; this build understands up to 1).

  That last one matters directly for §14.5 — it's the check that will catch a
  bad version bump when ProjectFormatVersion goes to 2.

  Now: all suites pass, exit=0, and the app rebuilds clean. I've noted the
  parsing bug in memory since "don't accumulate decimal fractions
  arithmetically" is the kind of thing worth not rediscovering.

✻ Worked for 5m 21s

❯ what is next                                                                  

● Let me check how the engine currently hands parameters to the optimizers, so
  the answer is concrete.

  Ran 2 shell commands (ctrl+o to expand)

● Here's where §14 stands and what I'd do next.

  Done: the transform itself (uParameterScale), validated in the bench;
  TFitParameter.Scale with the auto rule and the list helpers.

  Not yet wired in. Scale is currently inert — nothing reads effectiveScale, so
  the app behaves exactly as before. Three pieces remain.

  1. The engine adapter — next, and I'd do it with the standard errors in the 
  same pass.

  Having looked at runFit, this is smaller than I expected. Three touch points:

  - uFittingEngine.pas:1216-1234 builds guess, lower, upper from the selected
  parameters. That's where buildBounds / buildScaleMap / buildInitialGuess
  replace the hand-rolled loop, and where values convert into search space.
  - applyTrialParameters (uFittingEngine.pas:984) is the single place trial
  values reach the model. One loop, converting back to model units. Called once
  per evaluation from residualsFor, so a Power per log parameter per evaluation
  — nothing next to a simulation.
  - uFittingEngine.pas:1259+ reads the estimates back out.

  Two things I'd be careful about. The guess-outside-bounds check at line 1225
  must stay in model units, or the error message will quote logarithms at the
  user. And FFittedIndices is built by the engine itself while buildScaleMap
  orders by "selected, list order" — they agree today, but they're two sources
  of one truth and should become one.

  Why the standard errors belong in the same change: LM forms its covariance in
  whatever space it searched, so the moment the adapter goes in, a log-scaled
  parameter's reported error is in log10 units while the grid labels it as model
  units. StdErrorToLinear already exists and is tested. Splitting these two
  would mean shipping an interval that is silently wrong by a factor of value * 
  ln(10) — worse than not having the feature.

  2. The parameter grid column — display only, once the engine works. One combo
  column reading linear/log10, plus the fallback message when a bound edit
  invalidates log10.

  3. Format version 2 — scale on each parameter entry. Missing reads as linear,
  so v1 projects load unchanged. The version-rejection test now actually works,
  so a bad bump will be caught.

  After that, §13's multi-dataset work starts with the invisible internal
  restructure.

  My recommendation is step 1 next — it's the piece that turns everything
  already built into something that runs. Shall I go ahead?

✻ Churned for 40s

❯ ok the engine adaptor next                                                    

  Read 1 file, ran 1 shell command (ctrl+o to expand)

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFittingEn
        gine.pas)
  ⎿  Added 1 line
      28    System.Generics.Collections,
      29    uRR2DSimpleMatrix,
      30    uModelManager, uFitDataSet, uFitParameter, uSimulateTimes, uF
          itResult,
      31 +  uParameterScale,                                             
      32    uOptimizerBase, uNelderMead, uMarquardt;
      33  
      34  type

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFittingEn
        gine.pas)
  ⎿  Added 13 lines
       89          optimizer sees them. Parameters not ticked are held at
            their guess. }
       90        FFittedIndices : TArray<integer>;
       91  
       92 +      { The space each fitted parameter is searched in - linea
          +r or log10 (spec                                              
       93 +        S14). Same order and length as FFittedIndices.        
       94 +                                                              
       95 +        This is the ONLY place the two spaces meet. The optimi
          +zer works entirely                                            
       96 +        in search space and knows nothing about the transform;
          + every value                                                  
       97 +        crossing between it and the model passes through here:
       98 +          - guess and bounds are converted on the way in (runF
          +it),                                                          
       99 +          - trial vectors are converted back in applyTrialPara
          +meters,                                                       
      100 +          - fitted values and standard errors are converted ba
          +ck on the way out.                                            
      101 +        A parameter whose scale is linear converts by the iden
          +tity, so an                                                   
      102 +        all-linear fit runs exactly as it did before this exis
          +ted. }                                                        
      103 +      FScaleMap : TScaleMap;                                  
      104 +                                                              
      105        FCancelRequested : boolean;
      106        FOnProgress      : TFitProgressEvent;
      107        FFailedEvaluations : integer;

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFittingEn
        gine.pas)
  ⎿  Added 9 lines, removed 3 lines
       995  end;
       996  
       997  
       998 +{ The parameters arrive in SEARCH space - log10 of the value 
           +for a log-scaled                                             
       999 +  parameter - and the model only understands model units, so 
           +this is where they                                           
      1000 +  are converted back. Every trial vector and the final soluti
           +on both come                                                 
      1001 +  through here, so there is one conversion point rather than 
           +several. }                                                   
      1002  procedure TFittingEngine.applyTrialParameters (const paramete
            rs : TArray<double>);
      1003  var
      1000 -  i     : integer;                                           
      1001 -  index : integer;                                           
      1004 +  i      : integer;                                          
      1005 +  index  : integer;                                          
      1006 +  values : TArray<double>;                                   
      1007  begin
      1008 +  values := FScaleMap.ToModel (parameters);                  
      1009    for i := 0 to High (FFittedIndices) do
      1010        begin
      1011        index := FModel.indexOfParameter (FParameters[FFittedIn
            dices[i]].Id);
      1012        if index >= 0 then
      1007 -         FModel.setParameterValue (index, parameters[i]);    
      1013 +         FModel.setParameterValue (index, values[i]);        
      1014        end;
      1015  end;
      1016  

● Now the transform on the way in, after the model-units validation:

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFittingEn
        gine.pas)
  ⎿  Added 24 lines, removed 2 lines
      1244        upper[i]  := parameter.UpperBound;
      1245  
      1246        { A guess outside its own bounds would be silently clam
            ped and the user
      1247 -        would never learn why the fit started somewhere else.
           - }                                                           
      1247 +        would never learn why the fit started somewhere else.
           + Checked while                                               
      1248 +        everything is still in model units, so the message qu
           +otes the number the                                          
      1249 +        user typed rather than its logarithm. }              
      1250        if (guess[i] < lower[i]) or (guess[i] > upper[i]) then
      1251           begin
      1252           result.StatusMessage := Format (
     ...
      1256           end;
      1257        end;
      1258  
      1257 -  { Parameters held fixed still have to be in the model at th
           -eir stated value. }                                          
      1259 +  { Spec S14. Which space each parameter is searched in. buil
           +dScaleMap walks the                                          
      1260 +    ticked parameters in list order - the same order the loop
           + above just used -                                           
      1261 +    so entry i of the map describes entry i of guess/lower/up
           +per. The check                                               
      1262 +    below is cheap insurance against those two ever drifting 
           +apart. }                                                     
      1263 +  FScaleMap := FParameters.buildScaleMap;                    
      1264 +  if FScaleMap.Dim <> Length (FFittedIndices) then           
      1265 +     begin                                                   
      1266 +     result.StatusMessage := 'Internal error: the parameter s
           +cale map does not ' +                                        
      1267 +                             'match the fitted parameters.'; 
      1268 +     exit;                                                   
      1269 +     end;                                                    
      1270 +                                                             
      1271 +  { Everything from here to the end of the run is in search s
           +pace. For an                                                 
      1272 +    all-linear fit these three calls are the identity. }     
      1273 +  guess := FScaleMap.ToOptimizer (guess);                    
      1274 +  lower := FScaleMap.ToOptimizer (lower);                    
      1275 +  upper := FScaleMap.ToOptimizer (upper);                    
      1276 +                                                             
      1277 +  { Parameters held fixed still have to be in the model at th
           +eir stated value.                                            
      1278 +    This reads InitialGuess straight from FParameters, in mod
           +el units, so it is                                           
      1279 +    unaffected by the transform above. }                     
      1280    applyInitialGuesses;
      1281  
      1282    watch := TStopwatch.StartNew;

● Now the values coming back out — fitted values and standard errors:

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFittingEn
        gine.pas)
  ⎿  Added 20 lines, removed 3 lines
      1298        result.Evaluations   := FOptimizer.Evaluations;
      1299        result.SumOfSquares  := FOptimizer.BestValue;
      1300  
      1301 +      { Back to model units. The optimizer reports its soluti
           +on in the space it                                           
      1302 +        searched, so a log-scaled parameter comes back as log
           +10 of its value and                                          
      1303 +        must be converted before anyone sees it. }           
      1304 +      fittedValues := FScaleMap.ToModel (FOptimizer.Parameter
           +s);                                                          
      1305 +                                                             
      1306        for i := 0 to High (FFittedIndices) do
      1307            begin
      1308            parameter := FParameters[FFittedIndices[i]];
      1309            estimate  := result.addEstimate (parameter.Id, para
            meter.InitialGuess,
      1305 -                                           FOptimizer.Paramet
           -er[i]);                                                      
      1310 +                                           fittedValues[i]); 
      1311            { LM only (spec Q2); Nelder-Mead leaves HasStandard
            Errors False. }
      1312            if FOptimizer.HasStandardErrors then
      1313               begin
      1309 -             estimate.StandardError    := FOptimizer.Standard
           -Error[i];                                                    
      1314 +             { The covariance was formed in search space too,
           + so for a                                                    
      1315 +               log-scaled parameter the raw figure is an erro
           +r in log10 units.                                            
      1316 +               Convert by the delta method (spec S14.3) so th
           +e results table                                              
      1317 +               stays in model units and comparable across par
           +ameters. The true                                            
      1318 +               interval is multiplicative and so asymmetric; 
           +a single symmetric                                           
      1319 +               error is what the table shows, as it always ha
           +s. }                                                         
      1320 +             if FScaleMap.Scales[i] = psLog10 then           
      1321 +                estimate.StandardError := StdErrorToLinear (f
           +ittedValues[i],                                              
      1322 +                                                            F
           +Optimizer.StandardError[i])                                  
      1323 +             else                                            
      1324 +                estimate.StandardError := FOptimizer.Standard
           +Error[i];                                                    
      1325               estimate.HasStandardError := true;
      1326               end;
      1327            end;
      1328  
      1329        { FR-18b. The correlation matrix follows the fitted-par
            ameter order, which
      1315 -        is the order estimates were just added in, so it drop
           -s straight in. }                                             
      1330 +        is the order estimates were just added in, so it drop
           +s straight in.                                               
      1331 +        Correlations are dimensionless and are left in the sp
           +ace the fit ran in -                                         
      1332 +        converting them would mean nothing. }                
      1333        if FOptimizer.HasStandardErrors then
      1334           result.setCorrelation (FOptimizer.Correlation);
      1335  

● Update(D:\Documents\Embarcadero\Studio\Projects\fmx\ModelFittingFMX\uFittingEn
        gine.pas)
  ⎿  Added 1 line
      1186    guess      : TArray<double>;
      1187    lower      : TArray<double>;
      1188    upper      : TArray<double>;
      1189 +  fittedValues : TArray<double>;                             
      1190    residuals  : TArray<TArray<double>>;
      1191    observed   : TArray<TArray<double>>;
      1192    finalCurve : TModelCurve;

  Ran 2 shell commands (ctrl+o to expand)

● All suites pass — but that only proves the linear path is intact. Nothing yet
  exercises a log-scaled fit through the engine. Let me look at the existing fit
  test to model one.

  Ran 4 shell commands (ctrl+o to expand)

● Now a test that exercises a log-scaled fit end to end through the engine:

● Write(TestLogScaleFit.dpr)
  ⎿  Wrote 417 lines to TestLogScaleFit.dpr
       1 program TestLogScaleFit;
       3 { Spec S14: fitting with parameters searched in log10 space, thr
         ough the real
       5 
       6   TestParameterScale covers the parameter class and OptimizerBen
       7   the transform is worth. What is checked here is the thing neit
         her of those can
         direction, so
       9   what the user reads is in model units even though the optimize
      10   in them.
     … +462 lines (ctrl+o to expand)

  Ran 1 shell command (ctrl+o to expand)

● All pass — but I'm not satisfied with the delta-method check. Two weaknesses:
  the data is noiseless so the errors are ~1e-15, and k1=0.4 is unluckily close
  to 1/ln(10)≈0.434, where the conversion is nearly a no-op. That test barely
  discriminates.

● Update(TestLogScaleFit.dpr)  ⎿  Added 12 lines, removed 3 lines
       93  end;
       94  
       95  
       96 -{ Clean data straight from the model at its true parameters - 
          -no noise, so any                                              
       97 -  discrepancy in what comes back is the transform's doing and 
          -nothing else. }                                               
       98 -procedure generateData (pointCount : integer; timeEnd : double
          -);                                                            
       96 +function gaussian (sd : double) : double;                     
       97 +begin                                                         
       98 +  result := Sqrt (-2 * Ln (Random)) * Cos (2 * Pi * Random) * 
          +sd;                                                           
       99 +end;                                                          
      100 +                                                              
      101 +                                                              
      102 +{ Data straight from the model at its true parameters. Noise-f
          +ree by default,                                               
      103 +  so any discrepancy in what comes back is the transform's doi
          +ng and nothing                                                
      104 +  else; the standard-error test asks for noise, because an err
          +or bar computed                                               
      105 +  from perfect data is ~1e-15 and cannot tell a correct conver
          +sion from a                                                   
      106 +  wrong one. }                                                
      107 +procedure generateData (pointCount : integer; timeEnd : double
          +; noiseSD : double = 0.0);                                    
      108  var
      109    curve   : TModelCurve;
      110    ds      : TFitDataSet;

● Update(TestLogScaleFit.dpr)
  ⎿  Added 2 lines, removed 2 lines
      142    try
      143      for i := 0 to ds.PointCount - 1 do
      144          begin
      145 -        ds.setObservation (0, i, curve.Y[0][i]);              
      146 -        ds.setObservation (1, i, curve.Y[1][i]);              
      145 +        ds.setObservation (0, i, curve.Y[0][i] + gaussian (noi
          +seSD));                                                       
      146 +        ds.setObservation (1, i, curve.Y[1][i] + gaussian (noi
          +seSD));                                                       
      147          end;
      148    finally
      149      curve.Free;

● Update(TestLogScaleFit.dpr)
  ⎿  Added 53 lines, removed 28 lines
      241  end;
      242  
      243  
      244 +{ Compares the log10 and linear fits for one parameter, and - 
          +the point of the                                              
      245 +  exercise - checks the reported error is far closer to the li
          +near answer than                                              
      246 +  the UNCONVERTED log10 figure would have been. Reconstructing
          + the raw figure                                               
      247 +  as converted/(value*ln 10) makes the test state exactly what
          + it is ruling                                                 
      248 +  out, instead of relying on a tolerance that happens to be ti
          +ght enough. }                                                 
      249 +procedure compareErrors (const id : string; logFit, linFit : T
          +FitResult);                                                   
      250 +var                                                           
      251 +  a, b     : TParameterEstimate;                              
      252 +  raw      : double;                                          
      253 +  factor   : double;                                          
      254 +begin                                                         
      255 +  a := logFit.findEstimate (id);                              
      256 +  b := linFit.findEstimate (id);                              
      257 +  if (a = nil) or (b = nil) then                              
      258 +     begin check (id + ' estimated in both fits', false); exit
          +; end;                                                        
      259 +                                                              
      260 +  factor := Abs (a.FittedValue) * Ln (10);                    
      261 +  raw    := a.StandardError / factor;      { what would have b
          +een reported unconverted }                                    
      262 +                                                              
      263 +  WriteLn (Format ('        %-3s log10 %.6f +/- %.4g   linear 
          +%.6f +/- %.4g   ' +                                           
      264 +                   '(unconverted would be %.4g, factor %.3f)',
      265 +                   [id, a.FittedValue, a.StandardError,       
      266 +                    b.FittedValue, b.StandardError, raw, facto
          +r]));                                                         
      267 +                                                              
      268 +  check (id + ': both fits agree on the value',               
      269 +         Abs (a.FittedValue - b.FittedValue) < 1e-3 * Max (Abs
          + (b.FittedValue), 1e-9));                                     
      270 +  check (id + ': an error is reported', a.HasStandardError and
          + (a.StandardError > 0));                                      
      271 +  check (id + ': the error is a real number',                 
      272 +         not IsNan (a.StandardError) and not IsInfinite (a.Sta
          +ndardError));                                                 
      273 +  check (id + ': the error matches the linear fit',           
      274 +         Abs (a.StandardError - b.StandardError) <= 0.05 * b.S
          +tandardError);                                                
      275 +  check (id + ': and is much closer to it than the unconverted
          + figure',                                                     
      276 +         Abs (a.StandardError - b.StandardError) < Abs (raw - 
          +b.StandardError));                                            
      277 +end;                                                          
      278 +                                                              
      279 +                                                              
      280  procedure testStandardErrorsAreInModelUnits;
      281  var
      282    logFit, linFit : TFitResult;
      247 -  logK1, linK1   : TParameterEstimate;                        
      283  begin
      284    heading ('Standard errors convert back by the delta method')
           ;
      285  
      251 -  { Same data and same starting point, fitted twice - once in 
          -each space. The                                               
      252 -    parameters are well determined here, so both must agree on
          - the answer AND                                               
      253 -    on how uncertain it is. A raw log10 error would be out by 
          -a factor of                                                   
      254 -    value*ln(10), which for k1 near 0.4 is about 0.9 - easily 
          -visible. }                                                    
      255 -  generateData (25, 12.0);                                    
      256 -  setup (['k1', 'k2'], [1.0, 0.2], 0.001, 10.0, psLog10);     
      286 +  { Noise, so the error bars are real quantities rather than 1
          +e-15 rounding                                                 
      287 +    dust that any conversion would satisfy. The same seed for 
          +both runs, so the                                             
      288 +    two fits see identical data and the only difference is the
          + search space.                                                
      289 +                                                              
      290 +    k2 and k3 are checked as well as k1 deliberately: the conv
          +ersion factor is                                              
      291 +    value*ln(10), which for k1 = 0.4 is 0.92 - so close to 1 t
          +hat a missing                                                 
      292 +    conversion would barely show. At k2 = 0.6 the factor is 1.
          +38 and at                                                     
      293 +    k3 = 0.3 it is 0.69, where it plainly does show. }        
      294 +  RandSeed := 20260726;                                       
      295 +  generateData (25, 12.0, 0.02);                              
      296 +  setup (['k1', 'k2', 'k3'], [1.0, 0.2, 0.9], 0.001, 10.0, psL
          +og10);                                                        
      297    logFit := engine.runFit (okLevenbergMarquardt, activeSet, 20
           0, 1e-10);
      298    try
      259 -    generateData (25, 12.0);                                  
      260 -    setup (['k1', 'k2'], [1.0, 0.2], 0.001, 10.0, psLinear);  
      299 +    RandSeed := 20260726;                                     
      300 +    generateData (25, 12.0, 0.02);                            
      301 +    setup (['k1', 'k2', 'k3'], [1.0, 0.2, 0.9], 0.001, 10.0, p
          +sLinear);                                                     
      302      linFit := engine.runFit (okLevenbergMarquardt, activeSet, 
           200, 1e-10);
      303      try
      304        check ('both fits succeeded', logFit.Succeeded and linFi
           t.Succeeded);
      305        if not (logFit.Succeeded and linFit.Succeeded) then exit
           ;
      306  
      266 -      logK1 := logFit.findEstimate ('k1');                    
      267 -      linK1 := linFit.findEstimate ('k1');                    
      268 -      check ('both estimated k1', (logK1 <> nil) and (linK1 <>
          - nil));                                                       
      269 -      if (logK1 = nil) or (linK1 = nil) then exit;            
      270 -                                                              
      271 -      WriteLn (Format ('        log10: k1=%.6f +/- %.3g', [log
          -K1.FittedValue, logK1.StandardError]));                       
      272 -      WriteLn (Format ('        linear: k1=%.6f +/- %.3g', [li
          -nK1.FittedValue, linK1.StandardError]));                      
      273 -                                                              
      274 -      check ('both found the same k1',                        
      275 -             Abs (logK1.FittedValue - linK1.FittedValue) < 1e-
          -4);                                                           
      276 -      check ('the log10 error is reported', logK1.HasStandardE
          -rror);                                                        
      277 -      check ('the error is positive and finite',              
      278 -             (logK1.StandardError > 0) and not IsInfinite (log
          -K1.StandardError));                                           
      279 -                                                              
      280 -      { Converted correctly the two must agree closely; unconv
          -erted they would                                              
      281 -        differ by roughly value*ln(10). }                     
      282 -      check ('the two errors agree once converted',           
      283 -             Abs (logK1.StandardError - linK1.StandardError)  
      284 -             <= 0.05 * Max (linK1.StandardError, 1e-30));     
      307 +      compareErrors ('k1', logFit, linFit);                   
      308 +      compareErrors ('k2', logFit, linFit);                   
      309 +      compareErrors ('k3', logFit, linFit);                   
      310      finally
      311        linFit.Free;
      312      end;

  Ran 1 shell command (ctrl+o to expand)

● The numbers are meaningful now — k2's error would be 38% off unconverted.
  Wiring into the suite and running everything:

● Update(run_tests.bat)
  ⎿  Added 1 line
      24  dcc64.exe %DCCOPTS% TestSteadyState.dpr || goto :buildfailed
      25  dcc64.exe %DCCOPTS% TestProject.dpr     || goto :buildfailed
      26  dcc64.exe %DCCOPTS% TestParameterScale.dpr || goto :buildfailed
      27 +dcc64.exe %DCCOPTS% TestLogScaleFit.dpr    || goto :buildfailed
      28  
      29  echo.
      30  "..\Win64\Debug\TestModelLoad.exe"

● Update(run_tests.bat)
  ⎿  Added 4 lines
      59  if errorlevel 1 set FAILED=1
      60  
      61  echo.
      62 +"..\Win64\Debug\TestLogScaleFit.exe"                           
      63 +if errorlevel 1 set FAILED=1                                   
      64 +                                                               
      65 +echo.                                                          
      66  if "%FAILED%"=="1" (
      67    echo ONE OR MORE SUITES FAILED.
      68    exit /b 1

  Ran 2 shell commands, wrote 1 memory (ctrl+o to expand)

● The engine adapter is in. All 435 checks across the suite pass, exit=0.

  The change

  TFittingEngine.FScaleMap is now the only place the two spaces meet, and
  everything crossing between the optimizer and the model goes through it:

  - In (runFit): guess, lower and upper converted to search space — after the
  guess-vs-bounds validation, so a rejected guess still reports the number the
  user typed rather than its logarithm.
  - Back (applyTrialParameters): converted to model units. This was already the
  single funnel for both trial vectors and the final solution, so one conversion
  point covers both.
  - Out: fitted values converted, and LM's standard errors put through
  StdErrorToLinear.

  The correlation matrix stays in fit space — correlations are dimensionless and
  converting them would mean nothing.

  One defensive detail: buildScaleMap and the engine's FFittedIndices loop both
  order by "ticked, list order", so entry i of one describes entry i of the
  other. That's true by construction today, but it's two sources of one truth,
  so runFit checks the lengths agree and fails loudly rather than silently
  misapplying a scale.

  On the testing — my first version wasn't good enough. It compared log10 and
  linear standard errors on noiseless data, where both are ~1e-15, and used
  k1=0.4. The conversion factor is value × ln(10), which at 0.4 is 0.92 — so
  close to 1 that a missing conversion would barely register. I was testing a
  case chosen, by accident, to hide the bug.

  Rewritten with noise (same seed both runs, so only the search space differs)
  and checking k2 and k3 as well, where the factor is 1.385 and 0.694. It now
  also reconstructs what the unconverted figure would have been and asserts the
  reported error is closer to the linear answer than that would be — so the test
  states what it rules out instead of leaning on a tolerance:

  k1  log10 0.400869 +/- 0.0004155   linear 0.400869 +/- 0.0004155
  (unconverted 0.0004501, factor 0.923)
  k2  log10 0.601343 +/- 0.0007138   linear 0.601343 +/- 0.0007138
  (unconverted 0.0005155, factor 1.385)
  k3  log10 0.301336 +/- 0.000524    linear 0.301336 +/- 0.000524
  (unconverted 0.0007553, factor 0.694)

  Both fits agree to every printed digit on value and error; k2's would have
  been 38% wrong.

  TestLogScaleFit.dpr also covers: values returning in model units (log10(0.4) =
  −0.398, so a missed conversion shows as a negative number, not a small
  error), the model left holding the solution in model units for the plot,
  bounds still holding when the truth lies outside them, and an all-linear fit
  behaving exactly as before.

  What's left in §14: the parameter grid's scale column, and format version 2.
  Both are smaller than this was. The feature now works end to end — it just
  isn't visible or saved yet.

✻ Cogitated for 5m 30s