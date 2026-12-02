unit ufPreferences;

{ The preferences dialog.

  Its layout carries the one idea a user has to take away: the settings are in
  two groups, and which group a setting is in decides where it is stored. The top
  half can change a fitted number, so it is saved in the project and travels with
  it. The bottom half changes only speed or presentation, so it belongs to this
  machine and is remembered between sessions. Mixing them on one anonymous list
  would leave someone reasonably assuming that changing the random seed here
  affects every project they open, which it does not.

  No numerical logic. The dialog reads three records in and hands them back
  edited; validation is limited to keeping the values usable. }

interface

Uses
  System.SysUtils, System.Classes, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.Edit, FMX.ListBox,
  FMX.Dialogs,
  FMX.Controls.Presentation, FMX.Layouts,
  uAppPreferences, uFitProject, uBootstrap;

type
  TfrmPreferences = class (TForm)
    lblIntro: TLabel;
    pnlButtons: TLayout;
    btnOK: TButton;
    btnCancel: TButton;
    btnRestoreDefaults: TButton;
    pnlBody: TLayout;

    lblProjectHeading: TLabel;
    lblProjectNote: TLabel;
    lblSeed: TLabel;
    edtSeed: TEdit;
    lblStall: TLabel;
    edtStall: TEdit;
    lblPopulation: TLabel;
    edtPopulation: TEdit;

    lblProfileHeading: TLabel;
    lblConfidence: TLabel;
    cboConfidence: TComboBox;
    lblSteps: TLabel;
    edtSteps: TEdit;
    lblRefine: TLabel;
    edtRefine: TEdit;

    lblNumericsHeading: TLabel;
    lblRelTol: TLabel;
    edtRelTol: TEdit;
    edtAbsTol: TEdit;
    lblSpanRatio: TLabel;
    edtSpanRatio: TEdit;
    lblDerivStep: TLabel;
    edtDerivStep: TEdit;

    lblBootstrapHeading: TLabel;
    lblBootConfidence: TLabel;
    cboBootConfidence: TComboBox;
    lblBootSeed: TLabel;
    edtBootSeed: TEdit;
    chkInflateResiduals: TCheckBox;

    lblMachineHeading: TLabel;
    lblMachineNote: TLabel;
    chkPrefParallel: TCheckBox;
    lblPrefCores: TLabel;
    edtPrefCores: TEdit;
    lblPreview: TLabel;
    edtPreview: TEdit;
    lblPreviewDose: TLabel;
    edtPreviewDose: TEdit;
    lblFloor: TLabel;
    edtFloor: TEdit;

    procedure FormShow (Sender: TObject);
    procedure btnOKClick (Sender: TObject);
    procedure btnCancelClick (Sender: TObject);
    procedure btnRestoreDefaultsClick (Sender: TObject);
  private
    FPrefs     : TAppPreferences;
    FOptimizer : TProjectOptimizer;
    FProfile   : TProjectProfile;
    FNumerics  : TProjectNumerics;
    FBootstrap : TBootstrapOptions;

    procedure controlsFromValues;
    function  valuesFromControls (out errMsg : string) : boolean;
  end;

{ Shows the dialog and, on OK, writes the edited settings back through the three
  var parameters. False means the user cancelled and nothing was changed. }
function editPreferences (var prefs : TAppPreferences;
                          var optimizer : TProjectOptimizer;
                          var profile : TProjectProfile;
                          var numerics : TProjectNumerics;
                          var bootstrap : TBootstrapOptions) : boolean;

implementation

{$R *.fmx}

const
  { cboConfidence's items in this order. One table, so the list and the values
    cannot drift apart - the same rule the optimizer and weighting combos follow
    in ufMain. }
  ConfidenceByIndex : array [0..3] of double = (0.68, 0.90, 0.95, 0.99);


function editPreferences (var prefs : TAppPreferences;
                          var optimizer : TProjectOptimizer;
                          var profile : TProjectProfile;
                          var numerics : TProjectNumerics;
                          var bootstrap : TBootstrapOptions) : boolean;
var
  frm : TfrmPreferences;
begin
  result := false;
  frm := TfrmPreferences.Create (nil);
  try
    frm.FPrefs     := prefs;
    frm.FOptimizer := optimizer;
    frm.FProfile   := profile;
    frm.FNumerics  := numerics;
    frm.FBootstrap := bootstrap;

    if frm.ShowModal = mrOk then
       begin
       prefs     := frm.FPrefs;
       optimizer := frm.FOptimizer;
       profile   := frm.FProfile;
       numerics  := frm.FNumerics;
       bootstrap := frm.FBootstrap;
       result    := true;
       end;
  finally
    frm.Free;
  end;
end;


procedure TfrmPreferences.FormShow (Sender: TObject);
begin
  controlsFromValues;
end;


procedure TfrmPreferences.controlsFromValues;
var
  i    : integer;
  best : integer;
begin
  edtSeed.Text       := IntToStr (FOptimizer.Seed);
  edtStall.Text      := IntToStr (FOptimizer.StallGenerations);
  edtPopulation.Text := IntToStr (FOptimizer.PopulationSize);

  { Nearest listed level rather than an exact match, so a project carrying a
    confidence this build does not offer still selects something sensible instead
    of silently reading as 68%. }
  best := 2;
  for i := Low (ConfidenceByIndex) to High (ConfidenceByIndex) do
      if Abs (ConfidenceByIndex[i] - FProfile.Confidence) <
         Abs (ConfidenceByIndex[best] - FProfile.Confidence) then
         best := i;
  cboConfidence.ItemIndex := best;

  edtSteps.Text  := IntToStr (FProfile.StepsEachSide);
  edtRefine.Text := IntToStr (FProfile.RefineSteps);

  { A tolerance of 0 shows as an empty box rather than "0": the field means
    "leave the simulator alone", and blank says that better than a number that
    looks like a tolerance of zero. }
  if FNumerics.RelativeTolerance > 0 then
     edtRelTol.Text := FloatToStr (FNumerics.RelativeTolerance)
  else
     edtRelTol.Text := '';
  if FNumerics.AbsoluteTolerance > 0 then
     edtAbsTol.Text := FloatToStr (FNumerics.AbsoluteTolerance)
  else
     edtAbsTol.Text := '';

  edtSpanRatio.Text := FloatToStr (FNumerics.SpanRatio);
  edtDerivStep.Text := FloatToStr (FNumerics.DerivativeStep);

  best := 2;
  for i := Low (ConfidenceByIndex) to High (ConfidenceByIndex) do
      if Abs (ConfidenceByIndex[i] - FBootstrap.Confidence) <
         Abs (ConfidenceByIndex[best] - FBootstrap.Confidence) then
         best := i;
  cboBootConfidence.ItemIndex := best;

  edtBootSeed.Text                := IntToStr (FBootstrap.Seed);
  chkInflateResiduals.IsChecked   := FBootstrap.InflateResiduals;

  chkPrefParallel.IsChecked := FPrefs.Parallel;
  edtPrefCores.Text         := IntToStr (FPrefs.MaxWorkers);
  edtPreview.Text           := IntToStr (FPrefs.PreviewPoints);
  edtPreviewDose.Text       := IntToStr (FPrefs.PreviewDosePoints);
  edtFloor.Text             := FloatToStr (FPrefs.RSquaredFloor);
end;


{ Sets the message and returns False, so each check below reads as one line:
  `if bad then exit (report (why, errMsg));` }
function report (const msg : string; var target : string) : boolean;
begin
  target := msg;
  result := false;
end;


{ Reads every field, reporting the FIRST thing that is unusable rather than
  quietly substituting a default - a silently ignored preference is worse than a
  refused one, because the user sets it again next session and never learns why
  it did not take. }
function TfrmPreferences.valuesFromControls (out errMsg : string) : boolean;
var
  i : integer;
  d : double;
begin
  result := false;
  errMsg := '';

  if not TryStrToInt (Trim (edtSeed.Text), i) then
     exit (report ('The random seed must be a whole number.', errMsg));
  FOptimizer.Seed := i;

  if not TryStrToInt (Trim (edtStall.Text), i) or (i < 1) then
     exit (report ('Idle generations must be a whole number of 1 or more.', errMsg));
  FOptimizer.StallGenerations := i;

  if not TryStrToInt (Trim (edtPopulation.Text), i) or (i < 0) then
     exit (report ('Population size must be 0 (automatic) or a positive whole number.',
                   errMsg));
  FOptimizer.PopulationSize := i;

  if (cboConfidence.ItemIndex >= Low (ConfidenceByIndex)) and
     (cboConfidence.ItemIndex <= High (ConfidenceByIndex)) then
     FProfile.Confidence := ConfidenceByIndex[cboConfidence.ItemIndex];

  if not TryStrToInt (Trim (edtSteps.Text), i) or (i < 2) then
     exit (report ('Points either side must be 2 or more.', errMsg));
  FProfile.StepsEachSide := i;

  if not TryStrToInt (Trim (edtRefine.Text), i) or (i < 0) then
     exit (report ('Refinement steps must be 0 or more. 0 turns refinement off.',
                   errMsg));
  FProfile.RefineSteps := i;

  { Blank means "the simulator's own", which is what 0 records. }
  if Trim (edtRelTol.Text) = '' then
     FNumerics.RelativeTolerance := 0
  else if not TryStrToFloat (Trim (edtRelTol.Text), d) or (d <= 0) then
     exit (report ('The relative tolerance must be a positive number, or blank ' +
                   'to leave the simulator on its own setting.', errMsg))
  else
     FNumerics.RelativeTolerance := d;

  if Trim (edtAbsTol.Text) = '' then
     FNumerics.AbsoluteTolerance := 0
  else if not TryStrToFloat (Trim (edtAbsTol.Text), d) or (d <= 0) then
     exit (report ('The absolute tolerance must be a positive number, or blank ' +
                   'to leave the simulator on its own setting.', errMsg))
  else
     FNumerics.AbsoluteTolerance := d;

  if not TryStrToFloat (Trim (edtSpanRatio.Text), d) or (d <= 1) then
     exit (report ('The log10 span must be greater than 1. 100 means a decade ' +
                   'either side of the guess.', errMsg));
  FNumerics.SpanRatio := d;

  if not TryStrToFloat (Trim (edtDerivStep.Text), d) or (d <= 0) or (d >= 1) then
     exit (report ('The derivative step must be a small positive number, ' +
                   'for example 1E-4.', errMsg));
  FNumerics.DerivativeStep := d;

  if (cboBootConfidence.ItemIndex >= Low (ConfidenceByIndex)) and
     (cboBootConfidence.ItemIndex <= High (ConfidenceByIndex)) then
     FBootstrap.Confidence := ConfidenceByIndex[cboBootConfidence.ItemIndex];

  if not TryStrToInt (Trim (edtBootSeed.Text), i) then
     exit (report ('The resampling seed must be a whole number.', errMsg));
  FBootstrap.Seed := i;

  FBootstrap.InflateResiduals := chkInflateResiduals.IsChecked;

  FPrefs.Parallel := chkPrefParallel.IsChecked;

  if not TryStrToInt (Trim (edtPrefCores.Text), i) or (i < 0) then
     exit (report ('Cores must be 0 (all of them) or a positive whole number.', errMsg));
  FPrefs.MaxWorkers := i;

  if not TryStrToInt (Trim (edtPreview.Text), i) or (i < 10) then
     exit (report ('Preview points must be 10 or more.', errMsg));
  FPrefs.PreviewPoints := i;

  if not TryStrToInt (Trim (edtPreviewDose.Text), i) or (i < 5) then
     exit (report ('Dose sweep points must be 5 or more.', errMsg));
  FPrefs.PreviewDosePoints := i;

  if not TryStrToFloat (Trim (edtFloor.Text), d) or (d < 0) or (d > 0.9999) then
     exit (report ('The R-squared threshold must be between 0 and 0.9999.', errMsg));
  FPrefs.RSquaredFloor := d;

  { Belt and braces: the checks above cover what a user can type, clampToSane
    covers what a hand-edited preferences file might contain. }
  FPrefs.clampToSane;
  result := true;
end;


procedure TfrmPreferences.btnOKClick (Sender: TObject);
var
  errMsg : string;
begin
  if not valuesFromControls (errMsg) then
     begin
     ShowMessage (errMsg);
     exit;
     end;
  ModalResult := mrOk;
end;


procedure TfrmPreferences.btnCancelClick (Sender: TObject);
begin
  ModalResult := mrCancel;
end;


procedure TfrmPreferences.btnRestoreDefaultsClick (Sender: TObject);
begin
  { Only fills the controls. Nothing is committed until OK, so a mis-click here
    is recoverable with Cancel. }
  FPrefs     := TAppPreferences.Default;
  FOptimizer.Seed             := TProjectOptimizer.Default.Seed;
  FOptimizer.StallGenerations := TProjectOptimizer.Default.StallGenerations;
  FOptimizer.PopulationSize   := TProjectOptimizer.Default.PopulationSize;
  FProfile   := TProjectProfile.Default;
  FNumerics  := TProjectNumerics.Default;
  FBootstrap := TBootstrapOptions.Default;
  controlsFromValues;
end;

end.
