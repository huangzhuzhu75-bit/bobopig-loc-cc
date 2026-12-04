# ============================================================================
# killswitch-enable.ps1 — PC 断网保护（硬版）：锁住 Claude 桌面端和浏览器
#
# 原理：给 Claude 桌面端和主流浏览器加出站规则，封掉全部公网 IP，
# 只放行：局域网、保留地址、以及 FlClash 的 fake-ip 段 (198.18.0.0/15)。
# - FlClash 开着（TUN 模式）：这些程序的流量先变成 fake-ip 进隧道 → 放行，正常用。
# - FlClash 没开/崩了/刚开机还没起来：程序解析出真实公网 IP → 被规则挡死，
# 一个包都发不出去，Claude 不可能看到你的真实 IP。
# - 蓝屏/重启后规则依然生效（防火墙规则是持久化的，开机就先生效）。
# 前提：浏览器的「安全 DNS / DoH」保持关闭（你已关），否则浏览器会绕过
# fake-ip 直接连真实 IP，那时会被本规则误伤（连不上，而不是泄漏）。
# 范围：只锁 Claude 桌面端 + 检测到的浏览器 + Orca 及其跑的 agent 本体
# （Claude Code / Codex 命令行）。Tailscale 和其他软件不受影响。
# 关闭：运行 killswitch-disable.ps1 即可全部删除。
# ============================================================================

# --- 需要管理员权限，没有就自动提权重启自己 ---
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
if ($PSCommandPath) {
Write-Host "需要管理员权限，正在提权重新运行……"
Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
} else {
Write-Host "请先打开【管理员】PowerShell，再粘贴运行那行命令。"
}
exit
}

$Group = "ClaudeKillSwitch"
# 公网 IPv4 段（已挖掉：10/8、172.16/12、192.168/16 局域网，100.64/10 Tailscale，
# 169.254/16，127/8 回环，198.18.0.0/15 FlClash fake-ip 段）
$BlockRanges = @(
"0.0.0.0-9.255.255.255",
"11.0.0.0-100.63.255.255",
"100.128.0.0-126.255.255.255",
"128.0.0.0-169.253.255.255",
"169.255.0.0-172.15.255.255",
"172.32.0.0-192.167.255.255",
"192.169.0.0-198.17.255.255",
"198.20.0.0-223.255.255.255"
)

$Candidates = @(
@{ Name = "Claude"; Paths = @("$env:LOCALAPPDATA\AnthropicClaude\Claude.exe", "$env:LOCALAPPDATA\Programs\Claude\Claude.exe", "C:\Program Files\Claude\Claude.exe")},
@{ Name = "Chrome"; Paths = @("C:\Program Files\Google\Chrome\Application\chrome.exe", "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe", "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe")},
@{ Name = "Edge"; Paths = @("C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe", "C:\Program Files\Microsoft\Edge\Application\msedge.exe")},
@{ Name = "Firefox"; Paths = @("C:\Program Files\Mozilla Firefox\firefox.exe", "C:\Program Files (x86)\Mozilla Firefox\firefox.exe")},
@{ Name = "Brave"; Paths = @("C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe", "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe")},
@{ Name = "Orca"; Paths = @("$env:LOCALAPPDATA\Programs\Orca\Orca.exe", "$env:LOCALAPPDATA\Programs\orca\Orca.exe", "$env:LOCALAPPDATA\Orca\Orca.exe", "C:\Program Files\Orca\Orca.exe")},
@{ Name = "ClaudeCode"; Paths = @("$env:USERPROFILE\.local\bin\claude.exe")},
@{ Name = "Codex"; Paths = @("$env:USERPROFILE\.local\bin\codex.exe", "$env:APPDATA\npm\codex.exe")}
)

# 幂等：先清掉旧的同组规则
Get-NetFirewallRule -Group $Group -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue

$covered = @()
foreach ($app in $Candidates) {
$exe = $app.Paths | Where-Object { Test-Path $_} | Select-Object -First 1
if (-not $exe) { continue}
New-NetFirewallRule -DisplayName "KS-Block-$($app.Name)-v4" -Group $Group `
-Direction Outbound -Action Block -Enabled True -Profile Any `
-Program $exe -RemoteAddress $BlockRanges | Out-Null
New-NetFirewallRule -DisplayName "KS-Block-$($app.Name)-v6" -Group $Group `
-Direction Outbound -Action Block -Enabled True -Profile Any `
-Program $exe -RemoteAddress "2000::/3" | Out-Null
$covered += "$($app.Name) ($exe)"
}

Write-Host ""
Write-Host "======================================================================"
if ($covered.Count -gt 0) {
Write-Host " 断网保护已开启，已锁住以下程序（FlClash 没开时它们连不上公网）："
$covered | ForEach-Object { Write-Host " - $_"}
} else {
Write-Host " 警告：候选路径里一个程序都没找到，规则建了但没锁住任何程序。"
Write-Host " 把你实际用的 Claude/浏览器安装路径发给 Muse，让它补上。"
}
Write-Host ""
Write-Host " 现在验证一下（重要）："
Write-Host " 1) 完全退出 FlClash，打开 Claude / 浏览器 → 应该连不上网（这是对的）。"
Write-Host " 2) 重新打开 FlClash 并连上节点 → 应该恢复正常。"
Write-Host " 解除：运行 killswitch-disable.ps1。"
Write-Host "======================================================================"
Read-Host "按回车关闭"
