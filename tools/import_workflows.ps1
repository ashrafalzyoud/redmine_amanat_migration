param(
  [Parameter(Mandatory = $true)][string]$Source,
  [string]$Destination = (Join-Path $PSScriptRoot '..')
)

$ErrorActionPreference = 'Stop'
$sourcePath = (Resolve-Path -LiteralPath $Source).Path
$destinationPath = [System.IO.Path]::GetFullPath($Destination)
$workflowDirectory = Join-Path $destinationPath 'workflows'
$configDirectory = Join-Path $destinationPath 'config'
[void](New-Item -ItemType Directory -Force -Path $workflowDirectory)
[void](New-Item -ItemType Directory -Force -Path $configDirectory)

$contents = [System.IO.File]::ReadAllText($sourcePath)
$blocks = [regex]::Split($contents, '(?m)^={10,}\r?\n')
$records = [System.Collections.Generic.List[object]]::new()
$sequence = 0
$financialRollupNames = @(
  'طريقة احتساب احالة السلف', 'طريقة احتساب مسدد السلف', 'طريقة احتساب احالة العطاء',
  'طريقة احتساب مسدد العطاءات', 'طريقة احتساب فاتورة الشراء المباشر',
  'طريقة مرفوع للتسديد للسلف', 'طريقة مرفوع للتسديد مباشر', 'طريقة مرفوع تسديد عطاءات',
  'سلف وصل مقبوضات', 'قيمة السلفة'
)
$financialPositionNames = @(
  'حساب موقف مالي عطاءات', 'حساب المخصص السنوي الاجمالي', 'موقف مالي إدارة إجمالي',
  'موقف مالي عطاءات إجمالي', 'موقف مالي مواد', 'حساب الموقف المالي جديد 1',
  'خلاصة طلب شراء لللادارة فقط'
)
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Get-WorkflowTopic([string]$WorkflowName) {
  if ($WorkflowName -match 'سلف|السلفة|السلف|وصل المقبوضات') { return 'advances' }
  if ($WorkflowName -match 'عطاء|العطاء|شكاوي الشراء|العطاءات المركزية') { return 'tenders' }
  if ($WorkflowName -match 'شراء مباشر|الشراء المباشر|شعب المشتريات|معلومات الشركات|invoice|فاتورة|مباشر') { return 'direct_purchase' }
  return 'shared'
}

foreach ($block in $blocks) {
  $header = [regex]::Match(
    $block,
    '(?m)^NAME:\s*(.*?)\r?\nOBSERVABLE:\s*(\w+)\s*\|\s*POSITION:\s*(\d+)\s*\|\s*FOR_ALL:\s*(true|false)\s*\|\s*PROJECTS:\s*\[([^\]]*)\]'
  )
  if (-not $header.Success) { continue }

  $sequence++

  $name = $header.Groups[1].Value.Trim()
  $observable = $header.Groups[2].Value.Trim()
  $position = [int]$header.Groups[3].Value
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $nameHash = [System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($name))).Replace('-', '').Substring(0, 8).ToLowerInvariant()
  $sha.Dispose()
  $workflowKey = '{0:D3}_{1}' -f $position, $nameHash
  $forAll = $header.Groups[4].Value -eq 'true'
  $projectIds = @($header.Groups[5].Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | ForEach-Object { [int]$_ })
  $eventMatches = [regex]::Matches($block, '(?m)^--- ([a-z_]+) ---\r?\n')
  $events = [ordered]@{}

  for ($i = 0; $i -lt $eventMatches.Count; $i++) {
    $match = $eventMatches[$i]
    $start = $match.Index + $match.Length
    $end = if ($i + 1 -lt $eventMatches.Count) { $eventMatches[$i + 1].Index } else { $block.Length }
    $body = $block.Substring($start, $end - $start).Trim()
    $eventName = $match.Groups[1].Value

    # These report workflows use grouped SQL services instead of loading every issue.
    if ($eventName -eq 'before_save' -and $observable -eq 'issue' -and $financialPositionNames -contains $name) {
      $escapedName = $name.Replace("'", "\\'")
      $body = "RedmineMyRules::Services::FinancialPositionCalculator.call(self, '$escapedName')"
    }

    # The ten repeated total_value helpers are implemented by the SQL rollup service.
    if ($eventName -eq 'after_save' -and $financialRollupNames -contains $name) {
      $body = [regex]::Replace($body, '(?ms)^\s*def total_value\b.*?^\s*end\s*', '')
      $body = [regex]::Replace($body, '(?m)^\s*total_value\([^\r\n]*\).*(?:\r?\n|$)', '')
    }

    # Fix known source defects documented during migration.
    $body = $body.Replace('#{equa.to_s}', '#{@equa.to_s}')
    $body = $body.Replace('!= "19" || self.custom_field_value(10) != "18"', '!= "19" && self.custom_field_value(10) != "18"')
    $body = [regex]::Replace($body, '(?m)^([ \t]*)else (?!if\b)(?=.*(?:==|!=|>=|<=|&&|\|\|))(.+)$', '${1}elsif ${2}')
    if ($name -eq 'مخصص سنوي الامانات') {
      $body = $body.Replace('custom_field_id: 541, value: "oo"', 'custom_field_id: 541, value: oo')
    }

    if ($name -eq 'invoice' -and $eventName -eq 'before_save') {
      $body = [regex]::Replace(
        $body,
        '(?ms)^  year_duplicates = Invoice\.joins\(:custom_values\).*?^                            \.where\.not\(id: id\)',
@'
  year_duplicates = Invoice.joins(:custom_values)
                            .where(contact_id: contact_id)
                            .where(custom_values: { custom_field_id: 630, customized_type: 'Invoice' })
                            .where.not(id: id)
                            .to_a
                            .select do |invoice|
                              begin
                                Date.parse(invoice.custom_field_value(630).to_s).year == year
                              rescue ArgumentError, TypeError
                                false
                              end
                            end
'@
      )
      $body = $body.Replace('duplicates = text_duplicates & year_duplicates', 'duplicates = text_duplicates.pluck(:id) & year_duplicates.map(&:id)')
    }

    if ($name -eq 'invoice' -and $eventName -eq 'after_save') {
      $body = [regex]::Replace(
        $body,
        '(?ms)^  old_related_issues = Issue\.joins\(:custom_values\).*?^                             \.includes\(:custom_values\)',
@'
  old_related_issues = Issue.joins(:custom_values)
                             .where(custom_values: { custom_field_id: 621, customized_type: 'Issue' })
                             .where(tracker_id: [128, 161, 162])
                             .includes(:custom_values)
                             .to_a
                             .select do |issue|
                               issue.custom_field_value(621).to_s.gsub(/[\[\]"]/, '').split(',').map(&:strip).include?(id.to_s)
                             end
'@
      )
      $body = $body.Replace('old_related_issue_ids = old_related_issues.pluck(:id)', 'old_related_issue_ids = old_related_issues.map(&:id)')
      $normalizedValues = @'
Array(custom_field.value).flat_map { |value| value.to_s.gsub(/[\[\]"]/, '').split(',') }.map(&:strip)
'@
      $body = $body.Replace('Array(custom_field.value).map(&:to_s)', $normalizedValues.Trim())
    }

    if ($eventName -eq 'after_save' -and $name -eq 'طريقة احتساب مسدد السلف') {
      $prefix = @'
abd30 = (@issue.parent&.custom_field_value(293) || 0).to_f if tracker_id == 161 && @issue.parent
abd31 = (@issue.parent&.parent&.custom_field_value(293) || 0).to_f if tracker_id == 161 && @issue.parent
abd32 = (@issue.parent&.custom_field_value(293) || 0).to_f if tracker_id == 159 && @issue.parent
'@
      $body = $prefix + "`n" + $body
    }

    if ($eventName -eq 'after_save' -and $name -eq 'طريقة احتساب مسدد العطاءات') {
      $prefix = @'
abd1 = (@issue.parent&.custom_field_value(293) || 0).to_f if tracker_id == 128 && @issue.parent
abd2 = (@issue.parent&.parent&.custom_field_value(293) || 0).to_f if tracker_id == 128 && @issue.parent
abd3 = (@issue.root&.custom_field_value(293) || 0).to_f if tracker_id == 128
abd4 = (@issue.parent&.custom_field_value(293) || 0).to_f if tracker_id == 126 && @issue.parent
abd5 = (@issue.parent&.parent&.custom_field_value(293) || 0).to_f if tracker_id == 126 && @issue.parent
abd6 = (@issue.parent&.custom_field_value(293) || 0).to_f if @issue.parent
abd200 = (@issue.parent&.custom_field_value(294) || 0).to_f if @issue.parent
abd211 = (@issue.parent&.custom_field_value(292) || 0).to_f if @issue.parent
'@
      $body = $prefix + "`n" + $body
    }

    $sumEvaluator = [System.Text.RegularExpressions.MatchEvaluator]{
      param($matched)
      $scope = $matched.Groups['scope'].Value
      $fieldId = $matched.Groups['field'].Value
      "RedmineMyRules::Services::CustomValueSum.call(scope: $scope, field_id: $fieldId)"
    }
    $sumPattern = '(?<scope>Issue\.[^\r\n]*?)\.all\.sum\s*\{\s*\|\s*\w+\s*\|\s*\w+\.custom_field_value\((?<field>\d+)\)\.(?:to_f|to_i)\s*\}'
    $body = [regex]::Replace($body, $sumPattern, $sumEvaluator)
    $childrenSumPattern = '(?<scope>(?:self|@issue)\.children)\.all\.sum\s*\{\s*\|\s*\w+\s*\|\s*\w+\.custom_field_value\((?<field>\d+)\)\.(?:to_f|to_i)\s*\}'
    $body = [regex]::Replace($body, $childrenSumPattern, $sumEvaluator)

    $fileName = '{0}_{1}.rb' -f $workflowKey, $eventName
    $relativePath = "workflows/$fileName"
    [System.IO.File]::WriteAllText((Join-Path $workflowDirectory $fileName), ($body + "`n"), $utf8NoBom)
    $events[$eventName] = $relativePath
  }

  $records.Add([ordered]@{
    key = $workflowKey
    name = $name
    observable = $observable
    topic = Get-WorkflowTopic $name
    position = $position
    sequence = $sequence
    for_all = $forAll
    source_projects = $projectIds
    events = $events
  })
}

$manifestPath = Join-Path $configDirectory 'workflows.yml'
$manifest = ConvertTo-Json -InputObject @($records) -Depth 10
[System.IO.File]::WriteAllText($manifestPath, ($manifest + "`n"), $utf8NoBom)
Write-Output "Imported $($records.Count) workflows into $destinationPath"
