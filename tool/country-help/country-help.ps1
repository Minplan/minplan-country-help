param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Refresh', 'Restore', 'Verify', 'Monitor')]
    [string]$Mode,
    [string]$CurrentPath,
    [string]$HistoryDirectory,
    [string]$NotificationStatePath,
    [string]$VerifiedRecordsPath,
    [string]$Revision,
    # Refresh: where the Markdown summary of a changed candidate is written.
    [string]$SummaryPath
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($CurrentPath)) {
    $CurrentPath = Join-Path $PSScriptRoot '..\..\country-help\current.json'
}
if ([string]::IsNullOrWhiteSpace($HistoryDirectory)) {
    $HistoryDirectory = Join-Path $PSScriptRoot '..\..\country-help\versions'
}
if ([string]::IsNullOrWhiteSpace($VerifiedRecordsPath)) {
    $VerifiedRecordsPath = Join-Path $PSScriptRoot '..\..\country-help\verified-records.json'
}
if ([string]::IsNullOrWhiteSpace($NotificationStatePath)) {
    $NotificationStatePath = Join-Path $PSScriptRoot '..\..\country-help\notification-state.json'
}
Import-Module (Join-Path $PSScriptRoot 'CountryHelpPipeline.psm1') -Force

# Without the repository variable the catalog address is the repository's
# own GitHub Pages address (owner.github.io/repository/...).
if ([string]::IsNullOrWhiteSpace($env:MINPLAN_COUNTRY_HELP_CATALOG_URL) -and
    $env:GITHUB_REPOSITORY -match '^([^/]+)/([^/]+)$') {
    $env:MINPLAN_COUNTRY_HELP_CATALOG_URL = "https://$($Matches[1].ToLowerInvariant()).github.io/$($Matches[2])/country-help/current.json"
}

function Set-WorkflowOutput {
    param([string]$Name, [string]$Value)
    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_OUTPUT)) {
        Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value "$Name=$Value" -Encoding utf8
    }
}

function Get-CurrentApprovedDocument {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return $null
    }
    try {
        $document = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        Test-ApprovedCountryHelpDocument $document
        return $document
    }
    catch {
        throw "The current approved JSON is invalid; refusing to replace it: $($_.Exception.Message)"
    }
}

function Invoke-Refresh {
    try {
        $previous = Get-CurrentApprovedDocument $CurrentPath
        $hotline = Get-SourceJson 'https://agus-pleso.github.io/Hotline_Helper/api/v1/index.json'
        $control = Get-SourceJson 'https://raw.githubusercontent.com/fernando-195/emergency-and-helplines-api/main/data/all.json'
        # Records verified on official pages; an invalid file stops
        # the refresh and keeps the last approved JSON.
        # A missing file also stops it: the verified records must never
        # disappear silently from the published catalog.
        if (-not (Test-Path -LiteralPath $VerifiedRecordsPath)) {
            throw "The verified records file is missing: $VerifiedRecordsPath"
        }
        $verified = Get-Content -LiteralPath $VerifiedRecordsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $document = New-ApprovedCountryHelpDocument `
            -HotlineIndex $hotline `
            -ControlDataset $control `
            -PreviousDocument $previous `
            -VerifiedRecords $verified
        Test-ApprovedCountryHelpDocument $document
        $comparison = Compare-CountryHelpDocument -Previous $previous -Candidate $document
        if (-not $comparison.Changed) {
            Set-WorkflowOutput 'changed' 'false'
            Write-Output 'The sources give no change to the approved catalog; nothing to approve.'
            return
        }
        # A candidate only: it is published after the approval pull request
        # that the workflow opens with it has been merged.
        Publish-ApprovedCountryHelpDocument `
            -Document $document `
            -CurrentPath $CurrentPath `
            -HistoryDirectory $HistoryDirectory
        if (-not [string]::IsNullOrWhiteSpace($SummaryPath)) {
            Write-AtomicText $SummaryPath $comparison.Summary
        }
        Set-WorkflowOutput 'changed' 'true'
        Set-WorkflowOutput 'revision' ([string]$document.revision)
        Write-Output "Candidate country-help revision $($document.revision) written for approval."
        Write-Output $comparison.Summary
    }
    catch {
        $reason = $_.Exception.Message
        try {
            Invoke-CountryHelpNotification `
                -StatePath $NotificationStatePath `
                -FailureReason $reason `
                -Source 'monthly check' `
                -ApprovedJsonAvailable (Get-PublishedJsonAvailability $env:MINPLAN_COUNTRY_HELP_CATALOG_URL) | Out-Null
        }
        catch {
            Write-Error "Failure email could not be sent: $($_.Exception.Message)" -ErrorAction Continue
        }
        throw
    }
}

function Invoke-Restore {
    if ([string]::IsNullOrWhiteSpace($Revision)) {
        throw 'Restore requires -Revision with a version filename stem.'
    }
    if ($Revision -notmatch '^[A-Za-z0-9T-Z-]+$') {
        throw 'The requested revision contains unsupported characters.'
    }
    $versionPath = Join-Path $HistoryDirectory "$Revision.json"
    if (-not (Test-Path -LiteralPath $versionPath)) {
        throw "The requested country-help version was not found: $Revision"
    }
    $document = Get-Content -LiteralPath $versionPath -Raw | ConvertFrom-Json
    Test-ApprovedCountryHelpDocument $document
    Write-AtomicText $CurrentPath (ConvertTo-Json -InputObject $document -Depth 100)
    Write-Output "Restored country-help revision $Revision."
}

function Get-ExpectedRevision {
    if (-not [string]::IsNullOrWhiteSpace($Revision)) {
        return $Revision
    }
    $current = Get-CurrentApprovedDocument $CurrentPath
    if ($null -eq $current) {
        throw "No approved catalog at $CurrentPath."
    }
    return [string]$current.revision
}

# Checks that the public URL serves the approved catalog with the expected
# revision; GitHub Pages can take a few minutes to serve a new deployment.
function Invoke-Verify {
    $expected = Get-ExpectedRevision
    $failure = $null
    for ($attempt = 1; $attempt -le 10; $attempt++) {
        $failure = Get-PublicationFailure -Uri $env:MINPLAN_COUNTRY_HELP_CATALOG_URL -ExpectedRevision $expected
        if ($null -eq $failure) {
            Write-Output "The public catalog serves revision $expected at $env:MINPLAN_COUNTRY_HELP_CATALOG_URL."
            return
        }
        Write-Output "Attempt ${attempt}: $failure"
        if ($attempt -lt 10) { Start-Sleep -Seconds 30 }
    }
    throw $failure
}

function Get-LatestRunFailure {
    param([hashtable]$Headers, [string]$Repository, [string]$Workflow)

    $runs = Invoke-RestMethod `
        -Uri "https://api.github.com/repos/$Repository/actions/workflows/$Workflow/runs?per_page=20&status=completed" `
        -Headers $Headers -Method Get -TimeoutSec 20
    # A cancelled run (for example one replaced by a newer push) is not a
    # failure; the newest run with a real outcome decides.
    $latest = @(Get-PropertyValueSafe $runs 'workflow_runs') |
        Where-Object { $_.conclusion -notin @('cancelled', 'skipped', 'neutral') } |
        Select-Object -First 1
    if ($null -eq $latest) {
        return $null
    }
    if ($latest.conclusion -in @('failure', 'timed_out', 'startup_failure', 'action_required')) {
        return "The latest $Workflow run ($($latest.html_url)) ended with '$($latest.conclusion)'."
    }
    return $null
}

# GitHub disables scheduled workflows in a public repository after 60 days
# without activity. The daily monitor re-enables them, so the monthly check
# and the monitor itself keep running.
function Enable-ScheduledWorkflow {
    param([hashtable]$Headers, [string]$Repository, [string]$Workflow)

    $workflow = Invoke-RestMethod `
        -Uri "https://api.github.com/repos/$Repository/actions/workflows/$Workflow" `
        -Headers $Headers -Method Get -TimeoutSec 20
    if ($workflow.state -eq 'disabled_inactivity') {
        Invoke-RestMethod `
            -Uri "https://api.github.com/repos/$Repository/actions/workflows/$Workflow/enable" `
            -Headers $Headers -Method Put -TimeoutSec 20 | Out-Null
        Write-Output "Re-enabled $Workflow after GitHub disabled it for inactivity."
    }
}

function Get-PropertyValueSafe {
    param($Object, [string]$Name)
    if ($null -eq $Object -or -not ($Object.PSObject.Properties.Name -contains $Name)) { return $null }
    return $Object.$Name
}

function Invoke-Monitor {
    $repository = $env:GITHUB_REPOSITORY
    $token = $env:GITHUB_TOKEN
    if ([string]::IsNullOrWhiteSpace($repository) -or [string]::IsNullOrWhiteSpace($token)) {
        throw 'Monitor requires GITHUB_REPOSITORY and GITHUB_TOKEN.'
    }
    $headers = @{
        Authorization = "Bearer $token"
        Accept = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
        'User-Agent' = 'Minplan-Country-Help-Monitor'
    }
    # The monitor cannot re-enable itself once disabled; the monthly
    # last-check commit keeps the repository active for both schedules.
    try {
        Enable-ScheduledWorkflow -Headers $headers -Repository $repository -Workflow 'country-help-refresh.yml'
    }
    catch {
        Write-Warning "Could not check whether the monthly check is enabled: $($_.Exception.Message)"
    }
    $workflowUrl = "https://api.github.com/repos/$repository/actions/workflows/country-help-refresh.yml"
    try {
        $workflow = Invoke-RestMethod -Uri $workflowUrl -Headers $headers -Method Get -TimeoutSec 20
        # Recent runs of every event decide the outcome; the latest scheduled
        # run is read separately, so many manual runs cannot push it out.
        $recent = Invoke-RestMethod -Uri "$workflowUrl/runs?per_page=30" -Headers $headers -Method Get -TimeoutSec 20
        $scheduled = Invoke-RestMethod -Uri "$workflowUrl/runs?per_page=1&event=schedule" -Headers $headers -Method Get -TimeoutSec 20
        $runs = [pscustomobject]@{
            workflow_runs = @(@(Get-PropertyValueSafe $recent 'workflow_runs') + @(Get-PropertyValueSafe $scheduled 'workflow_runs') |
                Where-Object { $null -ne $_ } | Sort-Object id -Unique)
        }
        $failure = Get-MonthlyWorkflowFailure `
            -WorkflowRuns $runs `
            -WorkflowCreatedAt ([datetime](Get-PropertyValue $workflow 'created_at'))
    }
    catch {
        $failure = "The monitoring process could not read the monthly workflow status: $($_.Exception.Message)"
    }
    # The approved catalog must also be published: the last publication run
    # succeeded and the public URL serves the revision in the repository.
    if ($null -eq $failure) {
        try {
            $failure = Get-LatestRunFailure -Headers $headers -Repository $repository -Workflow 'country-help-publish.yml'
        }
        catch {
            $failure = "The monitoring process could not read the publication workflow status: $($_.Exception.Message)"
        }
    }
    if ($null -eq $failure) {
        $failure = Get-PublicationFailure -Uri $env:MINPLAN_COUNTRY_HELP_CATALOG_URL -ExpectedRevision (Get-ExpectedRevision)
    }
    if ($null -eq $failure) {
        try {
            $pulls = Invoke-RestMethod `
                -Uri "https://api.github.com/repos/$repository/pulls?state=open&per_page=100" `
                -Headers $headers -Method Get -TimeoutSec 20
            $failure = Get-PendingApprovalFailure -PullRequests $pulls
        }
        catch {
            $failure = "The monitoring process could not read the pending approvals: $($_.Exception.Message)"
        }
    }
    Invoke-CountryHelpNotification `
        -StatePath $NotificationStatePath `
        -FailureReason $failure `
        -Source 'monitor' `
        -ApprovedJsonAvailable (Get-PublishedJsonAvailability $env:MINPLAN_COUNTRY_HELP_CATALOG_URL) | Out-Null
    if ($null -ne $failure) {
        throw $failure
    }
    Write-Output 'The monthly check, the publication and the approvals are in order.'
}

switch ($Mode) {
    'Refresh' { Invoke-Refresh }
    'Restore' { Invoke-Restore }
    'Verify' { Invoke-Verify }
    'Monitor' { Invoke-Monitor }
}
