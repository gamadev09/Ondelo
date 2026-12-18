; Ondelo Desktop Windows Installer (Inno Setup 6)
; Build distributable first:  .\gradlew.bat :ondelo-desktop:createDistributable
; Then compile installer:     iscc ondelo-desktop\installer\Ondelo.iss

#define MyAppName "Ondelo"
#define MyAppVersion "1.0.0"
#define MyAppPublisher "gamadev09"
#define MyAppURL "https://gamadev09.github.io/Ondelo/"
#define MyAppExeName "Ondelo.exe"

[Setup]
AppId={{8D7C4E12-5B2A-4F6D-9C3E-2A7E1B6F4D91}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL=https://github.com/gamadev09/Ondelo/issues
AppUpdatesURL=https://github.com/gamadev09/Ondelo/releases
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\release-out
OutputBaseFilename=Ondelo-windows
SetupIconFile=..\src\main\resources\icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
WizardStyle=modern dark
WizardImageFile=wizard-side.bmp
WizardSmallImageFile=wizard-small.bmp
WizardImageStretch=no
Compression=lzma2/max
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"
Name: "portuguese"; MessagesFile: "compiler:Languages\Portuguese.isl"
Name: "french"; MessagesFile: "compiler:Languages\French.isl"
Name: "german"; MessagesFile: "compiler:Languages\German.isl"
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "..\build\compose\binaries\main\app\Ondelo\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
