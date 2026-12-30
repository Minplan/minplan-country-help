$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'CountryHelpPipeline.psm1') -Force

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw $Message
    }
}

function Assert-Throws {
    param([scriptblock]$Action, [string]$Message)
    try {
        & $Action
    }
    catch {
        return
    }
    throw $Message
}

$directory = Join-Path ([System.IO.Path]::GetTempPath()) ("minplan-country-help-" + [guid]::NewGuid().ToString('N'))
[System.IO.Directory]::CreateDirectory($directory) | Out-Null
try {
    $generatedAt = [datetime]::SpecifyKind([datetime]'2026-11-12T12:00:00', [DateTimeKind]::Utc)
    $hotline = [pscustomobject]@{
        countries = [pscustomobject]@{
            DK = [pscustomobject]@{
                country = [pscustomobject]@{ iso_code = 'DK'; name = 'Denmark' }
                emergency_services = @([pscustomobject]@{ name = 'Emergency'; phone = '112' })
                hotlines = @(
                    [pscustomobject]@{
                        id = 'dk-line'
                        name = 'Crisis line'
                        categories = @('suicide', 'crisis')
                        contacts = [pscustomobject]@{
                            phone = '70 201 201'
                            phone_alt = $null
                            email = 'help@example.invalid'
                            website = 'https://example.invalid'
                            chat_url = $null
                            address = $null
                        }
                        source = [pscustomobject]@{ url = 'https://official.example.invalid' }
                    }
                )
                metadata = [pscustomobject]@{ data_sources = @('https://official.example.invalid') }
            }
        }
    }
    $control = [pscustomobject]@{
        data = @(
            [pscustomobject]@{
                country = 'DK'
                emergency = [pscustomobject]@{ number = '112' }
                crisis = [pscustomobject]@{ number = '70201201' }
            }
        )
    }

    $first = New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $control -PreviousDocument $null -GeneratedAt $generatedAt
    Test-ApprovedCountryHelpDocument $first
    Assert-True ($first.countries.DK.emergency_numbers[0].phone -eq '112') 'Matching emergency-number values were not accepted.'
    Assert-True ($first.countries.DK.helplines[0].phone -eq '70 201 201') 'Matching crisis-line values were not accepted.'
    Write-Output 'PASS: matching source numbers are reconciled and produce a valid approved JSON document.'

    $hotline.countries.DK.hotlines[0].contacts.phone_alt = '70 201 201'
    $hotline.countries.DK.hotlines[0].contacts.phone = '99999999'
    $alternate = New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $control -PreviousDocument $null -GeneratedAt $generatedAt
    Assert-True ($alternate.countries.DK.helplines[0].phone -eq '70 201 201') 'An unmatched primary phone was published instead of the agreed alternative.'
    $hotline.countries.DK.hotlines[0].contacts.phone = '70 201 201'
    $hotline.countries.DK.hotlines[0].contacts.phone_alt = $null
    Write-Output 'PASS: only the phone number actually agreed by both sources is published.'

    $previousWithExtra = $first | ConvertTo-Json -Depth 100 | ConvertFrom-Json
    $previousWithExtra.countries.DK.helplines += [pscustomobject]@{
        record_id = 'helpline-DK-previous'
        full_name = 'Previously approved'
        phone = '12345678'
    }
    $previousWithExtra.countries.DK.emergency_numbers += [pscustomobject]@{
        record_id = 'emergency-DK-previous'
        full_name = 'Previously approved emergency'
        phone = '123'
    }
    $partialMatch = New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $control -PreviousDocument $previousWithExtra -GeneratedAt $generatedAt
    Assert-True (@($partialMatch.countries.DK.helplines | Where-Object { $_.record_id -eq 'helpline-DK-previous' -and $_.phone -eq '12345678' }).Count -eq 1) 'A previous helpline disappeared when another helpline matched.'
    Assert-True (@($partialMatch.countries.DK.helplines | Where-Object { $_.record_id -eq 'helpline-DK-dk-line' }).Count -eq 1) 'An agreed helpline was duplicated.'
    Assert-True (@($partialMatch.countries.DK.emergency_numbers | Where-Object { $_.record_id -eq 'emergency-DK-previous' -and $_.phone -eq '123' }).Count -eq 1) 'A previous emergency number disappeared when another number matched.'
    Assert-True (@($partialMatch.diagnostics | Where-Object { $_ -like '*retained for review*' }).Count -eq 2) 'Retained unmatched entries were not flagged for review.'
    Write-Output 'PASS: a partial match preserves and flags other previously approved numbers.'

    $differentControl = [pscustomobject]@{
        data = @(
            [pscustomobject]@{
                country = 'DK'
                emergency = [pscustomobject]@{ number = '999' }
                crisis = [pscustomobject]@{ number = '9999' }
            }
        )
    }
    $retained = New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $differentControl -PreviousDocument $first -GeneratedAt $generatedAt.AddDays(1)
    Assert-True ($retained.countries.DK.emergency_numbers[0].phone -eq '112') 'Source disagreement replaced the approved emergency number.'
    Assert-True ($retained.countries.DK.helplines[0].phone -eq '70 201 201') 'Source disagreement replaced the approved helpline.'
    Write-Output 'PASS: disagreement retains the last accepted values.'

    $missingControl = [pscustomobject]@{
        data = @([pscustomobject]@{ country = 'DK'; emergency = $null; crisis = $null })
    }
    $missing = New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $missingControl -PreviousDocument $first -GeneratedAt $generatedAt.AddDays(2)
    Assert-True ($missing.countries.DK.emergency_numbers[0].phone -eq '112') 'Missing control data replaced the approved emergency number.'
    Assert-True ($missing.countries.DK.helplines[0].phone -eq '70 201 201') 'Missing control data replaced the approved helpline.'
    Write-Output 'PASS: missing source values retain the last accepted values.'

    $partialControl = [pscustomobject]@{
        data = @(
            [pscustomobject]@{
                country = 'DK'
                emergency = [pscustomobject]@{ number = '112' }
                crisis = $null
            }
        )
    }
    $partial = New-ApprovedCountryHelpDocument `
        -HotlineIndex $hotline `
        -ControlDataset $partialControl `
        -PreviousDocument $null `
        -GeneratedAt $generatedAt.AddDays(3)
    Test-ApprovedCountryHelpDocument $partial
    Assert-True ($partial.countries.DK.helplines.Count -eq 0) 'A missing helpline was emitted as a null record.'
    Write-Output 'PASS: missing services without prior approved data produce empty arrays, not null records.'

    $currentPath = Join-Path $directory 'current.json'
    $historyPath = Join-Path $directory 'versions'
    Publish-ApprovedCountryHelpDocument -Document $first -CurrentPath $currentPath -HistoryDirectory $historyPath
    $originalText = Get-Content -LiteralPath $currentPath -Raw
    Assert-True (Get-AvailableApprovedJson $currentPath) 'A successfully published JSON file was not readable.'

    Assert-Throws {
        $badIndex = [pscustomobject]@{ countries = [pscustomobject]@{ DK = [pscustomobject]@{ country = $null } } }
        New-ApprovedCountryHelpDocument -HotlineIndex $badIndex -ControlDataset $control -PreviousDocument $first
    } 'Malformed source data did not fail validation.'
    Assert-True ((Get-Content -LiteralPath $currentPath -Raw) -eq $originalText) 'Invalid source data altered the previously approved JSON.'
    Write-Output 'PASS: malformed source data is rejected without changing the published JSON.'

    Assert-Throws {
        Publish-ApprovedCountryHelpDocument `
            -Document $retained `
            -CurrentPath $currentPath `
            -HistoryDirectory $historyPath `
            -BeforeCurrentReplace { throw 'simulated publication failure' }
    } 'The simulated publication failure did not propagate.'
    Assert-True ((Get-Content -LiteralPath $currentPath -Raw) -eq $originalText) 'A failed current-file replacement changed the previous file.'
    Write-Output 'PASS: a failed publication leaves the current JSON intact.'

    $versionPath = Join-Path $historyPath "$($first.revision).json"
    Assert-True (Test-Path -LiteralPath $versionPath) 'The versioned history file was not written.'
    $restored = Get-Content -LiteralPath $versionPath -Raw | ConvertFrom-Json
    Test-ApprovedCountryHelpDocument $restored
    Write-Output 'PASS: the versioned history file can be validated for rollback.'

    $statePath = Join-Path $directory 'notification-state.json'
    $sentMessages = [System.Collections.Generic.List[object]]::new()
    $send = { param($subject, $body) $sentMessages.Add([pscustomobject]@{ Subject = $subject; Body = $body }) }
    $firstNotice = Invoke-CountryHelpNotification -StatePath $statePath -FailureReason 'Source timeout' -ApprovedJsonAvailable $true -OccurredAt $generatedAt -SendMail $send
    $duplicateNotice = Invoke-CountryHelpNotification -StatePath $statePath -FailureReason 'Source timeout' -ApprovedJsonAvailable $false -OccurredAt $generatedAt.AddHours(1) -SendMail $send
    Assert-True ($firstNotice -eq 'failure-notified' -and $duplicateNotice -eq 'duplicate-suppressed') 'Identical errors were not deduplicated.'
    Assert-True ($sentMessages.Count -eq 1 -and $sentMessages[0].Body.Contains('Source timeout') -and $sentMessages[0].Body.Contains('available')) 'The failure email omitted required details.'
    $recovery = Invoke-CountryHelpNotification -StatePath $statePath -FailureReason $null -ApprovedJsonAvailable $true -OccurredAt $generatedAt.AddDays(1) -SendMail $send
    $duplicateRecovery = Invoke-CountryHelpNotification -StatePath $statePath -FailureReason $null -ApprovedJsonAvailable $true -OccurredAt $generatedAt.AddDays(2) -SendMail $send
    Assert-True ($recovery -eq 'recovery-notified' -and $duplicateRecovery -eq 'no-active-failure' -and $sentMessages.Count -eq 2) 'Recovery notification was not sent exactly once.'
    Write-Output 'PASS: duplicate failure emails are suppressed and recovery sends exactly one email.'

    $neverStarted = [pscustomobject]@{ workflow_runs = @() }
    Assert-True ((Get-MonthlyWorkflowFailure $neverStarted $generatedAt) -like '*never started*') 'The monitor did not detect a missing scheduled run.'
    Assert-True (
        $null -eq (Get-MonthlyWorkflowFailure -WorkflowRuns $neverStarted -Now $generatedAt -WorkflowCreatedAt $generatedAt.AddDays(-1))
    ) 'The monitor reported a missing run before a newly enabled schedule had a chance to run.'
    Assert-True (
        (Get-MonthlyWorkflowFailure -WorkflowRuns $neverStarted -Now $generatedAt -WorkflowCreatedAt $generatedAt.AddDays(-36)) -like '*never started*'
    ) 'The monitor did not report a schedule that remained inactive beyond its grace period.'
    $oldRun = [pscustomobject]@{
        workflow_runs = @([pscustomobject]@{
            created_at = $generatedAt.AddDays(-36).ToString('o')
            status = 'completed'
            conclusion = 'success'
            event = 'schedule'
        })
    }
    Assert-True ((Get-MonthlyWorkflowFailure $oldRun $generatedAt) -like '*did not start*') 'The monitor did not detect a stale monthly update.'
    $manualAfterOld = [pscustomobject]@{
        workflow_runs = @(
            [pscustomobject]@{ created_at = $generatedAt.AddDays(-1).ToString('o'); status = 'completed'; conclusion = 'success'; event = 'workflow_dispatch' },
            $oldRun.workflow_runs[0]
        )
    }
    Assert-True ((Get-MonthlyWorkflowFailure $manualAfterOld $generatedAt) -like '*did not start*') 'A manual run hid a scheduled run that no longer starts.'
    $rerunAfterFailure = [pscustomobject]@{
        workflow_runs = @(
            [pscustomobject]@{ created_at = $generatedAt.AddHours(-1).ToString('o'); status = 'completed'; conclusion = 'success'; event = 'workflow_dispatch' },
            [pscustomobject]@{ created_at = $generatedAt.AddDays(-2).ToString('o'); status = 'completed'; conclusion = 'failure'; event = 'schedule' }
        )
    }
    Assert-True ($null -eq (Get-MonthlyWorkflowFailure $rerunAfterFailure $generatedAt)) 'A successful manual rerun did not clear a failed scheduled run.'
    $cancelledLatest = [pscustomobject]@{
        workflow_runs = @(
            [pscustomobject]@{ created_at = $generatedAt.AddHours(-1).ToString('o'); status = 'completed'; conclusion = 'cancelled'; event = 'workflow_dispatch' },
            [pscustomobject]@{ created_at = $generatedAt.AddDays(-2).ToString('o'); status = 'completed'; conclusion = 'success'; event = 'schedule' }
        )
    }
    Assert-True ($null -eq (Get-MonthlyWorkflowFailure $cancelledLatest $generatedAt)) 'A cancelled run was reported as a failure.'
    $failedLatest = [pscustomobject]@{
        workflow_runs = @([pscustomobject]@{ created_at = $generatedAt.AddDays(-2).ToString('o'); status = 'completed'; conclusion = 'timed_out'; event = 'schedule' })
    }
    Assert-True ((Get-MonthlyWorkflowFailure $failedLatest $generatedAt) -like "*ended with 'timed_out'*") 'A timed-out monthly update was not reported.'
    $stuckRun = [pscustomobject]@{
        workflow_runs = @([pscustomobject]@{
            created_at = $generatedAt.AddHours(-3).ToString('o')
            status = 'queued'
            conclusion = $null
        })
    }
    Assert-True ((Get-MonthlyWorkflowFailure $stuckRun $generatedAt) -like '*did not complete*') 'The monitor did not detect a queued update that never completed.'
    Write-Output 'PASS: the independent freshness check detects missing, overdue and failed runs and ignores cancelled ones.'

    $pulls = @(
        [pscustomobject]@{ head = [pscustomobject]@{ ref = 'feature/other' }; created_at = $generatedAt.AddDays(-40).ToString('o'); html_url = 'https://example.invalid/pull/1' },
        [pscustomobject]@{ head = [pscustomobject]@{ ref = 'catalog-candidate/r1' }; created_at = $generatedAt.AddDays(-3).ToString('o'); html_url = 'https://example.invalid/pull/2' }
    )
    Assert-True ($null -eq (Get-PendingApprovalFailure -PullRequests $pulls -Now $generatedAt)) 'A recent approval request or an unrelated pull request was reported.'
    $pulls[1].created_at = $generatedAt.AddDays(-15).ToString('o')
    Assert-True ((Get-PendingApprovalFailure -PullRequests $pulls -Now $generatedAt) -like '*pull/2*more than 14 days*') 'An approval request waiting too long was not reported.'
    Assert-True ($null -eq (Get-PendingApprovalFailure -PullRequests @() -Now $generatedAt)) 'No pull requests was reported as a failure.'
    Write-Output 'PASS: an approval request waiting more than 14 days is reported.'

    Assert-Throws {
        Get-SourceJson 'http://127.0.0.1:1/unreachable'
    } 'A network error was not surfaced by the source fetcher.'
    Assert-True ((Get-Content -LiteralPath $currentPath -Raw) -eq $originalText) 'A failed network request changed the approved JSON.'
    Write-Output 'PASS: network errors are surfaced and do not replace the approved JSON.'

    # Records verified on official pages.
    $verified = [pscustomobject]@{
        schema_version = 1
        verified_on = '2026-12-08'
        countries = [pscustomobject]@{
            DK = [pscustomobject]@{
                country_name = 'Denmark'
                emergency_numbers = @()
                helplines = @(
                    [pscustomobject]@{ record_id = 'verified-DK-same'; full_name = 'Same number'; phone = '70201201'; audience = 'all'; source_url = 'https://official.example.invalid' },
                    [pscustomobject]@{ record_id = 'verified-DK-kids'; full_name = 'Children'; phone = '116 111'; audience = 'children_young_people'; source_url = 'https://official.example.invalid/kids' }
                )
            }
            FO = [pscustomobject]@{
                country_name = 'Faroe Islands'
                emergency_numbers = @([pscustomobject]@{ record_id = 'verified-FO-112'; full_name = 'Alarm'; phone = '112'; audience = 'all'; source_url = 'https://police.example.invalid' })
                helplines = @()
            }
        }
    }
    $withVerified = New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $control -PreviousDocument $first -VerifiedRecords $verified -GeneratedAt $generatedAt.AddDays(3)
    Test-ApprovedCountryHelpDocument $withVerified
    Assert-True ($withVerified.countries.DK.helplines[0].record_id -eq 'helpline-DK-dk-line') 'A verified record replaced an agreed record.'
    Assert-True (@($withVerified.countries.DK.helplines | Where-Object { $_.record_id -eq 'verified-DK-same' }).Count -eq 0) 'A verified record with an already published number was added.'
    Assert-True (@($withVerified.countries.DK.helplines | Where-Object { $_.record_id -eq 'verified-DK-kids' }).Count -eq 1) 'A verified children''s line was not added.'
    Assert-True ($withVerified.countries.FO.emergency_numbers[0].phone -eq '112') 'A country only in the verified records was not added.'
    Assert-True ($withVerified.countries.FO.country_name -eq 'Faroe Islands') 'The verified country name was not used.'
    Assert-True (@($withVerified.diagnostics | Where-Object { $_ -like '*verified-DK-same skipped*' }).Count -eq 1) 'A skipped verified record was not reported.'
    Write-Output 'PASS: verified records are added without replacing agreed records or duplicating numbers.'

    # A local name renames only the published record with the same number.
    $named = $verified | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $named.countries.DK | Add-Member -NotePropertyName local_names -NotePropertyValue @(
        [pscustomobject]@{ phone = '1 1 2'; full_name = 'Alarmcentralen'; source_url = 'https://official.example.invalid/112' }
    )
    $withLocal = New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $control -PreviousDocument $first -VerifiedRecords $named -GeneratedAt $generatedAt.AddDays(3)
    Test-ApprovedCountryHelpDocument $withLocal
    Assert-True ($withLocal.countries.DK.emergency_numbers[0].full_name -eq 'Alarmcentralen') 'The local name was not used for the published number.'
    Assert-True ($withLocal.countries.DK.emergency_numbers[0].phone -eq '112' -and $withLocal.countries.DK.emergency_numbers[0].record_id -eq $withVerified.countries.DK.emergency_numbers[0].record_id) 'A local name changed the number or the record id.'
    Assert-True ($withLocal.countries.DK.helplines[0].full_name -eq $withVerified.countries.DK.helplines[0].full_name) 'A local name renamed a record with another number.'
    Assert-True (@($withLocal.diagnostics | Where-Object { $_ -like '*local name*' }).Count -eq 1) 'A local name was not reported.'
    $badLocal = $named | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $badLocal.countries.DK.local_names[0].source_url = 'http://official.example.invalid/112'
    Assert-Throws {
        New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $control -PreviousDocument $first -VerifiedRecords $badLocal
    } 'A local name without an HTTPS source was accepted.'
    Write-Output 'PASS: a local name renames only the published record with that number.'

    # The main emergency number changes only the service type of that record.
    $withMainRecords = $verified | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $withMainRecords.countries.DK | Add-Member -NotePropertyName main_emergency_number -NotePropertyValue ([pscustomobject]@{
            phone = '112'; source_url = 'https://official.example.invalid/112'
        })
    $withMain = New-ApprovedCountryHelpDocument $hotline $control $null $withMainRecords
    Assert-True ($withMain.countries.DK.emergency_numbers[0].service_type -eq 'police') 'The main emergency number was not marked.'
    Assert-True ($withMain.countries.DK.emergency_numbers[0].phone -eq '112' -and $withMain.countries.DK.emergency_numbers[0].record_id -eq $withVerified.countries.DK.emergency_numbers[0].record_id) 'The main emergency number changed another field.'
    Assert-True (($withMain.countries.DK.helplines | ConvertTo-Json -Depth 20) -eq ($withVerified.countries.DK.helplines | ConvertTo-Json -Depth 20)) 'The main emergency number changed a helpline.'
    $withMainRecords.countries.DK.main_emergency_number.source_url = ''
    $refused = $false
    try { $null = New-ApprovedCountryHelpDocument $hotline $control $null $withMainRecords } catch { $refused = $true }
    Assert-True $refused 'A main emergency number without a source was accepted.'
    Write-Output 'PASS: the main emergency number changes only the service type.'

    $verified.countries.DK.helplines = @($verified.countries.DK.helplines[0])
    $afterRemoval = New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $control -PreviousDocument $withVerified -VerifiedRecords $verified -GeneratedAt $generatedAt.AddDays(4)
    Assert-True (@($afterRemoval.countries.DK.helplines | Where-Object { $_.record_id -eq 'verified-DK-kids' }).Count -eq 0) 'A verified record removed from the file stayed published.'
    Assert-True (@($afterRemoval.countries.DK.helplines | Where-Object { $_.record_id -eq 'helpline-DK-dk-line' }).Count -eq 1) 'Removing a verified record removed an agreed record.'
    Write-Output 'PASS: the verified-records file is the only source of verified records.'

    $invalid = $verified | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $invalid.countries.FO.emergency_numbers[0].source_url = 'http://insecure.example.invalid'
    Assert-Throws {
        New-ApprovedCountryHelpDocument -HotlineIndex $hotline -ControlDataset $control -PreviousDocument $first -VerifiedRecords $invalid
    } 'A verified record without an HTTPS source was accepted.'
    $repoVerified = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\country-help\verified-records.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Test-VerifiedCountryHelpRecords $repoVerified
    Write-Output 'PASS: invalid verified records are refused; the repository file is valid.'

    # Approval: only a change a user would see makes a candidate.
    $same = $withVerified | ConvertTo-Json -Depth 100 | ConvertFrom-Json
    $same.revision = 'other-revision'
    $same.generated_at = '2030-01-01T00:00:00Z'
    $same.diagnostics = @('a new diagnostic')
    Assert-True (-not (Compare-CountryHelpDocument -Previous $withVerified -Candidate $same).Changed) 'A new timestamp or diagnostic was treated as a catalog change.'
    $changed = $withVerified | ConvertTo-Json -Depth 100 | ConvertFrom-Json
    $changed.countries.DK.helplines[0].phone = '70 201 999'
    $changed.countries.FO.emergency_numbers = @()
    $diff = Compare-CountryHelpDocument -Previous $withVerified -Candidate $changed
    Assert-True $diff.Changed 'A changed phone number was not detected.'
    Assert-True ($diff.Summary.Contains("helplines: ``helpline-DK-dk-line`` phone changed from ""70 201 201"" to ""70 201 999"""))'The summary does not show the changed phone number.'
    Assert-True ($diff.Summary.Contains('**FO** emergency_numbers: removed `verified-FO-112`')) 'The summary does not show the removed record.'
    Assert-True ((Compare-CountryHelpDocument -Previous $null -Candidate $first).Summary -like '*DK**: country added*') 'A first catalog was not shown as added countries.'
    Write-Output 'PASS: candidate changes are detected per record and summarised for approval.'

    # Files are UTF-8 without BOM. Windows PowerShell reads such files as ANSI
    # unless told otherwise, which garbled non-Latin names and made a monthly
    # check report every such name as changed.
    $unicodeName = 'Mind Självmordslinjen — #いのちSOS'
    $unicode = $withVerified | ConvertTo-Json -Depth 100 | ConvertFrom-Json
    $unicode.countries.DK.helplines[0].full_name = $unicodeName
    $unicodeHistory = Join-Path $directory 'unicode-history'
    $unicodeCurrent = Join-Path $directory 'unicode-current.json'
    New-Item -ItemType Directory -Path $unicodeHistory -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $unicodeHistory 'unicode-rev.json'), (ConvertTo-Json -InputObject $unicode -Depth 100), [System.Text.UTF8Encoding]::new($false))
    & (Join-Path $PSScriptRoot 'country-help.ps1') -Mode Restore -Revision 'unicode-rev' -CurrentPath $unicodeCurrent -HistoryDirectory $unicodeHistory | Out-Null
    $restored = [System.IO.File]::ReadAllText($unicodeCurrent, [System.Text.UTF8Encoding]::new($false)) | ConvertFrom-Json
    Assert-True ($restored.countries.DK.helplines[0].full_name -eq $unicodeName) 'A restored revision changed non-Latin text.'
    $reread = [System.IO.File]::ReadAllText($unicodeCurrent, [System.Text.UTF8Encoding]::new($false)) | ConvertFrom-Json
    Assert-True (-not (Compare-CountryHelpDocument -Previous $reread -Candidate $unicode).Changed) 'Identical non-Latin text was reported as a change.'
    Write-Output 'PASS: non-Latin text survives a restore unchanged (UTF-8 without BOM).'

    Assert-True ((Get-PublicationFailure -Uri '' -ExpectedRevision 'x') -like '*not configured*') 'A missing public URL was not reported.'
    Assert-True ((Get-PublicationFailure -Uri 'http://127.0.0.1:1/current.json' -ExpectedRevision 'x') -like '*unavailable or invalid*') 'An unreachable public catalog was not reported.'
    Write-Output 'PASS: the publication check reports a missing or unreachable public catalog.'

    # Alerts before e-mail is set up: the issue is created, nothing throws,
    # and no repeated update is made for the same failure.
    $saved = @{}
    foreach ($name in @('COUNTRY_HELP_SMTP_HOST', 'GITHUB_REPOSITORY', 'GITHUB_TOKEN')) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
    try {
        [Environment]::SetEnvironmentVariable('COUNTRY_HELP_SMTP_HOST', $null)
        $env:GITHUB_REPOSITORY = 'example/catalog'
        $env:GITHUB_TOKEN = 'test-token'
        Assert-True (-not (Test-CountryHelpEmailConfigured)) 'E-mail was reported as configured without SMTP settings.'
        $calls = & (Get-Module CountryHelpPipeline) {
            $script:FakeIssues = [System.Collections.Generic.List[object]]::new()
            $script:FakePull = [pscustomobject]@{ number = 99; title = 'Minplan country-help alert: publication'; body = ''; state = 'open'; pull_request = [pscustomobject]@{ url = 'https://example.invalid/pull/99' } }
            $script:FakeCalls = [System.Collections.Generic.List[string]]::new()
            function script:Invoke-RestMethod {
                param($Uri, $Headers, $Method, $ContentType, $Body, $TimeoutSec)
                $script:FakeCalls.Add("$Method $Uri")
                # A real issue list: plain issues have no pull_request property, and an
                # open pull request with the same title must be ignored.
                if ($Method -eq 'Get') { return @(@($script:FakePull) + @($script:FakeIssues | Where-Object { $_.state -eq 'open' })) }
                $data = $Body | ConvertFrom-Json
                if ($Method -eq 'Post') {
                    $issue = [pscustomobject]@{ number = $script:FakeIssues.Count + 1; title = $data.title; body = $data.body; state = 'open' }
                    $script:FakeIssues.Add($issue)
                    return $issue
                }
                $target = $script:FakeIssues | Where-Object { $Uri.EndsWith("/issues/$($_.number)") } | Select-Object -First 1
                foreach ($name in @('body', 'state')) {
                    if ($data.PSObject.Properties.Name -contains $name) { $target.$name = $data.$name }
                }
                return $target
            }
            $first = Invoke-CountryHelpNotification -StatePath 'unused' -FailureReason 'Publish failed' -ApprovedJsonAvailable $true -Source 'publication'
            $again = Invoke-CountryHelpNotification -StatePath 'unused' -FailureReason 'Publish failed' -ApprovedJsonAvailable $true -Source 'publication'
            $count = $script:FakeCalls.Count
            # Another workflow's failure and recovery leave this alert open.
            $null = Invoke-CountryHelpNotification -StatePath 'unused' -FailureReason 'Check failed' -ApprovedJsonAvailable $true -Source 'monthly check'
            $otherRecovered = Invoke-CountryHelpNotification -StatePath 'unused' -FailureReason $null -ApprovedJsonAvailable $true -Source 'monthly check'
            $stateAfterOther = $script:FakeIssues[0].state
            $recovered = Invoke-CountryHelpNotification -StatePath 'unused' -FailureReason $null -ApprovedJsonAvailable $true -Source 'publication'
            $result = [pscustomobject]@{
                First = $first; Again = $again; CallsAfterAgain = $count
                Body = $script:FakeIssues[0].body; Title = $script:FakeIssues[0].title
                OtherTitle = $script:FakeIssues[1].title; OtherRecovered = $otherRecovered
                StateAfterOther = $stateAfterOther; OtherState = $script:FakeIssues[1].state
                State = $script:FakeIssues[0].state; Recovered = $recovered
                PullTouched = @($script:FakeCalls | Where-Object { $_ -like '*/issues/99' }).Count
            }
            Remove-Item function:script:Invoke-RestMethod
            $result
        }
        Assert-True ($calls.First -eq 'issue-only' -and $calls.Again -eq 'issue-only') 'An alert without SMTP did not stay an issue-only alert.'
        Assert-True ($calls.Body -like '*Publish failed*' -and $calls.Body -like '*SMTP is not configured*') 'The alert issue does not say what failed and that no e-mail was sent.'
        Assert-True ($calls.CallsAfterAgain -eq 4) 'A repeated failure changed the alert issue again.'
        Assert-True ($calls.Title -eq 'Minplan country-help alert: publication' -and $calls.OtherTitle -eq 'Minplan country-help alert: monthly check') 'Each workflow did not get its own alert issue.'
        Assert-True ($calls.OtherRecovered -eq 'recovery-notified' -and $calls.OtherState -eq 'closed' -and $calls.StateAfterOther -eq 'open') 'Recovery of one workflow closed another workflow''s alert.'
        Assert-True ($calls.Recovered -eq 'recovery-notified' -and $calls.State -eq 'closed') 'Recovery did not close the alert issue.'
        Assert-True ($calls.PullTouched -eq 0) 'A pull request with the alert title was treated as the alert issue.'
        Write-Output 'PASS: without SMTP an alert is one issue per workflow without errors, and only that workflow''s recovery closes it.'
    }
    finally {
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    }

    # Every command country-help.ps1 calls must be defined in the script, exported
    # by the module or built in. A private module function fails only when the
    # line runs, as the daily monitor did on 2026-12-10.
    $scriptTokens = $null
    $scriptErrors = $null
    $scriptAst = [System.Management.Automation.Language.Parser]::ParseFile(
        (Join-Path $PSScriptRoot 'country-help.ps1'), [ref]$scriptTokens, [ref]$scriptErrors)
    Assert-True (@($scriptErrors).Count -eq 0) 'country-help.ps1 has syntax errors.'
    $scriptFunctions = @($scriptAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) |
        ForEach-Object { $_.Name })
    $unknownCommands = @($scriptAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true) |
        ForEach-Object { $_.GetCommandName() } |
        Where-Object { $_ -match '^[A-Za-z]+-[A-Za-z0-9-]+$' -and $scriptFunctions -notcontains $_ -and -not (Get-Command $_ -ErrorAction SilentlyContinue) } |
        Sort-Object -Unique)
    Assert-True ($unknownCommands.Count -eq 0) "country-help.ps1 calls commands that are neither defined in it nor exported by the module: $($unknownCommands -join ', ')"
    Write-Output 'PASS: country-help.ps1 calls only its own functions, the module''s exported functions and built-in commands.'

    # A malformed address names the secret, never its value; no mail is sent.
    $mailNames = @('COUNTRY_HELP_SMTP_HOST', 'COUNTRY_HELP_SMTP_PORT', 'COUNTRY_HELP_SMTP_USER',
        'COUNTRY_HELP_SMTP_PASSWORD', 'COUNTRY_HELP_SMTP_FROM', 'COUNTRY_HELP_ALERT_EMAIL')
    $savedMail = @{}
    foreach ($name in $mailNames) { $savedMail[$name] = [Environment]::GetEnvironmentVariable($name) }
    try {
        $env:COUNTRY_HELP_SMTP_HOST = 'smtp.example.invalid'
        $env:COUNTRY_HELP_SMTP_PORT = '587'
        $env:COUNTRY_HELP_SMTP_USER = 'sender@example.invalid'
        $env:COUNTRY_HELP_SMTP_PASSWORD = 'unused'
        $env:COUNTRY_HELP_SMTP_FROM = "sender@example.invalid`n"
        $env:COUNTRY_HELP_ALERT_EMAIL = 'secret-value-not-an-address'
        $mailError = $null
        try { Send-CountryHelpEmail -Subject 'x' -Body 'x' } catch { $mailError = $_.Exception.Message }
        Assert-True ($mailError -eq 'The COUNTRY_HELP_ALERT_EMAIL secret is not a valid e-mail address.') "A bad recipient was not named (got: $mailError)."
        Assert-True ($mailError -notlike '*secret-value*') 'The error message revealed the secret value.'
        $env:COUNTRY_HELP_ALERT_EMAIL = 'recipient@example.invalid'
        $env:COUNTRY_HELP_SMTP_PORT = 'x'
        $mailError = $null
        try { Send-CountryHelpEmail -Subject 'x' -Body 'x' } catch { $mailError = $_.Exception.Message }
        Assert-True ($mailError -eq 'The COUNTRY_HELP_SMTP_PORT secret is not a number.') "A trailing line break in the sender was not trimmed, or a bad port was not named (got: $mailError)."
        Write-Output 'PASS: e-mail secrets are trimmed, and a malformed one is named without its value.'

        # EHLO with the sender's domain, not the runner's name (2026-12-10:
        # "Invalid HELO name" from mail.minplan.org).
        $sender = [System.Net.Mail.MailAddress]::new('alerts@minplan.org')
        $url = Get-CountryHelpSmtpUrl -SmtpHost 'mail.example.invalid' -Port 587 -From $sender
        Assert-True ($url -eq 'smtp://mail.example.invalid:587/minplan.org') "The SMTP URL does not name the sender's domain (got: $url)."

        $text = New-CountryHelpMailText -From $sender `
            -To ([System.Net.Mail.MailAddress]::new('recipient@example.invalid')) `
            -Subject 'Hjælpelinjer: ændringsforslag' -Body "Første linje`nAnden linje æøå"
        Assert-True ($text -notmatch "(?<!`r)`n") 'The mail has a line break without CR.'
        $head, $content = $text -split "`r`n`r`n", 2
        Assert-True ($head -match '(?m)^From: Minplan <alerts@minplan\.org>\r?$') 'The From header is wrong.'
        Assert-True ($head -match '(?m)^Message-ID: <[0-9a-f]{32}@minplan\.org>\r?$') 'The Message-ID is missing.'
        $subjectWord = [regex]::Match($head, '(?m)^Subject: =\?UTF-8\?B\?(.+)\?=\r?$').Groups[1].Value
        $decodedSubject = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($subjectWord))
        Assert-True ($decodedSubject -eq 'Hjælpelinjer: ændringsforslag') "The subject is not UTF-8 encoded (got: $decodedSubject)."
        $decodedBody = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(($content -replace '\s', '')))
        Assert-True ($decodedBody -eq "Første linje`r`nAnden linje æøå") "The body is not UTF-8 encoded (got: $decodedBody)."

        # A failed delivery names curl's reason, never the password.
        $env:COUNTRY_HELP_SMTP_PORT = '587'
        $env:COUNTRY_HELP_SMTP_PASSWORD = 'pw-"with\quote-not-shown'
        $mailError = $null
        try { Send-CountryHelpEmail -Subject 'x' -Body 'x' } catch { $mailError = $_.Exception.Message }
        Assert-True ($mailError -like 'The e-mail could not be sent (curl exit *') "A failed delivery was not reported (got: $mailError)."
        Assert-True ($mailError -notlike '*not-shown*') 'The error message revealed the password.'
        Assert-True ($mailError -like '*curl: (6)*') "curl's error line is missing (got: $mailError)."
        # Regression (12.12.2026): with Windows' UTF-8 setting the console's
        # input encoding writes a BOM, which Windows PowerShell 5.1 put in
        # front of curl's config ('<BOM>user' is unknown). Force that console
        # encoding where possible; curl must still get a clean config, and the
        # console encoding must be restored afterwards.
        $consoleBefore = $null
        try { $consoleBefore = [Console]::InputEncoding; [Console]::InputEncoding = [System.Text.UTF8Encoding]::new($true) } catch { $consoleBefore = $null }
        if ($null -ne $consoleBefore) {
            try {
                $bomError = $null
                try { Send-CountryHelpEmail -Subject 'x' -Body 'x' } catch { $bomError = $_.Exception.Message }
                Assert-True ($bomError -notlike '*config file option*') "curl received a BOM before its config (got: $bomError)."
                Assert-True ($bomError -like '*curl: (6)*') "curl's error line is missing with a BOM console encoding (got: $bomError)."
                Assert-True ([Console]::InputEncoding.GetPreamble().Length -gt 0) 'The console input encoding was not restored.'
            }
            finally {
                try { [Console]::InputEncoding = $consoleBefore } catch { }
            }
        }
        $m = Get-Module CountryHelpPipeline
        $failure = & $m { Get-CurlFailureText -VerboseText "* Connected`r`n> AUTH PLAIN c2VjcmV0`r`n< 250-AUTH PLAIN LOGIN`r`n< 535 Incorrect authentication data`r`n* Closing`r`ncurl: (67) Login denied" }
        Assert-True ($failure -eq '< 535 Incorrect authentication data | curl: (67) Login denied') "The server's refusal is not reported as expected (got: $failure)."
        Assert-True ($failure -notlike '*c2VjcmV0*') 'The failure text revealed what curl sent.'
        Write-Output 'PASS: e-mail is sent with curl, greets with the sender''s domain and is UTF-8 encoded.'
    }
    finally {
        foreach ($name in $mailNames) { [Environment]::SetEnvironmentVariable($name, $savedMail[$name]) }
    }
}
finally {
    Remove-Item -LiteralPath $directory -Recurse -Force
}
