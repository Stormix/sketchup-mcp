#Requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Discovery')]
param(
    [Parameter(Mandatory, ParameterSetName='Build')]
    [ValidatePattern('^[0-9a-f]{32}$')][string]$SyntheticSession,
    [Parameter(Mandatory, ParameterSetName='Compare')]
    [ValidatePattern('^[0-9a-f]{32}$')][string]$InspectSession,
    [Parameter(Mandatory, ParameterSetName='Compare')][string]$Baseline,
    [switch]$Offline,
    [string]$Executable,
    [string]$OutputRoot = (Join-Path $env:LOCALAPPDATA 'SketchupMCP\verification'),
    [ValidateRange(1,300)][int]$TimeoutSeconds = 75
)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$parser = $null
if (!$Executable) { $Executable = Join-Path $PSScriptRoot 'sketchup-mcp.exe' }
$Executable = (Get-Item -LiteralPath $Executable -ErrorAction Stop).FullName
$target = if ($SyntheticSession) { $SyntheticSession } else { $InspectSession }
$run = [Guid]::NewGuid().ToString('N')
$folder = (New-Item -ItemType Directory -Path (Join-Path $OutputRoot $run)).FullName
$clients = [Collections.Generic.List[Diagnostics.Process]]::new()
$log = [ordered]@{
    start_utc = [datetime]::UtcNow.ToString('o')
    executable_sha256 = (Get-FileHash -LiteralPath $Executable).Hash
    mode = $PSCmdlet.ParameterSetName
    session = $target
    completed = $false
    checks = [Collections.Generic.List[string]]::new()
    calls = [Collections.Generic.List[object]]::new()
}
# Reports can contain an empty string key for untagged or unpainted geometry.
if ($PSVersionTable.PSVersion.Major -lt 6) {
    Add-Type -AssemblyName System.Web.Extensions
    $parser = [Web.Script.Serialization.JavaScriptSerializer]::new()
    $parser.MaxJsonLength = 16777216
}
function Read-ObjectJson([string]$Text) {
    if ($parser) { return $parser.DeserializeObject($Text) }
    ConvertFrom-Json -AsHashtable -InputObject $Text
}
function Save-Evidence($Name, $Value) {
    [IO.File]::WriteAllText((Join-Path $folder $Name), (ConvertTo-Json -InputObject $Value -Depth 60), $utf8)
}
function Confirm-Check([bool]$Condition, [string]$Description) {
    if (!$Condition) { throw "Check failed - $Description" }
    $log.checks.Add($Description)
    Write-Host "Pass  $Description"
}
function New-Receipt { [Guid]::NewGuid().ToString('N') }
function Start-Client {
    $info = [Diagnostics.ProcessStartInfo]::new($Executable)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    $process = [Diagnostics.Process]::Start($info)
    $clients.Add($process)
    $client = @{ process=$process; errors=$process.StandardError.ReadToEndAsync(); serial=0 }
    $init = Invoke-Rpc $client 'initialize' @{
        protocolVersion='2025-11-25'; capabilities=@{}; clientInfo=@{name='sketchup-verify';version='1.0.0'}
    }
    if ($init.protocolVersion -ne '2025-11-25') { throw 'Unexpected initialize version' }
    Invoke-Rpc $client 'notifications/initialized' @{} -Notify
    $client
}
function Close-Client($Client, [int]$Seconds=3) {
    $process = $Client.process
    $process.StandardInput.Close()
    if (!$process.WaitForExit(1000 * $Seconds)) { throw "Server exceeded $Seconds second EOF shutdown deadline" }
    if ($process.ExitCode -ne 0) { throw "Server exited with code $($process.ExitCode)" }
}
function Invoke-Rpc($Client, $Method, $Parameters, [switch]$Notify, [switch]$DiscardResponse) {
    $request = @{jsonrpc='2.0';method=$Method;params=$Parameters}
    if (!$Notify) { $Client.serial++; $request.id = $Client.serial }
    $wire = $utf8.GetBytes((ConvertTo-Json -Depth 60 -Compress -InputObject $request) + "`n")
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $stream = $Client.process.StandardInput.BaseStream
    if (!$stream.WriteAsync($wire, 0, $wire.Length).Wait(1000 * $TimeoutSeconds)) { throw "Write timed out for $Method" }
    $stream.Flush()
    if ($Notify) { return }
    if ($DiscardResponse) {
        $discard = $Client.process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
        Close-Client $Client $TimeoutSeconds
        if (!$discard.Wait(1000)) { throw 'Response drain exceeded one second after server shutdown' }
        return
    }
    while ($true) {
        $remaining = 1000 * $TimeoutSeconds - $clock.ElapsedMilliseconds
        $read = $Client.process.StandardOutput.ReadLineAsync()
        if ($remaining -le 0 -or !$read.Wait([int]$remaining)) { throw "No response within $TimeoutSeconds seconds for $Method" }
        if ($null -eq $read.Result) {
            $reason = if ($Client.errors.Wait(1000)) { $Client.errors.Result } else { 'stderr still open' }
            throw "Server closed stdout during $Method. $reason"
        }
        $reply = Read-ObjectJson $read.Result
        if ($reply.jsonrpc -ne '2.0') { throw "Invalid JSON-RPC response for $Method" }
        if ($reply.method -eq 'notifications/progress') { continue }
        if ($reply.id -ne $request.id) { throw "Mismatched response ID for $Method" }
        if ($reply.error) { throw "RPC $Method $($reply.error.code) $($reply.error.message)" }
        return $reply.result
    }
}
function Invoke-Tool($Name, $Data, $Client=$primary, [string]$ExpectError) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $reply = Invoke-Rpc $Client 'tools/call' @{name=$Name;arguments=$Data}
    $body = $reply.structuredContent
    $log.calls.Add([ordered]@{tool=$Name; request_id=$Data.id; elapsed_ms=$timer.Elapsed.TotalMilliseconds;
        diagnostics=$body.diagnostics; revision=$body.revision; error=$body.error; blood_ms=$body.blood_ms
        bridge_roundtrip_ms=$body.bridge_roundtrip_ms; response_bytes=$body.response_bytes; pages=$body.pages})
    if ($null -eq $body) { throw "Missing structured result for $Name. $($reply.content[0].text)" }
    if ($Data.session -and $body.session -and $body.session -cne $Data.session) { throw 'Wrong model returned' }
    if ($ExpectError) {
        if (!$reply.isError -or $body.error -notmatch $ExpectError) { throw "Expected $ExpectError from $Name, received '$($body.error)'" }
    } elseif ($reply.isError -or $body.error) { throw "$Name failed. $($body.error)" }
    $body
}
function Invoke-Query($Operations, $Client=$primary) {
    $reply = Invoke-Tool sketchup_query @{session=$target;ops=@($Operations);diagnostics=$true} $Client
    if ($reply.revision -ne $script:revision) { throw 'Revision changed outside the test. Stop editing and repeat on a new disposable model.' }
    $reply
}
function Get-Rows([hashtable]$Filter=@{}) {
    $op = @{op='query';limit=100;revision=$script:revision} + $Filter
    for ($i=0; $i -lt 100; $i++) {
        $page = (Invoke-Query $op).results[0]
        foreach ($item in $page.items) { $item }
        if ($null -eq $page.next_cursor) { return }
        $op.cursor = $page.next_cursor
    }
    throw 'Query exceeded the 100-page verification limit'
}
function New-Batch($Operations) {
    if (!$SyntheticSession) { throw 'Live writes require -SyntheticSession' }
    @{session=$SyntheticSession;mode='apply';scope='one';revision=$script:revision;id=New-Receipt;ops=@($Operations);diagnostics=$true}
}
function Submit-Batch($Batch, $Client=$primary, [switch]$DiscardResponse) {
    $probe = $Batch.Clone()
    $probe.mode = 'preview'
    $probe.Remove('id')
    $preview = Invoke-Tool sketchup_edit $probe $Client
    if ($preview.revision -ne $Batch.revision) { throw 'Revision changed during preview' }
    if ($DiscardResponse) {
        $log.discarded_response_id = $Batch.id
        Invoke-Rpc $Client 'tools/call' @{name='sketchup_edit';arguments=$Batch} -DiscardResponse
        return
    }
    $response = Invoke-Tool sketchup_edit $Batch $Client
    if ($response.session -cne $SyntheticSession -or $null -eq $response.revision) { throw 'Incomplete edit receipt' }
    $script:revision = $response.revision
    $response
}
function Invoke-Analysis($Operation, $Filter=@{}) {
    $response = Invoke-Tool sketchup_analyze @{session=$target;operation=$Operation;query=(@{op='query'} + $Filter);diagnostics=$true}
    if ($response.revision -ne $script:revision) { throw 'Analysis observed a different revision' }
    $response
}
function Test-Wall($Width, $Area, $Volume) {
    $wall = @(Get-Rows @{kind='wall';fields=@('path','parameters','solid','opening_count','dimensions_mm','net_front_area_m2','volume_m3')})
    if ($wall.Count -ne 1) { throw "Expected one wall, found $($wall.Count)" }
    $row = $wall[0]
    $hole = $row.parameters.openings[0]
    Confirm-Check ($row.solid -and $row.opening_count -eq 1 -and $hole.width -eq $Width -and $hole.x -eq (3600 - $Width)/2 -and
        [math]::Abs($row.net_front_area_m2 - $Area) -lt 0.0001 -and [math]::Abs($row.volume_m3 - $Volume) -lt 0.000001) `
        "Centered $Width mm opening, $Area m2 front and $Volume m3 solid"
    $row
}
function Get-Handoff {
    $rows = @(Get-Rows @{fields=@('path','type','name','tag','material','bounds_mm','direct_faces','volume_m3','procedural')})
    if (!$rows.Count) { throw 'Portable model is empty' }
    if ($rows.procedural -contains $true) { throw 'Unexpected native controls in portable model' }
    $signatures = @{}
    foreach ($row in $rows) {
        $parentPath = $row.path -replace '(^|\.)\d+$',''
        if ($parentPath -and !$signatures.ContainsKey($parentPath)) { throw 'Missing model ancestor' }
        $bounds = foreach ($v in $row.bounds_mm) { [math]::Round([double]$v, 3) }
        $signatures[$row.path] = (ConvertTo-Json -Compress -InputObject @($signatures[$parentPath],$row.type,$row.name,
            $row.tag,$row.material,$bounds,$row.direct_faces,[math]::Round([double]$row.volume_m3, 6)))
    }
    @{objects=@($signatures.Values | Sort-Object);scenes=@((Invoke-Query @{op='catalog';kind='scenes'}).results[0].items.name | Sort-Object)}
}
function Test-Construction {
    $before = Invoke-Query @(@{op='query';geometry=$true;fields=@('path');limit=1},@{op='catalog';kind='camera'})
    Confirm-Check ($before.results[0].items.Count -eq 0 -and $null -eq $before.results[0].next_cursor) 'Disposable target contains no drawing elements'
    $second = Start-Client
    $original = New-Batch $wallPlan.ops
    $stale = New-Batch $wallPlan.ops
    $first = Submit-Batch $original
    Confirm-Check ($first.revision -gt $original.revision) 'First batch advanced the model revision'
    $log.original = Test-Wall 900 7.83 1.1745
    $path = $log.original.path
    $null = Invoke-Tool sketchup_edit $stale $second 'stale revision'
    $cancelled = New-Batch @{op='box';size=@(50,50,50)}
    $null = Invoke-Tool sketchup_session @{action='cancel';session=$target;id=$cancelled.id} $primary 'matching arrival'
    $null = Invoke-Tool sketchup_edit $cancelled $primary 'request cancelled'
    Confirm-Check (@(Get-Rows).Count -eq 1) 'Early cancellation prevented a matching edit'
    $null = Invoke-Query @{op='select';paths=@($path)}
    $mine = Invoke-Query @{op='query';selection='agent'}
    $theirs = Invoke-Query @(@{op='query';selection='agent'},@{op='query';selection='human'}) $second
    Confirm-Check ($mine.results[0].items[0].path -eq $path -and !$theirs.results[0].items.Count -and !$theirs.results[1].items.Count) 'A second client cannot see the first selection or use its stale revision'
    $widen = New-Batch @{op='opening';wall=$log.original.parameters;path=$path;opening_id='D1';width=1000;height=2100}
    $null = Submit-Batch $widen
    $log.widened = Test-Wall 1000 7.62 1.143
    $check = Invoke-Analysis @{op='check';intent=@(@{path=$path;dimensions_mm=@(3600,150,2700);net_front_area_m2=7.62;volume_m3=1.143;opening_count=1;solid=$true})}
    Confirm-Check ($check.inspected -eq 1 -and $check.findings.Count -eq 0 -and !$check.truncated) 'Independent measured-intent check'
    $undo = Invoke-Tool sketchup_session @{action='undo';session=$target;revision=$script:revision;id=New-Receipt;diagnostics=$true}
    $script:revision = $undo.revision
    $log.restored = Test-Wall 900 7.83 1.1745
    # The second operation fails inside the host, after creating the temporary solid.
    $invalid = New-Batch @(@{op='box';name='rollback-probe';size=@(300,300,300)},@{op='erase';path='$missing'})
    $failed = Invoke-Tool sketchup_edit $invalid $primary 'unknown batch id'
    $script:revision = $failed.revision
    $rows = @(Get-Rows)
    Confirm-Check ($rows.Count -eq 1 -and $rows[0].path -eq $path) 'Failed batch left no geometry behind'
    $null = Submit-Batch (New-Batch @{op='erase';path=$path})

    $drawing = Invoke-Tool sketchup_plan @{operation=@{op='dimensioned_plan';ops=@(
        @{op='storey';id='ground';height=2700;elements=@(
            @{op='room';id='hall';width=6000;depth=4500;thickness=150;material='Brick';tag='Structure';openings=@(@{id='front';width=900;height=2100;kind='door'})},
            @{op='furniture';style='chair';room='hall';width=460;depth=460;height=850;origin=@(800,800,0);material='Oak'},
            @{op='furniture';style='table';room='hall';width=1200;depth=750;height=740;origin=@(1500,800,0);material='Oak'},
            @{op='column';radius=150;origin=@(4650,3520,0)}
        )},
        @{op='storey';id='upper';origin=@(0,0,2850);height=2700;elements=@(
            @{op='room';id='study';width=6000;depth=4500;thickness=150;material='Brick';tag='Structure';openings=@(@{id='entry';x=4550;width=900;height=2100;kind='door'})},
            @{op='roof';origin=@(0,0,2700);width=6000;depth=4500;height=1100;thickness=120}
        )},
        @{op='stairs';origin=@(5450,-3800,0);angle=90;width=900;length=3800;height=2850;steps=16},
        @{op='arc';center=@(3000,0,2300);radius=500;sweep_deg=180;normal=@(0,-1,0)},
        @{op='box';id='seat';name='Seat A';size=@(500,500,450);origin=@(3500,2000,0);material='Oak'}
    )}}
    Save-Evidence 'plan.json' $drawing
    Confirm-Check ($drawing.uncertainties.Count -eq 0 -and $drawing.ops.Count -eq 5) 'Dimensioned two-storey plan has no unresolved assumptions'
    $ops = @(@{op='material';name='Brick';color=@(189,113,80)},@{op='material';name='Oak';color=@(195,153,100)},@{op='tag';name='Structure'}) + $drawing.ops
    $null = Submit-Batch (New-Batch $ops)
    $a = @(Get-Rows @{name='Seat A'})[0]
    $batch = New-Batch @{op='instance';path=$a.path;name='Seat B';matrix=@(1,0,0,0,0,1,0,0,0,0,1,0,300,0,0,1)}
    Submit-Batch $batch $second -DiscardResponse
    $reconnected = Start-Client
    $receipt = Invoke-Tool sketchup_session @{session=$target;action='receipt';id=$batch.id} $reconnected
    if (!$receipt.replayed -or $receipt.revision -le $script:revision) { throw 'Missing receipt after response loss' }
    $script:revision = $receipt.revision
    $replay = Invoke-Tool sketchup_edit $batch $reconnected
    $seats = @(Get-Rows @{name='Seat ';fields=@('path','name','definition','bounds_mm')})
    Confirm-Check ($replay.replayed -and $replay.revision -eq $script:revision -and $seats.Count -eq 2 -and $seats[0].definition -eq $seats[1].definition) 'A new client recovered the discarded result and a retry created no extra instance'
    $filter = @{paths=@($seats.path)}
    $collisions = Invoke-Analysis @{op='check'} $filter
    $log.collision = @($collisions.findings | Where-Object code -EQ 'collision')[0]
    $delta = $log.collision.translate_mm
    Confirm-Check ($log.collision.path -and [math]::Abs($delta[0] - 200) -lt 0.1) 'Measured 200 mm overlap between repeated seats'
    $null = Submit-Batch (New-Batch @{op='transform';path=$log.collision.path;matrix=@(1,0,0,0,0,1,0,0,0,0,1,0,$delta[0],$delta[1],$delta[2],1)})
    $corrected = Invoke-Analysis @{op='check'} $filter
    $unchanged = @(Get-Rows @{path=$a.path})[0]
    Confirm-Check ($corrected.inspected -eq 2 -and !$corrected.findings.Count -and [math]::Abs($unchanged.bounds_mm[0] - $a.bounds_mm[0]) -lt 0.01) 'Moving one copy cleared the overlap and preserved the original'
    $null = Submit-Batch (New-Batch @(@{op='scene';name='Verification ISO';preset='iso'},@{op='scene';name='Verification Top';preset='top'}))
    $rows = @(Get-Rows @{fields=@('kind','direct_faces','volume_m3','storey','bounds_mm')})
    foreach ($kind in 'door','furniture','column','stairs','roof') {
        if ($rows.kind -notcontains $kind) { throw "Missing $kind in design" }
    }
    $stairs = @($rows | Where-Object kind -EQ 'stairs')[0].bounds_mm
    $entry = @($rows | Where-Object { $_.storey -eq 'upper' -and $_.kind -eq 'door' })[0].bounds_mm
    Confirm-Check ($stairs.Count -eq 6 -and $entry.Count -eq 6 -and [math]::Abs($stairs[4]) -lt 0.1 -and
        [math]::Abs($stairs[0]-$entry[0]) -lt 0.1 -and [math]::Abs($stairs[3]-$entry[3]) -lt 0.1 -and
        [math]::Abs($stairs[5]-$entry[2]) -lt 0.1 -and $stairs[0] -gt 3450) 'Stair run reaches the upper doorway and clears the lower entrance'
    $report = Invoke-Analysis @{op='report';csv=$true}
    $measured = 0.0
    foreach ($row in $rows) {
        if ($row.direct_faces -gt 0) { $measured += [double]$row.volume_m3 }
    }
    Confirm-Check ($rows.storey -contains 'upper' -and $rows.storey -contains 'ground' -and $report.by_room.hall -and $report.by_material.Oak -and $report.by_tag.Structure -and
        $report.csv -match 'volume_m3' -and $measured -gt 0 -and [math]::Abs($measured - $report.total.volume_m3) -lt 0.00001) 'Report agrees with measured parts in the furnished design'
    [IO.File]::WriteAllText((Join-Path $folder 'quantities.csv'), $report.csv, $utf8)
    Save-Evidence 'report.json' $report
    $views = foreach ($preset in 'iso','top','front') { @{file=(Join-Path $folder "$preset.png");preset=$preset} }
    $null = Submit-Batch (New-Batch @{op='capture';views=$views;width=960;height=720})
    foreach ($view in $views) {
        $bytes = [IO.File]::ReadAllBytes($view.file)
        if ([BitConverter]::ToString($bytes,0,8) -ne '89-50-4E-47-0D-0A-1A-0A') { throw "Invalid image $($view.file)" }
    }
    $after = (Invoke-Query @{op='catalog';kind='camera'}).results[0]
    foreach ($property in 'eye','target','up') {
        for ($i=0; $i -lt 3; $i++) {
            if ([math]::Abs($before.results[1][$property][$i] - $after[$property][$i]) -gt 0.001) { throw 'Camera changed during capture' }
        }
    }
    Confirm-Check ($views.Count -eq 3) 'Three PNG views captured with the original camera restored'
    $reference = Get-Handoff
    Confirm-Check ($reference.scenes -contains 'Verification ISO' -and $reference.scenes -contains 'Verification Top') 'Both named scenes exist'
    Save-Evidence 'handoff.json' $reference
    $copy = Join-Path $folder 'portable.skp'
    $saved = Submit-Batch (New-Batch @{op='portable_copy';file=$copy})
    Confirm-Check ($saved.results[0].source_unchanged -and (Get-Item -LiteralPath $copy).Length -gt 0) 'Portable SKP saved to a new file'
    $formats = $log.host_build.capabilities.exporters
    $format = @('dae','obj','stl','pdf' | Where-Object { $formats -contains $_ })[0]
    if (!$format) { throw 'No supported verification exporter detected' }
    $output = Join-Path $folder "design.$format"
    $null = Submit-Batch (New-Batch @{op='export';file=$output;preset='iso'})
    Confirm-Check ((Get-Item -LiteralPath $output).Length -gt 0) "Nonempty $format export"
}
function Test-Offline {
    $path = Join-Path $folder 'offline.skp'
    $create = @{operation=@{op='generate';path=$path;operations=$wallPlan.ops}}
    $written = Invoke-Tool sketchup_file $create
    $read = Invoke-Tool sketchup_file @{operation=@{op='inspect';path=$path}}
    $log.offline_model = $read
    Confirm-Check ($written.reopened -and $read.root_and_definitions.faces -gt 0 -and $read.bounds_mm.Count -eq 6 -and
        [math]::Abs($read.bounds_mm[3] - $read.bounds_mm[0] - 3600) -lt 0.1) 'Offline SDK generated, reopened and inspected the 3600 mm wall'
    $digest = (Get-FileHash -LiteralPath $path).Hash
    $null = Invoke-Tool sketchup_file $create $primary 'exist|overwrite|new path|unused'
    Confirm-Check ((Get-FileHash -LiteralPath $path).Hash -eq $digest) 'Offline worker refused to replace its output'
}
try {
    $primary = Start-Client
    $catalog = Invoke-Rpc $primary 'tools/list' @{}
    foreach ($name in 'session','query','edit','analyze','search','file','plan') {
        if ($catalog.tools.name -notcontains "sketchup_$name") { throw "Missing sketchup_$name" }
    }
    $guide = Invoke-Rpc $primary 'resources/read' @{uri='sketchup://guide'}
    Confirm-Check ($guide.contents[0].text.Length -gt 0) 'MCP 2025 handshake, seven tools and guide resource'
    $modern = Invoke-Rpc $primary 'server/discover' @{_meta=@{
        'io.modelcontextprotocol/protocolVersion'='2026-07-28';'io.modelcontextprotocol/clientCapabilities'=@{}
    }}
    Confirm-Check ($modern.resultType -eq 'complete') 'MCP 2026 discovery'
    $search = Invoke-Tool sketchup_search @{query='wall'}
    Confirm-Check ($search.operations[0].schema.required -contains 'height') 'Search returned the wall input schema'
    $wallPlan = Invoke-Tool sketchup_plan @{operation=@{op='dimensioned_plan';paths=@(@{
        id='proof';kind='wall';points=@(@(0,0),@(3600,0));height=2700;thickness=150;openings=@(@{id='D1';width=900;height=2100})
    })}}
    Confirm-Check ($wallPlan.ops[0].op -eq 'wall' -and $wallPlan.wall_lengths_mm[0] -eq 3600) 'Dimensioned plan preview'
    $available = Invoke-Tool sketchup_session @{action='list'}
    Write-Host "SketchUp sessions found  $($available.sessions.Count)"
    foreach ($entry in $available.sessions) {
        Write-Host "$($entry.session)  PID $($entry.pid)  SketchUp $($entry.build)  Ruby $($entry.ruby)"
    }
    $log.sessions = $available.sessions
    $status = @{operation=@{op='sdk_status'}}
    if (!$env:SKETCHUP_SDK_DLL -and !$Offline) {
        $log.sdk = Invoke-Tool sketchup_file $status $primary 'SKETCHUP_SDK_DLL'
        Write-Host "SDK unavailable  $($log.sdk.error)"
    } else {
        $log.sdk = Invoke-Tool sketchup_file $status
        Confirm-Check ($log.sdk.ok -and $log.sdk.sdk_api) "SDK API $($log.sdk.sdk_api)"
    }
    if ($Offline) { Test-Offline }
    if ($target) {
        if ($available.sessions.session -cnotcontains $target) { throw 'Requested session is unavailable. Run discovery again.' }
        $live = Invoke-Tool sketchup_session @{action='status';session=$target;diagnostics=$true}
        $script:revision = $live.revision
        $log.host_build = $live.results[0]
        Confirm-Check ($live.session -ceq $target -and $null -ne $live.revision -and $log.host_build.build -match '^(20)?2[67]\.') 'Connected to the selected 2026 or 2027 model'
        if ($SyntheticSession) { Test-Construction }
        if ($InspectSession) {
            $reference = Read-ObjectJson ([IO.File]::ReadAllText((Get-Item -LiteralPath $Baseline).FullName, $utf8))
            $actual = Get-Handoff
            Save-Evidence 'handoff.json' $actual
            foreach ($key in 'objects','scenes') {
                $diff = @(Compare-Object -CaseSensitive -ReferenceObject $reference[$key] -DifferenceObject $actual[$key])
                if ($diff.Count) { Save-Evidence "changed-$key.json" $diff }
                Confirm-Check ($diff.Count -eq 0) "Reopened $key match the supplied baseline"
            }
        }
    } else { Write-Host 'No live model was queried or edited.' }
    Close-Client $primary
    $log.completed = $true
} catch {
    $log.failure = $_.Exception.Message
    throw
} finally {
    foreach ($process in $clients) {
        try {
            if (!$process.HasExited) {
                $process.StandardInput.Close()
                if (!$process.WaitForExit(3000)) { $process.Kill() }
            }
        } finally { $process.Dispose() }
    }
    $log.end_utc = [datetime]::UtcNow.ToString('o')
    Save-Evidence 'evidence.json' $log
    Write-Host "Evidence  $folder"
}
