program FormStreamProbe;

{ Does every .fmx actually LOAD?

  This exists because of a bug the compiler cannot see. `ufPickParameter.fmx`
  carried `StyledSettings` and `TextSettings.Font.*` on a TListBox, copied from a
  TMemo where both are valid. FMX's TListBox is a TScrollBox, not a TTextControl,
  and publishes neither - so the form compiled perfectly and then raised
  "Property StyledSettings does not exist" the moment a user opened it.

  A .fmx is a resource, not code. Nothing checks it against the components it
  names until the form is constructed, which in a GUI application means "when the
  user reaches that screen" - and for a dialog reached only after a 200-replicate
  bootstrap, that can be a very long way in.

  So: construct every form, once, in a program small enough to run in a second.
  Constructing is the whole test. Anything the streaming system rejects raises
  here instead of in front of a user. }

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  System.UITypes,
  FMX.Forms,
  FMX.Types,
  ufPickParameter in '..\ufPickParameter.pas' {frmPickParameter},
  ufPreferences in '..\ufPreferences.pas' {frmPreferences},
  uCommonTypes in '..\uCommonTypes.pas',
  uFitParameter in '..\uFitParameter.pas',
  uParameterScale in '..\Optimizers\Global\uParameterScale.pas',
  uFitResult in '..\uFitResult.pas',
  uLinearAlgebra in '..\Optimizers\uLinearAlgebra.pas',
  uOptimizerBase in '..\Optimizers\uOptimizerBase.pas',
  uBootstrap in '..\Optimizers\uBootstrap.pas',
  uProfileLikelihood in '..\Optimizers\uProfileLikelihood.pas',
  uPRNG in '..\Optimizers\Global\uPRNG.pas',
  uAppPreferences in '..\uAppPreferences.pas';

var
  failures : integer = 0;


procedure say (const text : string);
begin
  WriteLn (text);
  Flush (Output);
end;


{ Constructs one form and frees it, reporting whatever the streaming system said
  rather than just "it failed" - the message names the offending property, which
  is the entire diagnostic. }
procedure probe (const name : string; cls : TComponentClass);
var
  form : TComponent;
begin
  form := nil;
  try
    try
      form := cls.Create (nil);
      say ('  PASS  ' + name + ' streams');
    except
      on E: Exception do
         begin
         say ('  FAIL  ' + name + ': ' + E.ClassName + ': ' + E.Message);
         Inc (failures);
         end;
    end;
  finally
    form.Free;
  end;
end;


begin
  say ('=== every .fmx is constructed once ===');
  say ('');

  { Application.Initialize before any form: FMX needs its platform services and
    its style book up before a styled control can be created. }
  Application.Initialize;

  probe ('ufPickParameter', TfrmPickParameter);
  probe ('ufPreferences',   TfrmPreferences);

  { ufMain is deliberately NOT probed. Its FormCreate loads libroadrunner and
    libantimony, builds a plot component and reads the preferences file, so
    constructing it here would test all of that rather than the .fmx, and would
    fail for reasons that have nothing to do with streaming. It is also the one
    form that cannot reach a user unopened. }

  say ('');
  if failures = 0 then
     say ('All checks passed.')
  else
     begin
     say (Format ('%d CHECK(S) FAILED.', [failures]));
     ExitCode := 1;
     end;
end.
