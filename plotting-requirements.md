# Plotting requirements

What the model-fitting application needs from `TSkPlotPaintBox`
(`..\RhodyComponents\PlottingComponent\Source`).

Separate from `specification.md` because these are requests against a **shared
component** used by other applications, not decisions internal to this one. Each
item says what the app needs, whether it can be worked around today, and what the
workaround costs.

Written 2026-07-27, prompted by bootstrap histograms (spec §11.2c).

---

## 1. How the app uses the component today

Two paint boxes. `plotMain` shows data and fitted curves. `plotResiduals` is the
lower panel and is **overloaded on purpose**: it shows residuals, or profile
likelihood, and now bootstrap distributions, one view at a time, switched by what
the user last asked for. The overlay approach has worked well and this document
assumes it continues — a bootstrap view is a third thing that panel can show, not
a fourth panel.

Everything is built out of one primitive: `TPlotSeries`, a list of X/Y points
with a line, markers, optional Y error bars, and optional drop lines to a
baseline. The app adds series with `AddSeries` and wipes a layer with
`ClearSeriesKind`.

Non-obvious things already relied on:

- `OriginOnAxis` is switched **off** for the profile view and back **on** for
  residuals. Residuals need the zero line; profiles cluster near a ratio of 1.0
  and forcing zero onto the axis squeezes them into a sliver.
- A reference line is a two-point series with `MarkerVisible := false`. That is
  how the profile threshold line and the bootstrap interval bounds are drawn. It
  works.
- `TColorManager.NextColor` gives each overlaid parameter its own colour, and the
  legend's `ClickToToggle` lets the user isolate one.
- **`Series.Name` is identity, not decoration.** Three separate things key off
  it: the legend text, the plot editor's series list (`ufPlotEditor` line 425),
  and saved styling (`CaptureStylingJson` does
  `SeriesMap.AddPair (S.Name, S.SaveStyleToJson)`). So every series must carry a
  unique, non-empty name, and legend membership must be expressed through
  `ShowInLegend` alone. Learned the hard way: a reference line given an empty
  name to keep it out of the legend became invisible to the editor and filed its
  styling under `""`.

---

## 2. What a histogram needs

A bootstrap produces a few hundred fitted values per parameter. The natural
picture is a distribution: where the replicates landed, how wide, whether it is
skewed, whether it piles up against a bound.

### 2.1 What can be done today, and will be

**A step outline.** One polyline tracing the top of the bins:

```
(x0, 0) → (x0, h0) → (x1, h0) → (x1, h1) → (x2, h1) → … → (xn, 0)
```

This is a real and standard way to draw a histogram — matplotlib calls it
`histtype='step'` — and it needs **no change to the component at all**. It works
with the existing zoom, legend, colour cycling and PNG/PDF export, and because it
is an outline rather than a filled block it **overlays cleanly**, which is exactly
what is wanted here: several parameters' distributions on one pair of axes, the
way the profiles already share one pair.

For overlaid histograms an outline is arguably better than filled bars, which
occlude each other and need transparency to be readable at all.

**Decision: ship the step outline. No component change is required for §11.2c.**

### 2.2 What is missing, and would be better

**A filled area series.** Given a point list and a fill colour with an opacity,
fill the polygon. Nothing in `TPlotSeries` fills anything today.

That single primitive buys two features, not one:

1. Filled histogram bars, for the single-parameter case where occlusion is not a
   problem and a filled bar reads better than an outline.
2. **Confidence envelopes / bands** behind fitted curves — already on the roadmap
   as spec §11.5, already flagged there as needing component work. Bootstrapping
   is what will generate those bands, so the two arrive together.

Suggested shape, deliberately minimal and additive:

```pascal
property FillVisible : Boolean     read FFillVisible write FFillVisible;
property FillColor   : TAlphaColor read FFillColor   write FFillColor;
property FillOpacity : Single      read FFillOpacity write FFillOpacity;
property FillBaseline : Double     read FFillBaseline write FFillBaseline;
```

`FillBaseline` in data coordinates, mirroring `DropLineBaseline`: fill between the
polyline and that baseline. For a band, two series would not work — a band needs
an upper and a lower edge — so either a second point list (`FillToData`) or a
closed polygon. `FillToData` is the smaller change and covers both cases: a
histogram fills to a constant baseline, a band fills to the other curve.

**Priority: wanted, not blocking.** §11.2c ships without it.

### 2.3 Explicitly rejected: drop lines as bars

`TPlotSeries` already has drop lines — a vertical stem from every point to a
baseline — and with a wide enough `DropLineWidth` they would look like filled
bars.

They are not usable as bars. `DropLineWidth` is in **pixels**, so the bars would
keep a fixed screen width while the bins moved underneath them on zoom: they would
overlap when zoomed out and leave gaps when zoomed in, and a histogram whose bars
do not tile is not a histogram. Noted here so it is not re-proposed.

---

## 3. Smaller items

### 3.1 More series kinds

`TSeriesKind = (skSimulation, skData)`. The app uses `ClearSeriesKind` to wipe one
layer without disturbing another, and with two values everything overlaid on
`plotResiduals` — profile curves, threshold line, and now histograms — has to be
`skSimulation`, so they can only be cleared together.

That happens to be fine right now, because switching views clears everything
anyway. It stops being fine as soon as one view wants to redraw part of itself.

Two ways out, either acceptable:

- Add a value or two (`skOverlay`, `skReference`), or
- a `ClearSeriesWhere` taking a predicate, or matching on the existing free-form
  `SeriesId` / `Tag`.

**Priority: low.** The app can carry its own bookkeeping until something needs it.

### 3.1a A hidden series should not affect the auto-scale

`CalculateDataBounds` walks every series in `FSeriesList` and never checks
`Series.Visible`. So hiding a series — through the legend's `ClickToToggle`, or
through the plot editor — removes it from the picture but leaves it stretching
the axes.

This reads as a defect rather than a missing feature: most plotting libraries
exclude hidden series from autoscaling, and the current behaviour has no case
where it is the wanted answer. The fix looks like one line at the top of the
series loop:

```pascal
for Series in FSeriesList do
begin
  if not Series.Visible then Continue;
  …
```

**Why the app cares.** Bootstrap distributions can be shown in model units, where
one parameter runs to 0.29 and another to 14336. Overlaying them all and letting
the user click the legend to isolate one would be the natural interaction — and
it would work today except that the axis stays spanning the full range, so the
isolated parameter collapses to an invisible spike at the left-hand edge.

The app works around it by drawing **one parameter at a time**, selected from the
plot-view combo, which is a reasonable interaction in its own right. But the
legend-click version is better, and it is one line away.

**Priority: medium.** A small, self-contained change that also fixes the same
problem for anyone hiding a large simulation series to look at a small one.

### 3.2 Reference lines that stay out of the auto-scale

A bootstrap view wants vertical lines at the point estimate and at the two
interval bounds. A two-point series does this today, and `ShowInLegend := False`
keeps it out of the legend.

The one rough edge is auto-scaling: a reference line's endpoints count towards the
data bounds, so a line drawn from `y = 0` to `y = max` is fine but one drawn to an
arbitrary large value would stretch the axis. The app can simply pick sensible
endpoints, so this is a note rather than a request.

**Priority: none. Works today.**

### 3.3 What is NOT being asked for

- No second Y axis. Normalising removes the need (see §4).
- No new marker shapes.
- No box plots or violin plots. A histogram plus a printed interval says the same
  thing, and the report already carries the numbers.

---

## 4. How the bootstrap view will be laid out

Recorded here because it decides what the component is asked for.

There are **two** bootstrap views, because the same draws answer two different
questions.

**Overlaid, normalised.** X is the parameter value divided by its point estimate
— the same normalisation the profile view uses, and for the same reason:
parameters spanning 0.29 to 14336 cannot otherwise share an axis. Every
distribution centres near 1.0 and they become directly comparable, which is what
says *which* parameters the data pins down.

**One parameter, model units.** X is the raw fitted value, so a parameter fitted
at 35 is drawn around 35 and the plot reads as "35 give or take 4" rather than
"1.0 give or take 0.11". This is the form a result gets quoted in, and it is not
recoverable by eye from a ratio axis. Necessarily one parameter at a time — see
§3.1a for why the alternative (overlay everything, click the legend to isolate)
does not work yet.

Both are reachable from the existing plot-view combo, whose item list becomes
dynamic: `Residuals`, `Profile likelihood`, `Bootstrap: all (relative)`, then one
`Bootstrap: <id>` per parameter. No new control, and the plot toolbar had no room
for one — 624 of its 655 design pixels are already spent.

Past 25 parameters the per-parameter entries stop being a chooser and become a
scroll bar — B2 fits 116 — so above that threshold the combo carries a single
`Bootstrap: choose parameter...` entry that opens a filterable picker
(`ufPickParameter`), listing each parameter with its fitted value and its
interval half-width as a percentage. With a hundred parameters the question is
almost never "show me this named one"; it is "show me the badly determined
ones", and that column is the answer.

The rest of this section describes the overlaid view.

**Shared bins.** Because everything is normalised to its own point estimate, all
parameters occupy roughly the same range and can share one set of bin edges,
computed over the pooled normalised draws. Sharing bins is what makes the overlay
honest: different bin widths per curve would make one look narrower than another
for reasons that have nothing to do with the data.

**Bin count** by the Freedman–Diaconis rule (`width = 2·IQR / n^(1/3)`), which
adapts to the sample rather than fixing an arbitrary number, falling back to
Sturges when the IQR is zero — which happens, for instance, on noise-free data
where every replicate returns the same answer.

**Y axis: fraction of replicates**, not raw count, so the picture does not change
when the user asks for 200 replicates instead of 60.

**Reference lines are black, solid, and sized against the grid.** The component's
major grid lines are grey, solid, width 1.0 (`TGridStyle`'s constructor). The
first version of these lines was grey, dashed, width 1.0 — which is to say it was
a grid line, and read as one. They are now black and solid, the fitted value at
width 2.5 and the interval bounds at 1.5.

All three share one colour deliberately. The histogram takes palette slot 1,
which is red, so a coloured reference would compete with the data it annotates.
Position separates the estimate from its bounds — the estimate is always between
them — and weight backs that up.

*General lesson for anything drawn on these plots:* grey at width 1.0 is the
grid's own styling, and dashes read as grid whatever the colour. An annotation
has to differ in both weight and colour to be seen as an annotation.

`OriginOnAxis` **off**, as for profiles. Bootstrap draws cluster near 1.0.

---

## 5. Summary for the component author

| # | Request | Priority | Blocking? |
|---|---|---|---|
| 2.2 | Filled area series (`FillVisible`/`FillColor`/`FillOpacity` + fill to a baseline or to a second point list) | **Wanted** — also unblocks confidence bands, spec §11.5 | No |
| 3.1a | Exclude hidden series from `CalculateDataBounds` — reads as a defect, one line | **Medium** | No |
| 3.1 | More `TSeriesKind` values, or clear-by-predicate | Low | No |
| 2.3 | Drop lines as bars | Rejected — pixel width does not tile | — |
| 3.2 | Reference lines | Already works | — |

Nothing here blocks bootstrap plotting. The step outline of §2.1 is what gets
built first, and the filled-area request is worth doing on its own merits because
confidence bands need it anyway.
