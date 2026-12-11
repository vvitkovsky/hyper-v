#Requires -Version 5.1
# VMS v10's desktop applications sign in through the default browser: System
# Manager and Spotter open https://sso.mirasys.local:9300/login (the VM's own
# SSO service) and the page hands the result back through a mirasys-vau: link.
# On a fresh Windows, Microsoft Edge puts three things in the way: its
# first-run pages, the question whether to save the password, and the question
# whether the page may open the application. This guest script block turns
# them off with Edge policies, for this test VM only. It returns the policies
# it set.
$script:VMSBrowserPolicyGuest={
    $key='HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    $null=New-Item -Path $key -Force
    Set-ItemProperty -Path $key -Name HideFirstRunExperience -Value 1 -Type DWord
    Set-ItemProperty -Path $key -Name PasswordManagerEnabled -Value 0 -Type DWord
    Set-ItemProperty -Path $key -Name AutoLaunchProtocolsFromOrigins -Value '[{"protocol":"mirasys-vau","allowed_origins":["https://sso.mirasys.local:9300"]}]' -Type String
    # A running Edge keeps the old behaviour until it is started again.
    Get-Process -Name msedge -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    'HideFirstRunExperience, PasswordManagerEnabled=0, AutoLaunchProtocolsFromOrigins (mirasys-vau from https://sso.mirasys.local:9300)'
}
