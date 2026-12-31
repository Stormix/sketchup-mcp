; Built by packaging/installer.ps1, which passes Version, Stage and Output.
#define Repo "https://github.com/stormixlabs/sketchup-mcp"

[Setup]
AppId={{6C1D0C0B-7C39-4A0C-9A55-5B1E3F0E2D27}
AppName=SketchUp MCP
AppVersion={#Version}
AppVerName=SketchUp MCP {#Version}
AppPublisher=Stormix
AppPublisherURL={#Repo}
AppSupportURL={#Repo}/issues
VersionInfoVersion={#Version}
DefaultDirName={localappdata}\Programs\SketchUpMCP
DisableDirPage=yes
DefaultGroupName=SketchUp MCP
DisableProgramGroupPage=yes
DisableReadyPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
CloseApplications=no
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
OutputDir={#Output}
OutputBaseFilename=SketchUp-MCP-Setup-Windows-x64
UninstallDisplayName=SketchUp MCP

[InstallDelete]
Type: files; Name: "{app}\sketchup-mcp.old-*.exe"
Type: files; Name: "{code:Plugins|2026}\sketchup_mcp\*.rb"; Check: HasSketchUp('2026')
Type: files; Name: "{code:Plugins|2027}\sketchup_mcp\*.rb"; Check: HasSketchUp('2027')

[Files]
; A running server also locks this runtime, so an update keeps the copy it finds.
Source: "{#Stage}\app\vcruntime140.dll"; DestDir: "{app}"; Flags: onlyifdoesntexist
Source: "{#Stage}\app\*"; DestDir: "{app}"; Excludes: "sketchup-mcp.exe,vcruntime140.dll"; Flags: ignoreversion recursesubdirs
Source: "{#Stage}\plugins\*"; DestDir: "{code:Plugins|2026}"; Flags: ignoreversion recursesubdirs; Check: HasSketchUp('2026')
Source: "{#Stage}\plugins\*"; DestDir: "{code:Plugins|2027}"; Flags: ignoreversion recursesubdirs; Check: HasSketchUp('2027')
; Last, so that a failure above leaves the installed server in place.
Source: "{#Stage}\app\sketchup-mcp.exe"; DestDir: "{app}"; Flags: ignoreversion; BeforeInstall: MoveRunningServer

[Icons]
Name: "{group}\Getting started"; Filename: "{app}\Getting started.html"
Name: "{group}\Connect AI apps"; Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""{app}\connect.ps1"" -Show"
Name: "{group}\Uninstall SketchUp MCP"; Filename: "{uninstallexe}"

[Run]
Filename: "{app}\Getting started.html"; Description: "Show me how to start"; Flags: postinstall shellexec skipifsilent nowait

[UninstallRun]
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\connect.ps1"" -Remove"; Flags: runhidden; RunOnceId: "Disconnect"

[UninstallDelete]
Type: files; Name: "{app}\sketchup-mcp.old-*.exe"
Type: files; Name: "{app}\connections.txt"

[Code]
function Plugins(Version: String): String;
begin
  Result := ExpandConstant('{userappdata}\SketchUp\SketchUp ' + Version + '\SketchUp\Plugins');
end;

function HasSketchUp(Version: String): Boolean;
begin
  Result := FileExists(ExpandConstant('{commonpf64}\SketchUp\SketchUp ' + Version + '\SketchUp\SketchUp.exe'))
    or DirExists(ExpandConstant('{userappdata}\SketchUp\SketchUp ' + Version));
end;

function Processes(Filter: String): Variant;
var
  Locator: Variant;
begin
  Locator := CreateOleObject('WbemScripting.SWbemLocator');
  Result := Locator.ConnectServer('.', 'root\cimv2').ExecQuery('SELECT * FROM Win32_Process WHERE ' + Filter);
end;

function SketchUpRunning: Boolean;
begin
  Result := Processes('Name = ''SketchUp.exe''').Count > 0;
end;

function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:UPDATE|0}') = '1';
end;

function InitializeSetup: Boolean;
begin
  Result := HasSketchUp('2026') or HasSketchUp('2027');
  if not Result then
    SuppressibleMsgBox('SketchUp 2026 or 2027 was not found on this computer.' + #13#10#13#10 +
      'Install SketchUp, open it once, then run this installer again.', mbError, MB_OK, IDOK);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Waits: Integer;
begin
  Result := '';
  if IsUpdate then
    Waits := 120;
  while SketchUpRunning do
    if Waits > 0 then
    begin
      Waits := Waits - 1;
      Sleep(500);
    end
    else if SuppressibleMsgBox('Save your work and close every SketchUp window, then choose Retry.',
      mbInformation, MB_RETRYCANCEL, IDCANCEL) = IDCANCEL then
    begin
      Result := 'SketchUp is still open. Close it, then run this installer again.';
      Exit;
    end;
end;

{ Windows cannot replace a running program but can rename it, so an open AI app keeps its old copy. }
procedure MoveRunningServer;
var
  Server: String;
begin
  Server := ExpandConstant('{app}\sketchup-mcp.exe');
  if FileExists(Server) and not DeleteFile(Server) then
    RenameFile(Server, ExpandConstant('{app}\sketchup-mcp.old-') + GetDateTimeString('yyyymmddhhnnss', #0, #0) + '.exe');
end;

procedure FillGettingStarted;
var
  Page: AnsiString;
  Text, Server: String;
begin
  LoadStringFromFile(ExpandConstant('{app}\Getting started.html'), Page);
  Text := UTF8Decode(Page);
  Server := ExpandConstant('{app}\sketchup-mcp.exe');
  StringChangeEx(Server, '&', '&amp;', True);
  StringChangeEx(Text, '%SERVER%', Server, True);
  SaveStringToFile(ExpandConstant('{app}\Getting started.html'), UTF8Encode(Text), False);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Code: Integer;
begin
  if CurStep = ssPostInstall then
  begin
    FillGettingStarted;
    Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
      '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\connect.ps1') + '"',
      '', SW_HIDE, ewWaitUntilTerminated, Code);
  end;
  if (CurStep = ssDone) and IsUpdate then
    SuppressibleMsgBox('SketchUp MCP is now version {#Version}.' + #13#10#13#10 +
      'You can open SketchUp again. Restart your AI app too.', mbInformation, MB_OK, IDOK);
end;

procedure CurPageChanged(CurPageID: Integer);
var
  Lines: TArrayOfString;
begin
  if (CurPageID = wpFinished) and LoadStringsFromFile(ExpandConstant('{app}\connections.txt'), Lines) then
  begin
    WizardForm.FinishedLabel.Caption := 'SketchUp MCP is installed.' + #13#10#13#10 + StringJoin(#13#10, Lines) + #13#10#13#10 +
      'Quit your AI app completely and reopen it, then open SketchUp.';
    WizardForm.IncTopDecHeight(WizardForm.RunList, WizardForm.AdjustLabelHeight(WizardForm.FinishedLabel));
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Items, Item: Variant;
  Path: String;
  I: Integer;
begin
  if CurUninstallStep <> usUninstall then
    Exit;
  Items := Processes('Name LIKE ''sketchup-mcp%''');
  for I := 0 to Items.Count - 1 do
  begin
    Item := Items.ItemIndex(I);
    if not VarIsNull(Item.ExecutablePath) then
    begin
      Path := Item.ExecutablePath;
      if Pos(Lowercase(ExpandConstant('{app}\')), Lowercase(Path)) = 1 then
        Item.Terminate();
    end;
  end;
  Sleep(500);
end;
