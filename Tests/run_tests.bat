@echo off
REM Builds and runs the non-UI smoke tests.
REM The exes are emitted into Win64\Debug so they pick up libantimony.dll and
REM libRoadRunner\bin\roadrunner_c_api.dll exactly as the real application does.

setlocal
call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat"
cd /d "%~dp0"

if not exist "..\Win64\Debug\TestDcu" mkdir "..\Win64\Debug\TestDcu"

REM -$Q+ -$R+ match the application's Debug configuration
REM (DCC_IntegerOverflowCheck / DCC_RangeChecking in modelFittingProject.dproj).
REM A plain dcc64 command line defaults BOTH OFF, so without these the tests
REM compile under weaker rules than the thing they are testing - which is exactly
REM how splitmix64's intentional wrap-around passed every test and then raised
REM "Integer overflow" on the first PSO/DE run in the real application.
set DCCOPTS=-B -E..\Win64\Debug -N0..\Win64\Debug\TestDcu -$Q+ -$R+ ^
  -NSSystem;Xml;Data;Datasnap;Web;Soap;Winapi;System.Win;FMX ^
  -U"..;..\Optimizers;..\Optimizers\Global;..\..\..\CommonCode\libRoadRunner"

set FAILED=0

echo === Building tests ===
dcc64.exe %DCCOPTS% TestModelLoad.dpr   || goto :buildfailed
dcc64.exe %DCCOPTS% TestDataImport.dpr  || goto :buildfailed
dcc64.exe %DCCOPTS% TestPreview.dpr     || goto :buildfailed
dcc64.exe %DCCOPTS% TestFitting.dpr     || goto :buildfailed
dcc64.exe %DCCOPTS% TestMarquardt.dpr   || goto :buildfailed
dcc64.exe %DCCOPTS% TestSteadyState.dpr || goto :buildfailed
dcc64.exe %DCCOPTS% TestProject.dpr     || goto :buildfailed
dcc64.exe %DCCOPTS% TestParameterScale.dpr || goto :buildfailed
dcc64.exe %DCCOPTS% TestLogScaleFit.dpr    || goto :buildfailed
dcc64.exe %DCCOPTS% TestBootstrap.dpr      || goto :buildfailed
dcc64.exe %DCCOPTS% TestBootstrapFit.dpr   || goto :buildfailed
REM A .fmx is a resource, not code: nothing checks it against the components it
REM names until the form is constructed. A TListBox carrying a TMemo's
REM StyledSettings compiled fine and raised in front of the user.
dcc64.exe %DCCOPTS% FormStreamProbe.dpr    || goto :buildfailed

echo.
"..\Win64\Debug\TestModelLoad.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestDataImport.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestPreview.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestFitting.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestMarquardt.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestSteadyState.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestProject.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestParameterScale.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestLogScaleFit.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestBootstrap.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\TestBootstrapFit.exe"
if errorlevel 1 set FAILED=1

echo.
"..\Win64\Debug\FormStreamProbe.exe"
if errorlevel 1 set FAILED=1

echo.
if "%FAILED%"=="1" (
  echo ONE OR MORE SUITES FAILED.
  exit /b 1
)
echo All suites passed.
exit /b 0

:buildfailed
echo Compilation failed.
exit /b 1
