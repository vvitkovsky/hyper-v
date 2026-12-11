# Removes this checkout's vm-* skill links from ~\.claude\skills (Claude Code)
# and ~\.agents\skills (Codex): the opposite of register-skills.ps1. Only
# links that point into this checkout are removed, never a folder or another
# checkout's link, and nothing in the checkout itself: the settings and saved
# accounts in ~\.vm, the VMs, the templates and their nightly tasks all stay.
# Unregister a template first (vm-create-template) when its nightly updates
# should stop too. Needs no administrator.
[CmdletBinding()]
param()
& (Join-Path $PSScriptRoot 'register-skills.ps1') -Remove
exit $LASTEXITCODE
