param([int]$ExitCode=0)
# Disposable provider model: no provider binary, environment mutation, auth input or network.
if ([Console]::IsInputRedirected -ne [Console]::IsOutputRedirected) { exit 91 }
exit $ExitCode
