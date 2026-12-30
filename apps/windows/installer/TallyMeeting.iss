#if GetEnv("TALLY_BUILD_FLAVOR") == "official"
  #define MyAppName "Tally Meeting"
  #define MyAppId "app.tally.meeting"
  #define MyArtifact "Tally-Meeting"
  #define MyPublishDir "publish-meeting-win-x64"
#elif GetEnv("TALLY_BUILD_FLAVOR") == "dev"
  #define MyAppName "Tally Meeting Dev"
  #define MyAppId "app.tally.meeting.dev"
  #define MyArtifact "Tally-Meeting-Dev"
  #define MyPublishDir "publish-meeting-dev-win-x64"
#elif (GetEnv("TALLY_BUILD_FLAVOR") == "opensource") || (GetEnv("TALLY_BUILD_FLAVOR") == "")
  #define MyAppName "Tally Meeting Open Source"
  #define MyAppId "app.tally.meeting.opensource"
  #define MyArtifact "Tally-Meeting-OpenSource"
  #define MyPublishDir "publish-meeting-opensource-win-x64"
#else
  #error Invalid TALLY_BUILD_FLAVOR
#endif
#define MyAppVersion "0.10.0"
#define MyAppExeName "TallyMeeting.exe"

[Setup]
AppId={{{#MyAppId}}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=Tally
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputBaseFilename={#MyArtifact}-v{#MyAppVersion}-Windows-Setup-x64
SetupIconFile=..\Resources\TallyMeeting.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\build\{#MyPublishDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
