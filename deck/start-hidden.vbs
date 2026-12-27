' Start the deck server without a window (used at Windows login) and restart it if it dies.
' Output goes to server.log in this folder (older ones: server.1.log ... server.5.log).
' Restarts are recorded in restart.log. Stop it with stop.bat (that ends this script first, so no restart).
Option Explicit
Dim fso, sh, dir, code, began, ran, delay, f
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
sh.CurrentDirectory = dir
delay = 5
Do
    began = Now
    code = sh.Run("powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\server.ps1"" -Log", 0, True)
    If code = 0 Then Exit Do   ' exit 0 = another server is already running
    ran = DateDiff("s", began, Now)
    ' Died soon after starting: wait longer each time (up to 60 s). Otherwise restart after 5 s.
    If ran < 60 Then
        delay = delay * 2
        If delay > 60 Then delay = 60
    Else
        delay = 5
    End If
    On Error Resume Next
    Set f = fso.OpenTextFile(dir & "\restart.log", 8, True)
    f.WriteLine Now & "  server exited (code " & code & ") after " & ran & " s, restarting in " & delay & " s"
    f.Close
    On Error GoTo 0
    WScript.Sleep delay * 1000
Loop
