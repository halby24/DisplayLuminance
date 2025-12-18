Set shell = CreateObject("WScript.Shell")
shell.CurrentDirectory = "E:\Repos\python\DisplayLuminance"
shell.Run "cmd /c uv run set-display-luminance", 0, False
