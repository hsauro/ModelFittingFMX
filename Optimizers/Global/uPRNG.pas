unit uPRNG;

{ A small, self-contained, reproducible pseudo-random generator for the global
  optimizers and their benchmark harness.

  Why not Delphi's Random: the optimizers are stochastic, so every benchmark
  result must be reproducible from a seed and identical on Windows and macOS.
  A dedicated splitmix64 generator gives that guarantee independently of the
  RTL's implementation, and is a plain value type (no shared global state), so
  each worker in a future parallel run can hold its own stream.

  splitmix64 is fast, passes the usual statistical tests, and is the generator
  recommended for seeding others. It is more than adequate for optimizer noise. }

interface

type
  TRandom = record
  private
    FState : UInt64;
  public
    procedure Seed (s : UInt64);
    function NextUInt64 : UInt64;
    function NextFloat : double;                    { uniform [0, 1) }
    function NextInRange (lo, hi : double) : double; { uniform [lo, hi) }
    function NextInt (n : Integer) : Integer;        { uniform [0, n) }
    function NextGaussian : double;                  { standard normal, mean 0 sd 1 }
  end;

implementation

uses
  System.Math;

const
  GOLDEN = UInt64 ($9E3779B97F4A7C15);   { splitmix64 increment }

procedure TRandom.Seed (s : UInt64);
begin
  FState := s;
end;


(* Overflow checking MUST be off through splitmix64.

   The addition and both multiplications below are supposed to wrap modulo 2^64 -
   that is what the algorithm is, not an accident. With overflow checking in
   force Delphi raises EIntOverflow on the very first random number, so every
   particle-swarm and differential-evolution run dies before producing anything.

   This is not hypothetical and it is easy to miss: the application's Debug
   configuration sets DCC_IntegerOverflowCheck and DCC_RangeChecking to true,
   while a plain dcc64 command line - which is how the tests used to be built -
   defaults them off. The optimizers therefore passed every test and then failed
   in the app with "The fit failed: Integer overflow". Tests\run_tests.bat now
   passes the same two switches so the gap cannot reopen.

   Saved and restored rather than simply switched off, so this unit does not
   quietly relax the setting for whatever is compiled after it.

   Written as a parenthesis-star comment on purpose: the save/restore below uses
   brace directives, and a brace comment would be closed by the first one. *)
{$IFOPT Q+}{$DEFINE PRNG_RESTORE_Q}{$Q-}{$ENDIF}
{$IFOPT R+}{$DEFINE PRNG_RESTORE_R}{$R-}{$ENDIF}

function TRandom.NextUInt64 : UInt64;
var
  z : UInt64;
begin
  FState := FState + GOLDEN;
  z := FState;
  z := (z xor (z shr 30)) * UInt64 ($BF58476D1CE4E5B9);
  z := (z xor (z shr 27)) * UInt64 ($94D049BB133111EB);
  Result := z xor (z shr 31);
end;

{$IFDEF PRNG_RESTORE_Q}{$Q+}{$UNDEF PRNG_RESTORE_Q}{$ENDIF}
{$IFDEF PRNG_RESTORE_R}{$R+}{$UNDEF PRNG_RESTORE_R}{$ENDIF}


function TRandom.NextFloat : double;
begin
  { Top 53 bits -> a double in [0, 1) with full mantissa resolution. }
  Result := (NextUInt64 shr 11) * (1.0 / 9007199254740992.0);
end;


function TRandom.NextInRange (lo, hi : double) : double;
begin
  Result := lo + (hi - lo) * NextFloat;
end;


function TRandom.NextInt (n : Integer) : Integer;
begin
  if n <= 0 then
     Exit (0);
  Result := Integer (NextUInt64 mod UInt64 (n));
end;


function TRandom.NextGaussian : double;
var
  u1, u2 : double;
begin
  { Box-Muller. u1 is floored off zero so Ln is finite. }
  u1 := NextFloat;
  if u1 < 1E-300 then
     u1 := 1E-300;
  u2 := NextFloat;
  Result := Sqrt (-2.0 * Ln (u1)) * Cos (2.0 * Pi * u2);
end;

end.
