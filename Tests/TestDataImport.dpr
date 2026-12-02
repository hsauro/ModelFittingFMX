program TestDataImport;

{ M2 smoke test: the CSV reader and TFitDataSet, without the UI.

  The reader was rewritten from the EnzymeFitting original (see the header of
  uCSVReader.pas), so the dialect cases below are the regression net for that. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.Math,
  System.IOUtils,
  uCSVReader in '..\uCSVReader.pas',
  uFitDataSet in '..\uFitDataSet.pas';

var
  failures : integer = 0;
  section  : string = '';


procedure heading (const text : string);
begin
  section := text;
  WriteLn (text);
end;


procedure check (const description : string; condition : boolean);
begin
  if condition then
     WriteLn ('  PASS  ', description)
  else
     begin
     WriteLn ('  FAIL  ', description);
     Inc (failures);
     end;
end;


function near (a, b : double) : boolean;
begin
  result := (not IsNan (a)) and (not IsNan (b)) and (Abs (a - b) < 1e-9);
end;


function loadText (const text : string) : TFitDataSet;
var
  errMsg : string;
begin
  result := TFitDataSet.Create;
  if not result.loadFromText (text, 'test', errMsg) then
     begin
     WriteLn ('  FAIL  load failed: ', errMsg);
     Inc (failures);
     end;
end;

// ---------------------------------------------------------------------------

{ The defect that made the original unusable: a plain unquoted header row. }
procedure testUnquotedHeaders;
var
  ds : TFitDataSet;
begin
  heading ('Unquoted headers, CRLF');
  ds := loadText ('time,S1,S2'#13#10 +
                  '0,1.0,2.0'#13#10 +
                  '1,1.5,2.5'#13#10);
  try
    check ('independent header read', ds.IndependentHeader = 'time');
    check ('two observed columns', ds.ColumnCount = 2);
    check ('first column named S1', (ds.ColumnCount > 0) and (ds.Columns[0].Header = 'S1'));
    check ('second column named S2', (ds.ColumnCount > 1) and (ds.Columns[1].Header = 'S2'));
    check ('two points', ds.PointCount = 2);
    check ('S1 row 1 is 1.5', (ds.ColumnCount > 0) and near (ds.Columns[0].Values[1], 1.5));
    check ('S2 row 0 is 2.0', (ds.ColumnCount > 1) and near (ds.Columns[1].Values[0], 2.0));
  finally
    ds.Free;
  end;
end;


procedure testUnixLineEndings;
var
  ds : TFitDataSet;
begin
  heading ('LF-only line endings');
  ds := loadText ('time,S1'#10'0,1'#10'1,2'#10'2,3'#10);
  try
    check ('three points, not one', ds.PointCount = 3);
    check ('last value is 3', (ds.ColumnCount > 0) and near (ds.Columns[0].Values[2], 3.0));
  finally
    ds.Free;
  end;
end;


{ The EnzymeFitting dialect must keep working. }
procedure testQuotedHeaders;
var
  ds : TFitDataSet;
begin
  heading ('Quoted headers (original dialect)');
  ds := loadText ('"time","S1"'#13#10'0,1'#13#10'1,2'#13#10);
  try
    check ('quotes stripped from header', ds.IndependentHeader = 'time');
    check ('column named S1', (ds.ColumnCount > 0) and (ds.Columns[0].Header = 'S1'));
    check ('two points', ds.PointCount = 2);
  finally
    ds.Free;
  end;
end;


procedure testTabSeparated;
var
  ds : TFitDataSet;
begin
  heading ('Tab separated (Excel paste)');
  ds := loadText ('time'#9'S1'#9'S2'#13#10'0'#9'1'#9'10'#13#10'1'#9'2'#9'20'#13#10);
  try
    check ('two observed columns', ds.ColumnCount = 2);
    check ('S2 row 1 is 20', (ds.ColumnCount > 1) and near (ds.Columns[1].Values[1], 20.0));
  finally
    ds.Free;
  end;
end;


{ An empty cell used to consume a token and shift every later column left. }
procedure testEmptyFieldDoesNotShiftColumns;
var
  ds : TFitDataSet;
begin
  heading ('Empty field keeps later columns aligned');
  ds := loadText ('time,S1,S2'#13#10 +
                  '0,1.0,7.0'#13#10 +
                  '1,,8.0'#13#10 +
                  '2,3.0,9.0'#13#10);
  try
    check ('three points', ds.PointCount = 3);
    check ('gap reads as missing', ds.isMissing (0, 1));
    check ('S2 on the gap row is still 8', (ds.ColumnCount > 1) and near (ds.Columns[1].Values[1], 8.0));
    check ('S2 last row is 9', (ds.ColumnCount > 1) and near (ds.Columns[1].Values[2], 9.0));
    check ('S1 last row is 3', (ds.ColumnCount > 0) and near (ds.Columns[0].Values[2], 3.0));
  finally
    ds.Free;
  end;
end;


procedure testShortRow;
var
  ds : TFitDataSet;
begin
  heading ('Row with too few values');
  ds := loadText ('time,S1,S2'#13#10'0,1,2'#13#10'1,3'#13#10);
  try
    check ('two points', ds.PointCount = 2);
    check ('absent trailing cell is missing, not zero', ds.isMissing (1, 1));
  finally
    ds.Free;
  end;
end;


procedure testNonNumericCell;
var
  ds : TFitDataSet;
begin
  heading ('Non-numeric cell (NA marker)');
  ds := loadText ('time,S1'#13#10'0,1'#13#10'1,NA'#13#10'2,3'#13#10);
  try
    check ('three points', ds.PointCount = 3);
    check ('NA reads as missing', ds.isMissing (0, 1));
    check ('following row survives', (ds.ColumnCount > 0) and near (ds.Columns[0].Values[2], 3.0));
  finally
    ds.Free;
  end;
end;


procedure testScientificNotation;
var
  ds : TFitDataSet;
begin
  heading ('Scientific notation');
  ds := loadText ('time,S1'#13#10 +
                  '0,1.5e-3'#13#10 +
                  '1,2E+2'#13#10 +
                  '2,4e-10'#13#10);
  try
    check ('1.5e-3 parsed', (ds.ColumnCount > 0) and near (ds.Columns[0].Values[0], 0.0015));
    check ('2E+2 parsed',   (ds.ColumnCount > 0) and near (ds.Columns[0].Values[1], 200.0));
    check ('three-digit exponent parsed',
           (ds.ColumnCount > 0) and (Abs (ds.Columns[0].Values[2] - 4e-10) < 1e-20));
  finally
    ds.Free;
  end;
end;


procedure testErrorTerms;
var
  ds : TFitDataSet;
begin
  heading ('Per-point error terms');
  ds := loadText ('time,S1'#13#10 +
                  '0,1.0 ' + #177 + ' 0.1'#13#10 +
                  '1,2.0 ' + #177 + ' 0.4'#13#10);
  try
    check ('values read past the error term',
           (ds.ColumnCount > 0) and near (ds.Columns[0].Values[1], 2.0));
    check ('error term captured',
           (ds.ColumnCount > 0) and near (ds.Columns[0].Errors[1], 0.4));
    check ('column reports it has errors',
           (ds.ColumnCount > 0) and ds.Columns[0].hasErrors);

    ds.Weighting := wmFromDataErrors;
    check ('weight is 1/sigma', near (ds.weightAt (0, 1), 2.5));
    ds.Weighting := wmUniform;
    check ('uniform weight is 1', near (ds.weightAt (0, 1), 1.0));
    ds.Weighting := wmInverseValue;
    check ('relative weight is 1/|y|', near (ds.weightAt (0, 1), 0.5));
  finally
    ds.Free;
  end;
end;


{ A point with no error term must not get an infinite weight and swamp the fit. }
procedure testMissingErrorTermWeight;
var
  ds : TFitDataSet;
begin
  heading ('Weighting when an error term is absent');
  ds := loadText ('time,S1'#13#10 +
                  '0,1.0 ' + #177 + ' 0.1'#13#10 +
                  '1,2.0'#13#10);
  try
    ds.Weighting := wmFromDataErrors;
    check ('point with sigma uses 1/sigma', near (ds.weightAt (0, 0), 10.0));
    check ('point without sigma falls back to 1', near (ds.weightAt (0, 1), 1.0));
  finally
    ds.Free;
  end;
end;


procedure testNoHeaderRow;
var
  ds : TFitDataSet;
begin
  heading ('File with no header row');
  ds := loadText ('0,1,2'#13#10'1,3,4'#13#10);
  try
    check ('generated independent name', ds.IndependentHeader = 'X');
    check ('two generated columns', ds.ColumnCount = 2);
    check ('first generated name is Y1', (ds.ColumnCount > 0) and (ds.Columns[0].Header = 'Y1'));
    check ('data intact', (ds.ColumnCount > 1) and near (ds.Columns[1].Values[1], 4.0));
  finally
    ds.Free;
  end;
end;


procedure testCommentLines;
var
  ds : TFitDataSet;
begin
  heading ('Comment lines');
  ds := loadText ('# provenance note'#13#10 +
                  '# true values: k1=0.4'#13#10 +
                  'time,S1'#13#10 +
                  '0,1'#13#10 +
                  '# a comment part way down'#13#10 +
                  '1,2'#13#10);
  try
    check ('header found after the comments', ds.IndependentHeader = 'time');
    check ('comments are not counted as rows', ds.PointCount = 2);
    check ('values intact', (ds.ColumnCount > 0) and near (ds.Columns[0].Values[1], 2.0));
  finally
    ds.Free;
  end;
end;


procedure testAutoMapping;
var
  ds      : TFitDataSet;
  symbols : TStringList;
begin
  heading ('Auto-mapping columns to model symbols');
  ds := loadText ('time,S1,S2,Unrelated'#13#10'0,1,2,3'#13#10'1,4,5,6'#13#10);
  symbols := TStringList.Create;
  try
    { RoadRunner hands back concentrations bracketed. }
    symbols.Add ('time');
    symbols.Add ('[S1]');
    symbols.Add ('[S2]');

    check ('two of three columns mapped', ds.autoMapColumns (symbols) = 2);
    check ('S1 mapped to [S1]', ds.Columns[0].Symbol = '[S1]');
    check ('S2 mapped to [S2]', ds.Columns[1].Symbol = '[S2]');
    check ('unrelated column left unmapped', not ds.Columns[2].isMapped);
    check ('mappedColumnCount agrees', ds.mappedColumnCount = 2);
  finally
    symbols.Free;
    ds.Free;
  end;
end;


procedure testValidation;
var
  ds     : TFitDataSet;
  errMsg : string;
begin
  heading ('Validation');

  ds := loadText ('time,S1'#13#10'0,1'#13#10'1,2'#13#10);
  try
    check ('unmapped dataset is rejected', not ds.validate (errMsg));
    WriteLn ('        ', errMsg);

    ds.Columns[0].Symbol := '[S1]';
    check ('mapped dataset validates', ds.validate (errMsg));
  finally
    ds.Free;
  end;

  { simulateEx walks forwards, so an out-of-order independent column is fatal. }
  ds := loadText ('time,S1'#13#10'0,1'#13#10'2,2'#13#10'1,3'#13#10);
  try
    ds.Columns[0].Symbol := '[S1]';
    check ('non-increasing independent column is rejected', not ds.validate (errMsg));
    WriteLn ('        ', errMsg);
  finally
    ds.Free;
  end;

  ds := loadText ('time,S1'#13#10'-1,1'#13#10'0,2'#13#10);
  try
    ds.Columns[0].Symbol := '[S1]';
    check ('negative start time is rejected', not ds.validate (errMsg));
    WriteLn ('        ', errMsg);
  finally
    ds.Free;
  end;

  ds := loadText ('dose,S1'#13#10'0,1'#13#10'1,2'#13#10);
  try
    ds.Columns[0].Symbol := '[S1]';
    ds.Kind := dsSteadyState;
    check ('dose response without a swept species is rejected', not ds.validate (errMsg));
    ds.SweptSymbol := '[Xo]';
    check ('dose response validates once swept species is set', ds.validate (errMsg));
  finally
    ds.Free;
  end;
end;


procedure testResidualCount;
var
  ds : TFitDataSet;
begin
  heading ('Residual count');
  ds := loadText ('time,S1,S2'#13#10 +
                  '0,1,4'#13#10 +
                  '1,,5'#13#10 +
                  '2,3,6'#13#10);
  try
    check ('nothing mapped means no residuals', ds.residualCount = 0);
    ds.Columns[0].Symbol := '[S1]';
    check ('one mapped column, one gap -> 2', ds.residualCount = 2);
    ds.Columns[1].Symbol := '[S2]';
    check ('both columns mapped -> 5', ds.residualCount = 5);
  finally
    ds.Free;
  end;
end;


{ ReadCSV takes the file path; everything above went through the string form. }
procedure testFileRoundTrip;
var
  ds       : TFitDataSet;
  fileName : string;
  errMsg   : string;
begin
  heading ('Import from a file on disk');
  fileName := TPath.Combine (TPath.GetTempPath, 'modelfitting_m2_test.csv');
  TFile.WriteAllText (fileName, 'time,S1,S2'#13#10'0,1,2'#13#10'1,3,4'#13#10'2,5,6'#13#10);

  ds := TFitDataSet.Create;
  try
    check ('loadFromCSVFile succeeds', ds.loadFromCSVFile (fileName, errMsg));
    if errMsg <> '' then
       WriteLn ('        ', errMsg);
    check ('three points', ds.PointCount = 3);
    check ('two series', ds.ColumnCount = 2);
    check ('source file recorded', ds.SourceFile = fileName);
    check ('name is the file name', ds.Name = 'modelfitting_m2_test.csv');
  finally
    ds.Free;
    TFile.Delete (fileName);
  end;
end;


procedure testTooFewColumns;
var
  ds     : TFitDataSet;
  errMsg : string;
begin
  heading ('A single-column file is refused');
  ds := TFitDataSet.Create;
  try
    check ('one column is rejected', not ds.loadFromText ('time'#13#10'0'#13#10'1'#13#10, 'test', errMsg));
    check ('with an explanation', Trim (errMsg) <> '');
    WriteLn ('        ', errMsg);
  finally
    ds.Free;
  end;
end;


procedure testHandEditing;
var
  ds : TFitDataSet;
begin
  heading ('Hand editing (FR-5)');
  ds := loadText ('time,S1'#13#10'0,1'#13#10'1,2'#13#10);
  try
    ds.setObservation (0, 1, 9.5);
    check ('observation updated', near (ds.Columns[0].Values[1], 9.5));
    ds.setIndependentValue (1, 4.0);
    check ('independent value updated', near (ds.Independent[1], 4.0));
    ds.setObservation (0, 1, NaN);
    check ('cleared point becomes missing', ds.isMissing (0, 1));
  finally
    ds.Free;
  end;
end;


{ The file MakeSampleData writes and that a user will actually open first. }
procedure testShippedSampleFile;
var
  ds       : TFitDataSet;
  fileName : string;
  errMsg   : string;
  symbols  : TStringList;
begin
  heading ('Shipped sample_timecourse.csv');
  fileName := TPath.GetFullPath (TPath.Combine (
                TPath.GetDirectoryName (ParamStr (0)), '..\..\sample_timecourse.csv'));

  if not TFile.Exists (fileName) then
     begin
     WriteLn ('  SKIP  not generated yet (run MakeSampleData): ', fileName);
     exit;
     end;

  ds := TFitDataSet.Create;
  symbols := TStringList.Create;
  try
    check ('sample file loads', ds.loadFromCSVFile (fileName, errMsg));
    if errMsg <> '' then
       WriteLn ('        ', errMsg);
    check ('21 points', ds.PointCount = 21);
    check ('two series', ds.ColumnCount = 2);
    check ('independent column is time', ds.IndependentHeader = 'time');

    symbols.Add ('time'); symbols.Add ('[S1]'); symbols.Add ('[S2]');
    check ('both series auto-map', ds.autoMapColumns (symbols) = 2);
    check ('validates as a fittable set', ds.validate (errMsg));
    if errMsg <> '' then
       WriteLn ('        ', errMsg);
    check ('42 observations', ds.residualCount = 42);
  finally
    symbols.Free;
    ds.Free;
  end;
end;


begin
  try
    WriteLn ('M2 - data ingestion');
    WriteLn ('-------------------');

    testUnquotedHeaders;
    testUnixLineEndings;
    testQuotedHeaders;
    testTabSeparated;
    testEmptyFieldDoesNotShiftColumns;
    testShortRow;
    testNonNumericCell;
    testScientificNotation;
    testErrorTerms;
    testMissingErrorTermWeight;
    testNoHeaderRow;
    testCommentLines;
    testAutoMapping;
    testValidation;
    testResidualCount;
    testFileRoundTrip;
    testTooFewColumns;
    testHandEditing;
    testShippedSampleFile;

    WriteLn;
    if failures = 0 then
       WriteLn ('All checks passed.')
    else
       WriteLn (failures, ' check(s) FAILED.');
    Halt (failures);
  except
    on E: Exception do
       begin
       WriteLn ('EXCEPTION in "', section, '" - ', E.ClassName, ': ', E.Message);
       Halt (2);
       end;
  end;
end.
