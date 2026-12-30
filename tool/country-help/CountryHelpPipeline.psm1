Set-StrictMode -Version Latest

$script:HotlineIndexUrl = 'https://agus-pleso.github.io/Hotline_Helper/api/v1/index.json'
$script:ControlDatasetUrl = 'https://raw.githubusercontent.com/fernando-195/emergency-and-helplines-api/main/data/all.json'

function Get-PropertyValue {
    param(
        [Parameter(Mandatory = $true)][AllowNull()]$Object,
        [Parameter(Mandatory = $true)][string]$Name
    )

    if ($null -eq $Object) {
        return $null
    }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            return ,$Object[$Name]
        }
        return $null
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }
    return ,$property.Value
}

function Test-IsPullRequest {
    param([Parameter(Mandatory = $true)]$Item)

    $property = $Item.PSObject.Properties['pull_request']
    return ($null -ne $property -and $null -ne $property.Value)
}

function Get-PropertyNames {
    param([Parameter(Mandatory = $true)]$Object)

    if ($Object -is [System.Collections.IDictionary]) {
        return @($Object.Keys)
    }
    return @($Object.PSObject.Properties | ForEach-Object { $_.Name })
}

function ConvertTo-NormalizedPhone {
    param([AllowNull()][string]$Phone)

    if ([string]::IsNullOrWhiteSpace($Phone)) {
        return ''
    }
    return [regex]::Replace($Phone, '\D', '')
}

function Get-CountryRecords {
    param(
        [Parameter(Mandatory = $true)]$HotlineIndex,
        [Parameter(Mandatory = $true)]$ControlDataset
    )

    $hotlineCountries = Get-PropertyValue $HotlineIndex 'countries'
    $controlRecords = Get-PropertyValue $ControlDataset 'data'
    if ($null -eq $hotlineCountries -or $null -eq $controlRecords) {
        throw 'A source JSON document is missing its expected country collection.'
    }

    $controlsByCode = @{}
    foreach ($record in @($controlRecords)) {
        $code = [string](Get-PropertyValue $record 'country')
        if ($code -notmatch '^[A-Z]{2}$' -or $controlsByCode.ContainsKey($code)) {
            throw 'The control source contains an invalid or duplicate country code.'
        }
        $controlsByCode[$code] = $record
    }
    if ($controlsByCode.Count -eq 0) {
        throw 'The control source returned no country records.'
    }

    $result = @{}
    foreach ($code in (Get-PropertyNames $hotlineCountries)) {
        $source = Get-PropertyValue $hotlineCountries $code
        if ($code -notmatch '^[A-Z]{2}$') {
            throw 'The primary source contains an invalid country code.'
        }

        $country = Get-PropertyValue $source 'country'
        $emergency = Get-PropertyValue $source 'emergency_services'
        $hotlines = Get-PropertyValue $source 'hotlines'
        if ((Get-PropertyValue $country 'iso_code') -ne $code -or
            $emergency -isnot [System.Collections.IEnumerable] -or
            $hotlines -isnot [System.Collections.IEnumerable]) {
            throw "The primary source returned an invalid record for $code."
        }

        if ($controlsByCode.ContainsKey($code)) {
            $result[$code] = [pscustomobject]@{
                Primary = $source
                Control = $controlsByCode[$code]
            }
        }
    }
    return $result
}

function Get-AgreedEmergencyNumbers {
    param($Primary, $Control, [AllowNull()][string]$ControlSourceUrl)

    $controlEmergency = Get-PropertyValue $Control 'emergency'
    $controlPhone = ConvertTo-NormalizedPhone ([string](Get-PropertyValue $controlEmergency 'number'))
    if ([string]::IsNullOrEmpty($controlPhone)) {
        return @()
    }

    $agreed = @()
    foreach ($entry in (Get-PropertyValue $Primary 'emergency_services')) {
        $phone = [string](Get-PropertyValue $entry 'phone')
        if ((ConvertTo-NormalizedPhone $phone) -ne $controlPhone) {
            continue
        }
        $name = [string](Get-PropertyValue $entry 'name')
        if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($phone)) {
            throw 'An emergency-number record with matching source numbers is incomplete.'
        }
        $agreed += [ordered]@{
            record_id = "emergency-$((Get-PropertyValue $Primary 'country').iso_code)-$controlPhone"
            full_name = $name
            phone = $phone
            service_type = 'emergency'
            source_url = @((Get-PropertyValue (Get-PropertyValue $Primary 'metadata') 'data_sources'))[0]
            control_source_url = $ControlSourceUrl
        }
    }
    return $agreed
}

function Get-AgreedHelplines {
    param($Primary, $Control, [AllowNull()][string]$ControlSourceUrl)

    $controlCrisis = Get-PropertyValue $Control 'crisis'
    $controlPhone = ConvertTo-NormalizedPhone ([string](Get-PropertyValue $controlCrisis 'number'))
    if ([string]::IsNullOrEmpty($controlPhone)) {
        return @()
    }

    $agreed = @()
    foreach ($entry in (Get-PropertyValue $Primary 'hotlines')) {
        $categories = Get-PropertyValue $entry 'categories'
        $contacts = Get-PropertyValue $entry 'contacts'
        $service = @($categories | Where-Object { $_ -in @('suicide', 'self_harm', 'crisis', 'mental_health') })
        if ($service.Count -eq 0) {
            continue
        }
        $phones = @(
            [string](Get-PropertyValue $contacts 'phone'),
            [string](Get-PropertyValue $contacts 'phone_alt')
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        $matchingPhones = @($phones | Where-Object { (ConvertTo-NormalizedPhone $_) -eq $controlPhone })
        if ($matchingPhones.Count -eq 0) {
            continue
        }
        $phone = [string]$matchingPhones[0]
        if ([string]::IsNullOrWhiteSpace([string](Get-PropertyValue $entry 'name'))) {
            throw 'A helpline record with matching source numbers is incomplete.'
        }
        $id = [string](Get-PropertyValue $entry 'id')
        $source = Get-PropertyValue $entry 'source'
        $agreed += [ordered]@{
            record_id = "helpline-$((Get-PropertyValue $Primary 'country').iso_code)-$id"
            full_name = [string](Get-PropertyValue $entry 'name')
            phone = $phone
            email = Get-PropertyValue $contacts 'email'
            website = Get-PropertyValue $contacts 'website'
            chat_address = Get-PropertyValue $contacts 'chat_url'
            address = Get-PropertyValue $contacts 'address'
            service_type = 'crisis'
            source_url = Get-PropertyValue $source 'url'
            control_source_url = $ControlSourceUrl
        }
    }
    return $agreed
}

function Merge-ApprovedRecords {
    param([object[]]$Agreed, [AllowNull()]$Previous)

    $result = [System.Collections.Generic.List[object]]::new()
    $ids = @{}
    foreach ($item in @($Agreed)) {
        $id = [string](Get-PropertyValue $item 'record_id')
        if ($ids.ContainsKey($id)) {
            throw "Duplicate agreed country-help record: $id."
        }
        $ids[$id] = $true
        $result.Add($item)
    }
    foreach ($item in @($Previous)) {
        if ($null -eq $item) {
            continue
        }
        $id = [string](Get-PropertyValue $item 'record_id')
        if (-not $ids.ContainsKey($id)) {
            $ids[$id] = $true
            $result.Add($item)
        }
    }
    return $result.ToArray()
}

function Test-VerifiedCountryHelpRecords {
    param([Parameter(Mandatory = $true)]$Verified)

    if ((Get-PropertyValue $Verified 'schema_version') -ne 1 -or
        $null -eq (Get-PropertyValue $Verified 'countries') -or
        [string]::IsNullOrWhiteSpace([string](Get-PropertyValue $Verified 'verified_on'))) {
        throw 'The verified country-help records failed schema validation.'
    }
    $countries = Get-PropertyValue $Verified 'countries'
    $ids = @{}
    foreach ($code in (Get-PropertyNames $countries)) {
        $country = Get-PropertyValue $countries $code
        if ($code -notmatch '^[A-Z]{2}$' -or
            [string]::IsNullOrWhiteSpace([string](Get-PropertyValue $country 'country_name')) -or
            $null -eq (Get-PropertyValue $country 'emergency_numbers') -or
            $null -eq (Get-PropertyValue $country 'helplines')) {
            throw "The verified country-help records have an invalid entry for $code."
        }
        foreach ($kind in @('emergency_numbers', 'helplines')) {
            $records = Get-PropertyValue $country $kind
            foreach ($item in @($records)) {
                if ($null -eq $item) { continue }
                $id = [string](Get-PropertyValue $item 'record_id')
                $source = [string](Get-PropertyValue $item 'source_url')
                if ($id -notmatch '^verified-[A-Z]{2}-[A-Za-z0-9._-]+$' -or
                    $ids.ContainsKey($id) -or
                    [string]::IsNullOrWhiteSpace([string](Get-PropertyValue $item 'full_name')) -or
                    [string]::IsNullOrWhiteSpace((ConvertTo-NormalizedPhone ([string](Get-PropertyValue $item 'phone')))) -or
                    $source -notmatch '^https://' -or
                    @('all', 'adults', 'children_young_people') -notcontains [string](Get-PropertyValue $item 'audience')) {
                    throw "The verified country-help records have an incomplete $kind entry for $code."
                }
                $ids[$id] = $true
            }
        }
        # Optional local names: the official name in the country's language for a
        # number that is already published (for example Japan's 119).
        # Get-PropertyValue returns a list as one object: assign first.
        $localNames = Get-PropertyValue $country 'local_names'
        foreach ($local in @($localNames)) {
            if ($null -eq $local) { continue }
            if ([string]::IsNullOrWhiteSpace([string](Get-PropertyValue $local 'full_name')) -or
                [string]::IsNullOrWhiteSpace((ConvertTo-NormalizedPhone ([string](Get-PropertyValue $local 'phone')))) -or
                [string](Get-PropertyValue $local 'source_url') -notmatch '^https://') {
                throw "The verified country-help records have an incomplete local name for $code."
            }
        }
        # Optional: which published number the app's emergency button uses in a
        # country with several (for example France's 112 beside SAMU 15).
        $main = Get-PropertyValue $country 'main_emergency_number'
        if ($null -ne $main -and
            ([string]::IsNullOrWhiteSpace((ConvertTo-NormalizedPhone ([string](Get-PropertyValue $main 'phone')))) -or
             [string](Get-PropertyValue $main 'source_url') -notmatch '^https://')) {
            throw "The verified country-help records have an incomplete main emergency number for $code."
        }
    }
}

# Adds the records verified on official pages (country-help/verified-records.json)
# to the approved countries. That file is the only source of verified records:
# earlier verified records are replaced by its current content. A verified
# record never replaces or removes a record agreed by the two automatic
# sources, and is skipped when the country already has the same number.
# A country's optional local_names give the official local-language name of a
# number that is already published; only that record's name changes.
function Add-VerifiedCountryHelpRecords {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Specialized.OrderedDictionary]$Countries,
        [AllowNull()]$Verified,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Diagnostics
    )

    $verifiedCountries = if ($null -eq $Verified) { $null } else { Get-PropertyValue $Verified 'countries' }
    $verifiedCodes = if ($null -eq $verifiedCountries) { @() } else { @(Get-PropertyNames $verifiedCountries) }
    foreach ($code in @(@($Countries.Keys) + $verifiedCodes | Sort-Object -Unique)) {
        $existing = $Countries[$code]
        $addition = if ($null -eq $verifiedCountries) { $null } else { Get-PropertyValue $verifiedCountries $code }
        $lists = [ordered]@{}
        foreach ($kind in @('emergency_numbers', 'helplines')) {
            $kept = [System.Collections.Generic.List[object]]::new()
            # Get-PropertyValue returns a list as one object: assign first.
            $current = Get-PropertyValue $existing $kind
            foreach ($item in @($current)) {
                if ($null -eq $item) { continue }
                if (([string](Get-PropertyValue $item 'record_id')).StartsWith('verified-')) { continue }
                $kept.Add($item)
            }
            $added = Get-PropertyValue $addition $kind
            foreach ($item in @($added)) {
                if ($null -eq $item) { continue }
                $phone = ConvertTo-NormalizedPhone ([string](Get-PropertyValue $item 'phone'))
                $same = @($kept | Where-Object { (ConvertTo-NormalizedPhone ([string](Get-PropertyValue $_ 'phone'))) -eq $phone })
                if ($same.Count -gt 0) {
                    $Diagnostics.Add("$code verified $kind $(Get-PropertyValue $item 'record_id') skipped: the number is already published.")
                    continue
                }
                $kept.Add($item)
            }
            # A local name verified on an official page renames the published record with
            # the same number. Only the name changes; number and sources stay as approved.
            $localNames = Get-PropertyValue $addition 'local_names'
            foreach ($local in @($localNames)) {
                if ($null -eq $local) { continue }
                $localPhone = ConvertTo-NormalizedPhone ([string](Get-PropertyValue $local 'phone'))
                $localName = [string](Get-PropertyValue $local 'full_name')
                for ($i = 0; $i -lt $kept.Count; $i++) {
                    $item = $kept[$i]
                    if ((ConvertTo-NormalizedPhone ([string](Get-PropertyValue $item 'phone'))) -ne $localPhone) { continue }
                    if ([string](Get-PropertyValue $item 'full_name') -ceq $localName) { continue }
                    $renamed = [ordered]@{}
                    foreach ($property in (Get-PropertyNames $item)) {
                        $renamed[$property] = Get-PropertyValue $item $property
                    }
                    $renamed['full_name'] = $localName
                    $kept[$i] = [pscustomobject]$renamed
                    $Diagnostics.Add("$code $kind $(Get-PropertyValue $item 'record_id') shown with its local name from the verified records.")
                }
            }
            # The app's emergency button takes the number with service type police,
            # or a country's only number. Only the service type changes here.
            $main = if ($kind -eq 'emergency_numbers') { Get-PropertyValue $addition 'main_emergency_number' } else { $null }
            if ($null -ne $main) {
                $mainPhone = ConvertTo-NormalizedPhone ([string](Get-PropertyValue $main 'phone'))
                $found = $false
                for ($i = 0; $i -lt $kept.Count; $i++) {
                    $item = $kept[$i]
                    if ((ConvertTo-NormalizedPhone ([string](Get-PropertyValue $item 'phone'))) -ne $mainPhone) { continue }
                    $found = $true
                    $marked = [ordered]@{}
                    foreach ($property in (Get-PropertyNames $item)) {
                        $marked[$property] = Get-PropertyValue $item $property
                    }
                    $marked['service_type'] = 'police'
                    $kept[$i] = [pscustomobject]$marked
                    break
                }
                if (-not $found) {
                    $Diagnostics.Add("$code main emergency number from the verified records is not published.")
                }
            }
            $lists[$kind] = $kept.ToArray()
        }
        if ($null -eq $existing -and @($lists.emergency_numbers).Count -eq 0 -and @($lists.helplines).Count -eq 0) {
            continue
        }
        $name = [string](Get-PropertyValue $existing 'country_name')
        if ([string]::IsNullOrWhiteSpace($name)) {
            $name = [string](Get-PropertyValue $addition 'country_name')
        }
        $Countries[$code] = [ordered]@{
            country_code = $code
            country_name = $name
            emergency_numbers = @($lists.emergency_numbers)
            helplines = @($lists.helplines)
        }
    }
}

function New-ApprovedCountryHelpDocument {
    param(
        [Parameter(Mandatory = $true)]$HotlineIndex,
        [Parameter(Mandatory = $true)]$ControlDataset,
        [AllowNull()]$PreviousDocument,
        [AllowNull()]$VerifiedRecords,
        [datetime]$GeneratedAt = [datetime]::UtcNow
    )
    if ($null -ne $VerifiedRecords) {
        Test-VerifiedCountryHelpRecords $VerifiedRecords
    }

    $records = Get-CountryRecords $HotlineIndex $ControlDataset
    $priorCountries = @{}
    if ($null -ne $PreviousDocument) {
        $prior = Get-PropertyValue $PreviousDocument 'countries'
        if ($null -eq $prior) {
            throw 'The previous approved JSON has no countries collection.'
        }
        foreach ($code in (Get-PropertyNames $prior)) {
            $priorCountries[$code] = Get-PropertyValue $prior $code
        }
    }

    $countries = [ordered]@{}
    $diagnostics = [System.Collections.Generic.List[object]]::new()
    foreach ($code in @($records.Keys | Sort-Object)) {
        $record = $records[$code]
        $primary = $record.Primary
        $control = $record.Control
        $primaryCountry = Get-PropertyValue $primary 'country'
        $controlSources = Get-PropertyValue $ControlDataset 'sources'
        $controlEmergencySource = Get-PropertyValue $controlSources 'emergency'
        $controlCrisisSource = Get-PropertyValue $controlSources 'crisis'
        $emergencyNumbers = @(Get-AgreedEmergencyNumbers `
                $primary `
                $control `
                ([string](Get-PropertyValue $controlEmergencySource 'url')))
        $helplines = @(Get-AgreedHelplines `
                $primary `
                $control `
                ([string](Get-PropertyValue $controlCrisisSource 'url')))
        $priorCountry = $priorCountries[$code]

        if (@($emergencyNumbers).Count -eq 0) {
            $previousEmergencyNumbers = Get-PropertyValue $priorCountry 'emergency_numbers'
            $emergencyNumbers = if ($null -eq $previousEmergencyNumbers) {
                @()
            }
            else {
                @($previousEmergencyNumbers)
            }
            if ($null -eq (Get-PropertyValue $Control 'emergency')) {
                $diagnostics.Add("$code emergency number missing from the control source; previous value retained.")
            }
            elseif (@($emergencyNumbers).Count -eq 0) {
                $diagnostics.Add("$code emergency number did not agree; no value published.")
            }
            else {
                $diagnostics.Add("$code emergency number did not agree; previous value retained.")
            }
        }
        else {
            $agreedCount = $emergencyNumbers.Count
            $emergencyNumbers = @(Merge-ApprovedRecords $emergencyNumbers (Get-PropertyValue $priorCountry 'emergency_numbers'))
            if ($emergencyNumbers.Count -gt $agreedCount) {
                $diagnostics.Add("$code previously approved emergency numbers were not matched; retained for review.")
            }
        }
        if (@($helplines).Count -eq 0) {
            $previousHelplines = Get-PropertyValue $priorCountry 'helplines'
            $helplines = if ($null -eq $previousHelplines) {
                @()
            }
            else {
                @($previousHelplines)
            }
            if ($null -eq (Get-PropertyValue $Control 'crisis')) {
                $diagnostics.Add("$code crisis line missing from the control source; previous value retained.")
            }
            elseif (@($helplines).Count -eq 0) {
                $diagnostics.Add("$code crisis line did not agree; no value published.")
            }
            else {
                $diagnostics.Add("$code crisis line did not agree; previous value retained.")
            }
        }
        else {
            $agreedCount = $helplines.Count
            $helplines = @(Merge-ApprovedRecords $helplines (Get-PropertyValue $priorCountry 'helplines'))
            if ($helplines.Count -gt $agreedCount) {
                $diagnostics.Add("$code previously approved helplines were not matched; retained for review.")
            }
        }

        if (@($emergencyNumbers).Count -eq 0 -and @($helplines).Count -eq 0) {
            continue
        }
        $countries[$code] = [ordered]@{
            country_code = $code
            country_name = [string](Get-PropertyValue $primaryCountry 'name')
            emergency_numbers = @($emergencyNumbers)
            helplines = @($helplines)
        }
    }

    foreach ($code in $priorCountries.Keys) {
        if (-not $countries.Contains($code)) {
            $countries[$code] = $priorCountries[$code]
            $diagnostics.Add("$code was absent from the source index; previous country data retained.")
        }
    }
    Add-VerifiedCountryHelpRecords -Countries $countries -Verified $VerifiedRecords -Diagnostics $diagnostics
    $sortedCountries = [ordered]@{}
    foreach ($code in @($countries.Keys | Sort-Object)) {
        $sortedCountries[$code] = $countries[$code]
    }
    $countries = $sortedCountries

    $generatedAtUtc = $GeneratedAt.ToUniversalTime()
    $timestamp = $generatedAtUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $countryJson = ConvertTo-Json -InputObject $countries -Depth 100 -Compress
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $digest = [System.BitConverter]::ToString(
            $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($countryJson))
        ).Replace('-', '').ToLowerInvariant().Substring(0, 12)
    }
    finally {
        $sha.Dispose()
    }
    return [ordered]@{
        schema_version = 1
        revision = "$($generatedAtUtc.ToString('yyyyMMddTHHmmssZ'))-$digest"
        generated_at = $timestamp
        sources = [ordered]@{
            hotline_helper = $script:HotlineIndexUrl
            emergency_and_helplines_api = $script:ControlDatasetUrl
            verified_records = if ($null -eq $VerifiedRecords) {
                $null
            }
            else {
                "country-help/verified-records.json (official pages, verified $([string](Get-PropertyValue $VerifiedRecords 'verified_on')); source_url per record)"
            }
        }
        licenses = [ordered]@{
            hotline_helper_data = [ordered]@{
                license = 'CC0-1.0'
                license_url = 'https://creativecommons.org/publicdomain/zero/1.0/'
                attribution = 'Hotline Helper, https://github.com/agus-pleso/Hotline_Helper'
            }
            emergency_and_helplines_api_data = [ordered]@{
                license = 'CC-BY-SA-4.0'
                license_url = 'https://creativecommons.org/licenses/by-sa/4.0/'
                attribution = 'Emergency and Helplines API by Fernando-195, data derived from Wikipedia; https://github.com/fernando-195/emergency-and-helplines-api'
            }
        }
        countries = $countries
        diagnostics = @($diagnostics)
    }
}

function Test-ApprovedCountryHelpDocument {
    param([Parameter(Mandatory = $true)]$Document)

    if ((Get-PropertyValue $Document 'schema_version') -ne 1 -or
        [string]::IsNullOrWhiteSpace([string](Get-PropertyValue $Document 'revision')) -or
        $null -eq (Get-PropertyValue $Document 'countries')) {
        throw 'The approved country-help JSON failed schema validation.'
    }
    $countries = Get-PropertyValue $Document 'countries'
    foreach ($code in (Get-PropertyNames $countries)) {
        $country = Get-PropertyValue $countries $code
        if ($code -notmatch '^[A-Z]{2}$' -or
            (Get-PropertyValue $country 'country_code') -ne $code -or
            $null -eq (Get-PropertyValue $country 'emergency_numbers') -or
            $null -eq (Get-PropertyValue $country 'helplines')) {
            throw "The approved country-help JSON has an invalid record for $code."
        }
        foreach ($kind in @('emergency_numbers', 'helplines')) {
            foreach ($item in (Get-PropertyValue $country $kind)) {
                if ([string]::IsNullOrWhiteSpace([string](Get-PropertyValue $item 'record_id')) -or
                    [string]::IsNullOrWhiteSpace([string](Get-PropertyValue $item 'full_name')) -or
                    [string]::IsNullOrWhiteSpace([string](Get-PropertyValue $item 'phone'))) {
                    throw "The approved country-help JSON has an incomplete $kind entry for $code."
                }
            }
        }
    }
}

function Write-AtomicText {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Text
    )

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $directory = [System.IO.Path]::GetDirectoryName($fullPath)
    [System.IO.Directory]::CreateDirectory($directory) | Out-Null
    $temporaryPath = Join-Path $directory ([System.IO.Path]::GetRandomFileName())
    $backupPath = "$temporaryPath.bak"
    try {
        [System.IO.File]::WriteAllText(
            $temporaryPath,
            $Text,
            [System.Text.UTF8Encoding]::new($false)
        )
        if ([System.IO.File]::Exists($fullPath)) {
            [System.IO.File]::Replace($temporaryPath, $fullPath, $backupPath)
        }
        else {
            [System.IO.File]::Move($temporaryPath, $fullPath)
        }
    }
    finally {
        if ([System.IO.File]::Exists($temporaryPath)) {
            [System.IO.File]::Delete($temporaryPath)
        }
        if ([System.IO.File]::Exists($backupPath)) {
            [System.IO.File]::Delete($backupPath)
        }
    }
}

function Publish-ApprovedCountryHelpDocument {
    param(
        [Parameter(Mandatory = $true)]$Document,
        [Parameter(Mandatory = $true)][string]$CurrentPath,
        [Parameter(Mandatory = $true)][string]$HistoryDirectory,
        [scriptblock]$BeforeCurrentReplace
    )

    Test-ApprovedCountryHelpDocument $Document
    $json = ConvertTo-Json -InputObject $Document -Depth 100
    $revision = [string](Get-PropertyValue $Document 'revision')
    $versionPath = Join-Path $HistoryDirectory "$revision.json"
    if (-not [System.IO.File]::Exists([System.IO.Path]::GetFullPath($versionPath))) {
        Write-AtomicText $versionPath $json
    }
    if ($null -ne $BeforeCurrentReplace) {
        & $BeforeCurrentReplace
    }
    Write-AtomicText $CurrentPath $json
}

function Get-AvailableApprovedJson {
    param([Parameter(Mandatory = $true)][string]$CurrentPath)

    $path = [System.IO.Path]::GetFullPath($CurrentPath)
    if (-not [System.IO.File]::Exists($path)) {
        return $false
    }
    try {
        $document = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        Test-ApprovedCountryHelpDocument $document
        return $true
    }
    catch {
        return $false
    }
}

function Get-SourceJson {
    param([Parameter(Mandatory = $true)][string]$Uri)

    $response = Invoke-WebRequest -Uri $Uri -Method Get -TimeoutSec 30 -UseBasicParsing
    if ($response.StatusCode -lt 200 -or $response.StatusCode -ge 300) {
        throw "Source request returned HTTP $($response.StatusCode): $Uri"
    }
    try {
        return $response.Content | ConvertFrom-Json
    }
    catch {
        throw "Source returned invalid JSON: $Uri"
    }
}

function Test-CountryHelpEmailConfigured {
    foreach ($name in @(
            'COUNTRY_HELP_SMTP_HOST', 'COUNTRY_HELP_SMTP_PORT', 'COUNTRY_HELP_SMTP_USER',
            'COUNTRY_HELP_SMTP_PASSWORD', 'COUNTRY_HELP_SMTP_FROM', 'COUNTRY_HELP_ALERT_EMAIL')) {
        if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))) {
            return $false
        }
    }
    return $true
}

# Compares the countries of two catalog documents by record_id and returns
# whether anything a user would see changed, with a Markdown summary for the
# approval request. generated_at, revision and diagnostics are ignored.
function Compare-CountryHelpDocument {
    param(
        [AllowNull()]$Previous,
        [Parameter(Mandatory = $true)]$Candidate
    )

    $before = @{}
    if ($null -ne $Previous) {
        $countries = Get-PropertyValue $Previous 'countries'
        foreach ($code in (Get-PropertyNames $countries)) { $before[$code] = Get-PropertyValue $countries $code }
    }
    $after = @{}
    $countries = Get-PropertyValue $Candidate 'countries'
    foreach ($code in (Get-PropertyNames $countries)) { $after[$code] = Get-PropertyValue $countries $code }

    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($code in @(@($before.Keys) + @($after.Keys) | Sort-Object -Unique)) {
        if (-not $after.ContainsKey($code)) { $lines.Add("- **$code**: country removed"); continue }
        if (-not $before.ContainsKey($code)) { $lines.Add("- **$code**: country added") }
        foreach ($kind in @('emergency_numbers', 'helplines')) {
            $old = @{}
            if ($before.ContainsKey($code)) {
                foreach ($item in (Get-PropertyValue $before[$code] $kind)) {
                    if ($null -ne $item) { $old[[string](Get-PropertyValue $item 'record_id')] = $item }
                }
            }
            $new = @{}
            foreach ($item in (Get-PropertyValue $after[$code] $kind)) {
                if ($null -ne $item) { $new[[string](Get-PropertyValue $item 'record_id')] = $item }
            }
            foreach ($id in @(@($old.Keys) + @($new.Keys) | Sort-Object -Unique)) {
                if (-not $new.ContainsKey($id)) {
                    $lines.Add("- **$code** ${kind}: removed ``$id`` ($([string](Get-PropertyValue $old[$id] 'full_name')), $([string](Get-PropertyValue $old[$id] 'phone')))")
                }
                elseif (-not $old.ContainsKey($id)) {
                    $lines.Add("- **$code** ${kind}: added ``$id`` ($([string](Get-PropertyValue $new[$id] 'full_name')), $([string](Get-PropertyValue $new[$id] 'phone')))")
                }
                else {
                    # Every field of the record (address, source_url, ...).
                    $fields = @(@(Get-PropertyNames $old[$id]) + @(Get-PropertyNames $new[$id]) | Sort-Object -Unique)
                    foreach ($field in $fields) {
                        $a = ConvertTo-Json -InputObject (Get-PropertyValue $old[$id] $field) -Depth 20 -Compress
                        $b = ConvertTo-Json -InputObject (Get-PropertyValue $new[$id] $field) -Depth 20 -Compress
                        if ($a -ne $b) { $lines.Add("- **$code** ${kind}: ``$id`` $field changed from $a to $b") }
                    }
                }
            }
        }
    }
    return [pscustomobject]@{
        Changed = $lines.Count -gt 0
        Summary = ($lines -join "`n")
    }
}

# Null when the catalog at $Uri is valid and has $ExpectedRevision, otherwise
# the reason.
function Get-PublicationFailure {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Uri,
        [Parameter(Mandatory = $true)][string]$ExpectedRevision
    )

    if ([string]::IsNullOrWhiteSpace($Uri)) {
        return 'The public catalog URL is not configured.'
    }
    try {
        $document = Get-SourceJson $Uri
        Test-ApprovedCountryHelpDocument $document
    }
    catch {
        return "The published catalog is unavailable or invalid at ${Uri}: $($_.Exception.Message)"
    }
    $published = [string](Get-PropertyValue $document 'revision')
    if ($published -ne $ExpectedRevision) {
        return "The published catalog has revision $published, expected $ExpectedRevision."
    }
    return $null
}

function Send-CountryHelpEmail {
    param(
        [Parameter(Mandatory = $true)][string]$Subject,
        [Parameter(Mandatory = $true)][string]$Body
    )

    $required = @(
        'COUNTRY_HELP_SMTP_HOST',
        'COUNTRY_HELP_SMTP_PORT',
        'COUNTRY_HELP_SMTP_USER',
        'COUNTRY_HELP_SMTP_PASSWORD',
        'COUNTRY_HELP_SMTP_FROM',
        'COUNTRY_HELP_ALERT_EMAIL'
    )
    foreach ($name in $required) {
        if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))) {
            throw "Email configuration is missing the $name secret."
        }
    }

    # Values pasted into GitHub secrets can carry spaces or a line break.
    # A bad address names the secret, never its value.
    $addresses = @{}
    foreach ($name in @('COUNTRY_HELP_SMTP_FROM', 'COUNTRY_HELP_ALERT_EMAIL')) {
        $value = [Environment]::GetEnvironmentVariable($name).Trim()
        try {
            $addresses[$name] = [System.Net.Mail.MailAddress]::new($value)
        }
        catch {
            throw "The $name secret is not a valid e-mail address."
        }
    }
    $port = 0
    if (-not [int]::TryParse($env:COUNTRY_HELP_SMTP_PORT.Trim(), [ref]$port)) {
        throw 'The COUNTRY_HELP_SMTP_PORT secret is not a number.'
    }

    # Sent with curl, as the alert mails on test2 (2026-12-10). .NET's
    # SmtpClient greets with the machine name, and a GitHub runner's name has
    # no domain, which mail.minplan.org refuses ("Invalid HELO name"). curl
    # greets with the domain in the URL path: the sender's domain.
    $from = $addresses['COUNTRY_HELP_SMTP_FROM']
    $to = $addresses['COUNTRY_HELP_ALERT_EMAIL']
    $url = Get-CountryHelpSmtpUrl -SmtpHost $env:COUNTRY_HELP_SMTP_HOST.Trim() -Port $port -From $from
    $curl = Get-Command -Name 'curl.exe', 'curl' -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($null -eq $curl) {
        throw 'curl is needed to send e-mail and was not found.'
    }

    $file = [System.IO.Path]::GetTempFileName()
    try {
        $mime = New-CountryHelpMailText -From $from -To $to -Subject $Subject -Body $Body
        [System.IO.File]::WriteAllText($file, $mime, [System.Text.UTF8Encoding]::new($false))
        # The login goes to curl on standard input (raw UTF-8, no BOM), never
        # on the command line.
        $config = 'user = "{0}"' -f (ConvertTo-CurlConfigText (
                '{0}:{1}' -f $env:COUNTRY_HELP_SMTP_USER.Trim(), $env:COUNTRY_HELP_SMTP_PASSWORD.Trim()))
        # --verbose only to report the server's refusal; see below.
        $arguments = @('--config', '-', '--verbose', '--silent', '--show-error', '--max-time', '60', '--ssl-reqd',
            '--url', $url, '--mail-from', $from.Address, '--mail-rcpt', $to.Address, '--upload-file', $file) |
            ForEach-Object { '"{0}"' -f ($_ -replace '"', '\"') }
        $start = [System.Diagnostics.ProcessStartInfo]::new($curl.Source, ($arguments -join ' '))
        $start.UseShellExecute = $false
        $start.RedirectStandardInput = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        # Standard input must start with the config itself. Windows PowerShell
        # 5.1 (.NET Framework) opens it with the console's input encoding,
        # which with Windows' UTF-8 setting (code page 65001) writes a BOM
        # first; curl then rejects '<BOM>user'. pwsh can set the encoding on
        # the start info; Windows PowerShell gets a BOM-less console encoding
        # for the moment the process starts.
        $noBom = [System.Text.UTF8Encoding]::new($false)
        $savedInputEncoding = $null
        if ($null -ne $start.PSObject.Properties['StandardInputEncoding']) {
            $start.StandardInputEncoding = $noBom
        }
        else {
            try {
                if ([Console]::InputEncoding.GetPreamble().Length -gt 0) {
                    $savedInputEncoding = [Console]::InputEncoding
                    [Console]::InputEncoding = $noBom
                }
            }
            catch {
                $savedInputEncoding = $null
            }
        }
        try {
            $process = [System.Diagnostics.Process]::Start($start)
        }
        finally {
            if ($null -ne $savedInputEncoding -and [Console]::InputEncoding -ne $savedInputEncoding) {
                try { [Console]::InputEncoding = $savedInputEncoding } catch { }
            }
        }
        try {
            $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($config + "`n")
            $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $process.StandardInput.Close()
            $errorText = $process.StandardError.ReadToEndAsync()
            [void]$process.StandardOutput.ReadToEnd()
            $process.WaitForExit()
            if ($process.ExitCode -ne 0) {
                $reason = Get-CurlFailureText -VerboseText $errorText.Result
                throw "The e-mail could not be sent (curl exit $($process.ExitCode)): $reason"
            }
        }
        finally {
            $process.Dispose()
        }
    }
    finally {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    }
}

function Get-CountryHelpSmtpUrl {
    param(
        [Parameter(Mandatory = $true)][string]$SmtpHost,
        [Parameter(Mandatory = $true)][int]$Port,
        [Parameter(Mandatory = $true)][System.Net.Mail.MailAddress]$From
    )
    # The path is the name curl gives in EHLO: a domain, not the runner.
    'smtp://{0}:{1}/{2}' -f $SmtpHost, $Port, $From.Host
}

function Get-CurlFailureText {
    param([AllowEmptyString()][string]$VerboseText)
    # Only the server's error replies ("< 535 ...") and curl's own error line.
    # Never the lines curl sends ("> AUTH ..." carries the login), nor any
    # other verbose output.
    $lines = @($VerboseText -split "`r?`n" | Where-Object {
            $_ -match '^< [45]\d\d[ -]' -or $_ -match '^curl: '
        } | ForEach-Object { $_.Trim() })
    $lines -join ' | '
}

function ConvertTo-CurlConfigText {
    param([Parameter(Mandatory = $true)][string]$Value)
    # A quoted value in a curl config file: backslash and quote are escaped.
    $Value.Replace('\', '\\').Replace('"', '\"')
}

function New-CountryHelpMailText {
    param(
        [Parameter(Mandatory = $true)][System.Net.Mail.MailAddress]$From,
        [Parameter(Mandatory = $true)][System.Net.Mail.MailAddress]$To,
        [Parameter(Mandatory = $true)][string]$Subject,
        [Parameter(Mandatory = $true)][string]$Body
    )
    $utf8 = [System.Text.Encoding]::UTF8
    $subjectWord = '=?UTF-8?B?{0}?=' -f [Convert]::ToBase64String($utf8.GetBytes($Subject))
    $bodyText = ($Body -replace "`r?`n", "`r`n")
    $encoded = [Convert]::ToBase64String($utf8.GetBytes($bodyText), 'InsertLineBreaks')
    $lines = @(
        "From: Minplan <$($From.Address)>"
        "To: $($To.Address)"
        "Subject: $subjectWord"
        'Date: ' + [datetime]::UtcNow.ToString('ddd, dd MMM yyyy HH:mm:ss +0000', [System.Globalization.CultureInfo]::InvariantCulture)
        "Message-ID: <$([guid]::NewGuid().ToString('N'))@$($From.Host)>"
        'MIME-Version: 1.0'
        'Content-Type: text/plain; charset=UTF-8'
        'Content-Transfer-Encoding: base64'
        ''
        $encoded
    )
    ($lines -join "`r`n") + "`r`n"
}

function Invoke-GitHubIssueNotification {
    param(
        [AllowNull()][string]$FailureReason,
        [Parameter(Mandatory = $true)][bool]$ApprovedJsonAvailable,
        [datetime]$OccurredAt = [datetime]::UtcNow,
        # Each workflow keeps its own alert, so one recovering does not close
        # another's open alert.
        [AllowNull()][string]$Source
    )

    $repository = $env:GITHUB_REPOSITORY
    $token = $env:GITHUB_TOKEN
    $headers = @{
        Authorization = "Bearer $token"
        Accept = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
        'User-Agent' = 'Minplan-Country-Help-Monitor'
    }
    $baseUrl = "https://api.github.com/repos/$repository"
    $title = if ([string]::IsNullOrWhiteSpace($Source)) { 'Minplan country-help JSON update alert' } else { "Minplan country-help alert: $Source" }
    $openIssues = Invoke-RestMethod `
        -Uri "$baseUrl/issues?state=open&per_page=100" `
        -Headers $headers `
        -Method Get `
        -TimeoutSec 20
    # The API returns pull requests in the issue list too; only they carry a
    # pull_request property. Plain issues lack it entirely, so it must not be
    # read directly under strict mode.
    $issue = @($openIssues | Where-Object {
        $null -ne $_ -and
        [string](Get-PropertyValue $_ 'title') -eq $title -and
        -not (Test-IsPullRequest $_)
    } | Select-Object -First 1)
    if ($issue.Count -gt 0) {
        $issue = $issue[0]
    }
    else {
        $issue = $null
    }

    if (-not [string]::IsNullOrWhiteSpace($FailureReason)) {
        $timeText = $OccurredAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        $availableText = if ($ApprovedJsonAvailable) { 'available' } else { 'not available or not verified' }
        $body = "Latest failure: $FailureReason`r`n`r`nTime (UTC): $timeText`r`nLast approved HTTPS JSON: $availableText"
        if ($null -eq $issue) {
            $issue = Invoke-RestMethod `
                -Uri "$baseUrl/issues" `
                -Headers $headers `
                -Method Post `
                -ContentType 'application/json' `
                -Body (ConvertTo-Json -InputObject @{ title = $title; body = $body } -Depth 10) `
                -TimeoutSec 20
        }
        elseif ([string](Get-PropertyValue $issue 'body') -notlike '*<!-- country-help-failure-email-sent -->*' -and
            [string](Get-PropertyValue $issue 'body') -notlike '*<!-- country-help-email-not-configured -->*') {
            Invoke-RestMethod `
                -Uri "$baseUrl/issues/$($issue.number)" `
                -Headers $headers `
                -Method Patch `
                -ContentType 'application/json' `
                -Body (ConvertTo-Json -InputObject @{ body = $body } -Depth 10) `
                -TimeoutSec 20 | Out-Null
        }
        if ([string](Get-PropertyValue $issue 'body') -like '*<!-- country-help-failure-email-sent -->*') {
            return 'duplicate-suppressed'
        }
        if (-not (Test-CountryHelpEmailConfigured)) {
            # The issue is the alert until e-mail is set up; GitHub notifies
            # the repository's watchers about it.
            if ([string](Get-PropertyValue $issue 'body') -notlike '*<!-- country-help-email-not-configured -->*') {
                Invoke-RestMethod `
                    -Uri "$baseUrl/issues/$($issue.number)" `
                    -Headers $headers `
                    -Method Patch `
                    -ContentType 'application/json' `
                    -Body (ConvertTo-Json -InputObject @{ body = "$body`r`n`r`nNo e-mail was sent: SMTP is not configured.`r`n<!-- country-help-email-not-configured -->" } -Depth 10) `
                    -TimeoutSec 20 | Out-Null
            }
            return 'issue-only'
        }
        Send-CountryHelpEmail `
            -Subject "${title}: failed" `
            -Body "$body`r`n`r`nThis alert remains open until the scheduled update recovers."
        Invoke-RestMethod `
            -Uri "$baseUrl/issues/$($issue.number)" `
            -Headers $headers `
            -Method Patch `
            -ContentType 'application/json' `
            -Body (ConvertTo-Json -InputObject @{ body = "$body`r`n`r`n<!-- country-help-failure-email-sent -->" } -Depth 10) `
            -TimeoutSec 20 | Out-Null
        return 'failure-notified'
    }

    if ($null -ne $issue) {
        $body = [string](Get-PropertyValue $issue 'body')
        if ($body -like '*<!-- country-help-failure-email-sent -->*') {
            $availableText = if ($ApprovedJsonAvailable) { 'available' } else { 'not available or not verified' }
            $timeText = $OccurredAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            Send-CountryHelpEmail `
                -Subject "${title}: recovered" `
                -Body "${title}: recovered.`r`n`r`n$($body -replace '<!-- country-help-failure-email-sent -->', '')`r`nRecovery time (UTC): $timeText`r`nLast approved HTTPS JSON: $availableText"
        }
        Invoke-RestMethod `
            -Uri "$baseUrl/issues/$($issue.number)" `
            -Headers $headers `
            -Method Patch `
            -ContentType 'application/json' `
            -Body (ConvertTo-Json -InputObject @{ state = 'closed' } -Depth 10) `
            -TimeoutSec 20 | Out-Null
        return 'recovery-notified'
    }
    return 'no-active-failure'
}

function Invoke-CountryHelpNotification {
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [AllowNull()][string]$FailureReason,
        [Parameter(Mandatory = $true)][bool]$ApprovedJsonAvailable,
        [datetime]$OccurredAt = [datetime]::UtcNow,
        [scriptblock]$SendMail,
        [AllowNull()][string]$Source
    )

    $state = [ordered]@{ active_failure = $null }
    if ([System.IO.File]::Exists([System.IO.Path]::GetFullPath($StatePath))) {
        $savedState = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $state.active_failure = Get-PropertyValue $savedState 'active_failure'
    }
    $sender = $SendMail
    if ($null -eq $sender) {
        if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_REPOSITORY) -and
            -not [string]::IsNullOrWhiteSpace($env:GITHUB_TOKEN)) {
            return Invoke-GitHubIssueNotification `
                -FailureReason $FailureReason `
                -ApprovedJsonAvailable $ApprovedJsonAvailable `
                -OccurredAt $OccurredAt `
                -Source $Source
        }
        $sender = { param($subject, $body) Send-CountryHelpEmail $subject $body }
    }

    if (-not [string]::IsNullOrWhiteSpace($FailureReason)) {
        $key = [regex]::Replace($FailureReason.Trim(), '\s+', ' ').ToLowerInvariant()
        if ($null -ne $state.active_failure -and $state.active_failure.key -eq $key) {
            return 'duplicate-suppressed'
        }
        $availableText = if ($ApprovedJsonAvailable) { 'available' } else { 'not available or not verified' }
        $timeText = $OccurredAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        $body = "Country-help JSON refresh failed.`r`n`r`nReason: $FailureReason`r`nTime (UTC): $timeText`r`nLast approved HTTPS JSON: $availableText"
        & $sender 'Minplan country-help JSON update failed' $body
        $state.active_failure = [ordered]@{
            key = $key
            reason = $FailureReason
            notified_at = $timeText
        }
        Write-AtomicText $StatePath (ConvertTo-Json -InputObject $state -Depth 20)
        return 'failure-notified'
    }

    if ($null -ne $state.active_failure) {
        $timeText = $OccurredAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        $availableText = if ($ApprovedJsonAvailable) { 'available' } else { 'not available or not verified' }
        $body = "Country-help JSON update has recovered.`r`n`r`nPrevious failure: $($state.active_failure.reason)`r`nTime (UTC): $timeText`r`nLast approved HTTPS JSON: $availableText"
        & $sender 'Minplan country-help JSON update recovered' $body
        $state.active_failure = $null
        Write-AtomicText $StatePath (ConvertTo-Json -InputObject $state -Depth 20)
        return 'recovery-notified'
    }
    return 'no-active-failure'
}

function Get-MonthlyWorkflowFailure {
    param(
        [AllowNull()]$WorkflowRuns,
        [datetime]$Now = [datetime]::UtcNow,
        [AllowNull()][object]$WorkflowCreatedAt,
        [int]$MaximumAgeDays = 35,
        [int]$MaximumRunHours = 2
    )

    # Runs of every event count for the outcome, so a successful manual rerun
    # clears a failed scheduled run. Only scheduled runs count for the
    # interval, so manual runs cannot hide a schedule GitHub has disabled.
    # A cancelled or skipped run says nothing about the update and is ignored.
    $runs = @()
    foreach ($run in (Get-PropertyValue $WorkflowRuns 'workflow_runs')) {
        if ($null -ne $run) { $runs += $run }
    }
    $now = $Now.ToUniversalTime()
    $sorted = @($runs | Sort-Object { [datetime](Get-PropertyValue $_ 'created_at') } -Descending)
    $relevant = @($sorted | Where-Object {
        $status = [string](Get-PropertyValue $_ 'status')
        $status -ne 'completed' -or (Get-PropertyValue $_ 'conclusion') -notin @('cancelled', 'skipped', 'neutral')
    })
    if ($relevant.Count -gt 0) {
        $latest = $relevant[0]
        $created = [datetime](Get-PropertyValue $latest 'created_at')
        $status = [string](Get-PropertyValue $latest 'status')
        if ($status -ne 'completed' -and $now - $created.ToUniversalTime() -gt [timespan]::FromHours($MaximumRunHours)) {
            return 'The monthly country-help update did not complete within the allowed time.'
        }
        if ($status -eq 'completed' -and (Get-PropertyValue $latest 'conclusion') -in @('failure', 'timed_out', 'startup_failure', 'action_required')) {
            return "The latest monthly country-help update ended with '$(Get-PropertyValue $latest 'conclusion')'."
        }
    }
    $scheduled = @($sorted | Where-Object { (Get-PropertyValue $_ 'event') -eq 'schedule' })
    if ($scheduled.Count -eq 0) {
        if ($null -ne $WorkflowCreatedAt -and
            $now - ([datetime]$WorkflowCreatedAt).ToUniversalTime() -le [timespan]::FromDays($MaximumAgeDays)) {
            return $null
        }
        return 'The scheduled monthly country-help update has never started.'
    }
    $lastScheduled = [datetime](Get-PropertyValue $scheduled[0] 'created_at')
    if ($now - $lastScheduled.ToUniversalTime() -gt [timespan]::FromDays($MaximumAgeDays)) {
        return 'The scheduled monthly country-help update did not start within the expected interval.'
    }
    return $null
}

# An approval request that waits too long is reported, so a monthly change is
# not forgotten. Returns $null when no candidate has waited past the limit.
function Get-PendingApprovalFailure {
    param(
        [AllowNull()]$PullRequests,
        [datetime]$Now = [datetime]::UtcNow,
        [int]$MaximumWaitDays = 14
    )

    foreach ($pull in $PullRequests) {
        $head = Get-PropertyValue $pull 'head'
        $ref = [string](Get-PropertyValue $head 'ref')
        if (-not $ref.StartsWith('catalog-candidate/')) { continue }
        $created = [datetime](Get-PropertyValue $pull 'created_at')
        if ($Now.ToUniversalTime() - $created.ToUniversalTime() -gt [timespan]::FromDays($MaximumWaitDays)) {
            return "The catalog update $(Get-PropertyValue $pull 'html_url') has waited for approval for more than $MaximumWaitDays days."
        }
    }
    return $null
}

function Get-PublishedJsonAvailability {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Uri)

    if ([string]::IsNullOrWhiteSpace($Uri)) {
        return $false
    }
    try {
        $document = Get-SourceJson $Uri
        Test-ApprovedCountryHelpDocument $document
        return $true
    }
    catch {
        return $false
    }
}

Export-ModuleMember -Function @(
    'Compare-CountryHelpDocument',
    'ConvertTo-NormalizedPhone',
    'Get-PublicationFailure',
    'Test-CountryHelpEmailConfigured',
    'Get-AgreedEmergencyNumbers',
    'Get-AgreedHelplines',
    'Get-AvailableApprovedJson',
    'Get-MonthlyWorkflowFailure',
    'Get-PendingApprovalFailure',
    'Get-PublishedJsonAvailability',
    'Get-SourceJson',
    'Invoke-GitHubIssueNotification',
    'Invoke-CountryHelpNotification',
    'New-ApprovedCountryHelpDocument',
    'Publish-ApprovedCountryHelpDocument',
    'Send-CountryHelpEmail',
    'Get-CountryHelpSmtpUrl',
    'New-CountryHelpMailText',
    'Test-ApprovedCountryHelpDocument',
    'Test-VerifiedCountryHelpRecords',
    'Write-AtomicText'
)
