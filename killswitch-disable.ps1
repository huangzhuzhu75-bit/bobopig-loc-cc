# killswitch-disable.ps1 — 删除 killswitch-enable.ps1 建的全部防火墙规则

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

$rules = Get-NetFirewallRule -Group "ClaudeKillSwitch" -ErrorAction SilentlyContinue
if ($rules) {
    $rules | Remove-NetFirewallRule
    Write-Host "已删除 $($rules.Count) 条断网保护规则，Claude 和浏览器恢复直连能力。"
} else {
    Write-Host "没找到断网保护规则（可能已经删过了）。"
}
Read-Host "按回车关闭"
