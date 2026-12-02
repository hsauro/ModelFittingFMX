unit uCommonTypes;

{ Shared value types used across the model-fitting units.

  Deliberately dependency-free: uAntimonyAPI needs TModelErrorState, and pulling
  in a unit that references the plotting library would make the Antimony binding
  depend on the UI stack. }

interface

type
  { Result of an Antimony -> SBML conversion. On success ok = True and sbmlStr
    holds the generated SBML; on failure errMsg holds the libantimony message. }
  TModelErrorState = record
      errMsg : String;
      sbmlStr : String;
      ok : Boolean;
  end;

implementation

end.
