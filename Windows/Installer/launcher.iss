#ifndef AppVersion
  #error AppVersion must be passed by the build script
#endif
[Setup]
AppId={{14D4A6A9-568D-46E7-B2F6-22AFA190E5EC}
AppName=Local Route Launcher
AppVersion={#AppVersion}
AppPublisher=Oliver
AppPublisherURL=https://github.com/oliver804/Local-Route-Launcher
AppSupportURL=https://github.com/oliver804/Local-Route-Launcher/issues
DefaultDirName={localappdata}\Programs\Local Route Launcher
DefaultGroupName=Local Route Launcher
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Windows 10 1809 (build 17763), including LTSC 2019; keep Windows 11 eligible.
; Do not raise this to the build machine's OS version (see docs/WINDOWS-COMPATIBILITY.md).
MinVersion=10.0.17763
OutputDir=..\..\dist\{#AppVersion}
OutputBaseFilename=Local-Route-Launcher-{#AppVersion}-windows-x64-setup
SetupIconFile=..\..\build\windows\Launcher.ico
UninstallDisplayIcon={app}\LocalRouteLauncher.exe
AppMutex=Local\LocalRouteLauncher
CloseApplications=no
RestartApplications=no
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
LicenseFile=..\..\LICENSE
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"; Flags: unchecked
[Files]
Source: "..\..\build\windows\publish\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Icons]
Name: "{group}\Local Route Launcher"; Filename: "{app}\LocalRouteLauncher.exe"
Name: "{autodesktop}\Local Route Launcher"; Filename: "{app}\LocalRouteLauncher.exe"; Tasks: desktopicon
[Run]
Filename: "{app}\LocalRouteLauncher.exe"; Description: "Open Local Route Launcher"; Flags: nowait postinstall skipifsilent
; Settings intentionally remain in LocalAppData\LocalRouteLauncher after uninstall.

[Code]
function InitializeUninstall(): Boolean;
var
  Code: Integer;
begin
  Result := True;
  if not RegKeyExists(HKLM64, 'SYSTEM\CurrentControlSet\Services\LocalRouteLauncherRouting') then Exit;
  Result := False;
  if UninstallSilent then Exit;
  if CheckForMutexes('Local\LocalRouteLauncher') then begin
    MsgBox('Stop Gemini and Muse and exit Local Route Launcher before uninstalling.', mbInformation, MB_OK);
    Exit;
  end;
  if MsgBox('Remove the shared Gemini and Muse routing service before uninstalling? This requires administrator approval.',
            mbConfirmation, MB_YESNO) <> IDYES then Exit;
  if ShellExec('runas', ExpandConstant('{app}\RoutingServiceSetup.exe'), '--remove',
               ExpandConstant('{sys}'), SW_SHOWNORMAL, ewWaitUntilTerminated, Code) then begin
    Result := (Code = 0) or (Code = 1060) or (Code = 3010);
    if Code = 3010 then MsgBox('Restart Windows to finish removing service files.', mbInformation, MB_OK);
  end;
  if not Result then MsgBox('Could not remove the routing service. Uninstall cancelled.', mbError, MB_OK);
end;
