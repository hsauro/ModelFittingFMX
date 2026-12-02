unit uSimulateTimes;

{ Binds roadrunner's simulateTimes, which uRoadRunner.API.pas does not wrap.

    RRCDataPtr simulateTimes (RRHandle handle, const double* times, int size);

  Why this lives here rather than in the shared CommonCode binding: that unit's
  loadMethod halts the program when an export is missing, so adding an entry
  point there would break any project still shipping an older
  roadrunner_c_api.dll. Resolving it locally and lazily means a DLL without the
  export simply reports "unavailable" and the caller falls back.

  Why it matters: it is the only way to get model values at *arbitrary*
  observation times. simulateEx walks a uniform grid, so fitting against
  unevenly sampled data would otherwise need interpolation - which biases every
  residual it touches.

  *** Do not mix simulateTimes and simulateEx on one RoadRunner instance. ***

  'times' and 'steps' are both persistent SimulateOptions. simulateTimes leaves
  its times vector behind, and every later simulateEx on that instance then
  fails with

      "If the 'times' and the 'steps' settings are both used, the number of
       steps must equal the length of the 'times' vector, minus one."

  reset, resetAll and setNumPoints do not clear the cached vector, and the C API
  exposes no call that does - the instance is poisoned for good. Verified
  against roadrunner_c_api as shipped here. TFittingEngine therefore drives
  *every* simulation through this unit, expressing even a uniform preview grid
  as an explicit array, so simulateEx is never called on the same instance. }

interface

Uses
  System.SysUtils, System.Classes,
  uRRTypes, uRR2DSimpleMatrix, uRoadRunner;

type
  ESimulateTimes = class (Exception);

{ True when the loaded DLL exports simulateTimes. Resolved once, on first ask. }
function simulateTimesAvailable : boolean;

{ Simulates the model at exactly the times given, in order, and returns a
  matrix whose columns follow the current time-course selection list (column 0
  being time). The caller owns the result.

  The times must be ascending and hold at least two entries. Raises
  ESimulateTimes if the entry point is missing or the simulation fails. }
function simulateAtTimes (roadRunner : TRoadRunner;
                          const times : array of double;
                          quiet : boolean = false) : T2DMatrix;

implementation

Uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows,
  {$ENDIF}
  System.SyncObjs,
  uRoadRunner.API;

type
  TLibSimulateTimes = function (rrHandle : Pointer; times : PDouble;
                                size : integer) : PRRCData; cdecl;

var
  FResolved    : boolean = false;
  FSimTimes    : TLibSimulateTimes = nil;
  FResolveLock : TCriticalSection;


function resolveProc (module : HMODULE; const name : string) : Pointer;
begin
  {$IFDEF MSWINDOWS}
  result := Winapi.Windows.GetProcAddress (module, PChar (name));
  {$ELSE}
  result := System.SysUtils.GetProcAddress (module, name);
  {$ENDIF}
end;


function simulateTimesAvailable : boolean;
var
  module : HMODULE;
begin
  { Guarded, because a parallel fit calls this from every worker thread on every
    evaluation and the first call is often concurrent.

    The unguarded version set FResolved BEFORE doing the resolving, so a second
    thread arriving in that window saw "already resolved" with FSimTimes still
    nil and concluded the DLL has no simulateTimes - which makes an ordinary
    evaluation fail for a reason that is not true. Wrong numbers rather than a
    crash, but wrong numbers in the objective are worse. FResolved is now set
    last, and only under the lock. }
  if FResolved then
     exit (Assigned (FSimTimes));

  FResolveLock.Enter;
  try
    if not FResolved then
       begin
       { The DLL is already loaded by loadRoadRunner; this resolves the same
         module by its full path rather than loading a second copy. }
       module := SafeLoadLibrary (ExtractFilePath (ParamStr (0)) + TRoadRunnerAPI.LibName);
       if module <> 0 then
          @FSimTimes := resolveProc (module, 'simulateTimes');
       FResolved := true;
       end;
  finally
    FResolveLock.Leave;
  end;

  result := Assigned (FSimTimes);
end;


function simulateAtTimes (roadRunner : TRoadRunner;
                          const times : array of double;
                          quiet : boolean = false) : T2DMatrix;
var
  data     : PRRCData;
  values   : PDoubleArray;
  grid     : TArray<double>;
  r, c     : integer;
  rows     : integer;
  cols     : integer;
  i        : integer;
begin
  if roadRunner = nil then
     raise ESimulateTimes.Create ('No RoadRunner instance was supplied.');

  if Length (times) < 2 then
     raise ESimulateTimes.Create ('At least two time points are needed to simulate.');

  if not simulateTimesAvailable then
     raise ESimulateTimes.Create (
       'This build of roadrunner_c_api does not export simulateTimes.');

  { Copy into a contiguous TArray. An open array parameter is already
    contiguous, but taking the address of one is only safe for the duration of
    the call, and the copy also lets the ascending check read cleanly. }
  SetLength (grid, Length (times));
  for i := 0 to High (times) do
      begin
      grid[i] := times[i];
      if (i > 0) and (grid[i] <= grid[i - 1]) then
         raise ESimulateTimes.CreateFmt (
           'Time points must ascend, but entry %d (%g) does not follow %g.',
           [i + 1, grid[i], grid[i - 1]]);
      end;

  { RoadRunner keeps the 'steps' setting from whatever ran last, and refuses the
    call when it disagrees with the length of the times vector:
      "the number of steps must equal the length of the 'times' vector, minus
       one".
    A preceding simulateEx therefore poisons the next simulateTimes, so the
    count is reasserted on every call rather than assumed. }
  roadRunner.setNumberOfPoints (Length (grid));

  data := FSimTimes (roadRunner.Handle, @grid[0], Length (grid));
  if data = nil then
     begin
     { getLastError takes NO rrHandle (see uRoadRunner.API) - it reads a
       PROCESS-GLOBAL error buffer. Harmless when one thread simulates, but a
       parallel fit has several instances failing at once, all reading and
       causing the DLL to rewrite that one buffer.

       `quiet` is how a caller that does not need the text opts out. The fitting
       engine's objective is exactly that caller: a trial vector that will not
       integrate is an ordinary event in a search, it becomes a large finite cost
       and the message is never shown to anyone. }
     if quiet then
        raise ESimulateTimes.Create ('simulateTimes failed.')
     else
        raise ESimulateTimes.Create ('simulateTimes failed: ' + roadRunner.getLastError);
     end;

  try
    rows := data^.RSize;
    cols := data^.CSize;

    if (rows <= 0) or (cols <= 0) then
       raise ESimulateTimes.Create ('simulateTimes returned no data.');

    result := T2DMatrix.Create (rows, cols);
    values := PDoubleArray (data^.Data);
    for r := 0 to rows - 1 do
        for c := 0 to cols - 1 do
            result[r, c] := values^[r * cols + c];

    for c := 0 to cols - 1 do
        result.columnHeader.Add (AnsiString (data^.ColumnHeaders^[c]));
  finally
    { The C API hands ownership of the structure to us. }
    TRoadRunnerAPI.libFreeRCData (data);
  end;
end;

initialization
  FResolveLock := TCriticalSection.Create;

finalization
  FResolveLock.Free;

end.
