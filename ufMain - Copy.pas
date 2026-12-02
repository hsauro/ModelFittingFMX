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
  System.Math, System.IOUtils, System.Rtti,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Controls.Presentation, FMX.Layouts, FMX.TabControl, FMX.Memo,
  FMX.Memo.Types, FMX.ScrollBox, FMX.Grid, FMX.Grid.Style, FMX.Edit,
  FMX.ListBox, FMX.Objects, FMX.Platform, FMX.DialogService,
  SkPlotPaintBox, uPlotSeries, uColorManager,
  uModelManager, uFitParameter, uFitDataSet, uFittingEngine, uFitResult,
  uFitRunner, uFitProject, System.Skia, uPlotAnnotation, FMX.Skia;

type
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
    grdParams: TStringGrid;
    colFit: TCheckColumn;
    colParamId: TStringColumn;
    colInitial: TStringColumn;
    colLower: TStringColumn;
    colUpper: TStringColumn;
    colFitted: TStringColumn;
    colStdError: TStringColumn;
    splWork: TSplitter;
    tabWork: TTabControl;
    tbModel: TTabItem;
    pnlModelTools: TLayout;
    btnLoadModel: TButton;
    btnApplyModel: TButton;
    lblModelStatus: TLabel;
    pnlGlobalParams: TLayout;
    lblGlobalParams: TLabel;
    lstGlobalParams: TListBox;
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
    tbResults: TTabItem;
    pnlResultsTools: TLayout;
    btnResetParams: TButton;
    btnUseFitted: TButton;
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
    dlgOpenModel: TOpenDialog;
    dlgOpenCSV: TOpenDialog;
    dlgOpenProject: TOpenDialog;
    dlgSaveProject: TSaveDialog;

    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure btnNewClick(Sender: TObject);
    procedure btnOpenClick(Sender: TObject);
    procedure btnSaveClick(Sender: TObject);
    procedure btnSaveAsClick(Sender: TObject);
    procedure btnLoadModelClick(Sender: TObject);
    procedure btnApplyModelClick(Sender: TObject);
    procedure btnRunClick(Sender: TObject);
    procedure btnCancelClick(Sender: TObject);
    procedure grdParamsEditingDone(Sender: TObject; const ACol, ARow: Integer);
    procedure grdParamsMouseDown(Sender: TObject; Button: TMouseButton;
                                 Shift: TShiftState; X, Y: Single);
    procedure btnImportCSVClick(Sender: TObject);
    procedure btnPasteDataClick(Sender: TObject);
    procedure btnClearDataClick(Sender: TObject);
    procedure cboDatasetKindChange(Sender: TObject);
    procedure cboWeightingChange(Sender: TObject);
    procedure cboSweptSymbolChange(Sender: TObject);
    procedure chkPresimulateChange(Sender: TObject);
    procedure cboSteadyMethodChange(Sender: TObject);
    procedure grdMappingEditingDone(Sender: TObject; const ACol, ARow: Integer);
    procedure grdDataEditingDone(Sender: TObject; const ACol, ARow: Integer);
    procedure btnResetParamsClick(Sender: TObject);
    procedure btnUseFittedClick(Sender: TObject);
    procedure cboPlotViewChange(Sender: TObject);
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

    function  activeDataSet : TFitDataSet;

    procedure setDirty (value : boolean);
    procedure updateProjectTitle;

    { Project persistence (M7 / FR-20..FR-22). }
    function  currentOptimizerSettings : TProjectOptimizer;
    procedure applyOptimizerSettings (const opt : TProjectOptimizer);
    function  saveToPath (const fileName : string) : boolean;
    function  saveAs : boolean;
    function  saveCurrent : boolean;
    procedure openProjectFile (const fileName : string);
    procedure restoreDataTabFromActiveSet;

    { FR-22. Returns True to proceed (saved, or discarded), False to abort the
      New / Open / close that asked. }
    function  confirmSaveIfDirty : boolean;
    procedure clearToEmptyProject;

    { Called after every attempted model load, success or failure. }
    procedure applyLoadOutcome (succeeded : boolean);
    procedure showGlobalParameters;
    procedure writeParametersToGrid;
    procedure readGridIntoParameters;
    procedure updateRunEnabled;
    procedure reportError (const message : string);

    { Data tab. autoMap re-guesses column->symbol mappings from the model; a
      project restore passes False so the saved mapping is not overwritten. }
    procedure refreshMappingSymbols (autoMap : boolean = true);
    procedure applyDataLoadOutcome (succeeded : boolean; const errMsg : string);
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
      the two draw* routines are its halves. }
    procedure refreshPlot;
    function  residualsView : boolean;
    procedure drawFitOverlay (ds : TFitDataSet);
    procedure drawResiduals (ds : TFitDataSet);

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


function cellToBool (const value : string) : boolean;
begin
  result := SameText (Trim (value), 'True') or (Trim (value) = '1') or (Trim (value) = '-1');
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

  grdParams.RowCount  := 0;
  grdMapping.RowCount := 0;
  grdData.RowCount    := 0;

  { Wired here rather than in the .fmx (NFR-3) because it cannot be wired
    there: TStringGrid does not publish OnMouseDown, so the designer offers no
    way to set it, though TControl declares it public and it assigns fine at
    run time. See grdParamsMouseDown for why that event and not OnCellClick. }
  grdParams.OnMouseDown := grdParamsMouseDown;

  { Keeps the controls and the dataset agreeing from the first frame, rather
    than only once the user touches one of them. }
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


{ v1 always works on the first (only) set. Everything downstream goes through
  here so growing to several sets is a change of this one function. }
function TfrmMain.activeDataSet : TFitDataSet;
begin
  result := FDataSets[0];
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


procedure TfrmMain.applyLoadOutcome (succeeded : boolean);
begin
  if not succeeded then
     begin
     reportError (FModel.LastError);
     lblModelStatus.Text := 'Model failed to load.';
     lstGlobalParams.Clear;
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

  showGlobalParameters;
  FParameters.syncFromModel (FModel);
  writeParametersToGrid;

  { The symbol choices only exist once a model does, so a dataset imported
    before the model gets its chance to auto-map here. }
  refreshMappingSymbols;
  refreshPlot;
  updateRunEnabled;
end;


procedure TfrmMain.showGlobalParameters;
var
  i : integer;
begin
  lstGlobalParams.BeginUpdate;
  try
    lstGlobalParams.Clear;
    for i := 0 to FModel.ParameterCount - 1 do
        lstGlobalParams.Items.Add (Format ('%s = %g',
                                   [FModel.ParameterIds[i], FModel.getParameterValue (i)]));
  finally
    lstGlobalParams.EndUpdate;
  end;
end;


procedure TfrmMain.reportError (const message : string);
begin
  memModelErrors.Lines.Text := message;
end;

// ---------------------------------------------------------------------------
// Parameter grid
// ---------------------------------------------------------------------------

procedure TfrmMain.writeParametersToGrid;
var
  i  : integer;
  fp : TFitParameter;
begin
  FUpdatingGrid := true;
  try
    grdParams.BeginUpdate;
    try
      grdParams.RowCount := FParameters.Count;
      for i := 0 to FParameters.Count - 1 do
          begin
          fp := FParameters[i];
          grdParams.Cells[colFit.Index, i]      := BoolToStr (fp.Fit, True);
          grdParams.Cells[colParamId.Index, i]  := fp.Id;
          grdParams.Cells[colInitial.Index, i]  := FloatToStr (fp.InitialGuess);
          grdParams.Cells[colLower.Index, i]    := boundToStr (fp.LowerBound);
          grdParams.Cells[colUpper.Index, i]    := boundToStr (fp.UpperBound);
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
end;


{ Pulls the user's edits back out of the grid. Called on every edit, and again
  before a run so that a cell left mid-edit cannot be missed. }
procedure TfrmMain.readGridIntoParameters;
var
  i     : integer;
  fp    : TFitParameter;
  value : double;
begin
  for i := 0 to FParameters.Count - 1 do
      begin
      if i >= grdParams.RowCount then
         break;
      fp := FParameters[i];

      fp.Fit := cellToBool (grdParams.Cells[colFit.Index, i]);

      if TryStrToFloat (Trim (grdParams.Cells[colInitial.Index, i]), value) then
         fp.InitialGuess := value;

      fp.LowerBound := strToBound (grdParams.Cells[colLower.Index, i], NoLowerBound);
      fp.UpperBound := strToBound (grdParams.Cells[colUpper.Index, i], NoUpperBound);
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
  if (row < 0) or (row >= FParameters.Count) then
     exit;

  { Straight to the model - the cell is only ever a rendering of it. }
  FParameters[row].Fit := not FParameters[row].Fit;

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
  readGridIntoParameters;
  discardFitResults;
  Dirty := true;
  refreshPlot;
  updateRunEnabled;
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

  btnRun.Enabled    := FEngine.readyToFit (activeDataSet, dataErr) and not FFitRunning;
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

procedure TfrmMain.btnImportCSVClick(Sender: TObject);
var
  errMsg : string;
begin
  if not dlgOpenCSV.Execute then
     exit;

  applyDataLoadOutcome (activeDataSet.loadFromCSVFile (dlgOpenCSV.FileName, errMsg), errMsg);
end;


procedure TfrmMain.btnPasteDataClick(Sender: TObject);
var
  text   : string;
  errMsg : string;
begin
  if not readClipboardText (text) then
     begin
     ShowMessage ('There is no text on the clipboard to paste.');
     exit;
     end;

  applyDataLoadOutcome (activeDataSet.loadFromText (text, 'pasted data', errMsg), errMsg);
end;


procedure TfrmMain.btnClearDataClick(Sender: TObject);
begin
  activeDataSet.clear;
  clearDataGridColumns;
  grdData.RowCount    := 0;
  grdMapping.RowCount := 0;
  updateDataStatus;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
end;


procedure TfrmMain.applyDataLoadOutcome (succeeded : boolean; const errMsg : string);
begin
  if not succeeded then
     begin
     ShowMessage (errMsg);
     updateDataStatus;
     updateRunEnabled;
     exit;
     end;

  { Pre-selecting the obvious mappings is the difference between a usable
    import and a tedious one, so it happens on every load. }
  refreshMappingSymbols;
  writeDataToGrid;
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
  case cboWeighting.ItemIndex of
    1 : activeDataSet.Weighting := wmFromDataErrors;
    2 : activeDataSet.Weighting := wmInverseValue;
  else
    activeDataSet.Weighting := wmUniform;
  end;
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

{ True when the user has asked for residuals and there is a fit to draw them
  from. Residuals need fitted values, so before a run the view falls back to the
  fit overlay whatever the toggle says. }
function TfrmMain.residualsView : boolean;
begin
  result := (cboPlotView.ItemIndex = 1) and
            (FLastResult <> nil) and FLastResult.Succeeded and
            (Length (FLastResult.Residuals) > 0);
end;


procedure TfrmMain.refreshPlot;
var
  ds : TFitDataSet;
begin
  plotFit.ClearSeries;
  ds := activeDataSet;

  { A dose-response preview is a sweep, so it must use the settings currently
    showing in the steady-state edits, not the ones last committed. }
  if ds.Kind = dsSteadyState then
     applySteadyStateOptions;

  if ds.isEmpty then
     begin
     lblPlotStatus.Text := 'Load a model and import data to see the preview.';
     plotFit.ChartTitle.Text := 'Fit';
     plotFit.Redraw;
     exit;
     end;

  if residualsView then
     drawResiduals (ds)
  else
     drawFitOverlay (ds);

  plotFit.XAxisTitle.Text := ds.IndependentHeader;
  plotFit.Redraw;
end;


procedure TfrmMain.drawFitOverlay (ds : TFitDataSet);
var
  curve  : TModelCurve;
  series : TPlotSeries;
  colour : TAlphaColor;
  c, r   : integer;
  drawn  : integer;
begin
  plotFit.ChartTitle.Text := 'Fit';

  { A nil curve is not fatal - the observed points are still worth showing, and
    the reason the model is absent goes in the status line below. }
  curve := FEngine.buildPreviewCurve (ds);
  try
    TColorManager.ResetCycle;
    drawn := 0;

    for c := 0 to ds.ColumnCount - 1 do
        begin
        if not ds.Columns[c].isMapped then
           continue;

        { Data and model for one observable share a colour, so the eye pairs
          them without consulting the legend. }
        colour := TColorManager.NextColor;
        Inc (drawn);

        series := TPlotSeries.Create (ds.Columns[c].Header, colour, True);
        series.SeriesKind        := skData;
        series.LineVisible       := false;
        series.MarkerVisible     := true;
        series.MarkerShape       := symCircle;
        series.MarkerFillColor   := colour;
        series.MarkerStrokeColor := colour;
        for r := 0 to ds.PointCount - 1 do
            if not ds.isMissing (c, r) then
               series.AddXY (ds.Independent[r], ds.Columns[c].Values[r]);
        plotFit.AddSeries (series);

        if (curve <> nil) and curve.hasSeries (c) then
           begin
           series := TPlotSeries.Create (ds.Columns[c].Header + ' (model)', colour, false);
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
    else if (cboPlotView.ItemIndex = 1) then
       lblPlotStatus.Text := 'Run a fit to see residuals; showing the fit overlay meanwhile.'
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


{ FR-17 / FR-18a. Observed - fitted against the independent variable, one
  scatter per mapped column, with a zero reference line so departures from the
  fit read at a glance. }
procedure TfrmMain.drawResiduals (ds : TFitDataSet);
var
  residuals : TArray<TArray<double>>;
  series    : TPlotSeries;
  colour    : TAlphaColor;
  c, r      : integer;
  drawn     : integer;
  haveRange : boolean;
  minX, maxX, x : double;
begin
  plotFit.ChartTitle.Text := 'Residuals';
  residuals := FLastResult.Residuals;

  TColorManager.ResetCycle;
  drawn     := 0;
  haveRange := false;
  minX      := 0;
  maxX      := 0;

  for c := 0 to ds.ColumnCount - 1 do
      begin
      if not ds.Columns[c].isMapped then
         continue;
      if (c > High (residuals)) or (Length (residuals[c]) = 0) then
         continue;

      colour := TColorManager.NextColor;
      Inc (drawn);

      series := TPlotSeries.Create (ds.Columns[c].Header + ' residual', colour, True);
      series.SeriesKind        := skData;
      series.LineVisible       := false;
      series.MarkerVisible     := true;
      series.MarkerShape       := symCircle;
      series.MarkerFillColor   := colour;
      series.MarkerStrokeColor := colour;
      for r := 0 to ds.PointCount - 1 do
          begin
          if (r > High (residuals[c])) or IsNan (residuals[c][r]) or ds.isMissing (c, r) then
             continue;
          x := ds.Independent[r];
          series.AddXY (x, residuals[c][r]);
          if not haveRange then
             begin minX := x; maxX := x; haveRange := true; end
          else
             begin
             if x < minX then minX := x;
             if x > maxX then maxX := x;
             end;
          end;
      plotFit.AddSeries (series);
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
     plotFit.AddSeries (series);
     end;

  if drawn = 0 then
     lblPlotStatus.Text := 'No residuals to show for the fitted columns.'
  else
     lblPlotStatus.Text := Format ('Residuals (observed - fitted) from the %s fit.',
                                   [FLastResult.OptimizerName]);
end;


procedure TfrmMain.cboPlotViewChange(Sender: TObject);
begin
  refreshPlot;
end;

// ---------------------------------------------------------------------------
// Toolbar / fitting - stubs completed in later milestones
// ---------------------------------------------------------------------------

procedure TfrmMain.clearToEmptyProject;
begin
  memAntimony.Lines.Clear;
  memModelErrors.Lines.Clear;
  lstGlobalParams.Clear;
  FParameters.Clear;
  writeParametersToGrid;

  { A cleared project keeps no results. }
  FreeAndNil (FLastResult);
  memResults.Lines.Clear;
  showCorrelation (nil);
  cboPlotView.ItemIndex := 0;

  activeDataSet.clear;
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
  result.Kind := selectedOptimizer;
  if not TryStrToInt (Trim (edtMaxIter.Text), result.MaxIterations) then
     result.MaxIterations := 200;
  if not TryStrToFloat (Trim (edtTolerance.Text), result.Tolerance) then
     result.Tolerance := 1E-6;
end;


procedure TfrmMain.applyOptimizerSettings (const opt : TProjectOptimizer);
begin
  if opt.Kind = okNelderMead then
     cboOptimizer.ItemIndex := 1
  else
     cboOptimizer.ItemIndex := 0;
  edtMaxIter.Text   := IntToStr (opt.MaxIterations);
  edtTolerance.Text := FloatToStr (opt.Tolerance);
end;


function TfrmMain.saveToPath (const fileName : string) : boolean;
var
  proj   : TFitProject;
  errMsg : string;
begin
  { A cell still mid-edit, and the steady-state edits which have no change
    handler, must reach the dataset before it is captured. }
  readGridIntoParameters;
  if activeDataSet.Kind = dsSteadyState then
     applySteadyStateOptions;

  proj := TFitProject.Create;
  try
    { FLastResult (may be nil) is saved too, so reopening shows the fit rather
      than a blank Results tab. }
    proj.captureFrom (FModel, FDataSets, FParameters, currentOptimizerSettings,
                      FLastResult);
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
begin
  ds := activeDataSet;

  FUpdatingGrid := true;
  try
    if ds.Kind = dsSteadyState then
       cboDatasetKind.ItemIndex := 1
    else
       cboDatasetKind.ItemIndex := 0;

    case ds.Weighting of
      wmFromDataErrors : cboWeighting.ItemIndex := 1;
      wmInverseValue   : cboWeighting.ItemIndex := 2;
    else
      cboWeighting.ItemIndex := 0;
    end;
  finally
    FUpdatingGrid := false;
  end;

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
    showGlobalParameters;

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

    restoreDataTabFromActiveSet;
    applyOptimizerSettings (proj.Optimizer);

    { Restore the saved fit, if the project carried one, so the Results tab and
      the fitted parameter columns come back without a re-run. }
    FreeAndNil (FLastResult);
    cboPlotView.ItemIndex := 0;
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
  if cboOptimizer.ItemIndex = 1 then
     result := okNelderMead
  else
     result := okLevenbergMarquardt;
end;


procedure TfrmMain.btnRunClick(Sender: TObject);
var
  errMsg        : string;
  maxIterations : integer;
  tolerance     : double;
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

  if not FEngine.readyToFit (activeDataSet, errMsg) then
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

  FRunner := TFitRunner.Create (FEngine, activeDataSet, selectedOptimizer,
                                maxIterations, tolerance,
                                fitProgress, fitComplete);
  FRunner.Start;
end;


procedure TfrmMain.btnCancelClick(Sender: TObject);
begin
  if (FRunner = nil) or not FFitRunning then
     exit;
  lblProgress.Text := 'Cancelling...';
  btnCancel.Enabled := false;
  FRunner.cancel;
end;


{ Marshalled onto the main thread by TFitRunner. }
procedure TfrmMain.fitProgress (iteration : integer; currentValue : double);
begin
  lblProgress.Text := Format ('Iteration %d, sum of squares %.6g',
                              [iteration, currentValue]);
end;


procedure TfrmMain.fitComplete (fitResult : TFitResult);
begin
  FFitRunning := false;
  setRunningState (false);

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

  { The parameter table now carries fitted values, so the preview redraws on
    the solution rather than the guesses. }
  refreshPlot;

  lblProgress.Text := fitResult.summary;
  tabWork.TabIndex := 2;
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
  i        : integer;
  estimate : TParameterEstimate;
  lines    : TStringList;
begin
  { Ownership was taken in fitComplete; freeing here would destroy the very
    object being rendered. }
  lines := TStringList.Create;
  try
    lines.Add ('Optimizer      : ' + fitResult.OptimizerName);
    lines.Add ('Status         : ' + fitResult.StatusMessage);
    lines.Add (Format ('Converged      : %s', [BoolToStr (fitResult.Converged, True)]));
    lines.Add ('');
    lines.Add (Format ('Sum of squares : %.8g', [fitResult.SumOfSquares]));
    lines.Add (Format ('Chi-square     : %.8g  (SSR / %d degrees of freedom)',
                       [fitResult.ChiSquare, fitResult.DegreesOfFreedom]));
    lines.Add (Format ('RMSE           : %.6g', [fitResult.RMSE]));
    lines.Add (Format ('R-squared      : %.6f', [fitResult.RSquared]));
    lines.Add ('');
    lines.Add (Format ('Observations   : %d', [fitResult.ObservationCount]));
    lines.Add (Format ('Iterations     : %d', [fitResult.Iterations]));
    lines.Add (Format ('Simulations    : %d', [fitResult.Evaluations]));
    lines.Add (Format ('Elapsed        : %.2f s', [fitResult.ElapsedMs / 1000]));
    lines.Add ('');
    lines.Add ('Parameter            Initial          Fitted         Std error');
    lines.Add ('--------------------------------------------------------------');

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
var
  i : integer;
begin
  { FR-19. Back to the values the model was loaded with, guesses included. }
  for i := 0 to FParameters.Count - 1 do
      FParameters[i].InitialGuess := FParameters[i].OriginalValue;

  discardFitResults;
  FEngine.restoreOriginalValues;
  writeParametersToGrid;
  refreshPlot;
  updateRunEnabled;
  Dirty := true;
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
