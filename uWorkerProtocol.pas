unit uWorkerProtocol;

{ The wire format between the application and a fitting worker process
  (spec S11.1f).

  Why processes at all. libroadrunner has two thread-safety faults (S11.1e): a
  concurrent parameter write and a concurrent failing integration each corrupt
  the heap. Both live in state the library shares across instances INSIDE ONE
  PROCESS, so worker threads have to serialise the integration and lose the whole
  benefit - measured at 1.0x. Separate processes share nothing, so both faults
  simply do not apply.

  Why the format is this shape. A round trip costs about 26 ms regardless of how
  little data it carries. That is not bandwidth - 1.2 KB through a pipe is
  microseconds - and it is not scheduler granularity either, which was tested and
  ruled out. Whatever it is, it is a FIXED cost per exchange, so the protocol
  sends a whole batch of trial vectors in one message and gets all their costs
  back in one reply. Measured on B2, 144 parameters, against a 7.2 ms evaluation:

      batch  1    26.4 ms overhead per evaluation
      batch  5     5.1 ms
      batch 10     2.5 ms
      batch 20     1.3 ms

  A generation of 200 members across 20 workers is 10 each, which is why 10 is
  the size the pool aims for.

  Everything is little-endian binary and fixed width. No text, no versioning
  negotiation: parent and worker are built from the same source at the same time
  and shipped together, so a mismatch is a build error rather than something to
  detect at runtime. The one thing that IS checked is the residual count, because
  a worker that disagrees about the measurement plan would return costs computed
  against a different problem - see TWorkerHello. }

interface

Uses
  System.SysUtils;

const
  { Bumped whenever a record below changes shape. The worker refuses to run
    against a parent that does not match, which turns a silent wrong answer into
    a startup failure. }
  WorkerProtocolVersion = 2;

  { What the pool aims to hand a worker in one message. Not a hard limit - a
    generation rarely divides evenly - just the target the measurements above
    point at. }
  PreferredBatchSize = 10;

type
  { Sent by the worker once, after it has loaded the project and built its
    objective. The parent will not send work until it has read this and agreed
    with it.

    ResidualCount is the check that matters. The measurement plan's length and
    ORDER are a hard contract (the Jacobian differences that vector), and both
    sides build it independently from the same project file. Identical inputs
    through identical code should give identical plans - but "should" is not good
    enough when the failure mode is a plausible-looking wrong answer, so the
    number is compared and a mismatch stops the run. }
  TWorkerHello = packed record
    Version       : Int32;
    Ok            : Int32;    { 0 = the worker failed to start; see its log }
    ParameterCount : Int32;   { how many parameters it expects per vector }
    ResidualCount : Int32;
  end;

  { Sent by the PARENT immediately after reading the hello: the ids of the fitted
    parameters, in the order its trial vectors use.

    This is not decoration. The order of a trial vector comes from the order of
    the parameter list, which comes from the model - and a worker that rebuilds
    the project from a file can get that list permuted. Measured: parent and
    worker agreed on 144 parameters and 110 residuals and still disagreed
    completely, because entry 3 of a vector was a different parameter on each
    side. Every cost came back as MaxDouble and the timing looked like a 53x
    speed-up.

    So the worker permutes incoming vectors into its own order using these ids,
    and refuses to run if any id is missing. Format: Count, then Count entries of
    [Int32 byte length][UTF-8 bytes]. }
  TWorkerIdHeader = packed record
    Count : Int32;
  end;

  { The worker's answer to that: 1 if every id was found and a permutation was
    built, 0 if not. }
  TWorkerIdAck = packed record
    Ok      : Int32;
    Matched : Int32;   { how many of the parent's ids it located }
  end;

  { Header of a work message: BatchCount vectors of ParameterCount doubles each,
    following immediately. }
  TWorkRequest = packed record
    BatchCount     : Int32;
    ParameterCount : Int32;
  end;

  { A reply is BatchCount doubles and nothing else. A failed evaluation comes back
    as a large finite cost exactly as it does in-process, so there is no error
    channel to get out of step with the data channel. }

{ Bytes on the wire for a request's payload and its reply. Named rather than
  inlined so the two sides cannot disagree by arithmetic. }
function workPayloadBytes (batchCount, parameterCount : integer) : integer;
function replyBytes (batchCount : integer) : integer;

implementation

function workPayloadBytes (batchCount, parameterCount : integer) : integer;
begin
  result := batchCount * parameterCount * SizeOf (double);
end;


function replyBytes (batchCount : integer) : integer;
begin
  result := batchCount * SizeOf (double);
end;

end.
