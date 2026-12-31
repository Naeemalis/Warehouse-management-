#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif

[Setup]
AppId={{B2C54B2E-5F9B-4DCE-9B20-8B1A7E2A4C61}
AppName=NaeemSoft WMS
AppVersion={#AppVersion}
AppPublisher=NaeemSoft
DefaultDirName={autopf}\NaeemSoft\WMS
DefaultGroupName=NaeemSoft WMS
OutputDir=..\dist
OutputBaseFilename=NaeemSoft-WMS-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\naeemsoft_wms.exe
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
PrivilegesRequired=admin
UninstallDisplayName=NaeemSoft WMS
CloseApplications=yes
CloseApplicationsFilter=naeemsoft_wms.exe
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional shortcuts:"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\NaeemSoft WMS"; Filename: "{app}\naeemsoft_wms.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\NaeemSoft WMS"; Filename: "{app}\naeemsoft_wms.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\naeemsoft_wms.exe"; Description: "Launch NaeemSoft WMS"; Flags: nowait runasoriginaluser
