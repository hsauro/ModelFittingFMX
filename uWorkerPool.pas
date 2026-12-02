unit uWorkerPool;

{ A pool of fitting worker PROCESSES (spec S11.1f).

  Why processes rather than threads: libroadrunner shares state across instances
  inside one process, and two of those shared things corrupt the heap when touched
  concurrently (S11.1e). Threads therefore have to serialise the integration,
  which measured 1.0x - no gain at all. Separate processes share nothing.

  What this unit is and is not. It moves doubles between processes and knows
  nothing about fitting: no model, no datasets, no optimizer. That keeps it
  testable on its own and keeps uFittingEngine free of process handling. The
  workers rebuild the objective themselves from a project file the caller writes.

  Scheduling. One request per worker goes out before any reply is read, so every
  worker is computing at once; then the replies are collected. That is a STATIC
  split, and its weakness is honest: a worker handed stiff trial vectors finishes
  late and the others idle at the barrier. Evaluations on B2 range from about 7 ms
  to over 100 ms depending on how awkward the parameters are, so that imbalance is
  real. A dynamic queue - hand out the next chunk when a worker reports back -
  needs a parent thread per worker to avoid blocking on a slow one, and is the
  obvious next step if the measurement says imbalance is costing much.

  Windows only for now. macOS parity is required (CLAUDE.md) and needs posix_spawn
  with pipe redirection; the interface here is deliberately platform-free so only
  the private half changes. }

interface

Uses
  System.SysUtils, System.Classes, System.Math,
  {$IFDEF MSWINDOWS}
  Winapi.Windows,
  {$ENDIF}
  uWorkerProtocol;

type
  EWorkerPool = class (Exception);

  { One child process and the two pipes to it. }
  TWorkerProcess = class (TObject)
    private
      {$IFDEF MSWINDOWS}
      FProcess   : THandle;
      FToChild   : THandle;   { we write work here }
      FFromChild : THandle;   { we read replies here }
      {$ENDIF}
      FAlive     : boolean;
      FHello     : TWorkerHello;
      FIndex     : integer;

      function  readExactly (var buffer; bytes : integer) : boolean;
      function  writeExactly (const buffer; bytes : integer) : boolean;
    public
      { logFile empty sends the worker's diagnostics to NUL, which is what a real
        run wants. Give it a path when diagnosing: a worker that misbehaves is
        otherwise completely silent, which cost real time the first time this
        pool returned 200 costs of MaxDouble. }
      constructor Create (index : integer;
                          const workerExe, projectFile, logFile : string);

      { Sends the parent's fitted-parameter ids, in vector order, and waits for the
        worker to confirm it built a permutation. False means this worker cannot
        be used - see the note on TWorkerIdHeader for why counts alone are not
        enough. }
      function agreeParameterOrder (const ids : TArray<string>;
                                    const scales : TArray<integer>) : boolean;
      destructor  Destroy; override;

      { Sends `count` vectors of `dim` doubles, taken from flat[offset...].
        Returns False if the worker has died. }
      function sendWork (const flat : TArray<double>;
                         offset, count, dim : integer) : boolean;

      { Reads `count` costs into costs[offset...]. }
      function readCosts (var costs : TArray<double>;
                          offset, count : integer) : boolean;

      property Alive : boolean read FAlive;
      property Hello : TWorkerHello read FHello;
      property Index : integer read FIndex;
  end;

  TWorkerPool = class (TObject)
    private
      FWorkers     : TArray<TWorkerProcess>;
      FDim         : integer;
      FResiduals   : integer;
      FLastError   : string;

      function  liveCount : integer;
    public
      { Spawns `count` workers, each loading `projectFile`. Workers that fail to
        start are dropped and the pool carries on with fewer - a slower fit, not
        a failed one - unless none start at all.

        Every worker must agree on the parameter count and the residual count.
        The residual count is the one that matters: the measurement plan's order
        is a hard contract, both sides derive it from the same project, and a
        disagreement would mean costs computed against a different problem. A
        mismatch is refused rather than reported. }
      { parameterIds are the parent's fitted parameter ids IN VECTOR ORDER. Every
        worker must be able to match all of them; one that cannot is dropped. }
      constructor Create (count : integer;
                          const workerExe, projectFile : string;
                          const parameterIds : TArray<string>;
                          const parameterScales : TArray<integer>;
                          const logDir : string = '');
      destructor  Destroy; override;

      { Evaluates n vectors. xs is flat: n * Dim doubles. Returns False and sets
        LastError if the pool could not complete the batch, in which case the
        caller must fall back to evaluating in-process. }
      function evaluateBatch (const xs : TArray<double>;
                              var costs : TArray<double>; n : integer) : boolean;

      property WorkerCount   : integer read liveCount;
      property Dim           : integer read FDim;
      property ResidualCount : integer read FResiduals;
      property LastError     : string  read FLastError;
  end;

implementation

{$IFDEF MSWINDOWS}
const
  { Bigger than the 4 KB default so a whole batch fits without the write blocking
    until the child drains it: 10 vectors x 144 parameters is 11.5 KB, and the
    point of sending to every worker before reading anyone is that none of those
    writes should stall. }
  PipeBufferBytes = 256 * 1024;
{$ENDIF}


constructor TWorkerProcess.Create (index : integer;
                                   const workerExe, projectFile, logFile : string);
{$IFDEF MSWINDOWS}
var
  sa       : TSecurityAttributes;
  inRd, inWr, outRd, outWr : THandle;
  si       : TStartupInfo;
  pi       : TProcessInformation;
  nul      : THandle;
  cmd      : string;
{$ENDIF}
begin
  inherited Create;
  FIndex := index;
  FAlive := false;

  {$IFDEF MSWINDOWS}
  sa.nLength              := SizeOf (sa);
  sa.bInheritHandle       := true;
  sa.lpSecurityDescriptor := nil;

  if not CreatePipe (inRd, inWr, @sa, PipeBufferBytes) then
     raise EWorkerPool.Create ('could not create the work pipe');
  if not CreatePipe (outRd, outWr, @sa, PipeBufferBytes) then
     begin
     CloseHandle (inRd); CloseHandle (inWr);
     raise EWorkerPool.Create ('could not create the reply pipe');
     end;

  { Our ends must not be inherited, or the child holds them open and a read never
    reaches end-of-file. }
  SetHandleInformation (inWr,  HANDLE_FLAG_INHERIT, 0);
  SetHandleInformation (outRd, HANDLE_FLAG_INHERIT, 0);

  { The child's stdout and stderr both go to NUL. libroadrunner writes CVODE
    diagnostics to them, and pointing several workers at one handle made Windows
    serialise those writes - which showed up as 13 ms of phantom "IPC cost" in an
    earlier measurement. }
  if logFile <> '' then
     nul := CreateFile (PChar (logFile), GENERIC_WRITE,
                        FILE_SHARE_WRITE or FILE_SHARE_READ,
                        @sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0)
  else
     nul := CreateFile ('NUL', GENERIC_WRITE, FILE_SHARE_WRITE or FILE_SHARE_READ,
                        @sa, OPEN_EXISTING, 0, 0);

  FillChar (si, SizeOf (si), 0);
  si.cb         := SizeOf (si);
  si.dwFlags    := STARTF_USESTDHANDLES or STARTF_USESHOWWINDOW;
  si.wShowWindow := SW_HIDE;
  si.hStdInput  := inRd;
  si.hStdOutput := nul;
  si.hStdError  := nul;

  cmd := Format ('"%s" "%s" %d', [workerExe, projectFile, NativeInt (outWr)]);

  if not CreateProcess (nil, PChar (cmd), nil, nil, true,
                        CREATE_NO_WINDOW, nil, nil, si, pi) then
     begin
     CloseHandle (inRd); CloseHandle (inWr);
     CloseHandle (outRd); CloseHandle (outWr);
     CloseHandle (nul);
     raise EWorkerPool.CreateFmt ('could not start worker %d (%s)',
                                  [index, SysErrorMessage (GetLastError)]);
     end;

  FProcess   := pi.hProcess;
  FToChild   := inWr;
  FFromChild := outRd;
  CloseHandle (pi.hThread);

  { Closing the child's ends here is what makes end-of-file work in both
    directions. }
  CloseHandle (inRd);
  CloseHandle (outWr);
  CloseHandle (nul);

  { The handshake. Blocks until the worker has loaded the project and built its
    objective, which for B2 is about half a second. }
  FAlive := readExactly (FHello, SizeOf (FHello))
            and (FHello.Ok <> 0)
            and (FHello.Version = WorkerProtocolVersion);
  {$ELSE}
  raise EWorkerPool.Create ('worker processes are not implemented on this ' +
                            'platform yet - see uWorkerPool');
  {$ENDIF}
end;


destructor TWorkerProcess.Destroy;
begin
  {$IFDEF MSWINDOWS}
  { Closing the work pipe is the worker's cue to exit: its next read reaches
    end-of-file and it returns from serve(). Given a moment to do that, then
    killed if it will not. }
  if FToChild <> 0 then
     CloseHandle (FToChild);

  if FProcess <> 0 then
     begin
     if WaitForSingleObject (FProcess, 2000) = WAIT_TIMEOUT then
        TerminateProcess (FProcess, 1);
     CloseHandle (FProcess);
     end;

  if FFromChild <> 0 then
     CloseHandle (FFromChild);
  {$ENDIF}
  inherited;
end;


function TWorkerProcess.readExactly (var buffer; bytes : integer) : boolean;
{$IFDEF MSWINDOWS}
var
  got  : cardinal;
  done : integer;
  p    : PByte;
begin
  { Pipe reads can return short, so this loops. A partial reply accepted as
    complete would misalign every cost after it. }
  p    := @buffer;
  done := 0;
  while done < bytes do
        begin
        if not ReadFile (FFromChild, p[done], bytes - done, got, nil) or (got = 0) then
           begin
           FAlive := false;
           exit (false);
           end;
        Inc (done, integer (got));
        end;
  result := true;
end;
{$ELSE}
begin
  result := false;
end;
{$ENDIF}


function TWorkerProcess.writeExactly (const buffer; bytes : integer) : boolean;
{$IFDEF MSWINDOWS}
var
  put  : cardinal;
  done : integer;
  p    : PByte;
begin
  p    := @buffer;
  done := 0;
  while done < bytes do
        begin
        if not WriteFile (FToChild, p[done], bytes - done, put, nil) or (put = 0) then
           begin
           FAlive := false;
           exit (false);
           end;
        Inc (done, integer (put));
        end;
  result := true;
end;
{$ELSE}
begin
  result := false;
end;
{$ENDIF}


function TWorkerProcess.agreeParameterOrder (const ids : TArray<string>;
                                            const scales : TArray<integer>) : boolean;
var
  header : TWorkerIdHeader;
  ack    : TWorkerIdAck;
  i      : integer;
  bytes  : TBytes;
  len    : Int32;
  scale  : Int32;
begin
  result := false;
  if not FAlive then
     exit;

  header.Count := Length (ids);
  if not writeExactly (header, SizeOf (header)) then
     exit;

  for i := 0 to High (ids) do
      begin
      bytes := TEncoding.UTF8.GetBytes (ids[i]);
      len   := Length (bytes);
      if not writeExactly (len, SizeOf (len)) then
         exit;
      if len > 0 then
         if not writeExactly (bytes[0], len) then
            exit;

      { The scale travels with the id. See TFittingEngine.fittedParameterScales
        for why it is not left to the worker to work out. }
      scale := scales[i];
      if not writeExactly (scale, SizeOf (scale)) then
         exit;
      end;

  if not readExactly (ack, SizeOf (ack)) then
     exit;

  result := ack.Ok <> 0;
  if not result then
     FAlive := false;
end;


function TWorkerProcess.sendWork (const flat : TArray<double>;
                                  offset, count, dim : integer) : boolean;
var
  request : TWorkRequest;
begin
  result := false;
  if not FAlive then
     exit;

  request.BatchCount     := count;
  request.ParameterCount := dim;

  if not writeExactly (request, SizeOf (request)) then
     exit;
  result := writeExactly (flat[offset], workPayloadBytes (count, dim));
end;


function TWorkerProcess.readCosts (var costs : TArray<double>;
                                   offset, count : integer) : boolean;
begin
  result := false;
  if not FAlive then
     exit;
  result := readExactly (costs[offset], replyBytes (count));
end;


// ---------------------------------------------------------------------------
// TWorkerPool
// ---------------------------------------------------------------------------

constructor TWorkerPool.Create (count : integer;
                                const workerExe, projectFile : string;
                                const parameterIds : TArray<string>;
                                const parameterScales : TArray<integer>;
                                const logDir : string = '');
var
  i      : integer;
  w      : TWorkerProcess;
  live   : integer;
begin
  inherited Create;
  FDim       := Length (parameterIds);
  FResiduals := -1;
  FLastError := '';

  if not FileExists (workerExe) then
     raise EWorkerPool.CreateFmt ('the worker program was not found at %s',
                                  [workerExe]);

  SetLength (FWorkers, 0);
  live := 0;

  for i := 0 to count - 1 do
      begin
      w := nil;
      try
        if logDir <> '' then
           w := TWorkerProcess.Create (i, workerExe, projectFile,
                                       IncludeTrailingPathDelimiter (logDir) +
                                       Format ('worker-%d.log', [i]))
        else
           w := TWorkerProcess.Create (i, workerExe, projectFile, '');
      except
        { One worker failing to start is a smaller pool, not a failed run. }
        on E: Exception do
           begin
           FLastError := E.Message;
           w.Free;
           w := nil;
           end;
      end;

      if (w = nil) or not w.Alive then
         begin
         if w <> nil then
            FLastError := Format ('worker %d did not report ready', [i]);
         w.Free;
         continue;
         end;

      { Every worker must describe the same problem. }
      if w.Hello.ParameterCount <> FDim then
         begin
         FLastError := Format ('worker %d expects %d parameters, this fit has %d',
                               [i, w.Hello.ParameterCount, FDim]);
         w.Free;
         continue;
         end;

      { The check that actually matters. Counts matching proved nothing. }
      if not w.agreeParameterOrder (parameterIds, parameterScales) then
         begin
         FLastError := Format ('worker %d could not match the parameter order', [i]);
         w.Free;
         continue;
         end;

      if FResiduals < 0 then
         FResiduals := w.Hello.ResidualCount
      else if w.Hello.ResidualCount <> FResiduals then
         begin
         FLastError := Format ('worker %d built %d residuals, worker 0 built %d',
                               [i, w.Hello.ResidualCount, FResiduals]);
         w.Free;
         continue;
         end;

      SetLength (FWorkers, live + 1);
      FWorkers[live] := w;
      Inc (live);
      end;

  if live = 0 then
     raise EWorkerPool.CreateFmt ('no worker process could be started (%s)',
                                  [FLastError]);
end;


destructor TWorkerPool.Destroy;
var
  i : integer;
begin
  for i := 0 to High (FWorkers) do
      FWorkers[i].Free;
  SetLength (FWorkers, 0);
  inherited;
end;


function TWorkerPool.liveCount : integer;
var
  i : integer;
begin
  result := 0;
  for i := 0 to High (FWorkers) do
      if FWorkers[i].Alive then
         Inc (result);
end;


function TWorkerPool.evaluateBatch (const xs : TArray<double>;
                                    var costs : TArray<double>; n : integer) : boolean;
var
  i, w        : integer;
  workers     : integer;
  share, extra : integer;
  offsets     : TArray<integer>;
  counts      : TArray<integer>;
  next        : integer;
begin
  result     := false;
  FLastError := '';

  workers := liveCount;
  if (workers = 0) or (n <= 0) then
     begin
     FLastError := 'no live worker processes';
     exit;
     end;

  if Length (xs) < n * FDim then
     begin
     FLastError := 'the batch is shorter than its own vector count';
     exit;
     end;

  SetLength (costs, n);
  SetLength (offsets, workers);
  SetLength (counts,  workers);

  { Contiguous split, remainder spread over the first few workers so nobody gets
    a share two larger than anyone else's. }
  share := n div workers;
  extra := n mod workers;
  next  := 0;
  w     := 0;
  for i := 0 to High (FWorkers) do
      begin
      if not FWorkers[i].Alive then
         continue;
      counts[w]  := share;
      if w < extra then
         Inc (counts[w]);
      offsets[w] := next;
      Inc (next, counts[w]);
      Inc (w);
      end;

  { EVERY request goes out before ANY reply is read. That is what makes the
    workers run concurrently - reading worker 0's answer first would leave the
    rest idle until it finished. }
  w := 0;
  for i := 0 to High (FWorkers) do
      begin
      if not FWorkers[i].Alive then
         continue;
      if counts[w] > 0 then
         if not FWorkers[i].sendWork (xs, offsets[w] * FDim, counts[w], FDim) then
            begin
            FLastError := Format ('worker %d stopped accepting work', [i]);
            exit;
            end;
      Inc (w);
      end;

  w := 0;
  for i := 0 to High (FWorkers) do
      begin
      if not FWorkers[i].Alive then
         continue;
      if counts[w] > 0 then
         if not FWorkers[i].readCosts (costs, offsets[w], counts[w]) then
            begin
            FLastError := Format ('worker %d stopped answering', [i]);
            exit;
            end;
      Inc (w);
      end;

  result := true;
end;

end.
