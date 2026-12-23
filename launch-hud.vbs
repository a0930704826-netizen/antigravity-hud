' Antigravity HUD - silent launcher (no console window is shown)
Option Explicit
Dim sh, fso, baseDir, ps1, cmd
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
baseDir = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = baseDir & "\antigravity-hud.ps1"
If Not fso.FileExists(ps1) Then WScript.Quit 1
cmd = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File """ & ps1 & """"
sh.Run cmd, 0, False
