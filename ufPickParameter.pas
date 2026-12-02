unit ufPickParameter;

{ Choose one bootstrapped parameter to plot (spec S11.2c).

  Why this exists. The lower-pane view list carries one entry per bootstrapped
  parameter, which is the fastest possible path while there are a handful of
  them. BioPreDyn B2 fits 116, and a flat 116-item combo is not a chooser, it is
  a scroll bar. Above ChooserThreshold the combo collapses to a single "choose
  parameter..." entry and this dialog takes over.

  It is a filter box and a list, the same idiom as the parameter filter on the
  Params tab, which earned its keep on exactly this problem. The list shows the
  fitted value and the interval half-width as a percentage, because with a
  hundred parameters the question is almost never "show me this named one" - it
  is "show me the badly determined ones", and that column is the answer.

  UI-free logic is kept out of here: TBootstrapResult does the statistics and
  this form only presents them. }

interface

Uses
  System.SysUtils, System.Classes, System.UITypes, System.Math,
  System.Generics.Collections,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.Edit, FMX.ListBox,
  FMX.Dialogs, FMX.Controls.Presentation, FMX.Layouts,
  uBootstrap;

const
  { Below this many parameters the picker is not used at all - they go straight
    into the view combo, where selecting one is a single click rather than a
    click, a dialog and a second click. }
  ChooserThreshold = 25;

type
  TfrmPickParameter = class (TForm)
    lblFilter: TLabel;
    edtFilter: TEdit;
    lblCount: TLabel;
    lstParameters: TListBox;
    pnlButtons: TLayout;
    btnShow: TButton;
    btnCancel: TButton;

    procedure FormShow (Sender: TObject);
    procedure edtFilterChangeTracking (Sender: TObject);
    procedure lstParametersDblClick (Sender: TObject);
    procedure btnShowClick (Sender: TObject);
    procedure btnCancelClick (Sender: TObject);
  private
    FBootstrap : TBootstrapResult;   { borrowed, never owned }

    { The chosen parameter indices. Carried in and out: on the way in they are
      the ticks to restore, on the way out they are the answer. }
    FChosen    : TArray<integer>;

    { Parallel to the list's items: which bootstrap parameter each row is. The
      list is filtered, so a row index is NOT a parameter index and must never
      be used as one. }
    FRowParameter : TArray<integer>;

    procedure populate;

    { True when parameter `index` is in FChosen. }
    function  isChosen (index : integer) : boolean;

    { Reads the ticks out of the list and into FChosen. Rows hidden by the filter
      keep whatever they had - a filter narrows the VIEW, not the selection, and
      silently dropping the parameters you cannot currently see would make the
      filter box destructive. }
    procedure harvestSelection;

    { Puts a monospaced font on every row. Must run after the rows are built,
      because it works on the TListBoxItem objects populate creates. See the call
      site for why this cannot be done in the .fmx. }
    procedure applyMonospacedRows;
  end;

{ Shows the dialog over `bootstrap` and returns the chosen parameter indices, in
  the order the list shows them. Empty means the user cancelled - which is NOT
  the same as choosing nothing, and the caller has to keep them apart or a cancel
  silently wipes the current view.

  `initial` is pre-selected where its entries are still in range, so reopening the
  dialog starts from what is on screen rather than from nothing.

  The caller keeps ownership of `bootstrap`. }
function pickBootstrapParameters (bootstrap : TBootstrapResult;
                                  const initial : TArray<integer>;
                                  out chosen : TArray<integer>) : boolean;

implementation

{$R *.fmx}

function pickBootstrapParameters (bootstrap : TBootstrapResult;
                                  const initial : TArray<integer>;
                                  out chosen : TArray<integer>) : boolean;
var
  frm : TfrmPickParameter;
begin
  result := false;
  SetLength (chosen, 0);
  if (bootstrap = nil) or (bootstrap.ParameterCount = 0) then
     exit;

  frm := TfrmPickParameter.Create (nil);
  try
    frm.FBootstrap := bootstrap;
    frm.FChosen    := Copy (initial);

    { OK with nothing ticked is a real answer - "show me none of them" - and is
      reported as success with an empty array, which the caller distinguishes from
      the False that means cancel. }
    result := frm.ShowModal = mrOk;
    if result then
       chosen := Copy (frm.FChosen);
  finally
    frm.Free;
  end;
end;


procedure TfrmPickParameter.FormShow (Sender: TObject);
begin
  populate;
  edtFilter.SetFocus;
end;


procedure TfrmPickParameter.edtFilterChangeTracking (Sender: TObject);
begin
  { Before the rows are rebuilt, or the ticks on the rows about to be replaced are
    lost. Typing in a search box must never discard a selection. }
  harvestSelection;
  populate;
end;


function TfrmPickParameter.isChosen (index : integer) : boolean;
var
  i : integer;
begin
  for i := 0 to High (FChosen) do
      if FChosen[i] = index then
         exit (true);
  result := false;
end;


{ The filter is a view, not a selection. A row the filter is hiding keeps its tick
  and stays in FChosen; only the rows on screen are re-read. Otherwise typing in
  the filter box would quietly discard half of what the user had ticked, which is
  the opposite of what a search box is for. }
procedure TfrmPickParameter.harvestSelection;
var
  i, p    : integer;
  onEdge  : boolean;
  kept    : TArray<integer>;
begin
  SetLength (kept, 0);

  { Everything currently off screen, kept as it was. }
  for i := 0 to High (FChosen) do
      begin
      onEdge := false;
      for p := 0 to High (FRowParameter) do
          if FRowParameter[p] = FChosen[i] then
             begin onEdge := true; Break; end;
      if not onEdge then
         begin
         SetLength (kept, Length (kept) + 1);
         kept[High (kept)] := FChosen[i];
         end;
      end;

  { Everything on screen, as it is now ticked. }
  for i := 0 to lstParameters.Count - 1 do
      if lstParameters.ListItems[i].IsSelected then
         begin
         SetLength (kept, Length (kept) + 1);
         kept[High (kept)] := FRowParameter[i];
         end;

  FChosen := kept;
end;


{ The columns in this list are made with %-20s and %12.6g, so a proportional font
  turns them into ragged text and the "which of these is badly determined" column
  stops being readable at a glance - which is the whole point of the list.

  The only family guaranteed on both Windows and macOS is Courier New, and FMX
  takes ONE family name with no fallback list, so the better native choice has to
  be made per platform here. Same substitution, and the same reasoning, as
  memResults in ufMain. }
procedure TfrmPickParameter.applyMonospacedRows;
var
  i    : integer;
  item : TListBoxItem;
  face : string;
begin
  face := 'Courier New';
  {$IFDEF MSWINDOWS}
  face := 'Consolas';
  {$ENDIF}
  {$IFDEF MACOS}
  face := 'Menlo';
  {$ENDIF}

  for i := 0 to lstParameters.Count - 1 do
      begin
      item := lstParameters.ListItems[i];

      { StyledSettings names the aspects the STYLE is allowed to own, so the two
        being set here have to come out of it or the style overwrites them the
        next time it is applied. }
      item.StyledSettings := item.StyledSettings -
                             [TStyledSetting.Family, TStyledSetting.Size];
      item.TextSettings.Font.Family := face;
      item.TextSettings.Font.Size   := 14;
      end;
end;


{ Rebuilds the list against the current filter, keeping the previously chosen
  parameter selected if it survived the filter. }
procedure TfrmPickParameter.populate;
var
  i        : integer;
  filter   : string;
  s        : TBootstrapStat;
  caption  : string;
  halfPct  : string;
  keepRow  : integer;
begin
  filter  := LowerCase (Trim (edtFilter.Text));
  keepRow := -1;

  lstParameters.BeginUpdate;
  try
    lstParameters.Clear;
    SetLength (FRowParameter, 0);

    for i := 0 to FBootstrap.ParameterCount - 1 do
        begin
        s := FBootstrap.statFor (i);

        { A parameter with no usable draws has nothing to plot, so offering it
          would produce an empty view - the failure the profile report was fixed
          for. Left out whatever the filter says. }
        if s.SampleCount = 0 then
           continue;

        if (filter <> '') and (Pos (filter, LowerCase (s.Id)) = 0) then
           continue;

        { The half-width as a percentage of the fitted value: the column that
          answers "which of these is badly determined". Blank rather than a
          misleading 0 where there is no interval, or where the estimate is zero
          and a percentage of it means nothing. }
        if s.HasInterval and (s.PointEstimate <> 0) then
           halfPct := Format ('%6.1f%%',
                              [100 * ((s.Upper - s.Lower) / 2) / Abs (s.PointEstimate)])
        else
           halfPct := '     - ';

        if s.HasInterval then
           caption := Format ('%-20s %12.6g  +/-%-11.4g %s',
                              [s.Id, s.PointEstimate,
                               (s.Upper - s.Lower) / 2, halfPct])
        else
           caption := Format ('%-20s %12.6g  %-14s %s',
                              [s.Id, s.PointEstimate, '(no interval)', halfPct]);

        lstParameters.Items.Add (caption);
        SetLength (FRowParameter, Length (FRowParameter) + 1);
        FRowParameter[High (FRowParameter)] := i;

        { Scroll to the FIRST chosen parameter, so reopening the dialog lands on
          the selection rather than at the top of a hundred rows. }
        if (keepRow < 0) and isChosen (i) then
           keepRow := High (FRowParameter);
        end;
  finally
    lstParameters.EndUpdate;
  end;

  { The rows are built with %-20s and %12.6g, so they only line up in a
    monospaced font - and this is the one place it can be set.

    Not in the .fmx, and not on the list box: FMX's TListBox publishes neither
    TextSettings nor StyledSettings (it is a TScrollBox, not a TTextControl), so a
    .fmx carrying them fails to stream with "Property StyledSettings does not
    exist" the moment the form is created. It had them, copied from a TMemo, where
    both are valid. TListBoxItem IS a TTextControl, so the font goes on the items.

    Removing Family and Size from StyledSettings is what stops the style putting
    its own font back - StyledSettings names the aspects the STYLE owns, so an
    aspect set here has to be taken out of it. }
  applyMonospacedRows;

  { The ticks, restored from FChosen. Done after the rows exist and after the
    font, because it works on the same TListBoxItem objects. }
  for i := 0 to lstParameters.Count - 1 do
      lstParameters.ListItems[i].IsSelected := isChosen (FRowParameter[i]);

  if keepRow >= 0 then
     lstParameters.ItemIndex := keepRow
  else if lstParameters.Count > 0 then
     lstParameters.ItemIndex := 0;

  if filter = '' then
     lblCount.Text := Format ('%d parameters, %d selected',
                              [lstParameters.Count, Length (FChosen)])
  else
     lblCount.Text := Format ('%d of %d, %d selected',
                              [lstParameters.Count, FBootstrap.ParameterCount,
                               Length (FChosen)]);

  { Nothing matched. Better to say so than to leave an empty box that reads as a
    failure. }
  btnShow.Enabled := lstParameters.Count > 0;
end;


{ Double-click means "just this one" - the single-parameter case, which is the
  common one, done in one gesture instead of tick-then-Show. It REPLACES the
  selection rather than adding to it, because that is what double-clicking a row
  means everywhere else. }
procedure TfrmPickParameter.lstParametersDblClick (Sender: TObject);
var
  row : integer;
begin
  row := lstParameters.ItemIndex;
  if (row < 0) or (row > High (FRowParameter)) then
     exit;

  { Through FRowParameter, never the row index itself - the list is filtered. }
  SetLength (FChosen, 1);
  FChosen[0]  := FRowParameter[row];
  ModalResult := mrOk;
end;


procedure TfrmPickParameter.btnShowClick (Sender: TObject);
begin
  harvestSelection;
  ModalResult := mrOk;
end;


procedure TfrmPickParameter.btnCancelClick (Sender: TObject);
begin
  ModalResult := mrCancel;
end;

end.
