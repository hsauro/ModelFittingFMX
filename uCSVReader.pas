unit uCSVReader;

{ Local copy of ..\EnzymeFitting\uCSVReader.pas (spec S3: reused as-is, or
  copied if refactoring is needed - refactoring was needed).

  The EnzymeFitting original could only read a narrow dialect. Changes here,
  none of which are back-ported to the original:

    - Unquoted header cells are accepted. The original only recognised a header
      row whose cells were double-quoted; a plain 'time,S1,S2' first line hit
      the scanner's error branch. Practically every CSV a user exports from
      Excel, R or pandas is unquoted, so this was the blocking defect.
    - LF-only (Unix) line endings are accepted; the original recognised CR and
      so treated a whole LF-terminated file as a single line.
    - Empty fields ('1.0,,3.0') no longer desynchronise the scanner. The
      original consumed a token on a non-numeric field, which then raced with
      the caller's own separator handling and silently shifted later columns.
      A missing value now reads back as NaN and the caller decides what to do.
    - FHeader is cleared rather than re-Created on the second pass; the
      original leaked the first pass's list.
    - The exponent is allowed three digits, so 1e-308 parses.

  The '<value> +/- <error>' cell form is retained from the original: it is how a
  dataset carries per-point measurement errors, which feed FR-8 weighting. Both
  the ASCII '+/-' and the single U+00B1 sign are accepted for the marker - the
  ASCII form so a file stays typeable by hand in any plain text or spreadsheet
  editor, the U+00B1 form for backward compatibility with files that used it. }

interface

Uses
  System.Classes, System.SysUtils, System.Math;

const
  EOF_CHAR = $7F;
  CR       = #13;
  LF       = #10;
  TAB      = #9;
  MAX_DIGIT_COUNT  = 3;

type
  ECSVException = class(Exception);

  TCSVErrorCode = (cOK, cFail);
  TcharCode   = (cLETTER, cDIGIT, cPOINT, cQuote, cSPECIAL, cMINUS, cPLUS, cSpace, cETX);
  TTokenCodes = (tEMPTY, tError, tIDENTIFIER, tNUMBER, tPLUS, tMINUS,
                 tSeparator, tPlusMinus, tSpace, tEOL, End_of_data);

  TDoubleArray = array of double;
  TDoubleMatrix = array of TDoubleArray;

  TCSV = class (TComponent)
           private
             FStream : TStream;
             FOwnsStream : boolean;
             Fch     : char;
             Fchar_table  : array[0..255] of TcharCode;
             FToken, Fprevious_token  : TTokenCodes;
             Fname, FPrevious_name : string;
             Fvalue : double;
             FRowCount, FColCount : integer;
             FCollectData : boolean;
             FData : TDoubleMatrix;
             FError : TDoubleMatrix;
             FHeader : TStringList;
             procedure LoadFromStream;
             procedure initialise_scanner;
             procedure nextchar;
             procedure ungetToken;
             procedure getSpecial;
             procedure getToken (IgnoreBlanks : boolean);
             procedure getWord;
             procedure getBareWord;
             procedure getNumber;
             procedure getPlusOrNumber;
             procedure getHeaderRow;
             procedure getDataRow;
             function  getRowCount : integer;
             function  getColCount : integer;
             function  getData (r, c : integer) : double;
             function  getError (r, c : integer) : double;
             function  getHeader (c : integer) : string;
             function  getNumberOfHeaders : integer;
             procedure getDatum (var val, error : double);
             procedure scanCurrentStream;
           public
             constructor create (AOwner : TComponent); override;
             destructor  destroy; override;

             function ReadCSV (filename : string) : TCSVErrorCode;

             { Same parser, fed from memory - used for clipboard paste (FR-5). }
             function ReadCSVFromString (const text : string) : TCSVErrorCode;

             property rows : integer read getRowCount;
             property cols : integer read getColCount;
             property data[r, c : integer] : double  read getData; default;
             property error[r, c : integer] : double  read getError;
             property dataMatrix : TDoubleMatrix read FData;
             property header[c : integer] : string read getHeader;
             property numberOfHeaders : integer read getNumberOfHeaders;
         end;

implementation

constructor TCSV.Create (AOwner : TComponent);
begin
  inherited Create (AOwner);
  FHeader := TStringList.Create;
end;


destructor TCSV.destroy;
begin
  FHeader.free;
  setLength (FData, 0, 0);
  setLength (FError, 0, 0);
  inherited Destroy;
end;


{ Two passes: the first sizes the matrices, the second fills them. }
procedure TCSV.scanCurrentStream;
begin
  initialise_scanner;
  FHeader.Clear;
  FRowCount := 0; FColCount := 0; FCollectData := false;
  FStream.Position := 0;
  LoadFromStream;

  setLength (FData, FRowCount, FColCount);
  setLength (FError, FRowCount, FColCount);

  FHeader.Clear;
  FRowCount := 0; FColCount := 0; FCollectData := true;
  FStream.Position := 0;
  LoadFromStream;
end;


function TCSV.ReadCSV (filename : string) : TCSVErrorCode;
begin
  FStream := TFileStream.Create (filename, fmOpenRead or fmShareDenyWrite);
  try
    scanCurrentStream;
  finally
    FreeAndNil (FStream);
  end;
  result := cOK;
end;


function TCSV.ReadCSVFromString (const text : string) : TCSVErrorCode;
var
  bytes : TBytes;
begin
  { The scanner reads one byte at a time, so hand it single-byte content. }
  bytes := TEncoding.ANSI.GetBytes (text);
  FStream := TBytesStream.Create (bytes);
  try
    scanCurrentStream;
  finally
    FreeAndNil (FStream);
  end;
  result := cOK;
end;


procedure TCSV.initialise_scanner;
var ch : char;
begin
  for ch := chr(0) to chr(255) do Fchar_table[ord(ch)] := cSPECIAL;
  for ch := '0' to '9' do Fchar_table[ord(ch)] := cDIGIT;
  for ch := 'A' to 'Z' do Fchar_table[ord(ch)] := cLETTER;
  for ch := 'a' to 'z' do Fchar_table[ord(ch)] := cLETTER;
  Fchar_table[ord('_')] := cLETTER;
  Fchar_table[ord('[')] := cLETTER;   { model selectors arrive as [S1] }
  Fchar_table[ord('.')] := cPOINT;
  Fchar_table[ord('"')] := cQuote;
  Fchar_table[ord('-')] := cMINUS;
  Fchar_table[ord('+')] := cPLUS;
  Fchar_table[ord(' ')] := cSpace;
  Fchar_table[EOF_CHAR] := cETX;
  { A UTF-8 encoded '+/-' arrives as the two bytes C2 B1; swallow the lead byte
    so the B1 that follows is recognised as the sign itself. }
  Fchar_table[$C2] := cSpace;

  Fprevious_token := tEMPTY;
  Fch := ' ';
end;


function TCSV.getRowCount : integer;
begin
  result := FRowCount;
end;


function TCSV.getColCount : integer;
begin
  result := FColCount;
end;


function TCSV.getData (r, c : integer) : double;
begin
  result := FData [r, c];
end;


function TCSV.getError (r, c : integer) : double;
begin
  result := FError [r, c];
end;


function TCSV.getHeader (c : integer) : string;
begin
  result := FHeader[c];
end;


function TCSV.getNumberOfHeaders : integer;
begin
  result := FHeader.count;
end;


{ Update ch to next character in input stream }
procedure TCSV.nextchar;
var
  b : byte;
begin
  if FStream.Read (b, 1) = 0 then
     Fch := char(EOF_CHAR)
  else
     Fch := char (b);
end;


procedure TCSV.getNumber;
{ The scanner walks the characters of the number and, as it goes, collects them
  into `digits` - the number exactly as it was written. The final value comes
  from ONE conversion of that text, not from arithmetic accumulated per digit.

  This matters. Building the fractional part by repeated multiplication
  (scale := scale * 0.1; value := value + digit * scale) does not round
  correctly: '0.05' came back as 0.050000000000000013, one unit in the last
  place high, while '0.1' happened to survive intact. Any such drift breaks the
  round-trip contract uCSVWriter promises - that a saved project reloads to the
  identical doubles and re-runs bit for bit - and quietly perturbs imported
  measurements too.

  The digit-by-digit accumulation is kept as a fallback for text the RTL
  declines, so no input that used to parse can start failing. }
var single_digit, scale, evalue : Extended; exponent_sign, digit_sign, digit_count : integer;
    digits : string;
    parsed : double;
    fmt    : TFormatSettings;
begin
  Fvalue := 0.0; evalue := 0.0; exponent_sign := 1; Fname := Fch;
  digits := '';
  { check for decimal point just in case user has typed some thing like .5 }
  if Fch = '-' then begin digit_sign := -1; digits := '-'; nextchar; end
  else
     begin
     digit_sign := 1;
     if Fch = '+' then nextchar;   { a leading + is not part of the magnitude }
     end;

  if Fch <> '.' then
     repeat
       single_digit := ord (Fch) - ord ('0');
       Fvalue := 10*Fvalue + single_digit;
       digits := digits + Fch;
       nextchar; Fname := Fname + Fch;
     until Fchar_table[ord(Fch)] <> cDIGIT;

  scale := 1;
  if Fch = '.' then
     begin
     { start collecting fractional part }
     digits := digits + '.';
     nextchar; Fname := Fname + Fch;
     if Fchar_table[ord(Fch)] <> cDIGIT then
        raise ECSVException.Create ('Syntax error while reading the data: a digit was expected after the decimal point');

     while Fchar_table[ord(Fch)] = cDIGIT do
       begin
       scale := scale * 0.1;
       single_digit := ord (Fch) - ord ('0');
       Fvalue := Fvalue + (single_digit * scale);
       digits := digits + Fch;
       nextchar; Fname := Fname + Fch;
       end;
     end;
  { next check for scientific notation }
  if (Fch = 'e') or (Fch = 'E') then
     begin
     digits := digits + 'e';
     nextchar; Fname := Fname + Fch;
     if (Fch = '-') or (Fch = '+') then
        begin
        if Fch = '-' then
           begin exponent_sign := -1; digits := digits + '-'; end
        else
           digits := digits + '+';
        nextchar; Fname := Fname + Fch;
        end;
     { accumulate exponent, check that first ch is a digit }
     if Fchar_table[ord(Fch)] <> cDIGIT then
        raise ECSVException.Create ('Syntax error while reading the data: a number was expected in the exponent');

     digit_count := 0;
     repeat
       inc (digit_count);
       single_digit := ord (Fch) - ord ('0');
       evalue := 10*evalue + single_digit;
       digits := digits + Fch;
       nextchar; Fname := Fname + Fch;
     until (Fchar_table[ord(Fch)] <> cDIGIT) or (digit_count > MAX_DIGIT_COUNT);

     if digit_count > MAX_DIGIT_COUNT then
        raise ECSVException.Create ('Syntax error while reading the data: too many digits in the exponent');

     evalue := evalue * exponent_sign;
     evalue := power (10.0, evalue);
     Fvalue := Fvalue * evalue;
     end;
  Fvalue := Fvalue * digit_sign;  { take care of any unary minus }

  { A form like '.5' or '-.5' is legal here but not to StrToFloat, so give the
    missing integer digit back before converting. }
  if (digits = '') or (digits = '-') then
     digits := digits + '0'
  else if digits[Length (digits)] = '.' then
     digits := digits + '0';
  if (digits <> '') and (digits[1] = '.') then
     digits := '0' + digits
  else if (Length (digits) > 1) and (digits[1] = '-') and (digits[2] = '.') then
     digits := '-0' + Copy (digits, 2, MaxInt);

  fmt := TFormatSettings.Invariant;
  if TryStrToFloat (digits, parsed, fmt) then
     Fvalue := parsed;

  Ftoken := tNUMBER;
  FName := Copy (FName, 1, Length (FName) - 1);
end;


{ A '+' is ambiguous: it can begin the ASCII '+/-' error marker (the typeable
  alternative to the U+00B1 sign) or be the leading sign of a number such as
  '+1.5'. Only the '/' that follows distinguishes them, so peek one character:

    - '+/'  -> the '+/-' marker; consume the '/' and the trailing '-' (tolerated
              if absent) and emit tPlusMinus, exactly as #177 does.
    - '+'   followed by anything else -> a signed number. The '+' is already
              consumed here (a leading '+' is not part of the magnitude), so
              getNumber resumes at the first digit or point. }
procedure TCSV.getPlusOrNumber;
begin
  nextchar;                { consume the '+' }
  if Fch = '/' then
     begin
     nextchar;             { consume the '/' }
     if Fch = '-' then
        nextchar;          { consume the trailing '-', if present }
     Ftoken := tPlusMinus;
     end
  else
     getNumber;            { Fch now sits on the first digit / point of the number }
end;


{ Scan a quoted identifier of the form "xyz" }
procedure TCSV.getWord;
begin
  Fname := ''; nextChar; { Jump over first " }
  while (Fchar_table [ord(Fch)] <> cQuote) and (Fchar_table [ord(Fch)] <> cETX) do
        begin
          Fname := Fname + Fch;
          nextChar;
        end;
  nextchar; { absorb the closing " }
  FToken := tIdentifier;
end;


{ Scan an unquoted header cell - everything up to the next separator or line
  end. This is the common case for CSVs exported from a spreadsheet. }
procedure TCSV.getBareWord;
begin
  Fname := '';
  while not CharInSet (Fch, [',', ';', TAB, CR, LF, char(EOF_CHAR)]) do
        begin
        Fname := Fname + Fch;
        nextChar;
        end;
  Fname := Trim (Fname);
  FToken := tIdentifier;
end;


{ Get special tokens }
procedure TCSV.getSpecial;
begin
  case Fch of
     ';',',',TAB : begin Ftoken := tSeparator; nextchar; end;
     ' '  : begin Ftoken := tSpace; nextchar; end;
     #177 : begin Ftoken := tPlusMinus; nextchar; end;   { the +/- sign }
     CR   : begin
            nextchar;
            if Fch = LF then nextchar;   { CRLF counts as one line ending }
            Ftoken := tEOL;
            end;
     LF   : begin nextchar; Ftoken := tEOL; end;
     '#'  : begin
            { A comment runs to the end of the line. Datasets routinely carry a
              provenance header, and losing the whole file to it would be a
              poor first experience. }
            while not CharInSet (Fch, [CR, LF, char(EOF_CHAR)]) do
                  nextchar;
            if Fch = CR then
               begin
               nextchar;
               if Fch = LF then nextchar;
               end
            else if Fch = LF then
               nextchar;
            Ftoken := tEOL;
            end;
  else
     begin
     Ftoken := tError;
     nextchar;
     end;
  end;
end;


{ Get the next token }
procedure TCSV.getToken (IgnoreBlanks : boolean);
begin
  { check if a token has been pushed back into the token stream, if so use it first }
  if Fprevious_token <> tEMPTY then
     begin
     Ftoken := Fprevious_token;
     Fname  := Fprevious_name;
     Fprevious_token := tEMPTY;
     exit;
     end;

  case Fchar_table[ord(Fch)] of
     cQuote  : GetWord;
     cLETTER : GetBareWord;
     cPOINT  : GetNumber; { just in case user has entered .5 etc }
     cDIGIT  : GetNumber;
     cMINUS  : GetNumber;
     cPLUS   : GetPlusOrNumber;
     cSpace  : begin Ftoken := tSpace; nextchar; end;
     cETX    : Ftoken := End_of_data;
   else
     getSpecial;
  end;
end;


{ push token back into token stream }
procedure TCSV.ungetToken;
begin
  Fprevious_token := Ftoken;
  Fprevious_name  := Fname;
end;


procedure TCSV.getHeaderRow;
begin
  inc (FColCount);
  FHeader.Add (Fname);
  getToken (false); { get separator token, if any }
  while Ftoken = tSpace do getToken (false);

  while Ftoken = tSeparator do
        begin
        inc (FColCount);
        getToken (true); { Get the header string }
        while Ftoken = tSpace do getToken (true);

        { An empty trailing cell is tolerated and gets a generated name. }
        if Ftoken = tIdentifier then
           FHeader.Add (Fname)
        else
           begin
           FHeader.Add ('Column ' + IntToStr (FColCount));
           if (Ftoken = tEOL) or (Ftoken = End_of_data) then
              exit;
           end;

        getToken (false); { get separator if any }
        while Ftoken = tSpace do getToken (false);
        end;
end;


{ Reads one cell. A cell is either a number, a number followed by '+/- number',
  or empty. Anything unparseable yields NaN so the caller can report the cell
  rather than silently substituting a zero. }
procedure TCSV.getDatum (var val, error : double);
begin
  error := 0.0;

  if Ftoken <> tNumber then
     begin
     val := NaN;
     { An empty cell leaves the separator / line end in place for the caller's
       loop to consume; only genuine garbage is skipped over here. }
     if not (Ftoken in [tSeparator, tEOL, End_of_data]) then
        getToken (true);
     exit;
     end;

  val := FValue;
  getToken (true);
  while Ftoken = tSpace do getToken (true);
  if Ftoken = tPlusMinus then
     begin
     getToken (true);
     while Ftoken = tSpace do getToken (true);
     if Ftoken <> tNumber then
        raise ECSVException.Create ('Syntax error while reading the data: an error term was expected on line ' + inttostr (FRowCount));
     error := FValue;
     getToken (true);
     end;
end;


procedure TCSV.getDataRow;
var col : integer; value, error : double;
begin
  while Ftoken = tSpace do
        getToken (true); { ignore any leading blanks }
  inc (FRowCount); Col := 1;
  GetDatum (value, error);
  { Store data }
  if FCollectData then
     begin
     FData[FRowCount-1, Col-1] := Value;
     FError[FRowCount-1, Col-1] := Error;
     end;

  while (Ftoken <> tEOL) and (FToken <> End_of_data) do
        begin
        if (Ftoken = tSeparator)  then
           getToken (true);
        while Ftoken = tSpace do
           getToken (true);
        if (Ftoken <> tEOL) and (Ftoken <> End_of_data) then
           begin
           GetDatum (value, error);
           inc (col); { count the columns to make sure there aren't too many }
           if (FColCount > 0) and (col > FColCount) then
              raise ECSVException.Create ('Line ' + inttostr (FRowCount) +
                    ' has more values than there are columns (' + inttostr (FColCount) + ')');
           if FCollectData then
              begin
              FData[FRowCount-1, Col-1] := Value;
              FError[FRowCount-1, Col-1] := Error;
              end;
           end;
        end;

  { Any columns the line stopped short of are missing, not zero. }
  if FCollectData then
     while col < FColCount do
        begin
        inc (col);
        FData[FRowCount-1, Col-1] := NaN;
        FError[FRowCount-1, Col-1] := 0.0;
        end;

  { If no headers were present then set FColCount here from the data }
  if FColCount = 0 then FColCount := Col;
end;


procedure TCSV.LoadFromStream;
var i : integer;
begin
  nextChar;
  getToken (true);
  { Skip any leading comment or blank lines before looking for the header. }
  while (Ftoken = tSpace) or (Ftoken = tEOL) do getToken (true);

  if Ftoken = tIdentifier then
     getHeaderRow;

  while (Ftoken <> End_of_data) do
        begin
        while (Ftoken = tEOL) or (Ftoken = tSpace) do
              getToken (true);
        if Ftoken <> End_of_data then
           getDataRow;
        end;

  // Add some generated headers if the file had none
  if (FHeader.Count = 0) and (FColCount > 0) then
      begin
      FHeader.Add ('X');
      for i := 1 to FColCount - 1 do
          FHeader.Add ('Y' + inttostr (i));
      end;
end;

end.
