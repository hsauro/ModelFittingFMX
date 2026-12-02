unit ufMain;

{ Main shell (spec S8).

  This unit contains no numerical logic. It wires the controls declared in
  ufMain.fmx to uModelManager / uFitDataSet / uFitParameter / uFittingEngine
  and renders their state.

  Milestone status: M1-M6 are live - Model and Data tabs, the overlay plot, and
  a background fit (Nelder-Mead or Levenberg-Marquardt) with progress, cancel,
  and LM covariance standard errors, against either a time course or a
  dose-response sweep. Project persistence arrives in M7. }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.Math, System.IOUtils, System.Rtti, System.Generics.Collections,
  System.Diagnostics,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Controls.Presentation, FMX.Layouts, FMX.TabControl, FMX.Memo,
  FMX.Memo.Types, FMX.ScrollBox, FMX.Grid, FMX.Grid.Style, FMX.Edit,
  FMX.ListBox, FMX.Objects, FMX.Platform, FMX.DialogService, FMX.Menus,
  SkPlotPaintBox, uPlotSeries, uColorManager, ufPlotEditor,
  uModelManager, uFitParameter, uParameterScale,
  uFitDataSet, uFittingEngine, uFitResult,
  uFitRunner, uFitProject, uProfileLikelihood, uProfileRunner,
  uBootstrap, uBootstrapRunner, ufPickParameter,
  uAppPreferences, ufPreferences, System.Skia, uPlotAnnotation, FMX.Skia;

const
  _VERSION_ = '0.6';

  { Spec S11.2c. Replicates above which starting a bootstrap asks first.

    A count, not a predicted duration, because the duration cannot be predicted
    before the run (see btnBootstrapClick). Set at the default so the default
    itself prompts once: two hundred fits is worth a deliberate yes, however
    quick each one turns out to be. }
  ReplicatesWorthWarningAbout = 200;

type
  { Spec S13 step 4. A dataset the plot is drawing, paired with the index of its
    residual block in the last fit result.

    The two are not the same number and cannot be derived from each other here:
    the result's blocks cover only the sets that took part in the fit (enabled and
    non-empty, in list order), while the plot may be asked to draw a set that has
    since been switched off. ResultIndex is -1 for a set with no block. }
  TPlottedSet = record
    DataSet     : TFitDataSet;
    ResultIndex : integer;
  end;

  { Spec S11.2c. What the LOWER plot pane is showing. The bootstrap views are two
    because the same draws answer two different questions: overlaid and
    normalised says which parameters are better determined than which, and one
    parameter in its own units says what values that parameter can actually
    take - "35 give or take 4" rather than "1.0 give or take 0.11".

    They cannot be one view. In model units a parameter at 0.29 and one at 14336
    have no shared axis to be drawn on, which is why the overlaid view normalises
    in the first place.

    lpvBootstrapMany is how SEVERAL are read in model units despite that: not one
    plot with several curves, which the shared axis forbids, but one small plot
    EACH, side by side, every one with its own axis. That is the standard answer
    to "comparable shapes, incomparable scales", and it is why the view exists
    separately rather than as an option on the overlaid one. }
  TLowerPaneView = (lpvResiduals,
                    lpvProfile,
                    lpvBootstrapAll,      { every parameter, x = value / fitted }
                    lpvBootstrapOne,      { one parameter, x in model units }
                    lpvBootstrapPick,     { opens the picker, then becomes ...Many }
                    lpvBootstrapMany);    { a grid of small plots, x in model units }

  TfrmMain = class(TForm)
    tbMain: TToolBar;
    btnNew: TButton;
    btnOpen: TButton;
    btnSave: TButton;
    btnSaveAs: TButton;
    lblProjectTitle: TLabel;
    pnlWork: TLayout;
    pnlParams: TLayout;
    pnlRunControls: TLayout;
    lblOptimizer: TLabel;
    cboOptimizer: TComboBox;
    lblMaxIter: TLabel;
    edtMaxIter: TEdit;
    lblTolerance: TLabel;
    edtTolerance: TEdit;
    btnRun: TButton;
    btnCancel: TButton;
    lblProgress: TLabel;
    lblParamsHeading: TLabel;
    pnlParamTools: TLayout;
    btnSelectAll: TButton;

    { Bulk bound setting. Typing 116 pairs of bounds by hand is not a thing
      anyone should be asked to do. }
    btnSetBounds: TButton;

    { Under the grid: how many parameters are ticked, out of how many, and how
      many the filter is currently hiding. Ticking 116 of 144 by hand is easy to
      get wrong and impossible to verify by looking. }
    lblParamCount: TLabel;
    btnUnselectAll: TButton;
    btnResetGuesses: TButton;
    lblParamsHint: TLabel;
    grdParams: TStringGrid;
    colFit: TCheckColumn;
    colParamId: TStringColumn;
    colInitial: TStringColumn;
    colLower: TStringColumn;
    colUpper: TStringColumn;
    edtParamFilter: TEdit;
    chkTickedFirst: TCheckBox;
    colScale: TPopupColumn;
    colFitted: TStringColumn;
    colStdError: TStringColumn;
    splWork: TSplitter;
    tabWork: TTabControl;
    tbModel: TTabItem;
    pnlModelTools: TLayout;
    btnLoadModel: TButton;
    btnApplyModel: TButton;
    btnExportSBML: TButton;
    lblModelStatus: TLabel;
    memModelErrors: TMemo;
    splModel: TSplitter;
    memAntimony: TMemo;
    tbData: TTabItem;
    pnlDataTools: TLayout;
    btnImportCSV: TButton;
    btnPasteData: TButton;
    btnClearData: TButton;
    lblDataStatus: TLabel;
    pnlDataOptions: TLayout;
    lblDatasetKind: TLabel;
    cboDatasetKind: TComboBox;
    lblWeighting: TLabel;
    cboWeighting: TComboBox;
    lblSweptSymbol: TLabel;
    cboSweptSymbol: TComboBox;
    lblSteadyHeading: TLabel;
    cboSteadyMethod: TComboBox;
    lblSteadyTol: TLabel;
    edtSteadyTol: TEdit;
    chkPresimulate: TCheckBox;
    lblStepEnd: TLabel;
    edtStepEnd: TEdit;
    lblStepPoints: TLabel;
    edtStepPoints: TEdit;
    pnlMapping: TLayout;
    lblMappingHeading: TLabel;
    grdMapping: TStringGrid;
    colMapHeader: TStringColumn;
    colMapSymbol: TPopupColumn;
    splData: TSplitter;
    grdData: TStringGrid;
    pnlDataSets: TLayout;
    lblDataSetsHeading: TLabel;
    pnlDataSetButtons: TLayout;
    btnAddDataSet: TButton;
    btnRemoveDataSet: TButton;
    btnRenameDataSet: TButton;
    lstDataSets: TListBox;
    splDataSets: TSplitter;
    pnlSetWeight: TLayout;
    lblSetWeight: TLabel;
    edtSetWeight: TEdit;
    tbResults: TTabItem;
    pnlResultsTools: TLayout;
    btnResetParams: TButton;
    btnUseFitted: TButton;

    { Spec S11.2. Launches profile likelihood over the ticked parameters. }
    btnProfile: TButton;
    btnBootstrap: TButton;
    lblReplicates: TLabel;
    edtReplicates: TEdit;
    memResults: TMemo;
    pnlCorrelation: TLayout;
    lblCorrelation: TLabel;
    grdCorrelation: TStringGrid;
    splMain: TSplitter;
    pnlPlot: TLayout;
    pnlPlotTools: TLayout;
    lblPlotView: TLabel;
    cboPlotView: TComboBox;
    lblPlotStatus: TLabel;
    plotFit: TSkPlotPaintBox;
    splPlots: TSplitter;
    plotResiduals: TSkPlotPaintBox;
    btnEditFit: TButton;
    btnSelectResiduals: TButton;

    { Spec S13 step 4. Hidden until there are two datasets to choose between -
      the same rule the dataset list on the Data tab follows. }
    chkShowAllSets: TCheckBox;

    { Spec S11.1b. Whether a population method spreads its generation across
      cores. Results are unaffected; only the wall clock changes. }
    chkParallel: TCheckBox;

    { Spec S11.1b. How many model instances the pool may build. Defaults to the
      processor count; lowering it trades speed for a responsive machine, and 1
      is the single-core path. }
    lblCores: TLabel;
    edtCores: TEdit;

    { Spec S11.1c. Chase a global search with a least-squares polish. Always
      enabled: when the polish cannot run, the Results pane explains why rather
      than the control quietly refusing to be pressed. }
    chkPolish: TCheckBox;
    dlgOpenModel: TOpenDialog;
    dlgOpenCSV: TOpenDialog;
    dlgOpenProject: TOpenDialog;

    MainMenu1: TMainMenu;dlgSaveProject: TSaveDialog;
    dlgSaveModel: TSaveDialog;
    mnuFile: TMenuItem;
    MenuItem2: TMenuItem;
    mnuOpen: TMenuItem;
    MenuItem4: TMenuItem;
    mnuSave: TMenuItem;
    mnuSaveAs: TMenuItem;
    MenuItem7: TMenuItem;
    mnuNew: TMenuItem;
    mnuHelp: TMenuItem;
    mnuAbout: TMenuItem;
    mnuPreferences: TMenuItem;
    mnuQuit: TMenuItem;

    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure btnNewClick(Sender: TObject);
    procedure btnOpenClick(Sender: TObject);
    procedure btnSaveClick(Sender: TObject);
    procedure btnSaveAsClick(Sender: TObject);
    procedure btnLoadModelClick(Sender: TObject);
    procedure btnApplyModelClick(Sender: TObject);
    procedure btnExportSBMLClick(Sender: TObject);
    procedure btnRunClick(Sender: TObject);
    procedure btnCancelClick(Sender: TObject);
    procedure grdParamsEditingDone(Sender: TObject; const ACol, ARow: Integer);
    procedure grdParamsMouseDown(Sender: TObject; Button: TMouseButton;
                                 Shift: TShiftState; X, Y: Single);
    procedure btnSelectAllClick(Sender: TObject);
    procedure btnUnselectAllClick(Sender: TObject);
    procedure btnResetGuessesClick(Sender: TObject);
    procedure btnSetBoundsClick(Sender: TObject);
    procedure btnImportCSVClick(Sender: TObject);
    procedure btnPasteDataClick(Sender: TObject);
    procedure btnClearDataClick(Sender: TObject);
    procedure cboDatasetKindChange(Sender: TObject);
    procedure cboWeightingChange(Sender: TObject);
    procedure btnAddDataSetClick(Sender: TObject);
    procedure btnRemoveDataSetClick(Sender: TObject);
    procedure btnRenameDataSetClick(Sender: TObject);
    procedure lstDataSetsChange(Sender: TObject);
    procedure lstDataSetsChangeCheck(Sender: TObject);
    procedure edtSetWeightExit(Sender: TObject);
    procedure edtParamFilterChangeTracking(Sender: TObject);
    procedure chkTickedFirstChange(Sender: TObject);
    procedure cboSweptSymbolChange(Sender: TObject);
    procedure chkPresimulateChange(Sender: TObject);
    procedure cboSteadyMethodChange(Sender: TObject);
    procedure grdMappingEditingDone(Sender: TObject; const ACol, ARow: Integer);
    procedure grdDataEditingDone(Sender: TObject; const ACol, ARow: Integer);
    procedure btnResetParamsClick(Sender: TObject);
    procedure btnUseFittedClick(Sender: TObject);
    procedure btnProfileClick(Sender: TObject);
    procedure btnBootstrapClick(Sender: TObject);
    procedure cboPlotViewChange(Sender: TObject);
    procedure btnEditFitClick(Sender: TObject);
    procedure btnSelectResidualsClick(Sender: TObject);
    procedure chkShowAllSetsChange(Sender: TObject);
    procedure mnuAboutClick(Sender: TObject);
    procedure mnuPreferencesClick(Sender: TObject);
  private
    FModel        : TModelManager;
    FParameters   : TFitParameterList;

    { v1 fits one dataset, but the engine and the project file are shaped for
      several (spec S11.4), so the list is the owner even now. }
    FDataSets     : TFitDataSetList;

    { Owns nothing; it is handed the three above. }
    FEngine       : TFittingEngine;

    { Non-nil only while a fit is running (FR-13). }
    FRunner       : TFitRunner;
    FFitRunning   : boolean;
    FLastResult   : TFitResult;

    FProjectFile  : string;
    FDirty        : boolean;
    FUpdatingGrid : boolean;   { suppresses OnEditingDone while we repopulate }

    { The same idea for the dataset list: rebuilding it fires OnChange and
      OnChangeCheck, which must not be mistaken for the user clicking. }
    FUpdatingDataSetList : boolean;

    { Which parameter each GRID ROW shows. With a filter or "ticked first" in
      play a row is no longer its parameter's index in FParameters, so every
      place that used to treat them as the same number now goes through
      paramAtRow. A model with 144 parameters is unusable without this. }
    FParamRows : TArray<integer>;

    { Set when a bound edit forced a pinned log10 back to linear (spec S14.4);
      shown on the status line once the edit has been dealt with. }
    FScaleFallback : string;

    { Residual columns (by data-column header) the user has hidden in the lower
      plot. Kept on the form, not the transient plot series, so the choice
      survives a redraw or a re-fit. }
    FHiddenResiduals : TStringList;

    { True when the live progress figure is the WEIGHTED sum of squares, i.e.
      when any dataset in the run uses a weighting mode. Set at run start. }
    FProgressIsWeighted : boolean;

    { Spec S11.2. The last set of profiles, and the thread computing them.
      FProfiles outlives the runner - the plot and the report read it long after
      the run finished - so it is detached from the runner rather than borrowed. }
    FProfiles       : TObjectList<TParameterProfile>;
    FProfileRunner  : TProfileRunner;
    FProfileRunning : boolean;

    { "id: reason" for parameters that produced no profile. Reported even when
      NOTHING could be profiled, which is the case that previously showed the
      user an empty plot and no explanation at all. }
    FProfileSkipped : TStringList;

    { Spec S11.2a. Profile settings for THIS project, saved with it so a reported
      confidence interval can be reproduced. Seeded from the defaults and updated
      by whatever the user enters at the prompt. }
    FProfileSettings : TProjectProfile;

    { Spec S11.2b. Numerical settings for THIS project - integrator tolerances,
      the log10 span and the LM derivative step. All four change results, so they
      are saved with the project rather than kept per machine. }
    FNumerics : TProjectNumerics;

    { Spec S11.1f. The temporary .omex the worker processes loaded for the run in
      flight, so it can be deleted when the run ends. Empty when no fit is using
      worker processes. }
    FWorkerProjectFile : string;

    { Spec S11.2c. The last bootstrap, and the thread computing it. Detached from
      the runner for the same reason FProfiles is: the plot and the report read
      it long after the run finished, and the runner is freed at the start of the
      next one. }
    FBootstrap        : TBootstrapResult;
    FBootstrapRunner  : TBootstrapRunner;
    FBootstrapRunning : boolean;

    { Spec S11.2c. Started when the run starts, read by bootstrapTimeLeft. The
      only source of a trustworthy "how long is left" - see btnBootstrapClick for
      why nothing available beforehand will do. }
    FBootstrapWatch   : TStopwatch;

    { Bootstrap settings for THIS project. Replicates comes from edtReplicates
      beside the button - it is the one a user changes run to run. The rest
      (seed, confidence, whether residuals are inflated) come from the
      preferences dialog's project half, because they are reproducibility
      settings changed rarely, and all four are saved in the .omex. }
    FBootstrapSettings : TBootstrapOptions;

    { Which parameter the picker last chose. Kept so its entry survives a
      rebuild and so the picker reopens on it. -1 = none yet. }
    { Spec S11.2c. The parameters the picker last chose, in list order. One entry
      is the ordinary single-parameter view; several is the small-multiples grid.
      Empty before anything has been picked. }
    FPickedParameters : TArray<integer>;


    { Spec S11.2c. Non-zero while the code is setting cboPlotView.ItemIndex
      itself, so cboPlotViewChange can tell a USER's choice from its own
      housekeeping.

      FMX fires OnChange for a programmatic assignment exactly as it does for a
      click, and one entry in this list is an ACTION - "choose parameter..." opens
      a dialog. Without this the two combined into a loop: picking a parameter
      called rebuildPlotViewList, which restored the selection it had captured on
      entry, which was still the "choose parameter..." entry, which fired OnChange,
      which reopened the dialog. The only way out was Cancel.

      A counter rather than a flag because rebuildPlotViewList calls
      selectLowerView, and both set the index. }
    FLowerViewUpdating : integer;

    FPlotViewKind  : TArray<TLowerPaneView>;
    FPlotViewParam : TArray<integer>;   { bootstrap parameter, or -1 }

    { Spec S11.2a. Settings belonging to this machine rather than to the project -
      speed and presentation only. Loaded at start-up, saved when the dialog is
      accepted. }
    FPrefs : TAppPreferences;


    FResidualMenu    : TPopupMenu;

    { Pushes FPrefs into the places that actually consume it. Separate from the
      dialog so start-up and OK take the same path. }
    procedure applyPreferences;

    { Records the simulator's tolerances into the project when it has none. }
    procedure captureIntegratorTolerances;

    { Spec S11.2. Profile handlers, marshalled onto the UI thread. }
    procedure profileProgress (const id : string; step, total : integer);
    procedure profileDone (profile : TParameterProfile; index, total : integer);
    procedure profileAllDone (cancelled : boolean);

    { Writes the profile verdicts into the Results pane. }
    procedure showProfileReport;

    { Draws every profile into the lower pane, normalised so parameters on wildly
      different scales share one axis. }
    procedure drawProfiles;

    { Spec S11.2c. }
    procedure bootstrapProgress (replicate, total, failed : integer);

    { Spec S11.2c. "About N minutes left", measured from the replicates already
      finished. Empty until there are enough of them to mean anything. }
    function  bootstrapTimeLeft (replicate, total : integer) : string;
    procedure bootstrapAllDone (cancelled : boolean);
    procedure showBootstrapReport;
    procedure drawBootstrap (onlyParameter : integer);

    { Spec S11.2c. ONE parameter's distribution in its own units, with the fitted
      value and the interval marked on it, into whichever plot it is given. }
    procedure drawBootstrapOne (plot : TSkPlotPaintBox; index : integer);

    { The interval for one parameter, in figures, for the status line. }
    function  bootstrapStatusFor (index : integer) : string;

    { Spec S11.2c. Every parameter in FPickedParameters, overlaid on one plot in
      model units - because comparing them is the reason for choosing several,
      and comparison needs a shared axis. }
    procedure drawBootstrapMany;

    { Spec S11.2c. cboPlotView's items are no longer fixed: once a bootstrap
      exists the list gains one entry per parameter, so a distribution can be
      seen in its OWN units rather than as a ratio.

      That means nothing may test cboPlotView.ItemIndex against a literal again.
      These two arrays run parallel to the combo's items and are the only
      supported way to ask what is selected. Rebuilt by rebuildPlotViewList
      whenever the set of bootstrapped parameters changes. }
    procedure rebuildPlotViewList;
    function  currentLowerView (out parameterIndex : integer) : TLowerPaneView;
    procedure selectLowerView (view : TLowerPaneView; parameterIndex : integer);

    function  activeDataSet : TFitDataSet;

    { Spec S13.6. The share of the last fit's weighted error attributable to this
      dataset, for the dataset list. False when there is no fit to report. }
    function  shareForDataSet (ds : TFitDataSet; out share : double) : boolean;

    procedure setDirty (value : boolean);
    procedure updateProjectTitle;

    { Project persistence (M7 / FR-20..FR-22). }
    function  currentOptimizerSettings : TProjectOptimizer;
    procedure applyOptimizerSettings (const opt : TProjectOptimizer);
    function  saveToPath (const fileName : string) : boolean;

    { Spec S11.1f. Writes the temporary .omex the worker PROCESSES load, and
      deletes it again when the fit is over.

      This lives in the form rather than in the engine because uFitProject uses
      uFittingEngine, so the engine cannot use uFitProject back - the caller has
      to be the one that writes the file. Failure is not an error: the engine
      simply runs the fit in one process. }
    function  writeWorkerProject : boolean;
    procedure discardWorkerProject;

    function  saveAs : boolean;
    function  saveCurrent : boolean;
    procedure openProjectFile (const fileName : string);
    procedure restoreDataTabFromActiveSet;

    { Parameter-grid bulk actions. }
    procedure setAllFit (value : boolean);
    procedure resetGuessesToModel;

    { FR-22. Returns True to proceed (saved, or discarded), False to abort the
      New / Open / close that asked. }
    function  confirmSaveIfDirty : boolean;
    procedure clearToEmptyProject;

    { Called after every attempted model load, success or failure. }
    procedure applyLoadOutcome (succeeded : boolean);
    procedure writeParametersToGrid;
    procedure readGridIntoParameters;
    procedure refreshScaleCell (row : integer);

    { Rebuilds FParamRows from the filter box and the "ticked first" box. }
    procedure buildParamRows;
    { The parameter a grid row is showing, or nil if the row is out of range. }
    function  paramAtRow (row : integer) : TFitParameter;

    { True when this parameter passes the name filter. Ticked state does NOT
      exempt a parameter - see buildParamRows. }
    function  matchesParamFilter (fp : TFitParameter; const filter : string) : boolean;

    { Refreshes lblParamCount. Cheap; call it after anything that can change a
      tick or the filter. }
    procedure updateParamCount;

    { Spec S13.4. Rebuilds the dataset list and decides whether it is on screen
      at all - it appears only once there is more than one set to choose
      between, so a user with a single data file sees the tab exactly as it has
      always looked. }
    procedure refreshDataSetList;
    function  addDataSet (const name : string) : TFitDataSet;

    { Import helpers. dataSetForFile finds the set already loaded from a path,
      so re-importing replaces rather than duplicates. }
    function  dataSetForFile (const fileName : string) : TFitDataSet;
    function  importOneFile (const fileName : string; out errMsg : string) : boolean;
    procedure updateRunEnabled;
    procedure reportError (const message : string);

    { Data tab. autoMap re-guesses column->symbol mappings from the model; a
      project restore passes False so the saved mapping is not overwritten. }
    procedure refreshMappingSymbols (autoMap : boolean = true);
    procedure applyDataLoadOutcome (target : TFitDataSet;
                                    succeeded : boolean; const errMsg : string);
    procedure writeDataToGrid;
    procedure writeMappingToGrid;
    procedure updateDataStatus;
    procedure clearDataGridColumns;

    { Pushes cboDatasetKind's selection into the dataset and onto the swept
      species controls. Shared by the combo's own handler and by New, which
      resets the combo and must not leave the two out of step. }
    procedure applyDatasetKind;

    { Reads the steady-state controls into the dataset. The edits carry no
      change handler - a sweep is far too expensive to redo on every keystroke,
      and edtMaxIter / edtTolerance are read the same way - so this is called
      from the points that are about to act on the settings.

      A value that will not parse is stored as an invalid one rather than
      quietly discarded, so validate reports it and Run is disabled, instead of
      the user watching a number they typed have no effect. }
    procedure applySteadyStateOptions;
    procedure writeSteadyStateToControls;
    function  readClipboardText (out text : string) : boolean;

    { Plot (FR-16, FR-17). refreshPlot draws whichever view the toggle selects;
      the two draw* routines are its halves.

      Spec S13 step 4: both take a LIST of datasets, so one set or several are the
      same code path rather than two. }
    procedure refreshPlot;
    function  haveFittedResiduals : boolean;
    procedure residualMenuItemClick (Sender: TObject);
    procedure drawFitOverlay (const plotted : TArray<TPlottedSet>);
    procedure drawResiduals (const plotted : TArray<TPlottedSet>);

    { Spec S13 step 4. Which datasets to draw, and how many could be drawn. }
    function  setsToPlot : TArray<TPlottedSet>;
    function  countPlottableSets : integer;
    function  markerForColumn (index : integer) : TMarkerShape;
    function  residualKey (ds : TFitDataSet; column : integer) : string;

    { FR-18b. Fills grdCorrelation from the result, or shows "not available". }
    procedure showCorrelation (fitResult : TFitResult);

    { Fitting (FR-11 .. FR-15) }
    procedure fitProgress (iteration : integer; currentValue : double);
    procedure fitComplete (fitResult : TFitResult);
    procedure setRunningState (running : boolean);
    procedure showResults (fitResult : TFitResult);
    procedure discardFitResults;
    function  selectedOptimizer : TOptimizerKind;

    property Dirty : boolean read FDirty write setDirty;
  public
    { Public declarations }
  end;

var
  frmMain: TfrmMain;

implementation

{$R *.fmx}

const
  { grdData column 0 is always the independent variable. }
  IndependentColumn = 0;

  { cboOptimizer's items are listed in TOptimizerKind order in ufMain.fmx, so
    the combo index maps straight onto the enum. One table, used by both
    selectedOptimizer and applyOptimizerSettings, so the list and the mapping
    cannot drift apart. Adding an optimizer means an item in the .fmx and an
    entry here. }
  OptimizerByIndex : array [0..3] of TOptimizerKind =
    (okLevenbergMarquardt, okNelderMead, okParticleSwarm, okDifferentialEvolution);

  { Spec S13.6. cboWeighting's items in TWeightingMode order, same one-table rule
    as the optimizer combo above. }
  WeightingByIndex : array [0..5] of TWeightingMode =
    (wmUniform, wmFromDataErrors, wmInverseValue, wmMean, wmMeanSquare, wmStdDev);


function cellToBool (const value : string) : boolean;
begin
  result := SameText (Trim (value), 'True') or (Trim (value) = '1') or (Trim (value) = '-1');
end;


{ Two model texts are "the same" ignoring line-ending style and surrounding
  whitespace. The editor stores CRLF while a file-loaded or back-converted model
  may hold LF, so a raw compare would report a change the user never made. }
function sameModelText (const a, b : string) : boolean;

  function normalise (const s : string) : string;
  begin
    result := StringReplace (s, #13#10, #10, [rfReplaceAll]);
    result := StringReplace (result, #13, #10, [rfReplaceAll]);
    result := Trim (result);
  end;

begin
  result := normalise (a) = normalise (b);
end;

// ---------------------------------------------------------------------------
// Lifetime
// ---------------------------------------------------------------------------

procedure TfrmMain.FormCreate(Sender: TObject);
var
  errMsg : string;
begin
  if not TModelManager.initialiseLibraries (errMsg) then
     begin
     ShowMessage (errMsg);
     Halt;
     end;

  FModel      := TModelManager.Create;
  FParameters := TFitParameterList.Create;

  FDataSets := TFitDataSetList.Create;
  FDataSets.Add (TFitDataSet.Create);

  FEngine := TFittingEngine.Create (FModel, FDataSets, FParameters);

  FProjectFile := '';
  FDirty       := false;
  updateProjectTitle;

  { Spec S11.1f. The saved preference wins; 0 there means "decide for me", and
    the box then shows the number that will actually be used rather than a bare 0.

    Sixteen, not the processor count. This box now sizes a pool of worker
    PROCESSES, and the measurement says the curve flattens at sixteen: 8 workers
    4.34x, 12 workers 6.54x, 16 workers 7.80x, 20 workers 7.75x. Beyond sixteen
    the extra processes cost a model load and a copy of the model in memory each
    and return nothing. Capped by the machine, so a small laptop is not asked for
    sixteen. }
  if FPrefs.MaxWorkers > 0 then
     edtCores.Text := IntToStr (FPrefs.MaxWorkers)
  else
     edtCores.Text := IntToStr (Min (DefaultWorkerProcesses,
                                     Max (1, integer (TThread.ProcessorCount))));
  chkParallel.IsChecked := FPrefs.Parallel;

  FEngine.PreviewPoints     := FPrefs.PreviewPoints;
  FEngine.PreviewDosePoints := FPrefs.PreviewDosePoints;
  uFitResult.setRSquaredFloor (FPrefs.RSquaredFloor);

  FProfileSettings := TProjectProfile.Default;
  FNumerics        := TProjectNumerics.Default;
  FBootstrapSettings := TBootstrapOptions.Default;
  edtReplicates.Text := IntToStr (FBootstrapSettings.Replicates);

  SetLength (FPickedParameters, 0);

  { Spec S11.2c. The lower-pane view list is built in code, not in the .fmx, so
    it can grow a parameter entry per bootstrap. Built once here so the parallel
    arrays are never shorter than the combo's items - currentLowerView would
    otherwise read every selection as Residuals. }
  rebuildPlotViewList;

  { Spec S11.2a. Before the controls are read for the first time, so the run
    panel opens showing the user's own defaults rather than the built-in ones. }
  FPrefs := loadPreferences;
  FProfileSkipped := TStringList.Create;
  FHiddenResiduals := TStringList.Create;
  FHiddenResiduals.Sorted := true;   { for fast IndexOf }

  grdParams.RowCount  := 0;
  grdMapping.RowCount := 0;
  grdData.RowCount    := 0;

  { Wired here rather than in the .fmx (NFR-3) because it cannot be wired
    there: TStringGrid does not publish OnMouseDown, so the designer offers no
    way to set it, though TControl declares it public and it assigns fine at
    run time. See grdParamsMouseDown for why that event and not OnCellClick. }
  grdParams.OnMouseDown := grdParamsMouseDown;

  { The results table needs a monospaced font to line its columns up, but the
    only such font guaranteed on both Windows and macOS is the rather spindly
    Courier New (the .fmx default). FMX takes one family name with no fallback,
    so the substitution has to be made per platform here: Consolas and Menlo are
    both native, heavier and cleaner, and each ships with its own OS. The size
    set in the designer is left untouched. }
  {$IFDEF MSWINDOWS}
  memResults.TextSettings.Font.Family := 'Consolas';
  {$ENDIF}
  {$IFDEF MACOS}
  memResults.TextSettings.Font.Family := 'Menlo';
  {$ENDIF}

  { Plot interaction (relies on the component's built-in behaviour, but set
    here so the intent is explicit rather than resting on a library default):

      - double-clicking either plot opens the plot editor (TSkPlotPaintBox.DblClick);
      - clicking a legend entry toggles that series on the chart. A hidden
        series stays listed, dimmed, so the same click brings it back. On the
        fit plot this lasts until the overlay is rebuilt (a guess edit or a
        re-fit restyles from scratch); the residual pane's persistent hide is
        the Residuals... popup, which survives a redraw. }
  plotFit.LegendStyle.ClickToToggle      := true;
  plotResiduals.LegendStyle.ClickToToggle := true;

  { The dataset list stays hidden while there is only one set (spec S13.4), so
    the tab opens looking exactly as it always has. }
  refreshDataSetList;

  writeSteadyStateToControls;
  applyDatasetKind;

  { Compile the model the editor is already showing, so the app opens in a
    working state: parameters listed, ready for data.

    Loading a model from a file compiles it as part of loading, so leaving the
    start-up model uncompiled made Apply/Compile look like a step that is
    sometimes required and sometimes not. It is only genuinely needed after
    editing the text.

    Not marked dirty - nothing has been changed, only made ready. }
  if Trim (memAntimony.Lines.Text) <> '' then
     begin
     FModel.loadFromAntimony (memAntimony.Lines.Text);
     applyLoadOutcome (FModel.ModelLoaded);
     end;

  showCorrelation (nil);   { sets the "not available" label until a fit runs }
  updateDataStatus;
  updateRunEnabled;
end;


procedure TfrmMain.FormDestroy(Sender: TObject);
begin
  if FRunner <> nil then
     begin
     FRunner.cancel;
     FRunner.WaitFor;
     FRunner.Free;
     end;
  FLastResult.Free;
  FEngine.Free;
  FDataSets.Free;
  FParameters.Free;
  FModel.Free;
  FProfileRunner.Free;
  FProfiles.Free;
  FBootstrapRunner.Free;
  FBootstrap.Free;
  FProfileSkipped.Free;
  FHiddenResiduals.Free;
end;


{ FR-22. A dirty project gets a save prompt before the window closes; Cancel
  keeps it open. A fit in flight is cancelled first so the worker thread is not
  torn down mid-run. }
procedure TfrmMain.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  CanClose := confirmSaveIfDirty;
  if CanClose and FFitRunning and (FRunner <> nil) then
     FRunner.cancel;
end;


{ The set the Data tab is currently showing. Everything on that tab reads and
  writes through here, which is why growing from one dataset to several was
  largely a change to this one function (spec S13 step 2).

  Note this is a UI notion only. A fit uses every ENABLED set, whichever one
  happens to be selected here - selection decides what is displayed, not what is
  fitted. }
function TfrmMain.activeDataSet : TFitDataSet;
var
  index : integer;
begin
  index := lstDataSets.ItemIndex;
  if (index >= 0) and (index < FDataSets.Count) then
     result := FDataSets[index]
  else
     result := FDataSets[0];
end;


{ A new, empty set appended to the list and selected. }
function TfrmMain.addDataSet (const name : string) : TFitDataSet;
begin
  result := TFitDataSet.Create;
  result.Name := name;
  FDataSets.Add (result);

  refreshDataSetList;
  lstDataSets.ItemIndex := FDataSets.Count - 1;
end;


{ Spec S13.6. This dataset's share of the last fit's weighted error, if there is
  a last fit and it covered this set.

  Matched by NAME rather than by position, because the stats array covers only
  the sets that took part (enabled and non-empty) while the list shows them all -
  so index i in one is not index i in the other. Two sets sharing a name would be
  ambiguous, and the first match wins; that is a display nicety, not a number
  anyone computes with. }
function TfrmMain.shareForDataSet (ds : TFitDataSet; out share : double) : boolean;
var
  i : integer;
begin
  result := false;
  share  := 0;

  if (FLastResult = nil) or not FLastResult.Succeeded then
     exit;

  for i := 0 to High (FLastResult.DataSetStats) do
      if FLastResult.DataSetStats[i].Name = ds.Name then
         begin
         share  := FLastResult.DataSetStats[i].Share;
         exit (true);
         end;
end;


procedure TfrmMain.refreshDataSetList;
var
  i        : integer;
  item     : TListBoxItem;
  ds       : TFitDataSet;
  keep     : integer;
  mapped   : integer;
  c        : integer;
  visible  : boolean;
  share    : double;
begin
  keep := lstDataSets.ItemIndex;

  FUpdatingDataSetList := true;
  lstDataSets.BeginUpdate;
  try
    lstDataSets.Clear;
    for i := 0 to FDataSets.Count - 1 do
        begin
        ds := FDataSets[i];

        mapped := 0;
        for c := 0 to ds.ColumnCount - 1 do
            if ds.Columns[c].isMapped then
               Inc (mapped);

        item := TListBoxItem.Create (lstDataSets);
        item.Parent    := lstDataSets;

        { Spec S13.6, "most useful for the least work": after a fit, each set's
          share of the total error, here in the list rather than only in the
          results text. If one dataset is 94% of the fit that should be visible
          where the sets are, not something the user has to go and deduce.

          Share is of the WEIGHTED total - the quantity actually minimised. }
        if shareForDataSet (ds, share) then
           item.Text := Format ('%s  (%d pts, %d sp)  %.0f%% of error',
                                [ds.Name, ds.PointCount, mapped, share])
        else
           item.Text := Format ('%s  (%d pts, %d sp)',
                                [ds.Name, ds.PointCount, mapped]);
        item.IsChecked := ds.Enabled;
        end;
  finally
    lstDataSets.EndUpdate;
    FUpdatingDataSetList := false;
  end;

  if FDataSets.Count = 0 then
     lstDataSets.ItemIndex := -1
  else if (keep >= 0) and (keep < FDataSets.Count) then
     lstDataSets.ItemIndex := keep
  else
     lstDataSets.ItemIndex := 0;

  { Spec S13.4. The list is not shown until there is a choice to make. One
    dataset means the tab looks exactly as it did before any of this existed. }
  visible := FDataSets.Count > 1;
  pnlDataSets.Visible := visible;
  splDataSets.Visible := visible;
end;


procedure TfrmMain.btnAddDataSetClick(Sender: TObject);
begin
  addDataSet (Format ('data set %d', [FDataSets.Count + 1]));
  restoreDataTabFromActiveSet;
  Dirty := true;
end;


procedure TfrmMain.btnRemoveDataSetClick(Sender: TObject);
var
  index : integer;
begin
  index := lstDataSets.ItemIndex;
  if (index < 0) or (index >= FDataSets.Count) then
     exit;

  { There is always at least one set, so the last one is emptied rather than
    removed - the same state the Clear button leaves behind. }
  if FDataSets.Count = 1 then
     begin
     FDataSets[0].clear;
     FDataSets[0].Name := '';
     end
  else
     FDataSets.Delete (index);

  refreshDataSetList;
  restoreDataTabFromActiveSet;
  discardFitResults;
  Dirty := true;
  refreshPlot;
  updateRunEnabled;
end;


procedure TfrmMain.btnRenameDataSetClick(Sender: TObject);
var
  name : string;
begin
  if FDataSets.Count = 0 then
     exit;

  name := activeDataSet.Name;
  if not InputQuery ('Rename data set', 'Name', name) then
     exit;

  activeDataSet.Name := Trim (name);
  refreshDataSetList;
  Dirty := true;
end;


procedure TfrmMain.lstDataSetsChange(Sender: TObject);
begin
  if FUpdatingDataSetList then
     exit;
  restoreDataTabFromActiveSet;
  refreshPlot;
end;


{ The tick box is the set's Enabled flag: switch one off, fit the rest, and see
  how well the result predicts the one left out. }
procedure TfrmMain.lstDataSetsChangeCheck(Sender: TObject);
var
  item : TListBoxItem;
begin
  if FUpdatingDataSetList then
     exit;
  if not (Sender is TListBoxItem) then
     exit;

  item := Sender as TListBoxItem;
  if (item.Index < 0) or (item.Index >= FDataSets.Count) then
     exit;

  FDataSets[item.Index].Enabled := item.IsChecked;

  { Which data the fit covers has changed, so the last result no longer
    describes the problem on screen. }
  discardFitResults;
  Dirty := true;
  refreshPlot;
  updateRunEnabled;
end;


procedure TfrmMain.edtSetWeightExit(Sender: TObject);
var
  value : double;
begin
  if FDataSets.Count = 0 then
     exit;

  if TryStrToFloat (Trim (edtSetWeight.Text), value) and (value > 0) then
     begin
     if value <> activeDataSet.Weight then
        begin
        activeDataSet.Weight := value;
        discardFitResults;
        Dirty := true;
        end;
     end
  else
     { A weight of zero or below would delete the set from the fit rather than
       down-weight it, which is what the tick box is for. }
     edtSetWeight.Text := FloatToStr (activeDataSet.Weight);
end;

// ---------------------------------------------------------------------------
// Project title / dirty tracking (FR-22; completed in M7)
// ---------------------------------------------------------------------------

procedure TfrmMain.setDirty (value : boolean);
begin
  if FDirty = value then
     exit;
  FDirty := value;
  updateProjectTitle;
end;


procedure TfrmMain.updateProjectTitle;
var
  name : string;
begin
  if FProjectFile = '' then
     name := '(untitled project)'
  else
     { Qualified: FMX.Types also declares a TPath (the drawing primitive). }
    name := System.IOUtils.TPath.GetFileName (FProjectFile);

  if FDirty then
     name := name + ' *';

  lblProjectTitle.Text := name;
  Caption := 'Model Fitting - ' + name;
end;

// ---------------------------------------------------------------------------
// Model tab
// ---------------------------------------------------------------------------

procedure TfrmMain.btnLoadModelClick(Sender: TObject);
begin
  if not dlgOpenModel.Execute then
     exit;

  memModelErrors.Lines.Clear;
  if FModel.loadFromFile (dlgOpenModel.FileName) then
     memAntimony.Lines.Text := FModel.AntimonyText;

  applyLoadOutcome (FModel.ModelLoaded);
  if FModel.ModelLoaded then
     Dirty := true;
end;


procedure TfrmMain.btnApplyModelClick(Sender: TObject);
begin
  memModelErrors.Lines.Clear;
  FModel.loadFromAntimony (memAntimony.Lines.Text);
  applyLoadOutcome (FModel.ModelLoaded);
  if FModel.ModelLoaded then
     Dirty := true;
end;


{ Converts the editor's current Antimony to SBML and writes it out, so a model
  authored or edited here can be handed to another SBML tool. The editor text is
  used (not the last-compiled SBML) so what is exported is what the user sees,
  even before an Apply. A conversion error is reported the same way a compile
  error is - in the model-errors pane - rather than silently producing nothing. }
procedure TfrmMain.btnExportSBMLClick(Sender: TObject);
var
  sbml     : string;
  errMsg   : string;
  fileName : string;
begin
  memModelErrors.Lines.Clear;
  if not FModel.antimonyToSBML (memAntimony.Lines.Text, sbml, errMsg) then
     begin
     reportError (errMsg);
     ShowMessage ('Could not convert the model to SBML: ' + errMsg);
     exit;
     end;

  if not dlgSaveModel.Execute then
     exit;

  fileName := dlgSaveModel.FileName;
  if System.IOUtils.TPath.GetExtension (fileName) = '' then
     fileName := fileName + '.xml';

  try
    System.IOUtils.TFile.WriteAllText (fileName, sbml, TEncoding.UTF8);
  except
    on E: Exception do
       ShowMessage ('Could not write the SBML file: ' + E.Message);
  end;
end;


procedure TfrmMain.applyLoadOutcome (succeeded : boolean);
begin
  if not succeeded then
     begin
     reportError (FModel.LastError);
     lblModelStatus.Text := 'Model failed to load.';
     FParameters.Clear;
     writeParametersToGrid;
     refreshMappingSymbols;
     refreshPlot;
     updateRunEnabled;
     exit;
     end;

  memModelErrors.Lines.Clear;
  lblModelStatus.Text := Format ('Model loaded - %d global parameter(s).',
                                 [FModel.ParameterCount]);

  FParameters.syncFromModel (FModel);
  writeParametersToGrid;

  { The symbol choices only exist once a model does, so a dataset imported
    before the model gets its chance to auto-map here. }
  refreshMappingSymbols;
  refreshPlot;
  updateRunEnabled;
end;


procedure TfrmMain.reportError (const message : string);
begin
  memModelErrors.Lines.Text := message;
end;

// ---------------------------------------------------------------------------
// Parameter grid
// ---------------------------------------------------------------------------

{ Which parameters the grid shows, and in what order.

  A real model can carry well over a hundred global parameters - BioPreDyn's B2
  has 144 - and hunting eight of them down a flat list, three times over, is not
  a reasonable thing to ask of anyone. The filter box narrows the list to
  matching names; "Ticked first" floats the ones being fitted to the top so the
  working set can be read in one glance instead of scrolled for.

  A ticked parameter is ALWAYS shown, whatever the filter says. Hiding one that
  is part of the fit would let a user narrow the list, forget what is ticked
  out of sight, and run something other than what they think they are running. }
procedure TfrmMain.buildParamRows;
var
  i      : integer;
  filter : string;
  keep   : boolean;

  procedure add (index : integer);
  begin
    SetLength (FParamRows, Length (FParamRows) + 1);
    FParamRows[High (FParamRows)] := index;
  end;

begin
  SetLength (FParamRows, 0);
  filter := Trim (edtParamFilter.Text);

  { Two passes when floating the ticked ones, one otherwise. Both keep the
    model's own parameter order within each group, so the list never shuffles
    unpredictably as things are ticked.

    The filter applies to EVERY row, ticked or not. It used to exempt ticked
    parameters - the idea being that something you had selected should never be
    hidden from you - but the effect was that the search box stopped working
    entirely once everything was ticked, because every row then matched on being
    ticked rather than on the text. With 116 parameters selected that makes the
    filter useless at exactly the moment it is most needed.

    The concern behind the exemption was real, though: a hidden tick is a tick
    you can forget about. That is now answered properly by the count under the
    grid, which always reports the total across the whole list rather than what
    happens to be on screen. }
  if chkTickedFirst.IsChecked then
     for i := 0 to FParameters.Count - 1 do
         if FParameters[i].Fit and matchesParamFilter (FParameters[i], filter) then
            add (i);

  for i := 0 to FParameters.Count - 1 do
      begin
      if chkTickedFirst.IsChecked and FParameters[i].Fit then
         continue;   { already placed at the top, or filtered out with the rest }

      keep := matchesParamFilter (FParameters[i], filter);
      if keep then
         add (i);
      end;
end;


function TfrmMain.matchesParamFilter (fp : TFitParameter;
                                      const filter : string) : boolean;
begin
  result := (filter = '') or
            (Pos (LowerCase (filter), LowerCase (fp.Id)) > 0);
end;


function TfrmMain.paramAtRow (row : integer) : TFitParameter;
begin
  if (row < 0) or (row > High (FParamRows)) then
     exit (nil);
  result := FParameters[FParamRows[row]];
end;


procedure TfrmMain.edtParamFilterChangeTracking(Sender: TObject);
begin
  if FUpdatingGrid then
     exit;
  { The user's edits must not be lost when the rows they sit on move. }
  readGridIntoParameters;
  writeParametersToGrid;
end;


procedure TfrmMain.chkTickedFirstChange(Sender: TObject);
begin
  if FUpdatingGrid then
     exit;
  readGridIntoParameters;
  writeParametersToGrid;
end;


procedure TfrmMain.writeParametersToGrid;
var
  i  : integer;
  fp : TFitParameter;
begin
  buildParamRows;

  FUpdatingGrid := true;
  try
    grdParams.BeginUpdate;
    try
      grdParams.RowCount := Length (FParamRows);
      for i := 0 to High (FParamRows) do
          begin
          fp := FParameters[FParamRows[i]];
          grdParams.Cells[colFit.Index, i]      := BoolToStr (fp.Fit, True);
          grdParams.Cells[colParamId.Index, i]  := fp.Id;
          grdParams.Cells[colInitial.Index, i]  := FloatToStr (fp.InitialGuess);
          grdParams.Cells[colLower.Index, i]    := boundToStr (fp.LowerBound);
          grdParams.Cells[colUpper.Index, i]    := boundToStr (fp.UpperBound);

          { Spec S14.4. The space this parameter is estimated in. Chosen
            automatically from the bounds and shown here so the choice is
            visible and can be overruled - not so it has to be made. Everything
            else in the row stays in model units; the user never types a
            logarithm. }
          grdParams.Cells[colScale.Index, i]    := scaleToStr (fp.effectiveScale);
          if fp.HasResult then
             begin
             grdParams.Cells[colFitted.Index, i]   := FloatToStr (fp.FittedValue);
             grdParams.Cells[colStdError.Index, i] := FloatToStr (fp.StdError);
             end
          else
             begin
             grdParams.Cells[colFitted.Index, i]   := '';
             grdParams.Cells[colStdError.Index, i] := '';
             end;
          end;
    finally
      grdParams.EndUpdate;
    end;
  finally
    FUpdatingGrid := false;
  end;

  updateParamCount;
end;


{ Counts across the WHOLE parameter list, not the visible rows - the point of it
  is to tell the user about ticks the filter is hiding. }
procedure TfrmMain.updateParamCount;
var
  selected : integer;
  total    : integer;
  shown    : integer;
begin
  total    := FParameters.Count;
  selected := FParameters.countSelected;
  shown    := Length (FParamRows);

  if total = 0 then
     begin
     lblParamCount.Text := 'No parameters - load a model on the Model tab.';
     exit;
     end;

  lblParamCount.Text := Format ('%d of %d parameters ticked to fit', [selected, total]);

  { Only mentioned when the filter is actually hiding something, so the line
    stays short in the ordinary case. }
  if shown < total then
     lblParamCount.Text := lblParamCount.Text +
       Format ('   -   showing %d (filter hides %d)', [shown, total - shown]);
end;


{ Pulls the user's edits back out of the grid. Called on every edit, and again
  before a run so that a cell left mid-edit cannot be missed. }
procedure TfrmMain.readGridIntoParameters;
var
  i     : integer;
  fp    : TFitParameter;
  value : double;
begin
  for i := 0 to High (FParamRows) do
      begin
      if i >= grdParams.RowCount then
         break;
      fp := FParameters[FParamRows[i]];

      fp.Fit := cellToBool (grdParams.Cells[colFit.Index, i]);

      if TryStrToFloat (Trim (grdParams.Cells[colInitial.Index, i]), value) then
         fp.InitialGuess := value;

      fp.LowerBound := strToBound (grdParams.Cells[colLower.Index, i], NoLowerBound);
      fp.UpperBound := strToBound (grdParams.Cells[colUpper.Index, i], NoUpperBound);

      { Spec S14.4. Assigning the bounds above re-runs the automatic scale rule,
        but only for a parameter the user has not pinned. A pinned log10 can
        therefore survive a bound edit that just made a logarithm impossible, so
        it is caught here and reverted with a word of explanation.

        ScaleOverridden is cleared as well as the scale: their choice no longer
        means anything against these bounds, and handing the parameter back to
        the automatic rule means that fixing the bounds later restores a sensible
        scale by itself. Leaving it pinned would strand the parameter on linear
        with nothing on screen to say why.

        The scale column itself is NOT read back here. readGridIntoParameters
        runs on every edit, and by this point fp.Scale may already have been
        changed by the bound assignment above while the cell still shows the old
        text - reading it would take that stale text for a user's choice. The
        column is handled in grdParamsEditingDone instead, keyed on which column
        was actually edited. }
      if (fp.Scale = psLog10) and not fp.canUseLog10 then
         begin
         FScaleFallback     := scaleFallbackMessage (fp);
         fp.Scale           := psLinear;
         fp.ScaleOverridden := false;
         end;
      end;

  { Ticking a box comes through here and does NOT rewrite the grid - a full
    repaint mid-edit would disturb the cell being worked in - so the count has to
    be refreshed here as well as in writeParametersToGrid. }
  updateParamCount;
end;


{ Repaints one row's scale cell. Used after a bound edit, which can change the
  scale underneath the user without their having touched that column. Narrower
  than writeParametersToGrid on purpose - a full repaint mid-edit would disturb
  the cell they are working in. }
procedure TfrmMain.refreshScaleCell (row : integer);
begin
  if (row < 0) or (row >= grdParams.RowCount) or (paramAtRow (row) = nil) then
     exit;

  FUpdatingGrid := true;
  try
    grdParams.Cells[colScale.Index, row] :=
      scaleToStr (paramAtRow (row).effectiveScale);
  finally
    FUpdatingGrid := false;
  end;
end;


{ One click to tick any row.

  A TCheckColumn's checkbox is an *editor*: FMX only creates it once the cell is
  the selected one, so the first click on a row merely selects it and the second
  is the one that reaches the checkbox. Row 0 is selected at start-up, which is
  why that row alone appeared to work.

  The fix has two halves and needs both:

    - colFit is ReadOnly, so no editor is ever shown for it
      (FMX.Grid.Style: Editing := ... and not Columns[Model.Col].ReadOnly).
      Without this, a click on an already-selected cell would toggle twice -
      once natively, once here - and appear to do nothing. The cell still draws
      its tick normally, through TCheckColumn.DefaultDrawCell.

    - the click is handled in OnMouseDown rather than OnCellClick, because
      OnCellClick is raised from TStyledGrid.ClickTimerProc only when an editor
      is showing - which ReadOnly has just guaranteed never happens. OnMouseDown
      is a plain TControl event and fires regardless. }
procedure TfrmMain.grdParamsMouseDown(Sender: TObject; Button: TMouseButton;
                                      Shift: TShiftState; X, Y: Single);
var
  col, row : integer;
begin
  if FUpdatingGrid then
     exit;
  if Button <> TMouseButton.mbLeft then
     exit;

  { X and Y arrive in the grid's own coordinates, which is what CellByPoint
    expects, and it accounts for scrolling. }
  if not grdParams.CellByPoint (X, Y, col, row) then
     exit;
  if col <> colFit.Index then
     exit;
  if paramAtRow (row) = nil then
     exit;

  { Straight to the model - the cell is only ever a rendering of it. }
  paramAtRow (row).Fit := not paramAtRow (row).Fit;

  { Changing which parameters are fitted invalidates the last fit, exactly as
    editing a guess or a bound does. writeParametersToGrid then repaints both
    the tick and the now-empty result columns. }
  discardFitResults;
  writeParametersToGrid;
  Dirty := true;
  refreshPlot;
  updateRunEnabled;
end;


procedure TfrmMain.grdParamsEditingDone(Sender: TObject; const ACol, ARow: Integer);
begin
  if FUpdatingGrid then
     exit;

  { Spec S14.4. Picking from the Scale column is the user overruling the
    automatic rule, so it is recorded as their choice and the rule leaves it
    alone from here on - across bound edits, a model recompile and a save/load.
    Done before readGridIntoParameters so the fallback check in there sees the
    scale they just chose: asking for log10 on bounds that cannot support it is
    refused immediately, with the reason on the status line. }
  if (ACol = colScale.Index) and (paramAtRow (ARow) <> nil) then
     begin
     paramAtRow (ARow).Scale           := strToScale (grdParams.Cells[ACol, ARow]);
     paramAtRow (ARow).ScaleOverridden := true;
     end;

  FScaleFallback := '';
  readGridIntoParameters;

  { Typing in the Initial-guess column makes that guess the user's own, so a
    later model recompile keeps it instead of overwriting it (syncFromModel). }
  if (ACol = colInitial.Index) and (paramAtRow (ARow) <> nil) then
     paramAtRow (ARow).GuessOverridden := true;

  { A bound edit can change the scale without the Scale column being touched, so
    that cell has to be repainted or it will disagree with what the fit will do. }
  if (ACol = colLower.Index) or (ACol = colUpper.Index) or (ACol = colScale.Index) then
     refreshScaleCell (ARow);

  discardFitResults;
  Dirty := true;
  refreshPlot;
  updateRunEnabled;

  { After updateRunEnabled, which writes its own text to the same label. }
  if FScaleFallback <> '' then
     lblProgress.Text := FScaleFallback;
end;


procedure TfrmMain.setAllFit (value : boolean);
var
  i : integer;
begin
  if FParameters.Count = 0 then
     begin
     ShowMessage ('Load a model first - there are no parameters to select.');
     exit;
     end;

  { Applies to the rows on screen, not to all 144 behind a filter. "Select all"
    while a filter is showing six parameters means those six - selecting the
    hidden ones too would be a surprise the user could not see. With no filter
    the visible rows are every row, so this is the old behaviour. }
  for i := 0 to High (FParamRows) do
      FParameters[FParamRows[i]].Fit := value;

  discardFitResults;
  writeParametersToGrid;
  Dirty := true;
  refreshPlot;
  updateRunEnabled;
end;


procedure TfrmMain.btnSelectAllClick(Sender: TObject);
begin
  setAllFit (true);
end;


procedure TfrmMain.btnUnselectAllClick(Sender: TObject);
begin
  setAllFit (false);
end;


procedure TfrmMain.resetGuessesToModel;
var
  i : integer;
begin
  { Back to the values the model was compiled with, and clear the user-edited
    marks so a later model edit flows through to the guesses again. }
  for i := 0 to FParameters.Count - 1 do
      begin
      FParameters[i].InitialGuess    := FParameters[i].OriginalValue;
      FParameters[i].GuessOverridden := false;
      end;

  discardFitResults;
  FEngine.restoreOriginalValues;
  writeParametersToGrid;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


{ Bounds on every ticked parameter, as a multiplicative factor either side of
  that parameter's initial guess.

  Why multiplicative and not additive: a kinetic constant is known to within a
  factor, not to within a fixed amount, and the parameters in a real model span
  orders of magnitude - BioPreDyn's B2 covers about 13.7 of them. A factor of 10
  gives guess/10 .. guess*10, a 100-fold range, which is exactly how B2's own
  COPASI file bounds 108 of its 116 estimated parameters.

  It also sets up the log10 scaling for free: writing a bound re-runs
  TFitParameter's automatic scale rule, which chooses log10 once the range spans
  100-fold or more. So one press bounds the problem AND puts it in the space the
  global optimizers want to search. }
procedure TfrmMain.btnSetBoundsClick(Sender: TObject);
var
  text    : string;
  factor  : double;
  i       : integer;
  changed : integer;
  skipped : integer;
  p       : TFitParameter;
begin
  readGridIntoParameters;   { a cell still being edited counts }

  if FParameters.countSelected = 0 then
     begin
     ShowMessage ('Tick the parameters you want to bound first. ' +
                  'This sets bounds on the ticked ones only.');
     exit;
     end;

  text := '10';
  if not InputQuery ('Set bounds on ' + IntToStr (FParameters.countSelected) +
                     ' ticked parameter(s)',
                     'Factor either side of the initial guess', text) then
     exit;

  if not TryStrToFloat (Trim (text), factor) or (factor <= 1) then
     begin
     ShowMessage ('The factor must be a number greater than 1. ' +
                  '10 gives bounds of guess/10 to guess*10.');
     exit;
     end;

  changed := 0;
  skipped := 0;
  for i := 0 to FParameters.Count - 1 do
      begin
      p := FParameters[i];
      if not p.Fit then
         continue;

      { A guess of zero or below has no multiplicative range around it, and
        forcing one would either collapse the bounds onto zero or straddle it -
        neither of which log10 can represent. Left alone and counted, so the
        user is told rather than left to find it in the grid. }
      if (p.InitialGuess <= 0) or IsNan (p.InitialGuess) then
         begin
         Inc (skipped);
         continue;
         end;

      p.LowerBound := p.InitialGuess / factor;
      p.UpperBound := p.InitialGuess * factor;
      Inc (changed);
      end;

  writeParametersToGrid;
  Dirty := true;

  if skipped > 0 then
     ShowMessage (Format ('Bounded %d parameter(s) at guess/%g .. guess*%g.' +
                          sLineBreak + sLineBreak +
                          '%d were left alone because their initial guess is zero ' +
                          'or negative, which has no multiplicative range around ' +
                          'it. Set those by hand.',
                          [changed, factor, factor, skipped]))
  else
     lblProgress.Text := Format ('Bounded %d parameter(s) at guess/%g .. guess*%g.',
                                 [changed, factor, factor]);
end;


procedure TfrmMain.btnResetGuessesClick(Sender: TObject);
begin
  if FParameters.Count = 0 then
     begin
     ShowMessage ('Load a model first - there are no guesses to reset.');
     exit;
     end;
  resetGuessesToModel;
end;


{ Reports the first thing still standing between the user and a fit. }
procedure TfrmMain.updateRunEnabled;
var
  dataErr : string;
begin
  { The presimulation edits have no change handler, so their current contents
    are picked up here - readyToFit is about to validate them. }
  if activeDataSet.Kind = dsSteadyState then
     applySteadyStateOptions;

  { Run stays enabled whenever a fit is not already running: a click on a not-
    ready state reports exactly what is missing (btnRunClick -> readyToFit),
    which is friendlier than a greyed-out button with no explanation. The status
    line below still previews readiness at a glance. }
  btnRun.Enabled    := not FFitRunning;
  btnCancel.Enabled := FFitRunning;

  if FFitRunning then
     exit;

  if not FModel.ModelLoaded then
     lblProgress.Text := 'Load a model on the Model tab to begin.'
  else if activeDataSet.isEmpty then
     lblProgress.Text := 'Model ready. Import experimental data on the Data tab.'
  else if not activeDataSet.validate (dataErr) then
     lblProgress.Text := 'Data: ' + dataErr
  else if FParameters.countSelected = 0 then
     lblProgress.Text := 'Tick at least one parameter below to fit.'
  else
     lblProgress.Text := Format ('Ready: %d parameter(s) against %d observation(s).',
                                 [FParameters.countSelected,
                                  activeDataSet.residualCount]);
end;

// ---------------------------------------------------------------------------
// Data tab (FR-4 .. FR-8)
// ---------------------------------------------------------------------------

{ Spec S13. Importing a file ADDS a dataset rather than replacing the current
  one, because separate files generally hold different measurements - B2's five
  CSVs share no column at all - and replacing would silently discard the last
  import. The exception is the first import into an empty set, which fills it:
  otherwise every project would open with a blank set 1 no one asked for. }
{ The dataset already holding this file, or nil. Re-importing a file the project
  already has REPLACES that set rather than making a second copy of it: the
  reason to import the same path twice is that the file changed on disk, and
  quietly ending up with two datasets of the same name - both in the fit,
  double-counting every point - is not what anyone means by it. }
function TfrmMain.dataSetForFile (const fileName : string) : TFitDataSet;
var
  i : integer;
begin
  for i := 0 to FDataSets.Count - 1 do
      if (FDataSets[i].SourceFile <> '')
         and SameText (FDataSets[i].SourceFile, fileName) then
         exit (FDataSets[i]);
  result := nil;
end;


{ Imports one file into the set that should hold it: the one already loaded from
  that path, else the current set if it is still empty, else a new one. }
function TfrmMain.importOneFile (const fileName : string; out errMsg : string) : boolean;
var
  target : TFitDataSet;
begin
  target := dataSetForFile (fileName);

  if target = nil then
     begin
     if activeDataSet.isEmpty then
        target := activeDataSet
     else
        target := addDataSet (System.IOUtils.TPath.GetFileNameWithoutExtension (fileName));
     end
  else
     { Bring the set being replaced into view, so the grids below show what
       just changed rather than some other set. }
     lstDataSets.ItemIndex := FDataSets.IndexOf (target);

  if target.Name = '' then
     target.Name := System.IOUtils.TPath.GetFileNameWithoutExtension (fileName);

  result := target.loadFromCSVFile (fileName, errMsg);
  applyDataLoadOutcome (target, result, errMsg);
end;


procedure TfrmMain.btnImportCSVClick(Sender: TObject);
var
  errMsg  : string;
  i       : integer;
  failed  : integer;
begin
  if not dlgOpenCSV.Execute then
     exit;

  { Multi-select is on, so B2's five files arrive in one go rather than five
    trips through the dialog. Files is empty for some single-selection paths,
    hence the fallback to FileName. }
  failed := 0;
  if dlgOpenCSV.Files.Count > 0 then
     begin
     for i := 0 to dlgOpenCSV.Files.Count - 1 do
         if not importOneFile (dlgOpenCSV.Files[i], errMsg) then
            Inc (failed);
     end
  else
     if not importOneFile (dlgOpenCSV.FileName, errMsg) then
        Inc (failed);

  if failed > 0 then
     lblDataStatus.Text := Format ('%d file(s) could not be imported.', [failed]);
end;


procedure TfrmMain.btnPasteDataClick(Sender: TObject);
var
  text        : string;
  errMsg      : string;
  pasteTarget : TFitDataSet;
begin
  if not readClipboardText (text) then
     begin
     ShowMessage ('There is no text on the clipboard to paste.');
     exit;
     end;

  pasteTarget := activeDataSet;
  applyDataLoadOutcome (pasteTarget,
                        pasteTarget.loadFromText (text, 'pasted data', errMsg), errMsg);
end;


procedure TfrmMain.btnClearDataClick(Sender: TObject);
begin
  { Clears the SELECTED set only - New is what empties the whole project. }
  activeDataSet.clear;
  clearDataGridColumns;
  grdData.RowCount    := 0;
  grdMapping.RowCount := 0;

  { Its row in the list quotes point and species counts, both now zero. }
  refreshDataSetList;
  updateDataStatus;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


procedure TfrmMain.applyDataLoadOutcome (target : TFitDataSet;
                                         succeeded : boolean; const errMsg : string);
var
  symbols : TStringList;
begin
  if not succeeded then
     begin
     ShowMessage (errMsg);
     updateDataStatus;
     updateRunEnabled;
     exit;
     end;

  { Pre-selecting the obvious mappings is the difference between a usable
    import and a tedious one, so it happens on every load.

    The set that was just loaded is mapped BY NAME rather than by leaving it to
    refreshMappingSymbols, which maps whatever the dataset list has selected.
    With several sets those two are not reliably the same thing, and a set that
    missed its auto-map arrives at the fit with nothing mapped and stops it. }
  if (target <> nil) and not target.isEmpty then
     begin
     symbols := FModel.getTimeCourseSymbols;
     try
       target.autoMapColumns (symbols);
     finally
       symbols.Free;
     end;
     end;

  refreshMappingSymbols (false);
  writeDataToGrid;

  { The row's point and species counts have just changed, and the list may need
    to appear for the first time. }
  refreshDataSetList;
  updateDataStatus;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


{ Repopulates the model-symbol dropdown, optionally re-applies auto-mapping, and
  redraws the mapping grid. Safe to call with no model or no data. A project
  restore passes autoMap = False so the mapping saved with the project is not
  overwritten by a fresh guess. }
procedure TfrmMain.refreshMappingSymbols (autoMap : boolean = true);
var
  symbols : TStringList;
  i       : integer;
begin
  symbols := FModel.getTimeCourseSymbols;
  try
    colMapSymbol.Items.BeginUpdate;
    try
      colMapSymbol.Items.Clear;
      { A blank first entry is how the user says "ignore this column". }
      colMapSymbol.Items.Add ('');
      for i := 0 to symbols.Count - 1 do
          if not SameText (Trim (symbols[i]), 'time') then
             colMapSymbol.Items.Add (symbols[i]);
    finally
      colMapSymbol.Items.EndUpdate;
    end;

    if autoMap and not activeDataSet.isEmpty then
       activeDataSet.autoMapColumns (symbols);
  finally
    symbols.Free;
  end;

  { The swept-species list is boundary species only in v1 (spec Q3). }
  symbols := FModel.getBoundarySpeciesSymbols;
  try
    cboSweptSymbol.Items.BeginUpdate;
    try
      cboSweptSymbol.Items.Clear;
      cboSweptSymbol.Items.AddStrings (symbols);
    finally
      cboSweptSymbol.Items.EndUpdate;
    end;
  finally
    symbols.Free;
  end;

  { Re-select whatever the dataset still names, if the model still offers it.
    A name the new model has dropped leaves ItemIndex at -1 but the dataset's
    symbol intact, so the engine can say which symbol went missing rather than
    silently substituting another. }
  cboSweptSymbol.ItemIndex := cboSweptSymbol.Items.IndexOf (activeDataSet.SweptSymbol);

  { The boundary-species list only exists once a model does, so this is the
    first chance a dose-response set has to pick up a sole obvious sweep. }
  applyDatasetKind;

  writeMappingToGrid;
end;


procedure TfrmMain.writeMappingToGrid;
var
  i  : integer;
  ds : TFitDataSet;
begin
  ds := activeDataSet;
  FUpdatingGrid := true;
  try
    grdMapping.BeginUpdate;
    try
      grdMapping.RowCount := ds.ColumnCount;
      for i := 0 to ds.ColumnCount - 1 do
          begin
          grdMapping.Cells[colMapHeader.Index, i] := ds.Columns[i].Header;
          grdMapping.Cells[colMapSymbol.Index, i] := ds.Columns[i].Symbol;
          end;
    finally
      grdMapping.EndUpdate;
    end;
  finally
    FUpdatingGrid := false;
  end;
end;


procedure TfrmMain.grdMappingEditingDone(Sender: TObject; const ACol, ARow: Integer);
var
  ds : TFitDataSet;
begin
  if FUpdatingGrid then
     exit;

  ds := activeDataSet;
  if (ARow < 0) or (ARow >= ds.ColumnCount) then
     exit;

  ds.Columns[ARow].Symbol := Trim (grdMapping.Cells[colMapSymbol.Index, ARow]);

  { Mapping or unmapping a column changes the species count this set's row in
    the dataset list reports. }
  refreshDataSetList;
  updateDataStatus;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


{ grdData has one column per imported series, so its columns are created at run
  time - the count is only known then.

  Columns are grown and reused, never freed: destroying a TColumn of a grid that
  has been shown crashes inside FMX's column destructor (see
  showCorrelation for the full note). "Clearing" therefore means zero rows and
  every column hidden, not a freed column list. }
procedure TfrmMain.clearDataGridColumns;
var
  i : integer;
begin
  grdData.BeginUpdate;
  try
    grdData.RowCount := 0;
    for i := 0 to grdData.ColumnCount - 1 do
        grdData.Columns[i].Visible := false;
  finally
    grdData.EndUpdate;
  end;
end;


procedure TfrmMain.writeDataToGrid;
var
  ds    : TFitDataSet;
  c, r  : integer;
  need  : integer;
  col   : TColumn;

  function cellText (value : double) : string;
  begin
    if IsNan (value) then
       result := ''
    else
       result := FloatToStr (value);
  end;

begin
  ds   := activeDataSet;
  need := 1 + ds.ColumnCount;   { independent column plus one per series }

  FUpdatingGrid := true;
  try
    grdData.BeginUpdate;
    try
      grdData.RowCount := 0;

      while grdData.ColumnCount < need do
            begin
            col := TStringColumn.Create (grdData);
            col.Parent := grdData;
            end;

      for c := 0 to grdData.ColumnCount - 1 do
          begin
          col := grdData.Columns[c];
          col.Visible := c < need;
          if c = 0 then
             begin col.Header := ds.IndependentHeader; col.Width := 100; end
          else if c < need then
             begin col.Header := ds.Columns[c - 1].Header; col.Width := 100; end;
          end;

      grdData.RowCount := ds.PointCount;
      for r := 0 to ds.PointCount - 1 do
          begin
          grdData.Cells[IndependentColumn, r] := cellText (ds.Independent[r]);
          for c := 0 to ds.ColumnCount - 1 do
              grdData.Cells[c + 1, r] := cellText (ds.Columns[c].Values[r]);
          end;
    finally
      grdData.EndUpdate;
    end;
  finally
    FUpdatingGrid := false;
  end;
end;


procedure TfrmMain.grdDataEditingDone(Sender: TObject; const ACol, ARow: Integer);
var
  ds    : TFitDataSet;
  text  : string;
  value : double;
begin
  if FUpdatingGrid then
     exit;

  ds := activeDataSet;
  if (ARow < 0) or (ARow >= ds.PointCount) then
     exit;

  text := Trim (grdData.Cells[ACol, ARow]);
  { An emptied cell means "this point was not measured", which is different
    from a zero and must stay distinguishable. }
  if text = '' then
     value := NaN
  else if not TryStrToFloat (text, value) then
     begin
     ShowMessage ('"' + text + '" is not a number.');
     writeDataToGrid;
     exit;
     end;

  if ACol = IndependentColumn then
     ds.setIndependentValue (ARow, value)
  else if (ACol - 1) < ds.ColumnCount then
     ds.setObservation (ACol - 1, ARow, value);

  updateDataStatus;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


procedure TfrmMain.applyDatasetKind;
var
  isDoseResponse : boolean;
  integrating    : boolean;
begin
  isDoseResponse := cboDatasetKind.ItemIndex = 1;

  if isDoseResponse then
     activeDataSet.Kind := dsSteadyState
  else
     activeDataSet.Kind := dsTimeCourse;

  { The swept species is meaningless for a time course. }
  lblSweptSymbol.Enabled := isDoseResponse;
  cboSweptSymbol.Enabled := isDoseResponse;

  { These only mean anything when a steady state is being solved for. }
  integrating := cboSteadyMethod.ItemIndex <> 1;

  lblSteadyHeading.Enabled := isDoseResponse;
  cboSteadyMethod.Enabled  := isDoseResponse;

  { The step size drives both methods - it is the chunk for integration and the
    presimulation for the solver - but the tolerance and the presimulate switch
    each belong to just one of them. }
  lblStepEnd.Enabled    := isDoseResponse;
  edtStepEnd.Enabled    := isDoseResponse;
  lblStepPoints.Enabled := isDoseResponse;
  edtStepPoints.Enabled := isDoseResponse;

  lblSteadyTol.Enabled  := isDoseResponse and integrating;
  edtSteadyTol.Enabled  := isDoseResponse and integrating;
  chkPresimulate.Enabled := isDoseResponse and not integrating;

  if not isDoseResponse then
     begin
     activeDataSet.SweptSymbol := '';
     cboSweptSymbol.ItemIndex  := -1;
     exit;
     end;

  { Most models have exactly one boundary species, and making the user pick it
    from a list of one is the kind of friction the ease-of-use goal (spec S1)
    is meant to remove. With a choice to make, leave it to the user. }
  if (activeDataSet.SweptSymbol = '') and (cboSweptSymbol.Items.Count = 1) then
     begin
     cboSweptSymbol.ItemIndex  := 0;
     activeDataSet.SweptSymbol := cboSweptSymbol.Items[0];
     end;
end;


procedure TfrmMain.cboDatasetKindChange(Sender: TObject);
begin
  if FUpdatingGrid then
     exit;
  applyDatasetKind;
  updateDataStatus;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


procedure TfrmMain.applySteadyStateOptions;
var
  options : TSteadyStateOptions;
  value   : double;
  count   : integer;
begin
  options := activeDataSet.SteadyState;

  if cboSteadyMethod.ItemIndex = 1 then
     options.Method := ssmSolver
  else
     options.Method := ssmIntegrate;

  options.Presimulate := chkPresimulate.IsChecked;

  if TryStrToFloat (Trim (edtStepEnd.Text), value) then
     options.StepEnd := value
  else
     options.StepEnd := 0;    { validate rejects this and says why }

  if TryStrToInt (Trim (edtStepPoints.Text), count) then
     options.StepPoints := count
  else
     options.StepPoints := 0;

  if TryStrToFloat (Trim (edtSteadyTol.Text), value) then
     options.Tolerance := value
  else
     options.Tolerance := 0;

  activeDataSet.SteadyState := options;
end;


procedure TfrmMain.writeSteadyStateToControls;
var
  options : TSteadyStateOptions;
begin
  options := activeDataSet.SteadyState;
  FUpdatingGrid := true;
  try
    if options.Method = ssmSolver then
       cboSteadyMethod.ItemIndex := 1
    else
       cboSteadyMethod.ItemIndex := 0;

    chkPresimulate.IsChecked := options.Presimulate;
    edtStepEnd.Text          := FloatToStr (options.StepEnd);
    edtStepPoints.Text       := IntToStr (options.StepPoints);
    edtSteadyTol.Text        := FloatToStr (options.Tolerance);
  finally
    FUpdatingGrid := false;
  end;
end;


procedure TfrmMain.chkPresimulateChange(Sender: TObject);
begin
  if FUpdatingGrid then
     exit;
  applySteadyStateOptions;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


procedure TfrmMain.cboSteadyMethodChange(Sender: TObject);
begin
  if FUpdatingGrid then
     exit;
  applySteadyStateOptions;
  { Which of the two rows' settings apply depends on the method. }
  applyDatasetKind;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


procedure TfrmMain.cboSweptSymbolChange(Sender: TObject);
begin
  if FUpdatingGrid then
     exit;
  if cboSweptSymbol.ItemIndex >= 0 then
     activeDataSet.SweptSymbol := cboSweptSymbol.Items[cboSweptSymbol.ItemIndex]
  else
     activeDataSet.SweptSymbol := '';
  updateRunEnabled;
  Dirty := true;
end;


procedure TfrmMain.cboWeightingChange(Sender: TObject);
begin
  if FUpdatingGrid then
     exit;
  if (cboWeighting.ItemIndex >= Low (WeightingByIndex)) and
     (cboWeighting.ItemIndex <= High (WeightingByIndex)) then
     activeDataSet.Weighting := WeightingByIndex[cboWeighting.ItemIndex]
  else
     activeDataSet.Weighting := wmUniform;
  updateDataStatus;
  Dirty := true;
end;


procedure TfrmMain.updateDataStatus;
var
  ds      : TFitDataSet;
  note    : string;
  hasErrs : boolean;
  i       : integer;
begin
  ds := activeDataSet;

  if ds.isEmpty then
     begin
     lblDataStatus.Text := 'No data loaded.';
     exit;
     end;

  hasErrs := false;
  for i := 0 to ds.ColumnCount - 1 do
      if ds.Columns[i].hasErrors then
         hasErrs := true;

  note := Format ('%s: %d point(s), %d series, %d mapped.',
                  [ds.Name, ds.PointCount, ds.ColumnCount, ds.mappedColumnCount]);

  { Silently ignoring a requested weighting would let a user believe their
    error bars were used when they were not. }
  if (ds.Weighting = wmFromDataErrors) and not hasErrs then
     note := note + ' No imported error terms were found - points weighted equally.';

  lblDataStatus.Text := note;
end;


function TfrmMain.readClipboardText (out text : string) : boolean;
var
  service : IFMXClipboardService;
  value   : TValue;
begin
  result := false;
  text   := '';

  if not TPlatformServices.Current.SupportsPlatformService (IFMXClipboardService,
                                                            IInterface (service)) then
     exit;

  value := service.GetClipboard;
  if value.IsEmpty or not value.IsType<string> then
     exit;

  text   := value.AsString;
  result := Trim (text) <> '';
end;

// ---------------------------------------------------------------------------
// Plot (FR-16, FR-17) - fit overlay, or the residuals of the last fit
// ---------------------------------------------------------------------------

{ True when the last run produced residuals worth plotting. The residual pane
  needs fitted values, so it stays empty until a fit has run. }
function TfrmMain.haveFittedResiduals : boolean;
begin
  result := (FLastResult <> nil) and FLastResult.Succeeded and
            (Length (FLastResult.Residuals) > 0);
end;


{ Spec S11.2a. Puts the machine preferences where they are actually read. The
  Cores and Parallel controls on the run panel stay the live per-run setting;
  what a preference supplies is the value they start at, so a user who wants
  eight cores does not retype it every session. }
procedure TfrmMain.applyPreferences;
begin
  FEngine.PreviewPoints     := FPrefs.PreviewPoints;
  FEngine.PreviewDosePoints := FPrefs.PreviewDosePoints;

  { Spec S11.1f. Same rule as start-up: 0 in the preferences means "decide for
    me", and the box shows the number that decision arrives at rather than a 0
    the user would have to interpret. }
  if FPrefs.MaxWorkers > 0 then
     edtCores.Text := IntToStr (FPrefs.MaxWorkers)
  else
     edtCores.Text := IntToStr (Min (DefaultWorkerProcesses,
                                     Max (1, integer (TThread.ProcessorCount))));
  chkParallel.IsChecked     := FPrefs.Parallel;

  uFitResult.setRSquaredFloor (FPrefs.RSquaredFloor);

  { Spec S11.2b. The project half. setSpanRatio has to reach uFitParameter, whose
    bound setters call applyAutoScale with no argument and so cannot be handed
    the value any other way. }
  FEngine.RelativeTolerance := FNumerics.RelativeTolerance;
  FEngine.AbsoluteTolerance := FNumerics.AbsoluteTolerance;
  FEngine.DerivativeStep    := FNumerics.DerivativeStep;
  uFitParameter.setSpanRatio (FNumerics.SpanRatio);
end;


{ Spec S11.2b. Pins whatever the simulator is actually using, so the project
  records the tolerances in force rather than the fact that nobody set any. Only
  fills in a value that is still 0 - an explicit choice is never overwritten. }
procedure TfrmMain.captureIntegratorTolerances;
var
  rel, abs : double;
begin
  if (FNumerics.RelativeTolerance > 0) and (FNumerics.AbsoluteTolerance > 0) then
     exit;

  if not FEngine.readIntegratorTolerances (rel, abs) then
     exit;

  if FNumerics.RelativeTolerance <= 0 then
     FNumerics.RelativeTolerance := rel;
  if FNumerics.AbsoluteTolerance <= 0 then
     FNumerics.AbsoluteTolerance := abs;
end;


procedure TfrmMain.mnuPreferencesClick(Sender: TObject);
var
  prefs     : TAppPreferences;
  optimizer : TProjectOptimizer;
  profile   : TProjectProfile;
  numerics  : TProjectNumerics;
  bootstrap : TBootstrapOptions;
  errMsg    : string;
begin
  prefs   := FPrefs;
  profile := FProfileSettings;

  { Shows the real numbers rather than blanks the first time, by reading what the
    simulator is using. }
  captureIntegratorTolerances;
  numerics  := FNumerics;
  bootstrap := FBootstrapSettings;

  { The project half comes from where it actually lives - the engine - rather
    than from a copy the form keeps, so the dialog shows what the next fit will
    really use. }
  optimizer                  := currentOptimizerSettings;
  optimizer.Seed             := FEngine.Seed;
  optimizer.StallGenerations := FEngine.StallGenerations;
  optimizer.PopulationSize   := FEngine.PopulationSize;

  if not editPreferences (prefs, optimizer, profile, numerics, bootstrap) then
     exit;

  FPrefs           := prefs;
  FProfileSettings := profile;
  FNumerics        := numerics;

  { Replicates is NOT taken from the dialog - it lives beside the button on the
    Results tab, where a user changes it run to run. Carrying the dialog's copy
    back would silently overwrite whatever is in that box. }
  bootstrap.Replicates := FBootstrapSettings.Replicates;
  FBootstrapSettings   := bootstrap;

  FEngine.Seed             := optimizer.Seed;
  FEngine.StallGenerations := optimizer.StallGenerations;
  FEngine.PopulationSize   := optimizer.PopulationSize;

  applyPreferences;

  { The project half changed, so the project is dirty. The machine half is not
    part of the project and does not make it so. }
  Dirty := true;

  if not savePreferences (FPrefs, errMsg) then
     ShowMessage (errMsg);

  refreshPlot;   { the preview point count may have changed }
end;


procedure TfrmMain.mnuAboutClick(Sender: TObject);
begin
  showmessage ('Model Fitter, Version: ' + _VERSION_);
end;


{ Spec S13 step 4. The datasets the plot should draw, and for each one the index
  of its residual block in the last fit result.

  That index is its position among the ENABLED, NON-EMPTY sets in list order,
  because that is the order TFittingEngine.collectActiveSets builds FActiveSets
  in and therefore the order the residual blocks were recorded in. A disabled set
  took no part in the fit and has no block, which is why it cannot simply be its
  index in FDataSets. }
function TfrmMain.setsToPlot : TArray<TPlottedSet>;
var
  i, active : integer;
  showAll   : boolean;
  ds        : TFitDataSet;
begin
  SetLength (result, 0);
  showAll := chkShowAllSets.Visible and chkShowAllSets.IsChecked;

  active := 0;
  for i := 0 to FDataSets.Count - 1 do
      begin
      ds := FDataSets[i];
      if not ds.Enabled or ds.isEmpty then
         continue;

      if showAll or (ds = activeDataSet) then
         begin
         SetLength (result, Length (result) + 1);
         result[High (result)].DataSet    := ds;
         result[High (result)].ResultIndex := active;
         end;
      Inc (active);
      end;

  { The selected set may be switched off, or empty, and the user still expects to
    see it - a plot that silently goes blank when a set is disabled reads as a
    bug. It has no residual block, hence -1. }
  if Length (result) = 0 then
     begin
     SetLength (result, 1);
     result[0].DataSet     := activeDataSet;
     result[0].ResultIndex := -1;
     end;
end;


procedure TfrmMain.refreshPlot;
var
  ds     : TFitDataSet;
  plotted : TArray<TPlottedSet>;
  viewParam : integer;
begin
  plotFit.ClearSeries;
  plotResiduals.ClearSeries;
  ds := activeDataSet;

  { The toggle is pointless with one dataset, and an always-visible control that
    can never do anything is just clutter - the same rule the dataset list on the
    Data tab follows. }
  chkShowAllSets.Visible := countPlottableSets > 1;

  { A dose-response preview is a sweep, so it must use the settings currently
    showing in the steady-state edits, not the ones last committed. }
  if ds.Kind = dsSteadyState then
     applySteadyStateOptions;

  if ds.isEmpty and (countPlottableSets = 0) then
     begin
     lblPlotStatus.Text := 'Load a model and import data to see the preview.';
     plotFit.ChartTitle.Text := 'Fit';
     plotResiduals.ChartTitle.Text := 'Residuals';
     plotFit.Redraw;
     plotResiduals.Redraw;
     exit;
     end;

  plotted := setsToPlot;

  { Top pane: the fit overlay, always. Bottom pane: the residuals of the last
    fit, shown alongside so a pattern in the residuals reads against the curve
    it came from. The residual pane stays empty until a fit has run. }
  drawFitOverlay (plotted);
  plotFit.XAxisTitle.Text := plotted[0].DataSet.IndependentHeader;

  { Spec S11.2. The lower pane shows residuals or profile likelihood, chosen by
    cboPlotView. That combo previously existed but was never read by anything -
    its items were 'Fit overlay' / 'Residuals', neither of which it controlled,
    since both panes were always drawn. It now selects what the LOWER pane
    contains, which is the only choice there is to make. }
  case currentLowerView (viewParam) of
    lpvProfile :
      drawProfiles;

    lpvBootstrapAll :
      drawBootstrap (-1);

    lpvBootstrapOne :
      drawBootstrap (viewParam);

    lpvBootstrapMany :
      drawBootstrapMany;
  else
    if haveFittedResiduals then
       begin
       drawResiduals (plotted);
       plotResiduals.XAxisTitle.Text := plotted[0].DataSet.IndependentHeader;
       end
    else
       plotResiduals.ChartTitle.Text := 'Residuals';
  end;

  plotFit.Redraw;
  plotResiduals.Redraw;
end;


procedure TfrmMain.chkShowAllSetsChange(Sender: TObject);
begin
  refreshPlot;
end;


function TfrmMain.countPlottableSets : integer;
var
  i : integer;
begin
  result := 0;
  for i := 0 to FDataSets.Count - 1 do
      if FDataSets[i].Enabled and not FDataSets[i].isEmpty then
         Inc (result);
end;


{ Spec S13 step 4. One dataset drawn, or several overlaid.

  Colour means different things in the two cases, and it has to, because there is
  only one colour axis and two things competing for it:

  - One set: a colour per COLUMN, as it always was. Data and model for an
    observable share it, so the eye pairs them without the legend.
  - Several sets: a colour per SET, with the marker shape carrying the column.
    Which dataset a point came from is the question when five are overlaid, and
    the series names are prefixed with the set name so the legend still resolves
    the rest. }
procedure TfrmMain.drawFitOverlay (const plotted : TArray<TPlottedSet>);
var
  curve   : TModelCurve;
  series  : TPlotSeries;
  colour  : TAlphaColor;
  setColour : TAlphaColor;
  c, r, s : integer;
  drawn   : integer;
  pointIx : integer;
  hasErr  : boolean;
  sigma   : double;
  ds      : TFitDataSet;
  perSet  : boolean;
  label_  : string;
  shapeIx : integer;
begin
  plotFit.ChartTitle.Text := 'Fit';
  perSet := Length (plotted) > 1;

  TColorManager.ResetCycle;
  drawn := 0;

  for s := 0 to High (plotted) do
      begin
      ds := plotted[s].DataSet;
      if ds.isEmpty then
         continue;

      if perSet then
         setColour := TColorManager.NextColor
      else
         setColour := TAlphaColors.Black;   { unused when colouring per column }

  { A nil curve is not fatal - the observed points are still worth showing, and
    the reason the model is absent goes in the status line below. }
  curve := FEngine.buildPreviewCurve (ds);
  try
    shapeIx := 0;

    for c := 0 to ds.ColumnCount - 1 do
        begin
        if not ds.Columns[c].isMapped then
           continue;

        if perSet then
           colour := setColour
        else
           colour := TColorManager.NextColor;
        Inc (drawn);

        if perSet then
           label_ := ds.Name + ': ' + ds.Columns[c].Header
        else
           label_ := ds.Columns[c].Header;

        series := TPlotSeries.Create (label_, colour, True);
        series.SeriesKind        := skData;
        series.LineVisible       := false;
        series.MarkerVisible     := true;
        if perSet then
           series.MarkerShape := markerForColumn (shapeIx)
        else
           series.MarkerShape := symCircle;
        Inc (shapeIx);
        series.MarkerSize        := 4.0;
        series.MarkerFillColor   := colour;
        series.MarkerStrokeColor := colour;

        { Draw the imported +/- terms as Y error bars on the observed points,
          whenever the column carries any. This is a property of the data, so it
          is shown regardless of the weighting mode - a user weighting equally
          can still see the measurement spread. The per-point sigma is keyed to
          the series index AddXY returns, not to r: missing points are skipped,
          so the two diverge. }
        hasErr := ds.Columns[c].hasErrors;
        for r := 0 to ds.PointCount - 1 do
            if not ds.isMissing (c, r) then
               begin
               pointIx := series.AddXY (ds.Independent[r], ds.Columns[c].Values[r]);
               if hasErr then
                  begin
                  sigma := ds.Columns[c].Errors[r];
                  if sigma > 0 then
                     series.SetYError (pointIx, sigma);
                  end;
               end;
        if hasErr then
           begin
           series.ErrorBarsVisible := true;
           series.ErrorBarColor    := colour;
           end;
        plotFit.AddSeries (series);

        if (curve <> nil) and curve.hasSeries (c) then
           begin
           series := TPlotSeries.Create (label_ + ' (model)', colour, false);
           series.SeriesKind    := skSimulation;
           series.LineVisible   := true;
           series.LineColor     := colour;
           series.LineWidth     := 2.0;
           series.MarkerVisible := false;
           for r := 0 to curve.PointCount - 1 do
               series.AddXY (curve.X[r], curve.Y[c][r]);
           plotFit.AddSeries (series);
           end;
        end;

    if drawn = 0 then
       lblPlotStatus.Text := 'Map a data column to a model symbol to plot it.'
    else if curve = nil then
       lblPlotStatus.Text := 'Data only - ' + FEngine.LastError
    else if perSet then
       lblPlotStatus.Text := Format ('Model at the current guesses, over %d dataset(s).',
                                     [Length (plotted)])
    else if ds.Kind = dsSteadyState then
       lblPlotStatus.Text := Format ('Steady state swept over %s at the current guesses, ' +
                                     'through %d observed dose(s).',
                                     [ds.SweptSymbol, ds.PointCount])
    else
       lblPlotStatus.Text := Format ('Model at the current guesses, over %d observed point(s).',
                                     [ds.PointCount]);
  finally
    curve.Free;
  end;
      end;
end;


{ Marker shapes for the columns within one dataset, used only when several sets
  are overlaid and colour is carrying the dataset instead. symPoint is left out
  (too small to read at 4 px) and the list wraps, which is acceptable: a set with
  more than six mapped columns overlaid on others is past the point where any
  encoding helps. }
function TfrmMain.markerForColumn (index : integer) : TMarkerShape;
const
  shapes : array [0..5] of TMarkerShape =
    (symCircle, symSquare, symTriangle, symDiamond, symCross, symTimes);
begin
  result := shapes[index mod Length (shapes)];
end;


{ FR-17 / FR-18a. Observed - fitted against the independent variable, one
  scatter per mapped column, with a zero reference line so departures from the
  fit read at a glance. }
{ Colouring follows drawFitOverlay exactly - per column for one dataset, per
  dataset for several - so a series keeps the same colour in both panes and the
  residual scatter can be read against the curve it came from. }
procedure TfrmMain.drawResiduals (const plotted : TArray<TPlottedSet>);
var
  residuals : TArray<double>;
  series    : TPlotSeries;
  colour    : TAlphaColor;
  setColour : TAlphaColor;
  c, r, s   : integer;
  haveRange : boolean;
  minX, maxX, x : double;
  ds        : TFitDataSet;
  perSet    : boolean;
  label_    : string;
  shapeIx   : integer;
begin
  plotResiduals.ChartTitle.Text := 'Residuals';
  plotResiduals.YAxisTitle.Text := 'Residual';

  { Back on after the profile view turned it off: a residual scatter is only
    meaningful against zero, so the axis has to show zero even when every
    residual happens to fall on one side of it. }
  plotResiduals.OriginOnAxis := true;

  perSet := Length (plotted) > 1;

  TColorManager.ResetCycle;
  haveRange := false;
  minX      := 0;
  maxX      := 0;

  for s := 0 to High (plotted) do
      begin
      ds := plotted[s].DataSet;

      if perSet then
         setColour := TColorManager.NextColor
      else
         setColour := TAlphaColors.Black;

      shapeIx := 0;

  for c := 0 to ds.ColumnCount - 1 do
      begin
      if not ds.Columns[c].isMapped then
         continue;

      { Spec S13 step 4. Read this dataset's own block rather than the flat
        concatenation, which always started at set 0 - the reason the residual
        pane used to show the first set's numbers whichever set was selected. }
      residuals := FLastResult.residualColumn (plotted[s].ResultIndex, c);
      if Length (residuals) = 0 then
         continue;

      { Skip series the user has deselected in the Residuals... popup, but still
        advance the colour cycle so each column keeps its fit-plot colour. }
      if FHiddenResiduals.IndexOf (residualKey (ds, c)) >= 0 then
         begin
         if not perSet then
            TColorManager.NextColor;
         Inc (shapeIx);
         continue;
         end;

      if perSet then
         colour := setColour
      else
         colour := TColorManager.NextColor;

      if perSet then
         label_ := ds.Name + ': ' + ds.Columns[c].Header + ' residual'
      else
         label_ := ds.Columns[c].Header + ' residual';

      series := TPlotSeries.Create (label_, colour, True);
      series.SeriesKind        := skData;
      series.LineVisible       := false;
      series.MarkerVisible     := true;
      if perSet then
         series.MarkerShape := markerForColumn (shapeIx)
      else
         series.MarkerShape := symCircle;
      Inc (shapeIx);
      series.MarkerSize        := 4;
      series.MarkerFillColor   := colour;
      series.MarkerStrokeColor := colour;

      { A stem from every residual down to zero: the vertical distance is the
        residual, so over- and under-shoots read at a glance against the zero
        line drawn below. Baseline 0 is the same reference that line marks. }
      series.DropLinesVisible := true;
      series.DropLineBaseline := 0;
      series.DropLineColor    := colour;
      series.DropLineWidth    := 1.0;
      for r := 0 to ds.PointCount - 1 do
          begin
          if (r > High (residuals)) or IsNan (residuals[r]) or ds.isMissing (c, r) then
             continue;
          x := ds.Independent[r];
          series.AddXY (x, residuals[r]);
          if not haveRange then
             begin minX := x; maxX := x; haveRange := true; end
          else
             begin
             if x < minX then minX := x;
             if x > maxX then maxX := x;
             end;
          end;
      plotResiduals.AddSeries (series);
      end;
      end;

  { The zero line: a residual scatter is only meaningful relative to it. }
  if haveRange then
     begin
     series := TPlotSeries.Create ('zero', TAlphaColors.Gray, false);
     series.SeriesKind    := skSimulation;
     series.LineVisible   := true;
     series.LineColor     := TAlphaColors.Gray;
     series.LineWidth     := 1.0;
     series.MarkerVisible := false;
     series.AddXY (minX, 0);
     series.AddXY (maxX, 0);
     plotResiduals.AddSeries (series);
     end;
end;


procedure TfrmMain.cboPlotViewChange(Sender: TObject);
var
  view   : TLowerPaneView;
  param  : integer;
  chosen : TArray<integer>;
begin
  { Only a USER changing the combo may act on it. Every programmatic assignment
    is housekeeping - rebuilding the list, restoring a selection - and running the
    action for one of those is what turned "choose parameter..." into a loop that
    only Cancel escaped. The callers that assign the index also refresh the plot
    themselves, so nothing is lost by returning here. }
  if FLowerViewUpdating > 0 then
     exit;

  view := currentLowerView (param);

  { Spec S11.2c. "choose parameter..." is an action wearing a list entry's
    clothes: selecting it opens the picker and then turns into the ordinary
    single-parameter view. Cancelling must NOT leave the combo sitting on it,
    because the pane would then be showing whatever it showed before while the
    list claims otherwise. }
  if view = lpvBootstrapPick then
     begin
     { Cancel and "OK with nothing ticked" are different answers. Cancel leaves
       the selection alone and falls back to the overlaid view; an empty OK is a
       deliberate "none of them" and clears it. Collapsing the two would make
       Cancel destructive. }
     if not pickBootstrapParameters (FBootstrap, FPickedParameters, chosen) then
        begin
        selectLowerView (lpvBootstrapAll, -1);
        refreshPlot;
        exit;
        end;

     FPickedParameters := chosen;
     rebuildPlotViewList;                       { the picked entry appears }

     if Length (FPickedParameters) = 1 then
        selectLowerView (lpvBootstrapOne, FPickedParameters[0])
     else if Length (FPickedParameters) > 1 then
        selectLowerView (lpvBootstrapMany, -1)
     else
        selectLowerView (lpvBootstrapAll, -1);
     end;

  refreshPlot;
end;


{ Spec S11.2c. Rebuilds the lower-pane view list, keeping whatever was selected
  selected if it still exists.

  Residuals and profile likelihood are always there. Bootstrap adds "all
  parameters (relative)" plus one entry per parameter, so a distribution can be
  read in its own units - which is the form a user actually quotes, "35 give or
  take 4", and is not recoverable by eye from a ratio axis.

  One entry per parameter rather than a separate chooser control because the plot
  toolbar has no room for one (624 of its 655 design pixels are already spent),
  and because this combo already answers exactly this question: what is the lower
  pane showing. }
procedure TfrmMain.rebuildPlotViewList;
var
  i        : integer;
  wasKind  : TLowerPaneView;
  wasParam : integer;
  s        : TBootstrapStat;

  procedure add (const caption : string; kind : TLowerPaneView; param : integer);
  begin
    cboPlotView.Items.Add (caption);
    SetLength (FPlotViewKind,  Length (FPlotViewKind) + 1);
    SetLength (FPlotViewParam, Length (FPlotViewParam) + 1);
    FPlotViewKind [High (FPlotViewKind)]  := kind;
    FPlotViewParam[High (FPlotViewParam)] := param;
  end;

begin
  wasKind := currentLowerView (wasParam);

  { "choose parameter..." is an action, not a view, so there is nothing to
    restore TO. Rebuilding while the combo happens to sit on it - which is exactly
    the state during a pick - would otherwise re-select it at the end.

    Restoring to the picked parameter is what the user just asked for; before any
    pick, the overlaid view is the sensible neighbour. }
  if wasKind = lpvBootstrapPick then
     if Length (FPickedParameters) = 1 then
        begin
        wasKind  := lpvBootstrapOne;
        wasParam := FPickedParameters[0];
        end
     else if Length (FPickedParameters) > 1 then
        begin
        wasKind  := lpvBootstrapMany;
        wasParam := -1;
        end
     else
        begin
        wasKind  := lpvBootstrapAll;
        wasParam := -1;
        end;

  cboPlotView.BeginUpdate;
  try
    cboPlotView.Items.Clear;
    SetLength (FPlotViewKind, 0);
    SetLength (FPlotViewParam, 0);

    add ('Residuals',          lpvResiduals, -1);
    add ('Profile likelihood', lpvProfile,   -1);

    if (FBootstrap <> nil) and (FBootstrap.ParameterCount > 0) then
       begin
       add ('Bootstrap: all (relative)', lpvBootstrapAll, -1);

       { One entry per parameter is the fastest path while there are few of
         them - one click. Past ChooserThreshold it stops being a chooser and
         becomes a scroll bar: B2 fits 116 parameters, and nobody finds one of
         those in a flat combo. Above the threshold a single entry opens the
         filterable picker instead, and the chosen parameter is then appended
         so switching back to it is a click again. }
       if FBootstrap.ParameterCount <= ChooserThreshold then
          begin
          for i := 0 to FBootstrap.ParameterCount - 1 do
              begin
              s := FBootstrap.statFor (i);

              { A parameter with no usable draws would give an empty plot and an
                entry that does nothing, which is the failure mode the profile
                report was fixed for. Left out. }
              if s.SampleCount = 0 then
                 continue;

              add ('Bootstrap: ' + FBootstrap.Ids[i], lpvBootstrapOne, i);
              end;

          { The picker as well, not just above the threshold. A short list makes
            ONE parameter a single click, but it offers no way to ask for THREE -
            and "plot these three side by side" is a question people have with
            five parameters as readily as with a hundred. }
          add ('Bootstrap: choose parameters...', lpvBootstrapPick, -1);
          if Length (FPickedParameters) > 1 then
             add (Format ('Bootstrap: %d selected (own units)',
                          [Length (FPickedParameters)]), lpvBootstrapMany, -1);
          end
       else
          begin
          add ('Bootstrap: choose parameters...', lpvBootstrapPick, -1);

          { Whatever is on screen keeps its own entry, so the picker is only
            needed to CHANGE the selection, not to stay on it. One parameter is
            the ordinary single view; several is the small-multiples grid, named
            by count because a list of six ids would not fit in a combo. }
          if Length (FPickedParameters) = 1 then
             add ('Bootstrap: ' + FBootstrap.Ids[FPickedParameters[0]],
                  lpvBootstrapOne, FPickedParameters[0])
          else if Length (FPickedParameters) > 1 then
             add (Format ('Bootstrap: %d selected (own units)',
                          [Length (FPickedParameters)]), lpvBootstrapMany, -1);
          end;
       end;
  finally
    cboPlotView.EndUpdate;
  end;

  selectLowerView (wasKind, wasParam);
end;


{ The ONLY supported way to ask what the lower pane is showing. Nothing may
  compare cboPlotView.ItemIndex against a literal, because the list is no longer
  fixed. }
function TfrmMain.currentLowerView (out parameterIndex : integer) : TLowerPaneView;
var
  i : integer;
begin
  parameterIndex := -1;
  result         := lpvResiduals;

  i := cboPlotView.ItemIndex;
  if (i < 0) or (i > High (FPlotViewKind)) then
     exit;

  result         := FPlotViewKind[i];
  parameterIndex := FPlotViewParam[i];
end;


{ Selects a view by meaning rather than by position. Falls back to the nearest
  thing that still exists: an entry can vanish between one bootstrap and the next
  when a parameter is unticked, and silently landing on whatever now occupies
  that slot would show the user someone else's distribution. }
procedure TfrmMain.selectLowerView (view : TLowerPaneView; parameterIndex : integer);
var
  i        : integer;
  fallback : integer;
begin
  fallback := -1;

  { Every assignment below is housekeeping, not a user choice. See
    FLowerViewUpdating. }
  Inc (FLowerViewUpdating);
  try
    for i := 0 to High (FPlotViewKind) do
        begin
        if FPlotViewKind[i] <> view then
           continue;

        if FPlotViewParam[i] = parameterIndex then
           begin
           cboPlotView.ItemIndex := i;
           exit;
           end;

        if fallback < 0 then
           fallback := i;
        end;

    { The exact entry is gone. Any entry of the same kind is closer to what was
      asked for than dropping to Residuals, and dropping to Residuals is closer
      than leaving a stale index pointing at an unrelated parameter. }
    if fallback >= 0 then
       cboPlotView.ItemIndex := fallback
    else if (view in [lpvBootstrapAll, lpvBootstrapOne]) and (cboPlotView.Items.Count > 0) then
       cboPlotView.ItemIndex := 0
    else if cboPlotView.ItemIndex >= cboPlotView.Items.Count then
       cboPlotView.ItemIndex := 0;
  finally
    Dec (FLowerViewUpdating);
  end;
end;


{ Brings up the plotting component's own editor bound to the fit plot: series
  styling and show/hide, titles, axes, colours. Modeless and live - its changes
  redraw the plot immediately. Double-clicking the plot opens the same editor
  (TSkPlotPaintBox.DblClick), so this button is the discoverable route to it.
  Note that series colour/visibility set here are reset the next time the
  overlay is rebuilt (a parameter edit or re-fit), since drawFitOverlay
  restyles from scratch - as does a legend click-to-toggle on the fit plot. }
procedure TfrmMain.btnEditFitClick(Sender: TObject);
begin
  if plotFit.Series.Count = 0 then
     begin
     ShowMessage ('There is nothing on the fit plot to edit yet - load a model ' +
                  'and data first.');
     exit;
     end;

  if frmPlotEditor = nil then
     frmPlotEditor := TFrmPlotEditor.Create (Application);

  frmPlotEditor.CopyPropertiesToEditor (plotFit);
  frmPlotEditor.Show;
end;


{ Toggles a residual series in or out of FHiddenResiduals, then redraws. }
procedure TfrmMain.residualMenuItemClick (Sender: TObject);
var
  header : string;
  idx    : integer;
begin
  if not (Sender is TMenuItem) then
     exit;
  header := (Sender as TMenuItem).TagString;

  if FHiddenResiduals.Find (header, idx) then
     FHiddenResiduals.Delete (idx)   { was hidden -> show }
  else
     FHiddenResiduals.Add (header);  { was shown  -> hide }

  refreshPlot;
end;


{ A lightweight "which residuals to plot" popup: one checkable entry per mapped
  data column. Deliberately not the full plot editor - residual selection is all
  that is wanted here. }
{ Spec S13 step 4. The key a residual series is hidden under. Qualified by dataset
  name, because two datasets may well measure the same species - that is the
  normal case for B2 - and an unqualified header would hide both at once.

  Renaming a dataset orphans its hidden entries, so those series reappear. That is
  a cosmetic surprise rather than a wrong number, and the alternative is a stable
  synthetic id that the popup would then have to translate back for display. }
function TfrmMain.residualKey (ds : TFitDataSet; column : integer) : string;
begin
  result := ds.Name + '|' + ds.Columns[column].Header;
end;


procedure TfrmMain.btnSelectResidualsClick(Sender: TObject);
var
  plotted : TArray<TPlottedSet>;
  ds      : TFitDataSet;
  c, s    : integer;
  item    : TMenuItem;
  key     : string;
  any     : boolean;
  where   : TPointF;
begin
  { Rebuilt each time: the mapped columns change with the model and data. Covers
    exactly the datasets the plot is currently drawing, so the menu and the plot
    cannot disagree about what is on show. }
  plotted := setsToPlot;

  FreeAndNil (FResidualMenu);
  FResidualMenu := TPopupMenu.Create (Self);
  FResidualMenu.Parent := Self;

  any := false;
  for s := 0 to High (plotted) do
      begin
      ds := plotted[s].DataSet;
      for c := 0 to ds.ColumnCount - 1 do
          begin
          if not ds.Columns[c].isMapped then
             continue;
          any := true;
          key := residualKey (ds, c);

          item := TMenuItem.Create (FResidualMenu);
          if Length (plotted) > 1 then
             item.Text := ds.Name + ': ' + ds.Columns[c].Header
          else
             item.Text := ds.Columns[c].Header;
          item.TagString := key;
          { Checked = shown. Sorted list, so IndexOf is the membership test. }
          item.IsChecked := FHiddenResiduals.IndexOf (key) < 0;
          item.OnClick   := residualMenuItemClick;
          item.Parent    := FResidualMenu;
          end;
      end;

  if not any then
     begin
     ShowMessage ('No residual series to choose from - map at least one data ' +
                  'column and run a fit.');
     exit;
     end;

  { Screen coordinates: pop at the cursor, which is reliable across monitors and
    DPI where a control-relative transform is easy to get wrong. }
  where := Screen.MousePos;
  FResidualMenu.Popup (where.X, where.Y);
end;

// ---------------------------------------------------------------------------
// Toolbar / fitting - stubs completed in later milestones
// ---------------------------------------------------------------------------

procedure TfrmMain.clearToEmptyProject;
begin
  memAntimony.Lines.Clear;
  memModelErrors.Lines.Clear;
  FParameters.Clear;
  writeParametersToGrid;

  { A cleared project keeps no results. }
  FreeAndNil (FLastResult);
  memResults.Lines.Clear;
  showCorrelation (nil);
  FreeAndNil (FBootstrap);
  rebuildPlotViewList;
  selectLowerView (lpvResiduals, -1);

  { A new project has exactly one empty dataset - the state the application
    starts in. Clearing only the SELECTED set, as this used to, left every other
    imported file sitting in the list. The list owns its entries, so Delete
    frees them. }
  while FDataSets.Count > 1 do
        FDataSets.Delete (FDataSets.Count - 1);
  FDataSets[0].clear;
  FDataSets[0].Name    := '';
  FDataSets[0].Enabled := true;
  FDataSets[0].Weight  := 1.0;
  refreshDataSetList;

  clearDataGridColumns;
  grdData.RowCount    := 0;
  grdMapping.RowCount := 0;
  FUpdatingGrid := true;
  try
    cboDatasetKind.ItemIndex := 0;
    cboWeighting.ItemIndex   := 0;
  finally
    FUpdatingGrid := false;
  end;
  activeDataSet.SteadyState := TSteadyStateOptions.Default;
  writeSteadyStateToControls;
  applyDatasetKind;
  updateDataStatus;

  refreshPlot;
  lblModelStatus.Text := 'No model loaded.';
  FProjectFile := '';
  FDirty := false;
  updateProjectTitle;
  updateRunEnabled;
end;


procedure TfrmMain.btnNewClick(Sender: TObject);
begin
  if not confirmSaveIfDirty then
     exit;
  clearToEmptyProject;
end;


procedure TfrmMain.btnOpenClick(Sender: TObject);
begin
  if not confirmSaveIfDirty then
     exit;
  if not dlgOpenProject.Execute then
     exit;
  openProjectFile (dlgOpenProject.FileName);
end;


procedure TfrmMain.btnSaveClick(Sender: TObject);
begin
  saveCurrent;
end;


procedure TfrmMain.btnSaveAsClick(Sender: TObject);
begin
  saveAs;
end;


// ---------------------------------------------------------------------------
// Project persistence (M7 / FR-20 .. FR-22)
// ---------------------------------------------------------------------------

function TfrmMain.currentOptimizerSettings : TProjectOptimizer;
begin
  result.Kind     := selectedOptimizer;
  result.Parallel := chkParallel.IsChecked;

  { Spec S11.2a. Recorded so the file says what produced the fit. No controls for
    these yet - they come from the engine, which holds whatever the last loaded
    project set - so today they round-trip unchanged, which is the point. }
  result.Seed             := FEngine.Seed;
  result.StallGenerations := FEngine.StallGenerations;
  result.PopulationSize   := FEngine.PopulationSize;
  if not TryStrToInt (Trim (edtMaxIter.Text), result.MaxIterations) then
     result.MaxIterations := 200;
  if not TryStrToFloat (Trim (edtTolerance.Text), result.Tolerance) then
     result.Tolerance := 1E-6;
end;


procedure TfrmMain.applyOptimizerSettings (const opt : TProjectOptimizer);
var
  i : integer;
begin
  cboOptimizer.ItemIndex := 0;
  for i := Low (OptimizerByIndex) to High (OptimizerByIndex) do
      if OptimizerByIndex[i] = opt.Kind then
         begin
         cboOptimizer.ItemIndex := i;
         Break;
         end;

  FEngine.Seed             := opt.Seed;
  FEngine.StallGenerations := opt.StallGenerations;
  FEngine.PopulationSize   := opt.PopulationSize;

  edtMaxIter.Text        := IntToStr (opt.MaxIterations);
  edtTolerance.Text      := FloatToStr (opt.Tolerance);
  chkParallel.IsChecked  := opt.Parallel;
end;


function TfrmMain.saveToPath (const fileName : string) : boolean;
var
  proj          : TFitProject;
  errMsg        : string;
  editorText    : string;
  editorChanged : boolean;
begin
  { A cell still mid-edit, and the steady-state edits which have no change
    handler, must reach the dataset before it is captured. }
  readGridIntoParameters;
  if activeDataSet.Kind = dsSteadyState then
     applySteadyStateOptions;

  { The Antimony editor is the model the user sees. It only reaches FModel on
    Apply/Compile, so an edit made without recompiling would otherwise be lost:
    Save must persist the editor text, not the last compiled version. }
  editorText    := memAntimony.Lines.Text;
  editorChanged := not sameModelText (editorText, FModel.AntimonyText);

  proj := TFitProject.Create;
  try
    { When the editor differs from the compiled model, the saved fit no longer
      matches the model text being written, so it is dropped rather than
      restored against the wrong model on reload. An unchanged editor keeps the
      result (and the model's original SBML-vs-Antimony source). }
    if editorChanged then
       begin
       proj.captureFrom (FModel, FDataSets, FParameters, currentOptimizerSettings, nil);
       proj.setModelText (editorText, false);   { the editor holds Antimony }
       end
    else
       proj.captureFrom (FModel, FDataSets, FParameters, currentOptimizerSettings,
                         FLastResult);

    { Outside the branch on purpose: these settings describe how the project is
      configured, not what the last fit produced, so they are saved whether or
      not the result was dropped. (They were outside it by accident before, the
      else branch having lost its begin/end - same behaviour, but only because
      the statements happened to be idempotent.) }
    captureIntegratorTolerances;
    proj.Profile   := FProfileSettings;
    proj.Numerics  := FNumerics;
    proj.Bootstrap := FBootstrapSettings;

    result := proj.saveToFile (fileName, errMsg);
  finally
    proj.Free;
  end;

  if not result then
     begin
     ShowMessage (errMsg);
     exit;
     end;

  FProjectFile := fileName;
  FDirty       := false;
  updateProjectTitle;
end;


{ Spec S11.1f. The project file the worker processes load.

  Deliberately NOT saveToPath with a temporary name. Two differences matter:

  1. It captures the COMPILED model, never the Antimony editor's text. Save
     prefers the editor because that is what the user is looking at, but a fit
     runs against the model the engine compiled, and a worker handed unapplied
     edits would be fitting a different model - silently, and with every
     handshake check passing.
  2. It carries no fit result. A worker never reads one, and a large result
     would be written and parsed sixteen times for nothing.

  Everything else is the same sequence Save uses, because the whole design rests
  on a worker rebuilding the identical objective from this file. }
function TfrmMain.writeWorkerProject : boolean;
var
  proj   : TFitProject;
  errMsg : string;
  path   : string;
begin
  result := false;
  discardWorkerProject;

  { A unique name, not a fixed one: two copies of the application fitting at the
    same time would otherwise write the same file, and the loser's workers would
    silently load the winner's project. GetGUIDFileName rather than the process
    id because it is platform-free, which the macOS half of this has to be. }
  path := System.IOUtils.TPath.Combine (
            System.IOUtils.TPath.GetTempPath,
            'mfit-workers-' + System.IOUtils.TPath.GetGUIDFileName (false) +
            ProjectFileExtension);

  proj := TFitProject.Create;
  try
    try
      proj.captureFrom (FModel, FDataSets, FParameters, currentOptimizerSettings, nil);

      { The numerics decide what a trial vector MEANS - SpanRatio picks which
        parameters are searched in log10 - so a worker that fell back on the
        defaults would answer questions this fit never asked. }
      captureIntegratorTolerances;
      proj.Numerics := FNumerics;

      result := proj.saveToFile (path, errMsg);
    except
      { Never fatal. Without the file the engine runs the fit in one process,
        which is slower and identical. }
      on E: Exception do
         result := false;
    end;
  finally
    proj.Free;
  end;

  if result then
     FWorkerProjectFile := path;
end;


procedure TfrmMain.discardWorkerProject;
begin
  if FWorkerProjectFile = '' then
     exit;

  try
    if TFile.Exists (FWorkerProjectFile) then
       TFile.Delete (FWorkerProjectFile);
  except
    { A temp file that will not delete is not worth interrupting the user over;
      the operating system clears it eventually. }
  end;

  FWorkerProjectFile      := '';
  FEngine.WorkerProjectFile := '';
end;


function TfrmMain.saveAs : boolean;
var
  fileName : string;
begin
  result := false;
  if FProjectFile <> '' then
     dlgSaveProject.FileName := System.IOUtils.TPath.GetFileName (FProjectFile);

  if not dlgSaveProject.Execute then
     exit;

  fileName := dlgSaveProject.FileName;
  { A user who typed a bare name still gets a recognisable project file. }
  if System.IOUtils.TPath.GetExtension (fileName) = '' then
     fileName := fileName + ProjectFileExtension;

  result := saveToPath (fileName);
end;


function TfrmMain.saveCurrent : boolean;
begin
  if FProjectFile = '' then
     result := saveAs
  else
     result := saveToPath (FProjectFile);
end;


{ Rebuilds every Data-tab control from the (freshly restored) active dataset,
  without re-guessing the mapping or marking the project dirty. }
procedure TfrmMain.restoreDataTabFromActiveSet;
var
  ds : TFitDataSet;
  i  : integer;
begin
  ds := activeDataSet;

  FUpdatingGrid := true;
  try
    if ds.Kind = dsSteadyState then
       cboDatasetKind.ItemIndex := 1
    else
       cboDatasetKind.ItemIndex := 0;

    cboWeighting.ItemIndex := 0;
    for i := Low (WeightingByIndex) to High (WeightingByIndex) do
        if WeightingByIndex[i] = ds.Weighting then
           begin
           cboWeighting.ItemIndex := i;
           Break;
           end;
  finally
    FUpdatingGrid := false;
  end;

  edtSetWeight.Text := FloatToStr (ds.Weight);

  writeSteadyStateToControls;
  { autoMap = False: keep the mapping saved with the project. This also sets the
    swept-species combo and calls applyDatasetKind (enabling the right steady-
    state controls) and redraws the mapping grid. }
  refreshMappingSymbols (false);
  writeDataToGrid;
  updateDataStatus;
end;


procedure TfrmMain.openProjectFile (const fileName : string);
var
  proj   : TFitProject;
  errMsg : string;
  loaded : boolean;
begin
  proj := TFitProject.Create;
  try
    if not proj.loadFromFile (fileName, errMsg) then
       begin
       ShowMessage (errMsg);
       exit;
       end;

    { Compile the restored model first: parameters can only be synced against a
      loaded model, and the datasets are meaningless without one. }
    memModelErrors.Lines.Clear;
    if proj.ModelIsSBML then
       loaded := FModel.loadFromSBML (proj.ModelText)
    else
       loaded := FModel.loadFromAntimony (proj.ModelText);

    memAntimony.Lines.Text := FModel.AntimonyText;

    if not loaded then
       begin
       reportError (FModel.LastError);
       ShowMessage ('The project opened but its model would not compile: ' +
                    FModel.LastError);
       { Leave the rest untouched rather than restore data against no model. }
       lblModelStatus.Text := 'Model failed to load.';
       updateRunEnabled;
       exit;
       end;

    lblModelStatus.Text := Format ('Model loaded - %d global parameter(s).',
                                   [FModel.ParameterCount]);

    { Sync gives one entry per model parameter at model defaults; the project
      then overlays the saved fit flags, guesses and bounds by id. }
    FParameters.syncFromModel (FModel);
    proj.applyParametersTo (FParameters);
    writeParametersToGrid;

    { Adopt the restored datasets. Keep the "always at least one" invariant that
      activeDataSet depends on. }
    proj.moveDataSetsInto (FDataSets);
    if FDataSets.Count = 0 then
       FDataSets.Add (TFitDataSet.Create);

    { The list has to be rebuilt before the tab is restored: it decides which
      set is selected, and restoreDataTabFromActiveSet reads that selection. }
    refreshDataSetList;
    restoreDataTabFromActiveSet;
    applyOptimizerSettings (proj.Optimizer);
    FProfileSettings := proj.Profile;
    FNumerics        := proj.Numerics;

    FBootstrapSettings := proj.Bootstrap;
    edtReplicates.Text := IntToStr (FBootstrapSettings.Replicates);

    applyPreferences;

    { Restore the saved fit, if the project carried one, so the Results tab and
      the fitted parameter columns come back without a re-run. }
    FreeAndNil (FLastResult);

    { A restored project carries no bootstrap - only the settings that would
      produce one - so any parameter entries from the previous project have to
      go with it. }
    FreeAndNil (FBootstrap);
    rebuildPlotViewList;
    selectLowerView (lpvResiduals, -1);

    if proj.hasResult then
       begin
       FLastResult := proj.detachResult;
       FEngine.applyResultToParameters (FLastResult);
       writeParametersToGrid;
       showResults (FLastResult);
       showCorrelation (FLastResult);
       end
    else
       begin
       memResults.Lines.Clear;
       showCorrelation (nil);
       end;

    refreshPlot;
    updateRunEnabled;

    FProjectFile := fileName;
    FDirty       := false;
    updateProjectTitle;
  finally
    proj.Free;
  end;
end;


function TfrmMain.confirmSaveIfDirty : boolean;
var
  proceed : boolean;
begin
  if not FDirty then
     exit (true);

  proceed := true;
  { Synchronous on desktop: the callback runs before MessageDialog returns. }
  TDialogService.MessageDialog (
    'This project has unsaved changes. Save them before continuing?',
    TMsgDlgType.mtConfirmation,
    [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo, TMsgDlgBtn.mbCancel],
    TMsgDlgBtn.mbYes, 0,
    procedure (const AResult : TModalResult)
    begin
      case AResult of
        mrYes    : proceed := saveCurrent;   { False if the save was cancelled }
        mrNo     : proceed := true;          { discard the changes }
      else
        proceed := false;                    { mrCancel - abort the operation }
      end;
    end);

  result := proceed;
end;


// ---------------------------------------------------------------------------
// Fitting (FR-11 .. FR-15)
// ---------------------------------------------------------------------------

function TfrmMain.selectedOptimizer : TOptimizerKind;
begin
  if (cboOptimizer.ItemIndex >= Low (OptimizerByIndex)) and
     (cboOptimizer.ItemIndex <= High (OptimizerByIndex)) then
     result := OptimizerByIndex[cboOptimizer.ItemIndex]
  else
     result := okLevenbergMarquardt;
end;


procedure TfrmMain.btnRunClick(Sender: TObject);
var
  errMsg        : string;
  maxIterations : integer;
  tolerance     : double;
  cores         : integer;
  i             : integer;
begin
  if FFitRunning then
     exit;

  { The previous runner is freed here rather than in its own completion
    handler: that handler runs inside Synchronize, and destroying a thread from
    there would deadlock on its own WaitFor. By now it has terminated. }
  FreeAndNil (FRunner);

  readGridIntoParameters;
  if activeDataSet.Kind = dsSteadyState then
     applySteadyStateOptions;
  discardFitResults;

  if not FEngine.readyToFit (selectedOptimizer, errMsg) then
     begin
     ShowMessage (errMsg);
     exit;
     end;

  if not TryStrToInt (Trim (edtMaxIter.Text), maxIterations) or (maxIterations < 1) then
     begin
     ShowMessage ('Max iterations must be a whole number of 1 or more.');
     edtMaxIter.SetFocus;
     exit;
     end;

  if not TryStrToFloat (Trim (edtTolerance.Text), tolerance) or (tolerance <= 0) then
     begin
     ShowMessage ('Tolerance must be a positive number, for example 1e-6.');
     edtTolerance.SetFocus;
     exit;
     end;

  { The previous runner is freed here rather than in its own completion
    handler: that handler runs inside Synchronize, and destroying a thread from
    there deadlocks on its own WaitFor. }
  FFitRunning := true;
  setRunningState (true);
  lblProgress.Text := 'Starting...';

  { Spec S11.1b/S11.1e/S11.1f. Set before the runner starts, and read by runFit.
    The engine ignores all of this for a local method, which has no generation to
    spread out. }
  FEngine.Parallel := chkParallel.IsChecked;

  { A blank or unreadable box means "use the default", which is what 0 already
    means to the engine, so a typo costs the user a default rather than an error
    message. }
  if not TryStrToInt (Trim (edtCores.Text), cores) or (cores < 0) then
     cores := 0;
  FEngine.MaxWorkers      := cores;
  FEngine.WorkerProcesses := cores;

  { Spec S11.1f. The workers rebuild the whole objective from a project file, and
    the caller has to be the one that writes it - uFitProject uses uFittingEngine,
    so the engine cannot use uFitProject back.

    Written for every population run and then judged by the engine, which is the
    only place that can tell whether the fit is long enough to be worth starting
    processes for. Writing an .omex costs milliseconds; starting sixteen workers
    costs ten seconds, so the cheap half is done unconditionally and the expensive
    half is not. }
  discardWorkerProject;
  if chkParallel.IsChecked and (selectedOptimizer in GlobalOptimizerKinds) then
     if writeWorkerProject then
        FEngine.WorkerProjectFile := FWorkerProjectFile;

  { Whether the live figure below is the weighted sum or the plain one. Decided
    once, here, because the progress callback is on the hot path and because the
    weighting cannot change while the fit runs. }
  FProgressIsWeighted := false;
  for i := 0 to FDataSets.Count - 1 do
      if FDataSets[i].Enabled and not FDataSets[i].isEmpty and
         (FDataSets[i].Weighting <> wmUniform) then
         FProgressIsWeighted := true;

  FRunner := TFitRunner.Create (FEngine, selectedOptimizer,
                                maxIterations, tolerance,
                                fitProgress, fitComplete,
                                chkPolish.IsChecked);
  FRunner.Start;
end;


procedure TfrmMain.btnCancelClick(Sender: TObject);
begin
  { One Cancel button, two things it can be stopping. A profile run reaches the
    engine through the same cancelFit, so the only difference is which runner is
    told - and profiling stops at the end of the parameter in flight rather than
    mid-walk, because a half-walked profile would report "unbounded" for the side
    it never reached. }
  if FProfileRunning and (FProfileRunner <> nil) then
     begin
     lblProgress.Text  := 'Cancelling after this parameter...';
     btnCancel.Enabled := false;
     FProfileRunner.cancel;
     exit;
     end;

  { Spec S11.2c. A bootstrap stops after the replicate in flight, and unlike a
    profile it KEEPS what it collected: 60 replicates of 200 is a smaller sample,
    not a wrong one. Whether 60 is enough to quote an interval from is
    TBootstrapResult's decision, not this button's. }
  if FBootstrapRunning and (FBootstrapRunner <> nil) then
     begin
     lblProgress.Text  := 'Cancelling after this replicate...';
     btnCancel.Enabled := false;
     FBootstrapRunner.cancel;
     exit;
     end;

  if (FRunner = nil) or not FFitRunning then
     exit;
  lblProgress.Text := 'Cancelling...';
  btnCancel.Enabled := false;
  FRunner.cancel;
end;


{ Marshalled onto the main thread by TFitRunner. }
{ The number reported here is whatever the optimizer is MINIMISING, which under
  any weighting mode is the weighted sum of squares - not the unweighted figure
  the Results pane leads with. Saying just "sum of squares" invited a direct
  comparison between the two, which is how a run that was sitting exactly on its
  starting value looked like an improvement. }
procedure TfrmMain.fitProgress (iteration : integer; currentValue : double);
begin
  if FProgressIsWeighted then
     lblProgress.Text := Format ('Iteration %d, weighted sum of squares %.6g',
                                 [iteration, currentValue])
  else
     lblProgress.Text := Format ('Iteration %d, sum of squares %.6g',
                                 [iteration, currentValue]);
end;


procedure TfrmMain.fitComplete (fitResult : TFitResult);
var
  concern : string;
begin
  FFitRunning := false;
  setRunningState (false);

  { Spec S11.1f. The workers have already exited - runFit tears the pool down
    before it returns - so the temporary project file has no readers left. Done
    first, and for a failed fit as much as a successful one, so a run that ends
    badly does not leave an .omex of the whole project in the temp directory. }
  discardWorkerProject;

  { Take ownership before the runner is freed on the next run. }
  FreeAndNil (FLastResult);
  FLastResult := FRunner.detachResult;
  fitResult   := FLastResult;

  if not fitResult.Succeeded then
     begin
     lblProgress.Text := 'Fit failed.';
     memResults.Lines.Text := fitResult.StatusMessage;
     showCorrelation (nil);
     tabWork.TabIndex := 2;
     ShowMessage (fitResult.StatusMessage);
     exit;
     end;

  FEngine.applyResultToParameters (fitResult);
  writeParametersToGrid;
  showResults (fitResult);
  showCorrelation (fitResult);

  { Spec S13.6. The list now has a per-set error share to show, which it cannot
    have known before the fit finished. }
  refreshDataSetList;

  { The parameter table now carries fitted values, so the preview redraws on
    the solution rather than the guesses. }
  refreshPlot;

  tabWork.TabIndex := 2;

  { A run can "succeed" (the optimizer returned) yet land on a poor solution -
    a stall at a bad local minimum reads as a flat model curve. The goodness-of-
    fit numbers say so, but they are easy to miss, so surface a suspect fit
    plainly rather than leave the user to spot a large SSR in small type. }
  concern := fitResult.qualityConcern;
  if concern <> '' then
     begin
     { Short on purpose. The strip at the foot of the form is a few hundred
       pixels wide and everything that used to be crammed into it is now in the
       Results pane, where it can be read and copied. }
     lblProgress.Text := 'Fit complete - worth checking, see the Results tab.';
     ShowMessage ('The fit finished. One or two things are worth a look:' +
                  sLineBreak + sLineBreak + concern + sLineBreak + sLineBreak +
                  'If the plotted curves do not track the data, try different initial ' +
                  'guesses (or "Reset to model"), review which parameters are ticked, ' +
                  'or widen their bounds, then run again.');
     end
  else
     lblProgress.Text := 'Fit complete - see the Results tab.';
end;


procedure TfrmMain.setRunningState (running : boolean);
begin
  btnRun.Enabled    := not running;
  btnCancel.Enabled := running;

  { Changing the model or the data underneath a running fit would corrupt it. }
  btnLoadModel.Enabled  := not running;
  btnApplyModel.Enabled := not running;
  btnImportCSV.Enabled  := not running;
  btnPasteData.Enabled  := not running;
  btnClearData.Enabled  := not running;
  grdParams.Enabled     := not running;
  grdData.Enabled       := not running;
  grdMapping.Enabled    := not running;
  cboOptimizer.Enabled  := not running;
  btnNew.Enabled        := not running;
  btnOpen.Enabled       := not running;

  { Spec S11.2c. Both post-fit analyses drive the same engine, so starting one
    while the other is running would have two threads leasing the same worker
    pool. }
  btnProfile.Enabled    := not running;
  btnBootstrap.Enabled  := not running;
  edtReplicates.Enabled := not running;

  { Re-reading these mid-run would change the sweep underneath the optimizer.
    Re-enabled by applyDatasetKind, which knows whether they apply at all. }
  if running then
     begin
     cboSteadyMethod.Enabled := false;
     chkPresimulate.Enabled  := false;
     edtStepEnd.Enabled      := false;
     edtStepPoints.Enabled   := false;
     edtSteadyTol.Enabled    := false;
     end
  else
     applyDatasetKind;
end;


procedure TfrmMain.showResults (fitResult : TFitResult);
var
  i, j, n  : integer;
  estimate : TParameterEstimate;
  lines    : TStringList;
  cov      : TArray<TArray<double>>;
  concern  : string;

  { A parameter x parameter matrix as a monospaced, copy-pasteable block: a
    header row of parameter ids, then one labelled row each. cellFmt is the
    per-cell format (it must set the field width so columns line up, e.g.
    '%14.4f'). Reads fitResult and lines from the enclosing scope. }
  procedure addLabelledMatrix (const heading : string;
                               const m : TArray<TArray<double>>;
                               const cellFmt : string);
  var
    rr, cc : integer;
    row    : string;
  begin
    lines.Add ('');
    lines.Add (heading);

    row := Format ('%-14s', ['']);   { blank corner cell over the row labels }
    for cc := 0 to fitResult.EstimateCount - 1 do
        row := row + Format ('%14s', [fitResult[cc].Id]);
    lines.Add (row);

    for rr := 0 to High (m) do
        begin
        row := Format ('%-14s', [fitResult[rr].Id]);
        for cc := 0 to High (m[rr]) do
            row := row + Format (cellFmt, [m[rr][cc]]);
        lines.Add (row);
        end;
  end;

begin
  { Ownership was taken in fitComplete; freeing here would destroy the very
    object being rendered. }
  lines := TStringList.Create;
  try
    { Anything that makes the fit suspect goes at the TOP of the report as well
      as into the pop-up. The pop-up cannot be copied out of, and this text is
      exactly what a user wants to paste into an email or a notebook when asking
      what went wrong. memResults is a memo, so it selects and copies. }
    concern := fitResult.qualityConcern;
    if concern <> '' then
       begin
       { "WORTH CHECKING" rather than "UNRELIABLE". The concerns this raises are
         advisory - an R-squared under a round-number threshold, or a search that
         used its whole budget - and on real biological data neither is
         necessarily wrong. Shouting "unreliable" at a perfectly ordinary fit
         teaches the user to ignore the banner, which costs them the one time it
         matters. }
       lines.Add ('*** WORTH CHECKING ***');
       lines.Add (concern);
       lines.Add ('');
       lines.Add ('If the plotted curves do not track the data, try different initial');
       lines.Add ('guesses (or "Reset to model"), review which parameters are ticked,');
       lines.Add ('or widen their bounds, then run again.');
       lines.Add (StringOfChar ('=', 66));
       lines.Add ('');
       end;

    { Spec S11.1c. A polish that did not happen gets said plainly and at the top,
      because the user ticked a box and did not get what they asked for. It is
      not an error, so it sits above the numbers rather than in the warning
      banner - the fit below is perfectly good, it is just one stage not two. }
    if fitResult.PolishSkippedReason <> '' then
       begin
       lines.Add ('--- Levenberg-Marquardt polish not run ---');
       lines.Add (fitResult.PolishSkippedReason);
       lines.Add (StringOfChar ('-', 66));
       lines.Add ('');
       end;

    lines.Add ('Optimizer      : ' + fitResult.OptimizerName);

    { Where this result started, when it was the second of two stages. Without
      it the report would present a Levenberg-Marquardt fit as though it had
      found this on its own, which would be a fair bit of undeserved credit. }
    if fitResult.PolishedFrom <> '' then
       lines.Add ('Polished from  : ' + fitResult.PolishedFrom);

    lines.Add ('Status         : ' + fitResult.StatusMessage);
    lines.Add (Format ('Converged      : %s', [BoolToStr (fitResult.Converged, True)]));

    { These three used to exist only in the one-line summary on lblProgress, at
      the very bottom of the form where there is no room to read them. They
      belong here, in the pane that can be scrolled and copied. For a population
      method "iterations" means generations, which is worth saying rather than
      leaving the user to wonder why the count is so small. }
    if (fitResult.OptimizerName = optimizerKindToString (okParticleSwarm)) or
       (fitResult.OptimizerName = optimizerKindToString (okDifferentialEvolution)) then
       lines.Add (Format ('Generations    : %d', [fitResult.Iterations]))
    else
       lines.Add (Format ('Iterations     : %d', [fitResult.Iterations]));
    lines.Add (Format ('Evaluations    : %d', [fitResult.Evaluations]));
    lines.Add (Format ('Elapsed        : %.2f s', [fitResult.ElapsedMs / 1000]));

    { Spec S11.1f. Whether this run used worker processes, and if not, why not.
      Reported rather than left to be inferred from the clock: a user who ticked
      "use worker processes" and watched a fit take four minutes deserves to know
      whether it used them, and a fit the engine judged too short to bother with
      should say so instead of looking like the setting was ignored. }
    if FEngine.ProcessPoolNote <> '' then
       lines.Add ('Parallel       : ' + FEngine.ProcessPoolNote);

    lines.Add ('');
    lines.Add (Format ('Observations   : %d   (%d degrees of freedom)',
                       [fitResult.ObservationCount, fitResult.DegreesOfFreedom]));
    lines.Add (Format ('Sum of squares : %.8g   (unweighted, in data units)',
                       [fitResult.SumOfSquares]));

    { Spec S13.6. Shown only when weighting actually made a difference. With
      uniform weights the two are the same number and printing both would only
      invite the question of why. When they differ, the weighted one is what the
      optimizer minimised, and saying so is the whole point. }
    if fitResult.weightingChangedTheObjective then
       lines.Add (Format ('  weighted     : %.8g   (what the optimizer minimised)',
                          [fitResult.WeightedSumOfSquares]));

    { Chi-square and AIC are only statistics when there are degrees of freedom
      left. Fitting 116 parameters to 110 observations - which is B2 as published,
      and precisely what the global optimizers are for - leaves none, and
      DegreesOfFreedom is clamped to 1 to avoid dividing by zero. Printing
      "weighted SSR / 1 degrees of freedom" then yields a number that looks like a
      reduced chi-square and is not one. }
    if fitResult.HasDegreesOfFreedom then
       lines.Add (Format ('Chi-square     : %.8g  (weighted SSR / %d degrees of freedom)',
                          [fitResult.ChiSquare, fitResult.DegreesOfFreedom]))
    else
       lines.Add (Format ('Chi-square     : not meaningful - %d parameters were fitted ' +
                          'to %d observations,' + sLineBreak +
                          '                 so there are no degrees of freedom left.',
                          [fitResult.EstimateCount, fitResult.ObservationCount]));

    lines.Add (Format ('RMSE           : %.6g', [fitResult.RMSE]));
    lines.Add (Format ('R-squared      : %.6f', [fitResult.RSquared]));

    if not fitResult.HasDegreesOfFreedom then
       lines.Add ('                 (with at least as many parameters as data points, ' +
                  'a high R-squared' + sLineBreak +
                  '                  is expected and says little about the model)');

    { Same reasoning for AIC: it penalises parameter count, but the penalty term
      stops being a correction once k reaches n. AICc already declines to appear
      in that case, needing n - k - 1 > 0; AIC did not, so it is held back here. }
    if fitResult.HasInformationCriteria and fitResult.HasDegreesOfFreedom then
       begin
       lines.Add (Format ('AIC            : %.6g', [fitResult.AIC]));
       if not IsNan (fitResult.AICc) then
          lines.Add (Format ('AICc           : %.6g', [fitResult.AICc]));
       end;
    { Spec S13.5. The per-dataset breakdown sits ABOVE the parameter table and
      below the headline figures, because without it a healthy-looking total
      hides one dataset fitting badly - the most likely failure mode of a
      multi-dataset fit. Empty for a single-dataset fit, where it would only
      repeat the numbers just above.

      Share is a decomposition of the sum of squares reported above: the per-set
      figures add up to it exactly. }
    if Length (fitResult.DataSetStats) > 0 then
       begin
       lines.Add ('');
       lines.Add (Format ('%-20s %7s %14s %12s %9s',
                          ['Data set', 'Points', 'Sum of squares', 'RMSE', 'Share']));
       lines.Add (StringOfChar ('-', 66));
       for i := 0 to High (fitResult.DataSetStats) do
           lines.Add (Format ('%-20s %7d %14.6g %12.5g %8.1f%%',
                              [fitResult.DataSetStats[i].Name,
                               fitResult.DataSetStats[i].PointCount,
                               fitResult.DataSetStats[i].SumOfSquares,
                               fitResult.DataSetStats[i].RMSE,
                               fitResult.DataSetStats[i].Share]));
       end;

    lines.Add ('');
    lines.Add (Format ('Observations   : %d', [fitResult.ObservationCount]));
    lines.Add (Format ('Iterations     : %d', [fitResult.Iterations]));
    lines.Add (Format ('Simulations    : %d', [fitResult.Evaluations]));
    lines.Add (Format ('Elapsed        : %.2f s', [fitResult.ElapsedMs / 1000]));
    lines.Add ('');
    { Header uses the same field widths as the data rows below, so each title
      sits over its (right-aligned) number column. }
    lines.Add (Format ('%-18s %13s   %13s   %13s',
                       ['Parameter', 'Initial', 'Fitted', 'Std error']));
    lines.Add (StringOfChar ('-', 64));

    for i := 0 to fitResult.EstimateCount - 1 do
        begin
        estimate := fitResult[i];
        if estimate.HasStandardError then
           lines.Add (Format ('%-18s %13.6g   %13.6g   %13.6g',
                      [estimate.Id, estimate.InitialGuess, estimate.FittedValue,
                       estimate.StandardError]))
        else
           lines.Add (Format ('%-18s %13.6g   %13.6g   %13s',
                      [estimate.Id, estimate.InitialGuess, estimate.FittedValue,
                       'n/a']));
        end;

    { The correlation matrix is also shown as a grid on the Results tab, but
      only here can it (and the covariance it implies) be selected and copied. }
    if fitResult.HasCorrelation then
       begin
       addLabelledMatrix ('Correlation matrix', fitResult.Correlation, '%14.4f');

       { Covariance rebuilt from the correlation and the per-parameter standard
         errors: cov[i,j] = corr[i,j] * se[i] * se[j], so the diagonal is
         se[i]^2. Both derive from the same LM covariance, so a correlation
         matrix never exists without the standard errors it needs here. }
       n := fitResult.EstimateCount;
       SetLength (cov, n, n);
       for i := 0 to n - 1 do
           for j := 0 to n - 1 do
               cov[i][j] := fitResult.Correlation[i][j]
                            * fitResult[i].StandardError * fitResult[j].StandardError;
       addLabelledMatrix ('Covariance matrix', cov, '%14.6g');
       end;

    if fitResult.OptimizerName <> 'Levenberg-Marquardt' then
       begin
       lines.Add ('');
       lines.Add ('Standard errors are covariance-based and come from ' +
                  'Levenberg-Marquardt only (spec Q2).');
       end;

    memResults.Lines.Assign (lines);
  finally
    lines.Free;
  end;
end;


{ FR-18b. Renders the correlation matrix as a labelled grid, or explains its
  absence. grdCorrelation's columns are built here because their count is the
  number of fitted parameters, only known at run time. }
procedure TfrmMain.showCorrelation (fitResult : TFitResult);
var
  n, need, i, j : integer;
  col           : TColumn;
begin
  { Columns are grown and reused, never freed. Destroying a TColumn of a grid
    that has been realised (styled and shown - which grdCorrelation has been, on
    the Results tab, the moment a fit completes) crashes inside FMX's column
    destructor. So the pool only ever grows - by at most the number of fitted
    parameters, which is small - and columns not needed this time are hidden. }
  if (fitResult = nil) or not fitResult.HasCorrelation then
     n := 0
  else
     n := fitResult.EstimateCount;

  if n > 0 then
     need := n + 1     { a label column plus one per parameter }
  else
     need := 0;

  grdCorrelation.BeginUpdate;
  try
    { Clear the cells before reshaping, so nothing references a column that is
      about to change role. }
    grdCorrelation.RowCount := 0;

    while grdCorrelation.ColumnCount < need do
          begin
          col := TStringColumn.Create (grdCorrelation);
          col.Parent := grdCorrelation;
          end;

    for i := 0 to grdCorrelation.ColumnCount - 1 do
        begin
        col := grdCorrelation.Columns[i];
        col.Visible := i < need;
        if i = 0 then
           begin col.Header := ''; col.Width := 90; end
        else if i < need then
           begin col.Header := fitResult[i - 1].Id; col.Width := 80; end;
        end;

    if n = 0 then
       begin
       if (fitResult <> nil) and (fitResult.OptimizerName <> 'Levenberg-Marquardt') then
          lblCorrelation.Text := 'Parameter correlation matrix - not available ' +
                                 '(Levenberg-Marquardt only).'
       else
          lblCorrelation.Text := 'Parameter correlation matrix - not available.';
       exit;
       end;

    lblCorrelation.Text := 'Parameter correlation matrix';
    grdCorrelation.RowCount := n;
    for i := 0 to n - 1 do
        begin
        grdCorrelation.Cells[0, i] := fitResult[i].Id;
        for j := 0 to n - 1 do
            grdCorrelation.Cells[j + 1, i] := Format ('%.3f', [fitResult.Correlation[i][j]]);
        end;
  finally
    grdCorrelation.EndUpdate;
  end;
end;


{ Any edit to the model, the data or the parameter table invalidates the last
  fit, so the results are dropped and the preview goes back to the guesses. }
procedure TfrmMain.discardFitResults;
begin
  FParameters.clearResults;
  FreeAndNil (FLastResult);
  memResults.Lines.Clear;
  showCorrelation (nil);
end;


procedure TfrmMain.btnResetParamsClick(Sender: TObject);
begin
  { FR-19. Back to the values the model was loaded with, guesses included. }
  resetGuessesToModel;
end;


// ---------------------------------------------------------------------------
// Profile likelihood (spec S11.2)
// ---------------------------------------------------------------------------

procedure TfrmMain.btnProfileClick(Sender: TObject);
var
  ids    : TArray<string>;
  i      : integer;
  opts   : TProfileOptions;
  text   : string;
  steps  : integer;
  kind   : TOptimizerKind;
  errMsg : string;
begin
  if FProfileRunning or FFitRunning then
     exit;

  if FLastResult = nil then
     begin
     ShowMessage ('Run a fit first. A profile measures how much worse the fit ' +
                  'gets as each parameter is moved away from its fitted value, ' +
                  'so there has to be a fitted value to move away from.');
     exit;
     end;

  readGridIntoParameters;

  SetLength (ids, 0);
  for i := 0 to FParameters.Count - 1 do
      if FParameters[i].Fit then
         begin
         SetLength (ids, Length (ids) + 1);
         ids[High (ids)] := FParameters[i].Id;
         end;

  if Length (ids) = 0 then
     begin
     ShowMessage ('No parameters are ticked, so there is nothing to profile.');
     exit;
     end;

  { The inner optimizer. Levenberg-Marquardt where it is admissible, because each
    step warm-starts from the last and is then a short local refinement; a
    profile is two dozen of them per parameter, and the difference between LM and
    a search method there is seconds against minutes. Nelder-Mead is the fallback
    for an under-determined problem, where LM cannot run at all. }
  if FEngine.readyToFit (okLevenbergMarquardt, errMsg) then
     kind := okLevenbergMarquardt
  else
     kind := okNelderMead;

  { Spec S11.2a. From the project's own settings, not the compiled-in defaults, so
    re-opening a project offers what it was last profiled with. }
  opts.Confidence    := FProfileSettings.Confidence;
  opts.StepsEachSide := FProfileSettings.StepsEachSide;
  opts.RefineSteps   := FProfileSettings.RefineSteps;
  opts.StopFactor    := FProfileSettings.StopFactor;

  steps := opts.StepsEachSide;
  text  := IntToStr (steps);

  { The cost is stated in the prompt rather than left to be discovered, because
    it is the one number that decides whether this is a coffee break. }
  if not InputQuery (Format ('Profile %d parameter(s)', [Length (ids)]),
                     Format ('Points either side of each fitted value - each one ' +
                             're-fits everything else, so this is %d x 2 x N fits',
                             [Length (ids)]),
                     text) then
     exit;

  if not TryStrToInt (Trim (text), steps) or (steps < 2) then
     begin
     ShowMessage ('Give a number of 2 or more. Twelve is a reasonable default; ' +
                  'fewer is faster and coarser.');
     exit;
     end;
  opts.StepsEachSide := steps;

  { Remembered on the project, so saving records it and re-opening offers it. }
  FProfileSettings.StepsEachSide := steps;
  Dirty := true;

  FreeAndNil (FProfiles);
  FreeAndNil (FProfileRunner);

  FProfileRunning := true;
  setRunningState (true);
  btnCancel.Enabled := true;
  lblProgress.Text  := 'Profiling...';

  { The lower pane switches itself to the profile view, so the curves appear
    where the user is already looking rather than behind a combo they would have
    to know to change. }
  selectLowerView (lpvProfile, -1);

  FProfileRunner := TProfileRunner.Create (FEngine, FLastResult, ids, kind,
                                           200, 1E-8, opts,
                                           profileProgress, profileDone,
                                           profileAllDone);
  FProfileRunner.Start;
end;


{ Spec S11.2c. }
procedure TfrmMain.btnBootstrapClick(Sender: TObject);
var
  opts    : TBootstrapOptions;
  reps    : integer;
  kind    : TOptimizerKind;
  errMsg  : string;
  fitted  : integer;
  i       : integer;
begin
  if FProfileRunning or FFitRunning or FBootstrapRunning then
     exit;

  if FLastResult = nil then
     begin
     ShowMessage ('Run a fit first. A bootstrap reshuffles the residuals THIS ' +
                  'fit left behind, so there has to be a fit to take them from.');
     exit;
     end;

  { Spec S11.1f. Explicitly, even though the engine refuses a pool for a
    replicate on its own (see processPoolWanted): a replicate fits resampled
    observations that exist only in memory, so a worker loading a project file
    would compute costs against the REAL data and every check in the handshake
    would pass. Two guards, because the failure is silent and produces a
    plausible interval. }
  discardWorkerProject;

  readGridIntoParameters;

  fitted := 0;
  for i := 0 to FParameters.Count - 1 do
      if FParameters[i].Fit then
         Inc (fitted);

  if fitted = 0 then
     begin
     ShowMessage ('No parameters are ticked, so there is nothing to put a ' +
                  'confidence interval on.');
     exit;
     end;

  if not TryStrToInt (Trim (edtReplicates.Text), reps) or (reps < 1) then
     begin
     ShowMessage ('Replicates must be a whole number of 1 or more.');
     edtReplicates.SetFocus;
     exit;
     end;

  { Said plainly rather than left to be discovered. Below 20 the run still
    produces useful statistics - a mean, a spread, a bias - but no interval, and
    a user who asked for 10 and got no confidence interval would reasonably
    assume something had failed. }
  if reps < MinimumUsableReplicates then
     if MessageDlg (Format ('%d replicates is below the %d needed before a ' +
                            'confidence interval means anything - the 2.5th ' +
                            'percentile of %d draws is essentially the smallest ' +
                            'one.' + sLineBreak + sLineBreak +
                            'The run will still report the spread and the bias, ' +
                            'just no interval. Continue?',
                            [reps, MinimumUsableReplicates, reps]),
                    TMsgDlgType.mtWarning, [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo],
                    0) <> mrYes then
        exit;

  { What this costs, WITHOUT pretending to a number nobody can know yet.

    This dialog used to say "the fit just run took N seconds, so expect N x
    replicates". That was wrong, and wrong by a large factor in the common case.
    A replicate is NOT a repeat of the fit just run: it warm-starts from the point
    estimate rather than from the user's guesses, and it uses Levenberg-Marquardt
    or Nelder-Mead rather than whatever ran before - see the choice made twenty
    lines below, which is the very thing that makes a bootstrap affordable. A
    38-second differential-evolution fit predicted "2.1 hours" for two hundred
    short local refinements.

    Nothing available before the run fixes that. The per-replicate cost depends on
    how many refinement steps each resampled dataset needs, which is a property of
    the resampling and cannot be read off anything here. So the honest thing is to
    say what IS known - the shape of the work and how to stop it - and let the
    measured estimate appear in the progress line once there are replicates to
    measure (see bootstrapTimeLeft). }
  if reps >= ReplicatesWorthWarningAbout then
     if MessageDlg (Format ('This runs %d more fits.' + sLineBreak + sLineBreak +
                            'Each one starts from the values just fitted, so it ' +
                            'is a short refinement rather than a repeat of the ' +
                            'fit you just ran - usually much quicker than that ' +
                            'fit, though how much quicker cannot be known until ' +
                            'a few have finished. The progress line will show a ' +
                            'measured estimate once it can.' + sLineBreak +
                            sLineBreak +
                            'Cancel stops it early and keeps the replicates ' +
                            'already done. Continue?',
                            [reps]),
                    TMsgDlgType.mtConfirmation,
                    [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo], 0) <> mrYes then
        exit;

  { The same choice profiling makes, for the same reason: each replicate
    warm-starts from the point estimate, so where Levenberg-Marquardt is
    admissible it is a short refinement rather than a fresh search. }
  if FEngine.readyToFit (okLevenbergMarquardt, errMsg) then
     kind := okLevenbergMarquardt
  else
     kind := okNelderMead;

  opts            := FBootstrapSettings;
  opts.Replicates := reps;

  { Remembered on the project, so saving records it and re-opening offers it. }
  FBootstrapSettings.Replicates := reps;
  Dirty := true;

  FreeAndNil (FBootstrap);
  FreeAndNil (FBootstrapRunner);
  SetLength (FPickedParameters, 0);
  rebuildPlotViewList;      { the old parameter entries no longer refer to anything }

  FBootstrapRunning := true;
  setRunningState (true);
  btnCancel.Enabled := true;
  lblProgress.Text  := 'Bootstrapping...';

  { Started here rather than inside the runner: what the user is waiting for is
    wall-clock time from pressing the button, which includes anything the run does
    before the first replicate. }
  FBootstrapWatch := TStopwatch.StartNew;

  { The lower pane switches itself, so the distributions appear where the user is
    already looking rather than behind a combo they would have to know to
    change - the same thing profiling does. }
  { The list has no bootstrap entries until one exists; filled in when it does. }

  FBootstrapRunner := TBootstrapRunner.Create (FEngine, FLastResult, kind,
                                               200, 1E-8, opts,
                                               bootstrapProgress,
                                               bootstrapAllDone);
  FBootstrapRunner.Start;
end;


{ How long is left, from the replicates ALREADY DONE.

  This is the honest estimate and it costs nothing to make. A replicate is a short
  refinement warm-started from the point estimate, and nothing known before the run
  predicts how short - not the original fit's duration, which was a different
  optimizer starting from somewhere else entirely. So the number is measured rather
  than guessed, and it sharpens as the run goes on.

  Blank until two replicates are in: extrapolating a whole run from a single sample
  produces a figure that swings wildly over the first few updates, which reads as
  the tool not knowing what it is doing - and it does not, yet. }
function TfrmMain.bootstrapTimeLeft (replicate, total : integer) : string;
var
  perRep    : double;
  remaining : double;
begin
  result := '';
  if (replicate < 2) or (total <= replicate) then
     exit;

  perRep    := FBootstrapWatch.Elapsed.TotalSeconds / replicate;
  remaining := perRep * (total - replicate);

  if remaining < 45 then
     result := 'under a minute left'
  else if remaining < 3600 then
     result := Format ('about %.0f min left', [remaining / 60])
  else
     result := Format ('about %.1f hours left', [remaining / 3600]);
end;


procedure TfrmMain.bootstrapProgress (replicate, total, failed : integer);
var
  left : string;
begin
  { The failure count is only shown once there is one. A permanent "0 failed"
    invites the reader to stop noticing the number, which is exactly when it
    starts mattering. }
  left := bootstrapTimeLeft (replicate, total);
  if left <> '' then
     left := ', ' + left;

  if failed = 0 then
     lblProgress.Text := Format ('Bootstrapping: replicate %d of %d%s',
                                 [replicate, total, left])
  else
     lblProgress.Text := Format ('Bootstrapping: replicate %d of %d, %d discarded%s',
                                 [replicate, total, failed, left]);
end;


procedure TfrmMain.bootstrapAllDone (cancelled : boolean);
var
  err : string;
begin
  FBootstrapRunning := false;
  setRunningState (false);

  err := '';
  if FBootstrapRunner <> nil then
     begin
     FBootstrap := FBootstrapRunner.detachResult;
     err        := FBootstrapRunner.Error;
     end;

  if FBootstrap = nil then
     begin
     lblProgress.Text := 'Bootstrap failed.';
     if err = '' then
        err := 'The bootstrap could not be started.';
     ShowMessage (err);
     exit;
     end;

  if cancelled then
     lblProgress.Text := Format ('Bootstrap cancelled - the %d replicates ' +
                                 'already finished are kept.',
                                 [FBootstrap.Succeeded])
  else
     lblProgress.Text := 'Bootstrap complete - see the Results tab and the lower plot.';

  { The view list gains one entry per parameter now there is a bootstrap to
    look at, and jumps to the overlaid view so the result appears where the user
    is already looking. }
  rebuildPlotViewList;
  selectLowerView (lpvBootstrapAll, -1);

  showBootstrapReport;
  refreshPlot;
end;


{ Rewrites the Results pane as a bootstrap report.

  Verbose for the same reason the profile report is: "0.39043 .. 0.40146" does
  not say what kind of interval it is, at what level, or what assumption it
  rests on, and a reader who did not write this code cannot reconstruct any of
  that from the figures. Stated once at the top, not per parameter. }
procedure TfrmMain.showBootstrapReport;
var
  i     : integer;
  s     : TBootstrapStat;
  lines : TStringList;
  anyInterval : boolean;
  anyAtBound  : boolean;
  anyBias     : boolean;
begin
  if FBootstrap = nil then
     exit;

  lines := TStringList.Create;
  try
    lines.Add ('BOOTSTRAP CONFIDENCE INTERVALS');
    lines.Add ('');
    lines.Add (Format ('Each of %d synthetic datasets was built by reshuffling this fit''s',
                       [FBootstrap.Requested]));
    lines.Add ('own residuals around its fitted curve, and then fitted from scratch.');
    lines.Add ('The spread of the answers is what is reported below: if the experiment');
    lines.Add ('were repeated, this is roughly how much each parameter would move.');
    lines.Add ('');
    lines.Add (Format ('  replicates asked for   %d', [FBootstrap.Requested]));
    lines.Add (Format ('  replicates usable      %d', [FBootstrap.Succeeded]));
    if FBootstrap.Failed > 0 then
       lines.Add (Format ('  replicates discarded   %d  (did not converge, or ' +
                          'returned a value that was not a number)',
                          [FBootstrap.Failed]));
    lines.Add (Format ('  resampling seed        %d  (the same seed reproduces ' +
                       'these intervals exactly)', [FBootstrap.Seed]));
    if FBootstrap.Inflation > 1.0 then
       lines.Add (Format ('  residuals widened by   x%.4f  (a fit absorbs some of ' +
                          'its own noise; this puts it back)',
                          [FBootstrap.Inflation]));
    if FBootstrap.Cancelled then
       lines.Add ('  THIS RUN WAS CANCELLED - the replicates that finished are ' +
                  'all that is here.');
    lines.Add ('');

    anyInterval := false;
    anyAtBound  := false;
    anyBias     := false;

    lines.Add (Format ('%-16s %14s %12s %26s', ['parameter', 'fitted', 'std dev',
                                                'interval']));
    lines.Add (StringOfChar ('-', 72));

    for i := 0 to FBootstrap.ParameterCount - 1 do
        begin
        s := FBootstrap.statFor (i);

        if s.HasInterval then
           begin
           anyInterval := true;
           lines.Add (Format ('%-16s %14.6g %12.4g   %11.6g .. %-11.6g',
                      [s.Id, s.PointEstimate, s.StdDev, s.Lower, s.Upper]));
           end
        else
           lines.Add (Format ('%-16s %14.6g %12.4g   %s',
                      [s.Id, s.PointEstimate, s.StdDev,
                       Format ('no interval - only %d usable replicates',
                               [s.SampleCount])]));

        { Two things that make an interval misleading rather than merely wide,
          reported against the parameter they apply to rather than buried in a
          footnote. }
        if (s.SampleCount > 0) and (s.AtBoundCount * 4 >= s.SampleCount) then
           begin
           anyAtBound := true;
           lines.Add (Format ('%-16s   %d of %d replicates stopped ON A BOUND - ' +
                              'this interval describes the limit, not the data.',
                              ['', s.AtBoundCount, s.SampleCount]));
           end;

        if (s.StdDev > 0) and (Abs (s.Bias) > 0.5 * s.StdDev) then
           begin
           anyBias := true;
           lines.Add (Format ('%-16s   bias %+.4g, which is large next to the ' +
                              'spread - the interval is probably in the wrong place.',
                              ['', s.Bias]));
           end;
        end;

    lines.Add ('');

    if anyInterval then
       begin
       lines.Add (Format ('The intervals are %.0f%% PERCENTILE intervals: the ' +
                          'middle %.0f%% of the',
                          [FBootstrap.Confidence * 100,
                           FBootstrap.Confidence * 100]));
       lines.Add ('replicates, read off directly. They are not forced to be');
       lines.Add ('symmetric about the fitted value, and a lopsided one is telling you');
       lines.Add ('something real about the parameter.');
       lines.Add ('');
       lines.Add ('ON THE PLOT: choose "Bootstrap: <parameter>" in the view list under the');
       lines.Add ('lower plot to see one parameter in its own units. The thick black');
       lines.Add ('vertical line is the fitted value and the two thinner black vertical');
       lines.Add ('lines either side of it are the ends of the interval quoted above.');
       lines.Add ('"Bootstrap: all (relative)" overlays every parameter instead, each');
       lines.Add ('divided by its own fitted value, so the single black line at 1.0 is');
       lines.Add ('every fitted value at once and the widths are directly comparable.');
       lines.Add ('');
       lines.Add (Format ('A %.0f%% confidence interval does NOT mean there is a %.0f%% ' +
                          'probability that',
                          [FBootstrap.Confidence * 100,
                           FBootstrap.Confidence * 100]));
       lines.Add (Format ('this particular interval contains the true value. It means ' +
                          'that intervals', []));
       lines.Add (Format ('built this way contain it %.0f%% of the time.',
                          [FBootstrap.Confidence * 100]));
       end
    else
       begin
       lines.Add (Format ('NO CONFIDENCE INTERVALS ARE REPORTED. Below %d usable ' +
                          'replicates the',
                          [MinimumUsableReplicates]));
       lines.Add ('percentiles would be reading their own extreme values, so the');
       lines.Add ('numbers would describe the sample size rather than the data.');
       lines.Add ('Re-run with more replicates.');
       end;

    lines.Add ('');
    lines.Add ('Caveats, in order of how often they bite:');
    lines.Add ('');
    lines.Add ('  1. Resampling assumes the scatter is the same at every point of an');
    lines.Add ('     observable once weighted. Where the noise genuinely grows with');
    lines.Add ('     the value, these intervals are too wide at the quiet end and too');
    lines.Add ('     narrow at the loud end.');
    lines.Add ('');
    lines.Add ('  2. Every replicate started from the fitted values, so this measures');
    lines.Add ('     the basin the fit found. A bootstrap cannot discover that a better');
    lines.Add ('     optimum exists somewhere else, and does not claim to.');
    lines.Add ('');
    lines.Add ('  3. One parameter at a time. These are not a joint confidence region,');
    lines.Add ('     and correlated parameters will each look better determined than');
    lines.Add ('     the pair of them together is.');
    lines.Add ('');
    lines.Add ('  4. On a small dataset a bootstrap runs slightly narrow - measured at');
    lines.Add ('     6-9% on a 50-observation test problem, closing as observations');
    lines.Add ('     grow. Treat a borderline interval as borderline.');

    if anyAtBound then
       begin
       lines.Add ('');
       lines.Add ('  5. Replicates stopped on a bound, flagged above. Widen the bound and');
       lines.Add ('     re-run, or accept that the interval is reporting your limit.');
       end;

    if anyBias then
       begin
       lines.Add ('');
       lines.Add ('  A large bias was flagged above. That usually means the optimizer is');
       lines.Add ('  not reliably finding the same optimum on each replicate, rather than');
       lines.Add ('  anything about the data.');
       end;

    memResults.Lines.Assign (lines);
    memResults.GoToTextBegin;
  finally
    lines.Free;
  end;

  tabWork.ActiveTab := tbResults;
end;


{ Spec S11.2c and plotting-requirements.md S4. One histogram per parameter,
  overlaid on shared axes.

  Drawn as a STEP OUTLINE - a single polyline tracing the top of the bins - not
  as filled bars. The plotting component has no fill primitive today (see
  plotting-requirements.md S2.2), and for overlaid distributions an outline is
  the better picture anyway: filled bars occlude one another and need
  transparency before two of them can be read at all.

  X is the parameter divided by its own fitted value, exactly as the profile view
  normalises, because parameters spanning 0.29 to 14336 cannot otherwise share an
  axis. Bins are computed ONCE over the pooled normalised draws and shared by
  every parameter: different bin widths per curve would make one distribution
  look narrower than another for reasons that have nothing to do with the data. }
{ The bootstrap distributions.

  onlyParameter >= 0 is one parameter in its OWN units, and is delegated to
  drawBootstrapOne so that the single view and the small-multiples grid cannot
  drift apart - they are the same picture at two sizes.

  onlyParameter < 0 is every parameter overlaid, and is what the rest of this
  routine does. Those are normalised to their own fitted values, because in model
  units a parameter at 0.29 and one at 14336 have no shared axis; the ratio axis
  is what makes "which of these is better determined than which" answerable at a
  glance. }
procedure TfrmMain.drawBootstrap (onlyParameter : integer);
var
  i, k       : integer;
  draws      : TArray<double>;
  pooled     : TArray<double>;
  edges      : TArray<double>;
  counts     : TArray<integer>;
  series     : TPlotSeries;
  colour     : TAlphaColor;
  lo, hi     : double;
  bins       : integer;
  normalised : boolean;
  anyScaled  : boolean;
  peak       : double;
  frac       : double;
  usable     : integer;

  { A vertical line at x, from the axis to the tallest bar. Two points, no
    markers.

    Black and SOLID, at a width chosen against the grid rather than picked by
    eye: the component's major grid lines are grey, solid, width 1.0
    (TGridStyle's constructor), which is exactly what the first version of these
    lines was - grey and 1.0 - so they read as part of the grid. Black at 2.5 and
    1.5 cannot. Dashes were the other half of the problem and are gone; a dashed
    line next to a grid is a grid line to most eyes. }
  procedure addReferenceLine (x, top, width : double; const name : string);
  var
    line : TPlotSeries;
  begin
    line := TPlotSeries.Create (name, TAlphaColors.Black, false);
    line.SeriesKind    := skSimulation;
    line.LineVisible   := true;
    line.LineColor     := TAlphaColors.Black;
    line.LineWidth     := width;
    line.LineStyle     := ltSolid;
    line.MarkerVisible := false;
    line.ShowInLegend  := true;
    line.AddXY (x, 0);
    line.AddXY (x, top);
    plotResiduals.AddSeries (line);
  end;

begin
  { One parameter is the other view. Delegated rather than duplicated. }
  if onlyParameter >= 0 then
     begin
     drawBootstrapOne (plotResiduals, onlyParameter);
     if (FBootstrap <> nil) and (onlyParameter < FBootstrap.ParameterCount) then
        lblPlotStatus.Text := bootstrapStatusFor (onlyParameter);
     exit;
     end;

  plotResiduals.ChartTitle.Text := 'Bootstrap distributions';
  plotResiduals.YAxisTitle.Text := 'fraction of replicates';

  { Off for the same reason as the profile view: the draws cluster near 1.0, and
    forcing zero onto the x axis squeezes every distribution into a sliver. }
  plotResiduals.OriginOnAxis := false;

  if (FBootstrap = nil) or (FBootstrap.ParameterCount = 0) then
     begin
     lblPlotStatus.Text := 'No bootstrap yet - press "Bootstrap..." on the Results tab.';
     plotResiduals.XAxisTitle.Text := '';
     exit;
     end;

  { One pass to pool the draws, so every distribution shares one set of bins -
    otherwise the shapes are not comparable, which is the entire point here. }
  SetLength (pooled, 0);
  anyScaled := false;
  usable    := 0;
  for i := 0 to FBootstrap.ParameterCount - 1 do
      begin
      draws := FBootstrap.scaledDraws (i, normalised);
      if Length (draws) = 0 then
         continue;
      Inc (usable);
      if normalised then
         anyScaled := true;
      for k := 0 to High (draws) do
          begin
          SetLength (pooled, Length (pooled) + 1);
          pooled[High (pooled)] := draws[k];
          end;
      end;

  if usable = 0 then
     begin
     lblPlotStatus.Text := 'The bootstrap produced no usable replicates.';
     exit;
     end;

  if anyScaled then
     plotResiduals.XAxisTitle.Text := 'parameter / fitted value'
  else
     { A parameter whose fitted value is zero has no ratio, so the axis is in
       model units and must not be labelled as though it were a ratio. }
     plotResiduals.XAxisTitle.Text := 'parameter value';

  TArray.Sort<double> (pooled);
  lo    := pooled[0];
  hi    := pooled[High (pooled)];
  bins  := freedmanDiaconisBinCount (pooled);
  edges := binEdges (lo, hi, bins);

  TColorManager.ResetCycle;

  for i := 0 to FBootstrap.ParameterCount - 1 do
      begin
      draws := FBootstrap.scaledDraws (i, normalised);
      if Length (draws) = 0 then
         continue;

      colour := TColorManager.NextColor;
      counts := binCounts (draws, edges);

      series := TPlotSeries.Create (FBootstrap.Ids[i], colour, false);
      series.SeriesKind    := skSimulation;
      series.LineVisible   := true;
      series.LineColor     := colour;
      series.LineWidth     := 2.0;
      series.MarkerVisible := false;

      { The step outline. Two points per bin - up at the left edge, across at
        the bin height - plus a closing point back down to zero, so the shape
        reads as a distribution sitting on the axis rather than as a line
        wandering off. Heights are FRACTIONS of the replicate count, so asking
        for 200 replicates instead of 60 does not change the picture. }
      series.AddXY (edges[0], 0);
      for k := 0 to High (counts) do
          begin
          frac := counts[k] / Length (draws);
          series.AddXY (edges[k],     frac);
          series.AddXY (edges[k + 1], frac);
          end;
      series.AddXY (edges[High (edges)], 0);

      plotResiduals.AddSeries (series);
      end;

  { The point estimate. Every distribution is normalised to its own fitted
    value, so they all share this one reference at x = 1 - thin and black, the
    same convention the profile threshold line uses. Drawn only when the axis
    really is a ratio; in model units there is no single line to draw. }
  if not anyScaled then
     exit;

  peak := 0;
  for i := 0 to FBootstrap.ParameterCount - 1 do
      begin
      draws := FBootstrap.scaledDraws (i, normalised);
      if Length (draws) = 0 then
         continue;
      counts := binCounts (draws, edges);
      for k := 0 to High (counts) do
          if counts[k] / Length (draws) > peak then
             peak := counts[k] / Length (draws);
      end;

  addReferenceLine (1.0, peak, 2.5, 'fitted value');
end;


{ ONE parameter's bootstrap distribution, in that parameter's own units, into
  whichever plot it is given.

  Takes the plot as an argument rather than reaching for plotResiduals, so the
  single-parameter view has no privileged access to this drawing and a second
  caller cannot end up with its own copy of it. }
procedure TfrmMain.drawBootstrapOne (plot : TSkPlotPaintBox; index : integer);
var
  k      : integer;
  draws  : TArray<double>;
  edges  : TArray<double>;
  counts : TArray<integer>;
  series : TPlotSeries;
  colour : TAlphaColor;
  bins   : integer;
  peak   : double;
  frac   : double;
  s      : TBootstrapStat;

  { A vertical line at x, from the axis to the tallest bar. See the note in
    drawBootstrap: black and solid, at a weight that cannot be mistaken for the
    component's grey grid lines. }
  procedure addReferenceLine (x, top, width : double; const name : string);
  var
    line : TPlotSeries;
  begin
    line := TPlotSeries.Create (name, TAlphaColors.Black, false);
    line.SeriesKind    := skSimulation;
    line.LineVisible   := true;
    line.LineColor     := TAlphaColors.Black;
    line.LineWidth     := width;
    line.LineStyle     := ltSolid;
    line.MarkerVisible := false;
    line.ShowInLegend  := true;
    line.AddXY (x, 0);
    line.AddXY (x, top);
    plot.AddSeries (line);
  end;

begin
  plot.ClearSeries;
  plot.OriginOnAxis := false;

  if (FBootstrap = nil) or (index < 0) or (index >= FBootstrap.ParameterCount) then
     exit;

  s     := FBootstrap.statFor (index);
  draws := FBootstrap.sortedDraws (index);

  { Model units, never scaled - that is what this view is FOR. A fitted value of
    35 has to read as "35 give or take 4", not as "1.0 give or take 0.11". }
  plot.ChartTitle.Text := 'Bootstrap: ' + s.Id;
  plot.XAxisTitle.Text := s.Id;
  plot.YAxisTitle.Text := 'fraction of replicates';

  if Length (draws) = 0 then
     exit;

  bins   := freedmanDiaconisBinCount (draws);
  edges  := binEdges (draws[0], draws[High (draws)], bins);
  counts := binCounts (draws, edges);

  { Colour 1 of the palette, the same one the single view has always used, so
    switching between one plot and a grid of them does not repaint the data. }
  TColorManager.ResetCycle;
  colour := TColorManager.NextColor;

  series := TPlotSeries.Create (s.Id, colour, false);
  series.SeriesKind    := skSimulation;
  series.LineVisible   := true;
  series.LineColor     := colour;
  series.LineWidth     := 2.0;
  series.MarkerVisible := false;
  series.ShowInLegend  := true;

  { The step outline: two points per bin plus a closing point back to zero, so
    the shape sits on the axis instead of wandering off it. Heights are FRACTIONS
    of the replicate count, so 200 replicates and 60 give the same picture. }
  peak := 0;
  series.AddXY (edges[0], 0);
  for k := 0 to High (counts) do
      begin
      frac := counts[k] / Length (draws);
      if frac > peak then
         peak := frac;
      series.AddXY (edges[k],     frac);
      series.AddXY (edges[k + 1], frac);
      end;
  series.AddXY (edges[High (edges)], 0);
  plot.AddSeries (series);

  { The fitted value and the interval either side of it - the numbers this view
    exists to let someone read off. This is the one thing the overlaid view
    cannot show: there, every parameter's interval is a different width in ratio
    terms and eight pairs of bounds would be a thicket. }
  addReferenceLine (s.PointEstimate, peak, 2.5, 'fitted value');
  if s.HasInterval then
     begin
     { Named separately, and BOTH in the legend when there is one. The plot
       editor lists series by Name and the component saves styling keyed by name,
       so an unnamed series cannot be restyled and stores its styling under "".
       Legend membership is ShowInLegend and nothing to do with the name. }
     addReferenceLine (s.Lower, peak, 1.5,
                       Format ('%.0f%% interval (lower)', [s.Confidence * 100]));
     addReferenceLine (s.Upper, peak, 1.5,
                       Format ('%.0f%% interval (upper)', [s.Confidence * 100]));
     end;
end;


{ The status line for one parameter: the interval in figures, because reading it
  off an axis to three significant figures is not something anyone should have to
  do. }
function TfrmMain.bootstrapStatusFor (index : integer) : string;
var
  s : TBootstrapStat;
begin
  s := FBootstrap.statFor (index);
  if s.HasInterval then
     result := Format ('%s = %.6g, %.0f%% interval %.6g to %.6g  (std dev %.4g, ' +
                       '%d replicates)',
                       [s.Id, s.PointEstimate, s.Confidence * 100, s.Lower, s.Upper,
                        s.StdDev, s.SampleCount])
  else
     result := Format ('%s = %.6g, std dev %.4g from %d replicates - too few for ' +
                       'an interval',
                       [s.Id, s.PointEstimate, s.StdDev, s.SampleCount]);
end;


{ The chosen parameters overlaid on ONE plot, in their own units.

  Comparison is the reason for choosing several, and comparison means one axis.
  An earlier version drew a grid of small plots, one axis each - which sidesteps
  the scale problem and destroys the thing the view is for: two distributions in
  separate panels cannot be compared by eye, and the axes end up too small to
  read.

  The scale problem is real and is left to the user. Parameters differing by
  orders of magnitude will squash each other, and the answer to that is to choose
  parameters worth comparing - which is a judgement about the model, not one this
  code should make on the user's behalf. The relative view remains for when the
  magnitudes are hopeless.

  Bins are pooled across the selection, so every curve is binned identically.
  Unequal bin widths would make two identical distributions look different, which
  is the one thing a comparison view must not do. }
procedure TfrmMain.drawBootstrapMany;
var
  i, k       : integer;
  index      : integer;
  draws      : TArray<double>;
  pooled     : TArray<double>;
  edges      : TArray<double>;
  counts     : TArray<integer>;
  series     : TPlotSeries;
  colour     : TAlphaColor;
  bins       : integer;
  frac       : double;
  usable     : integer;
  names      : string;
begin
  plotResiduals.ClearSeries;
  plotResiduals.ChartTitle.Text := 'Bootstrap distributions';
  plotResiduals.XAxisTitle.Text := 'parameter value';
  plotResiduals.YAxisTitle.Text := 'fraction of replicates';

  { Off for the same reason as every other distribution view: forcing zero onto
    the axis squeezes the data into a sliver. }
  plotResiduals.OriginOnAxis := false;

  if (FBootstrap = nil) or (Length (FPickedParameters) = 0) then
     begin
     lblPlotStatus.Text := 'No parameters selected - choose some from the plot ' +
                           'view list.';
     exit;
     end;

  { One pass to pool the draws, so the bins are shared. }
  SetLength (pooled, 0);
  usable := 0;
  for i := 0 to High (FPickedParameters) do
      begin
      index := FPickedParameters[i];
      if (index < 0) or (index >= FBootstrap.ParameterCount) then
         continue;

      draws := FBootstrap.sortedDraws (index);
      if Length (draws) = 0 then
         continue;
      Inc (usable);
      for k := 0 to High (draws) do
          begin
          SetLength (pooled, Length (pooled) + 1);
          pooled[High (pooled)] := draws[k];
          end;
      end;

  if usable = 0 then
     begin
     lblPlotStatus.Text := 'None of the selected parameters has usable replicates.';
     exit;
     end;

  TArray.Sort<double> (pooled);
  bins  := freedmanDiaconisBinCount (pooled);
  edges := binEdges (pooled[0], pooled[High (pooled)], bins);

  TColorManager.ResetCycle;
  names := '';

  for i := 0 to High (FPickedParameters) do
      begin
      index := FPickedParameters[i];
      if (index < 0) or (index >= FBootstrap.ParameterCount) then
         continue;

      draws := FBootstrap.sortedDraws (index);
      if Length (draws) = 0 then
         continue;

      colour := TColorManager.NextColor;
      counts := binCounts (draws, edges);

      series := TPlotSeries.Create (FBootstrap.Ids[index], colour, false);
      series.SeriesKind    := skSimulation;
      series.LineVisible   := true;
      series.LineColor     := colour;
      series.LineWidth     := 2.0;
      series.MarkerVisible := false;
      series.ShowInLegend  := true;

      { The step outline, heights as FRACTIONS of the replicate count so a
        parameter with fewer usable draws is still on the same vertical scale. }
      series.AddXY (edges[0], 0);
      for k := 0 to High (counts) do
          begin
          frac := counts[k] / Length (draws);
          series.AddXY (edges[k],     frac);
          series.AddXY (edges[k + 1], frac);
          end;
      series.AddXY (edges[High (edges)], 0);

      plotResiduals.AddSeries (series);

      if names <> '' then
         names := names + ', ';
      names := names + FBootstrap.Ids[index];
      end;

  { No fitted-value or interval lines here. In the single view there is one of
    each and they are the numbers being read off; with six parameters there would
    be eighteen black lines over the top of the data. The figures are on the
    status line instead, and the single view still draws them. }
  if usable = 1 then
     lblPlotStatus.Text := bootstrapStatusFor (FPickedParameters[0])
  else
     lblPlotStatus.Text := Format ('%d parameters on one axis in model units: %s',
                                   [usable, names]);
end;




procedure TfrmMain.profileProgress (const id : string; step, total : integer);
begin
  lblProgress.Text := Format ('Profiling %s (%d of %d)...', [id, step, total]);
end;


procedure TfrmMain.profileDone (profile : TParameterProfile; index, total : integer);
begin
  { Each verdict as it lands, rather than a silent wait: on a long run the first
    few answers are useful well before the last parameter finishes. showProfileReport
    replaces these with the tidy version at the end. }
  memResults.Lines.Add (Format ('  %-14s %s', [profile.Id, profile.verdict]));
  memResults.GoToTextEnd;
end;


procedure TfrmMain.profileAllDone (cancelled : boolean);
begin
  FProfileRunning := false;
  setRunningState (false);

  if FProfileRunner <> nil then
     begin
     FProfiles := FProfileRunner.detachProfiles;

     { Copied out, not borrowed: the runner is freed at the start of the next run
       and the report is read long after that. }
     FProfileSkipped.Assign (FProfileRunner.Skipped);
     end;

  if cancelled then
     lblProgress.Text := 'Profiling cancelled - parameters finished before the stop are kept.'
  else
     lblProgress.Text := 'Profiling complete - see the Results tab and the lower plot.';

  showProfileReport;
  refreshPlot;
end;


{ Rewrites the Results pane as a profile report.

  Deliberately verbose. The numbers a profile produces are meaningless without
  the surrounding explanation - "threshold 1.68043" tells a reader nothing, and
  a range with no label does not say it is a confidence interval, let alone at
  what level or of what kind. Anyone who did not write this code has no way to
  reconstruct that from the figures, so the report states it. The explanation is
  printed once at the top, not per parameter. }
procedure TfrmMain.showProfileReport;
var
  i       : integer;
  prof    : TParameterProfile;
  nIdent  : integer;
  nOpen   : integer;
  nBad    : integer;
  first   : TParameterProfile;
  below   : double;
  above   : double;

  procedure add (const s : string);
  begin
    memResults.Lines.Add (s);
  end;

begin
  { Not "give up when the list is empty". An empty list with a populated skip
    list is exactly the case that needs explaining, and it is the one that used
    to leave the user staring at a captioned plot with nothing in it. }
  if ((FProfiles = nil) or (FProfiles.Count = 0)) and
     (FProfileSkipped.Count = 0) then
     exit;

  first := nil;
  if (FProfiles <> nil) and (FProfiles.Count > 0) then
     first := FProfiles[0];

  memResults.Lines.BeginUpdate;
  try
    memResults.Lines.Clear;
    add ('PROFILE LIKELIHOOD');
    add (StringOfChar ('=', 70));
    add ('');
    add ('WHAT WAS DONE');
    add ('  Each parameter in turn was held fixed at a series of values while');
    add ('  every OTHER parameter was re-fitted. That gives a curve for each');
    add ('  parameter: how much worse the best possible fit becomes as that');
    add ('  parameter is forced away from its fitted value. The lower plot shows');
    add ('  those curves.');
    add ('');
    add ('HOW TO READ THE RANGES');
    add ('  Each range below is a CONFIDENCE INTERVAL. Its edges are the values');
    add ('  at which the fit becomes significantly worse - that is, where the');
    add ('  curve crosses the threshold. Any value inside the range fits the data');
    add ('  essentially as well as the fitted value does.');

    if (first <> nil) and first.HasThreshold then
       begin
       add ('');
       add ('This threshold is indicated by the horizontal thin black line on the profile plot');
       add ('');
       add (Format ('  threshold = %.6g,  against a best fit of %.6g',
                    [first.Threshold, first.BestObjective]));
       add ('');
       add ('  The threshold is not a setting. It follows from the size of the');
       add ('  data set and the number of parameters:');
       add ('');
       add (Format ('      threshold = best x (1 + %.4f / %d)',
                    [first.chiSquareUsed, first.DegreesOfFreedom]));
       add ('');
       add (Format ('  where %d is the degrees of freedom (observations minus fitted',
                    [first.DegreesOfFreedom]));
       add (Format ('  parameters) and %.4f is the %.0f%% point of the chi-square',
                    [first.chiSquareUsed, first.Confidence * 100]));
       add ('  distribution with one degree of freedom.');
       add ('');
       add (Format ('WHAT A %.0f%% CONFIDENCE INTERVAL MEANS', [first.Confidence * 100]));
       add ('  If this experiment were repeated many times and this interval');
       add (Format ('  worked out each time, about %.0f in 100 of those intervals would',
                    [first.Confidence * 100]));
       add ('  contain the true value.');
       add ('');
       add ('  It does NOT mean there is a 95% probability that the true value is');
       add ('  inside this particular range. That is a different kind of interval');
       add ('  and needs assumptions this calculation does not make.');
       end;

    add ('');
    add (StringOfChar ('=', 70));
    add ('');

    nIdent := 0;
    nOpen  := 0;
    nBad   := 0;

    if FProfiles <> nil then
    for i := 0 to FProfiles.Count - 1 do
        begin
        prof := FProfiles[i];

        add (prof.Id);
        add (Format ('   fitted value        %.6g', [prof.BestValue]));

        if prof.isIdentifiable then
           begin
           add (Format ('   %.0f%% interval        %.6g  to  %.6g',
                        [prof.Confidence * 100,
                         prof.LowerBound.Value, prof.UpperBound.Value]));

           { The asymmetry, spelled out. It is the main thing this method can say
             that a standard error cannot, and it is invisible unless the two
             sides are given separately. }
           below := prof.BestValue - prof.LowerBound.Value;
           above := prof.UpperBound.Value - prof.BestValue;
           add (Format ('                       -%.6g  /  +%.6g', [below, above]));

           if (below > 0) and (above > 0) and
              ((below / above > 1.25) or (above / below > 1.25)) then
              begin
              add ('                       (lopsided - a single +/- error bar');
              add ('                        could not have shown this)');
              end;

           Inc (nIdent);
           end
        else
           begin
           add ('   ' + prof.verdict);
           if prof.FoundBetter then
              Inc (nBad)
           else
              Inc (nOpen);
           end;

        add ('');
        end;

    add (StringOfChar ('-', 70));

    if FProfiles <> nil then
       add (Format ('%d of %d parameters are determined by the data.',
                    [nIdent, FProfiles.Count]));

    if nOpen > 0 then
       begin
       add ('');
       add (Format ('%d parameter(s) have at least one OPEN side: the data does not',
                    [nOpen]));
       add ('bound them in that direction at all. No error bar is honest there,');
       add ('however precise the fitted value looks.');
       end;

    if nBad > 0 then
       begin
       add ('');
       add (Format ('%d parameter(s) found a BETTER fit than the one they were measured',
                    [nBad]));
       add ('against, which means that fit was not at a minimum. Re-run the fit');
       add ('and profile again - the intervals cannot be trusted until you do.');
       end;

    { Said plainly, and with the reason, for every parameter that produced
      nothing at all. }
    if FProfileSkipped.Count > 0 then
       begin
       add ('');
       add (Format ('%d parameter(s) could NOT be profiled:', [FProfileSkipped.Count]));
       for i := 0 to FProfileSkipped.Count - 1 do
           add ('   ' + FProfileSkipped[i]);
       end;

    if nIdent > 0 then
       begin
       add ('');
       add ('POINTS TO BEAR IN MIND');
       add ('  Each interval is for ONE parameter at a time, with the others free');
       add ('  to readjust. The region in which all of them are simultaneously');
       add ('  plausible is larger, so these are not the sides of a box.');
       add ('');
       add ('  Because the other parameters WERE re-fitted at every step, these');
       add ('  intervals already allow for correlation between parameters. A');
       add ('  standard error read off the covariance diagonal does not.');
       add ('');
       add ('  Weighting matters here. The threshold assumes the weights describe');
       add ('  the measurement error. A weighting derived from the data itself');
       add ('  (mean, mean square, standard deviation) only approximates that, so');
       add ('  treat the edges as good estimates rather than exact limits.');
       add ('');
       add ('  The interval depends on how finely the curve was sampled. If you');
       add ('  need to rely on these numbers, run the profile again with more');
       add ('  points either side and check that the range stops changing.');
       end;
  finally
    memResults.Lines.EndUpdate;
  end;

  tabWork.TabIndex := 2;
end;


{ Every profile on one pair of axes.

  The x axis is the parameter as a MULTIPLE of its fitted value, not the value
  itself. Without that, profiles for parameters spanning 0.29 to 14336 - which is
  what B2's eight give - cannot share an axis at all: seven of them collapse
  against the left edge. As a ratio they all centre on 1.0 and become directly
  comparable, which is also how the profile-likelihood literature presents them.

  The y axis is the objective, which every profile already shares, so the
  confidence threshold is one horizontal line rather than one per parameter. A
  curve that stays flat below that line is an unidentifiable parameter, and it
  reads as such at a glance. }
procedure TfrmMain.drawProfiles;
var
  i, k       : integer;
  prof       : TParameterProfile;
  series     : TPlotSeries;
  colour     : TAlphaColor;
  minX, maxX : double;
  haveRange  : boolean;
  ratio      : double;
  threshold  : double;
  haveThr    : boolean;
begin
  plotResiduals.ChartTitle.Text := 'Profile likelihood';
  plotResiduals.XAxisTitle.Text := 'parameter / fitted value';
  plotResiduals.YAxisTitle.Text := 'objective (weighted SSR)';

  { OriginOnAxis off for this view, and back on for residuals below.

    It forces the axes to include (0, 0), which is right for residuals - the zero
    line IS the reference there - and wrong here. A profile clusters tightly
    around a ratio of 1.0 (0.92 to 1.18 on TwoStepSteadyState, because the
    adaptive walk stops once it has bracketed the crossing), so demanding that the
    axis reach zero squeezes every curve into the right-hand sliver of the plot
    and the whole thing reads as empty. }
  plotResiduals.OriginOnAxis := false;

  if (FProfiles = nil) or (FProfiles.Count = 0) then
     begin
     lblPlotStatus.Text := 'No profiles yet - press "Profile likelihood..." on the Results tab.';
     exit;
     end;

  TColorManager.ResetCycle;
  haveRange := false;
  minX      := 1;
  maxX      := 1;
  haveThr   := false;
  threshold := 0;

  for i := 0 to FProfiles.Count - 1 do
      begin
      prof   := FProfiles[i];
      colour := TColorManager.NextColor;

      if prof.HasThreshold and not haveThr then
         begin
         threshold := prof.Threshold;
         haveThr   := true;
         end;

      series := TPlotSeries.Create (prof.Id, colour, True);
      series.SeriesKind        := skSimulation;
      series.LineVisible       := true;
      series.LineColor         := colour;
      series.LineWidth         := 2.0;
      series.MarkerVisible     := true;
      series.MarkerShape       := symCircle;
      series.MarkerSize        := 3.0;
      series.MarkerFillColor   := colour;
      series.MarkerStrokeColor := colour;

      for k := 0 to prof.Count - 1 do
          begin
          if not prof[k].Usable then
             continue;
          if prof.BestValue = 0 then
             continue;

          ratio := prof[k].Value / prof.BestValue;
          series.AddXY (ratio, prof[k].Objective);

          if not haveRange then
             begin minX := ratio; maxX := ratio; haveRange := true; end
          else
             begin
             if ratio < minX then minX := ratio;
             if ratio > maxX then maxX := ratio;
             end;
          end;

      plotResiduals.AddSeries (series);
      end;

  { The threshold. Everything below it fits acceptably and everything above does
    not, so where a curve crosses this line IS the confidence limit. }
  if haveThr and haveRange then
     begin
     { Thin and black, which is what the report tells the reader to look for.
       Grey was the first choice and it left the text and the plot disagreeing;
       black also reads as a reference line rather than as another data series,
       which is what it is. }
     { [0], not [1]: a single profiled parameter is an ordinary case - one
       parameter ticked, or seven of eight skipped - and indexing past the end
       raised there. }
     series := TPlotSeries.Create (Format ('%.0f%% threshold',
                                           [FProfiles[0].Confidence * 100]),
                                   TAlphaColors.Black, false);
     series.SeriesKind    := skSimulation;
     series.LineVisible   := true;
     series.LineColor     := TAlphaColors.Black;
     series.LineWidth     := 1.0;
     series.MarkerVisible := false;
     series.AddXY (minX, threshold);
     series.AddXY (maxX, threshold);
     plotResiduals.AddSeries (series);
     end;
end;


procedure TfrmMain.btnUseFittedClick(Sender: TObject);
begin
  if FLastResult = nil then
     begin
     ShowMessage ('There are no fitted values yet - run a fit first.');
     exit;
     end;

  FEngine.adoptFittedAsGuesses (FLastResult);
  discardFitResults;
  writeParametersToGrid;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;

end.
