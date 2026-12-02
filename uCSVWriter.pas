unit uCSVWriter;

{ Serialises a TFitDataSet to CSV text, the write side of uCSVReader (which is
  TCSV). Used by uFitProject to store each dataset as its own entry in the
  COMBINE/OMEX project archive.

  The format is exactly the dialect TCSV reads back, so the round trip needs no
  reader changes:

    - a header row: the independent-variable header, then one header per series;
    - one row per point: the independent value, then each series' value, with a
      per-point error appended inline as ' +/- <error>' when one is present;
    - an empty cell for a missing value (NaN), which TCSV restores as NaN.

  Numbers are written at the precision needed to round-trip the exact double
  (shortest form that reads back identically, %.17g as a fallback), so a
  restored project re-runs bit-for-bit rather than drifting on reload - the same
  contract uFitProject's JSON number writer keeps.

  The column->symbol mapping is deliberately NOT in the CSV: it lives in the
  project JSON, so the CSV stays a plain data table a user can edit in any
  spreadsheet. }

interface

uses
  uFitDataSet;

function datasetToCSVText (ds : TFitDataSet) : string;

implementation

uses
  System.SysUtils, System.Math, System.Classes;

{ The shortest text that reads back to the identical double. Mirrors
  uFitProject.numberOrNull so both persistence paths agree on precision. }
function numToStr (const value : double) : string;
var
  fmt : TFormatSettings;
begin
  fmt    := TFormatSettings.Invariant;
  result := FloatToStr (value, fmt);
  if StrToFloat (result, fmt) <> value then
     result := Format ('%.17g', [value], fmt);
end;


function datasetToCSVText (ds : TFitDataSet) : string;
var
  sb     : TStringBuilder;
  c, r   : integer;
  values : array of TArray<double>;
  errors : array of TArray<double>;
  indep  : TArray<double>;
  v, e   : double;
begin
  sb := TStringBuilder.Create;
  try
    { Header row. }
    sb.Append (ds.IndependentHeader);
    for c := 0 to ds.ColumnCount - 1 do
        sb.Append (',').Append (ds.Columns[c].Header);
    sb.AppendLine;

    { Pull each column's arrays once. errorsCopy can be shorter than the point
      count (a column that never carried a '+/-' term), so every read below is
      length-guarded. }
    indep := ds.independentValues;
    SetLength (values, ds.ColumnCount);
    SetLength (errors, ds.ColumnCount);
    for c := 0 to ds.ColumnCount - 1 do
        begin
        values[c] := ds.Columns[c].valuesCopy;
        errors[c] := ds.Columns[c].errorsCopy;
        end;

    for r := 0 to ds.PointCount - 1 do
        begin
        { Independent value; empty when missing. }
        if (r <= High (indep)) and not IsNan (indep[r]) then
           sb.Append (numToStr (indep[r]));

        for c := 0 to ds.ColumnCount - 1 do
            begin
            sb.Append (',');

            if (r > High (values[c])) or IsNan (values[c][r]) then
               Continue;   { missing point -> empty cell }

            v := values[c][r];
            sb.Append (numToStr (v));

            if (r <= High (errors[c])) then
               begin
               e := errors[c][r];
               if (not IsNan (e)) and (e > 0) then
                  sb.Append (' +/- ').Append (numToStr (e));
               end;
            end;

        sb.AppendLine;
        end;

    result := sb.ToString;
  finally
    sb.Free;
  end;
end;

end.
