# Runs the app with one made-up chat, clicks its text and checks that the chat's console comes forward.
# Writes into ~\.claude, so it is meant for a throwaway machine such as a GitHub runner.
param([string]$Exe)
$ErrorActionPreference = 'Stop'
if (-not $env:CI) { throw 'Only run this on a throwaway machine.' }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class Win {
  [StructLayout(LayoutKind.Sequential)] public struct R { public int L, T, Rt, B; }
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
  [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr w, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr w, out R r);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(int f, int x, int y, int d, IntPtr e);
  public static string Front() { var s = new StringBuilder(200); GetWindowText(GetForegroundWindow(), s, 200); return s.ToString(); }
}
'@
function Shot($name) {
  $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
  $i = New-Object Drawing.Bitmap $b.Width, $b.Height
  [Drawing.Graphics]::FromImage($i).CopyFromScreen(0, 0, 0, 0, $i.Size); $i.Save("$PWD\$name.png")
}
$chat = Start-Process cmd -ArgumentList '/k', 'title ChatWindow' -PassThru
$claude = "$HOME\.claude"; New-Item -Force -ItemType Directory "$claude\sessions", "$claude\projects\x" | Out-Null
@{ pid = $chat.Id; sessionId = 'test'; entrypoint = 'cli' } | ConvertTo-Json | Set-Content "$claude\sessions\1.json"
$log = "$claude\projects\x\test.jsonl"
$code = (1..40 | ForEach-Object { "const row$_ = lids.map(l => l.open * $_); // keep watching" }) -join "`n"
function Say($message) { @{ type = 'assistant'; timestamp = [DateTime]::UtcNow.ToString('o'); message = $message } | ConvertTo-Json -Depth 9 -Compress | Add-Content $log }
Say @{ content = @(@{ type = 'tool_use'; id = '1'; name = 'Write'; input = @{ file_path = 'C:\a\eye.js'; content = $code } }) }
$main = $log
foreach ($n in 1..12) {   # helpers of that chat, enough to need more than the first 8 eyes
  $log = "$claude\projects\x\test\subagents\agent-$n.jsonl"
  New-Item -Force -ItemType Directory (Split-Path $log) | Out-Null
  '{"description":"Check the lids"}' | Set-Content "$claude\projects\x\test\subagents\agent-$n.meta.json"
  Say @{ content = @(@{ type = 'tool_use'; id = '1'; name = 'Write'; input = @{ file_path = 'C:\a\lids.js'; content = $code } }) }
}
$log = $main
$app = Start-Process $Exe -PassThru
Start-Sleep 20; Shot 'writing'
'{"type":"permission-mode","permissionMode":"plan"}' | Add-Content $log   # the next screenshots show the green eye
Say @{ content = @(@{ type = 'text'; text = 'done' }); stop_reason = 'end_turn' }
Start-Sleep 3
$app.Refresh(); if ($app.HasExited) { throw "The app closed with code $($app.ExitCode)" }
[Win]::SetForegroundWindow($app.MainWindowHandle) | Out-Null; Start-Sleep 1; Shot 'waiting'
"In front before the click: $([Win]::Front())"
$r = New-Object Win+R; [Win]::GetWindowRect($app.MainWindowHandle, [ref]$r) | Out-Null
[Win]::SetCursorPos($r.L + 100, $r.B - 90) | Out-Null; [Win]::mouse_event(2, 0, 0, 0, 0); [Win]::mouse_event(4, 0, 0, 0, 0)
Start-Sleep 3; Shot 'clicked'
$front = [Win]::Front(); "In front after the click: $front"
Stop-Process $app; Stop-Process $chat
if ($front -notlike '*ChatWindow*') { throw 'The chat window did not come forward.' }
