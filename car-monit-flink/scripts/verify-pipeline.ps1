[CmdletBinding()]
param(
    [int]$Vehicles = 1000,
    [string]$Kafka = "localhost:9092",
    [string]$Topic = "device-raw-data",
    [int]$WaitSeconds = 180,
    [string]$RunId = "",
    [string]$BaseTime = "",
    [switch]$VerifySourceTables
)
$ErrorActionPreference = "Stop"
foreach ($name in @("GAUSSDB_HOST", "GAUSSDB_DATABASE", "GAUSSDB_USERNAME", "GAUSSDB_PASSWORD")) {
    if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))) {
        throw "Missing environment variable $name"
    }
}
if ($Vehicles -lt 1) { throw "Vehicles must be >= 1" }
if ($WaitSeconds -lt 0) { throw "WaitSeconds must be >= 0" }

$env:KAFKA_BOOTSTRAP_SERVERS = $Kafka
$env:KAFKA_RAW_TOPIC = $Topic
$env:SIM_VEHICLES = "$Vehicles"
$env:SIM_LOOPS = "1"
if ($RunId) { $env:SIM_RUN_ID = $RunId } else { $env:SIM_RUN_ID = [guid]::NewGuid().ToString() }
if ($BaseTime) { $env:SIM_BASE_TIME = $BaseTime }
$safeRunId = ($env:SIM_RUN_ID -replace '[^A-Za-z0-9]', '')
$platePrefix = "赣Z" + $safeRunId.Substring(0, [Math]::Min(8, $safeRunId.Length))
$env:SIM_PLATE_PREFIX = $platePrefix

mvn -B -ntp -f car-monit-flink/pom.xml clean package -DskipTests
if ($LASTEXITCODE -ne 0) { throw "Build failed" }
java -cp car-monit-flink/target/car-monit-flink-1.0.0.jar com.ruoyi.vehicle.flink.TrafficSimulatorProducer
if ($LASTEXITCODE -ne 0) { throw "Producer failed" }

Write-Host "Waiting $WaitSeconds seconds for Flink consumption and GaussDB writes..."
Start-Sleep -Seconds $WaitSeconds
$env:PGPASSWORD = $env:GAUSSDB_PASSWORD
$port = if ($env:GAUSSDB_PORT) { $env:GAUSSDB_PORT } else { "5432" }
$psqlArgs = @("--no-psqlrc", "-X", "-h", $env:GAUSSDB_HOST, "-p", $port, "-U", $env:GAUSSDB_USERNAME, "-d", $env:GAUSSDB_DATABASE, "-At", "-v", "ON_ERROR_STOP=1")
if ($env:GAUSSDB_SSLMODE) { $env:PGSSLMODE = $env:GAUSSDB_SSLMODE }

function Get-DbCount([string]$Sql) {
    $output = & psql @psqlArgs -c $Sql
    if ($LASTEXITCODE -ne 0) { throw "psql query failed (exit $LASTEXITCODE): $Sql" }
    $value = (($output | Out-String).Trim())
    $parsed = 0L
    if (-not [long]::TryParse($value, [Globalization.NumberStyles]::Integer, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
        throw "Expected one integer from psql, got: '$value'"
    }
    return $parsed
}

$like = "$platePrefix%"
$raw = Get-DbCount "SELECT count(*) FROM jl_data01.iot_traffic_raw_event WHERE source_system='IOTDA_SIMULATOR' AND plate_key LIKE '$like';"
$types = Get-DbCount "SELECT count(DISTINCT source_type) FROM jl_data01.iot_traffic_raw_event WHERE source_system='IOTDA_SIMULATOR' AND plate_key LIKE '$like';"
$mappedRawTypes = Get-DbCount "SELECT count(DISTINCT source_table) FROM jl_data01.iot_traffic_raw_event WHERE source_system='IOTDA_SIMULATOR' AND plate_key LIKE '$like' AND source_table NOT IN ('UNKNOWN','UNMAPPED_SERVICE_AREA_SOURCE');"
$trails = Get-DbCount "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE envehicleid LIKE '$like';"
$bad = Get-DbCount "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE envehicleid LIKE '$like' AND (trailpoints IS NULL OR cardinality(trailpoints)<3 OR trailtype IS NULL OR trailtype<>1 OR (entime IS NOT NULL AND extime<entime));"
$versions = Get-DbCount "SELECT count(*) FROM jl_data01.zdata_trail_fitting_version WHERE plate_key LIKE '$like';"
$registry = Get-DbCount "SELECT count(*) FROM jl_data01.zdata_trail_version_uuid_registry r JOIN jl_data01.zdata_trail_fitting_version v ON v.trajectory_id=r.trajectory_id AND v.version_no=r.version_no AND v.version_uuid=r.version_uuid WHERE v.plate_key LIKE '$like';"
$badVersions = Get-DbCount "SELECT count(*) FROM jl_data01.zdata_trail_fitting_version WHERE plate_key LIKE '$like' AND (version_uuid IS NULL OR content_hash IS NULL OR point_count<>cardinality(trailpoints));"
$duplicates = Get-DbCount "SELECT count(*) FROM (SELECT trajectory_id,version_no FROM jl_data01.zdata_trail_fitting_version WHERE plate_key LIKE '$like' GROUP BY trajectory_id,version_no HAVING count(*)>1) d;"
$quarantine = Get-DbCount "SELECT count(*) FROM jl_data01.iot_traffic_raw_message_quarantine WHERE raw_payload LIKE '%sim-$($env:SIM_RUN_ID)-%';"

Write-Host "raw_events=$raw logical_types=$types raw_source_labels=$mappedRawTypes latest_trails=$trails invalid_latest=$bad immutable_versions=$versions uuid_registry_join_rows=$registry invalid_versions=$badVersions duplicate_versions=$duplicates quarantined=$quarantine"
if ($raw -lt ($Vehicles * 20)) { throw "Raw event count below expected minimum ($($Vehicles * 20))" }
if ($types -lt 8) { throw "Not all eight logical event families reached raw landing" }
if ($mappedRawTypes -lt 7) { throw "Not all seven confirmed source labels reached raw landing; this is not a physical-table check" }
if ($trails -lt $Vehicles) { throw "Latest fitted trail count below vehicle count" }
if ($versions -lt $Vehicles -or $registry -lt $Vehicles) { throw "Immutable version or UUID registry count below vehicle count" }
if ($bad -gt 0 -or $badVersions -gt 0 -or $duplicates -gt 0 -or $quarantine -gt 0) { throw "Data consistency/quarantine checks failed" }

if ($VerifySourceTables) {
    $sourceCounts = [ordered]@{
        gantry = Get-DbCount "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_addcode WHERE platenumber LIKE '$like';"
        border = Get-DbCount "SELECT count(*) FROM jl_data01.ods_szdn_province_border_vehicle_weight_newstructure WHERE `"plateNo`" LIKE '$like';"
        prov = Get-DbCount "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_provcapture_addcode WHERE platenumber LIKE '$like';"
        station = Get-DbCount "SELECT count(*) FROM jl_data01.ods_rt_szdn_snapshot_flow_stationcapture_addcode WHERE platenumber LIKE '$like';"
        fee = Get-DbCount "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_records_01 WHERE vehicleplate LIKE '$like';"
        enter = Get-DbCount "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_enter_01 WHERE identifyvehicleid LIKE '$like';"
        exit = Get-DbCount "SELECT count(*) FROM jl_data01.ods_lwzxsfsj_fee_station_exit_01 WHERE exvehicleid LIKE '$like';"
        ledger = Get-DbCount "SELECT count(*) FROM jl_data01.iot_simulator_source_write_ledger WHERE source_system='IOTDA_SIMULATOR' AND event_id LIKE 'SIM:sim-$($env:SIM_RUN_ID)-%';"
    }
    $sourceCounts.GetEnumerator() | ForEach-Object { Write-Host ("source_{0}={1}" -f $_.Key, $_.Value) }
    if ($sourceCounts.gantry -lt ($Vehicles * 6) -or $sourceCounts.border -lt $Vehicles -or $sourceCounts.prov -lt $Vehicles -or $sourceCounts.station -lt $Vehicles -or $sourceCounts.fee -lt ($Vehicles * 8) -or $sourceCounts.enter -lt $Vehicles -or $sourceCounts.exit -lt $Vehicles -or $sourceCounts.ledger -lt ($Vehicles * 19)) {
        throw "Physical source-table reconciliation failed; inspect per-table counts and staging sink configuration"
    }
} else {
    Write-Warning "Physical source tables were NOT queried. Raw source labels are not proof of physical source-table persistence. Use -VerifySourceTables after enabling the staging-only sink and applying DDL 004."
}
Write-Host "E2E data consistency checks passed."
