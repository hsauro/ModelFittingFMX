unit uLinearAlgebra;

{ Just enough dense linear algebra for Levenberg-Marquardt: solve a small
  n x n system for the step, and invert n x n for the covariance matrix.

  Everything is TArray<TArray<double>> (row-major, square). n is the number of
  fitted parameters, so these are tiny - clarity beats cleverness. Nothing here
  reuses EnzymeFitting's uMatrix, which collides by unit name with CommonCode's
  uMatrix that this project already links for RoadRunner. }

interface

Uses
  System.SysUtils, System.Math;

type
  TMatrix2 = TArray<TArray<double>>;

{ Allocates an n x n matrix of zeros. }
function zeroMatrix (n : integer) : TMatrix2;

{ Deep copy - the routines below overwrite in place. }
function copyMatrix (const a : TMatrix2) : TMatrix2;

{ Solves A x = b for x by Gaussian elimination with partial pivoting. Returns
  False (and leaves x empty) when A is singular to working precision. A and b
  are not modified. }
function solveLinearSystem (const a : TMatrix2; const b : TArray<double>;
                            out x : TArray<double>) : boolean;

{ Inverts A by Gauss-Jordan with partial pivoting. Returns False when A is
  singular. A is not modified. }
function invertMatrix (const a : TMatrix2; out inverse : TMatrix2) : boolean;

implementation

function zeroMatrix (n : integer) : TMatrix2;
var
  i : integer;
begin
  SetLength (result, n);
  for i := 0 to n - 1 do
      SetLength (result[i], n);
end;


function copyMatrix (const a : TMatrix2) : TMatrix2;
var
  i : integer;
begin
  SetLength (result, Length (a));
  for i := 0 to High (a) do
      result[i] := Copy (a[i]);
end;


function solveLinearSystem (const a : TMatrix2; const b : TArray<double>;
                            out x : TArray<double>) : boolean;
var
  n          : integer;
  m          : TMatrix2;
  rhs        : TArray<double>;
  i, j, k    : integer;
  pivotRow   : integer;
  pivotValue : double;
  factor     : double;
  tmp        : TArray<double>;
  tmpValue   : double;
begin
  result := false;
  x := nil;
  n := Length (a);
  if (n = 0) or (Length (b) <> n) then
     exit;

  m   := copyMatrix (a);
  rhs := Copy (b);

  for k := 0 to n - 1 do
      begin
      { Partial pivot: largest magnitude in the column stabilises the solve. }
      pivotRow   := k;
      pivotValue := Abs (m[k][k]);
      for i := k + 1 to n - 1 do
          if Abs (m[i][k]) > pivotValue then
             begin
             pivotValue := Abs (m[i][k]);
             pivotRow   := i;
             end;

      if pivotValue < 1e-300 then
         exit;   { singular }

      if pivotRow <> k then
         begin
         tmp := m[k]; m[k] := m[pivotRow]; m[pivotRow] := tmp;
         tmpValue := rhs[k]; rhs[k] := rhs[pivotRow]; rhs[pivotRow] := tmpValue;
         end;

      for i := k + 1 to n - 1 do
          begin
          factor := m[i][k] / m[k][k];
          if factor = 0 then
             continue;
          for j := k to n - 1 do
              m[i][j] := m[i][j] - factor * m[k][j];
          rhs[i] := rhs[i] - factor * rhs[k];
          end;
      end;

  { Back-substitution. }
  SetLength (x, n);
  for i := n - 1 downto 0 do
      begin
      x[i] := rhs[i];
      for j := i + 1 to n - 1 do
          x[i] := x[i] - m[i][j] * x[j];
      x[i] := x[i] / m[i][i];
      end;

  result := true;
end;


function invertMatrix (const a : TMatrix2; out inverse : TMatrix2) : boolean;
var
  n          : integer;
  m          : TMatrix2;
  i, j, k    : integer;
  pivotRow   : integer;
  pivotValue : double;
  factor     : double;
  tmp        : TArray<double>;
begin
  result  := false;
  inverse := nil;
  n := Length (a);
  if n = 0 then
     exit;

  m       := copyMatrix (a);
  inverse := zeroMatrix (n);
  for i := 0 to n - 1 do
      inverse[i][i] := 1.0;

  for k := 0 to n - 1 do
      begin
      pivotRow   := k;
      pivotValue := Abs (m[k][k]);
      for i := k + 1 to n - 1 do
          if Abs (m[i][k]) > pivotValue then
             begin
             pivotValue := Abs (m[i][k]);
             pivotRow   := i;
             end;

      if pivotValue < 1e-300 then
         begin
         inverse := nil;
         exit;   { singular }
         end;

      if pivotRow <> k then
         begin
         tmp := m[k]; m[k] := m[pivotRow]; m[pivotRow] := tmp;
         tmp := inverse[k]; inverse[k] := inverse[pivotRow]; inverse[pivotRow] := tmp;
         end;

      { Normalise the pivot row. }
      factor := m[k][k];
      for j := 0 to n - 1 do
          begin
          m[k][j]       := m[k][j] / factor;
          inverse[k][j] := inverse[k][j] / factor;
          end;

      { Eliminate the column from every other row. }
      for i := 0 to n - 1 do
          begin
          if i = k then
             continue;
          factor := m[i][k];
          if factor = 0 then
             continue;
          for j := 0 to n - 1 do
              begin
              m[i][j]       := m[i][j] - factor * m[k][j];
              inverse[i][j] := inverse[i][j] - factor * inverse[k][j];
              end;
          end;
      end;

  result := true;
end;

end.
