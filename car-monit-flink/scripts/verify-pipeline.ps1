param([int]$Vehicles=1000,[string]$Kafka="localhost:9092",[string]$Topic="device-raw-data",[int]$WaitSeconds=180,[string]$RunId="",[string]$BaseTime="")
$ErrorActionPreference="Stop"
foreach($name in @("GAUSSDB_HOST","GAUSSDB_DATABASE","GAUSSDB_USERNAME","GAUSSDB_PASSWORD")){if(-not (Get-Item "Env:$name" -ErrorAction SilentlyContinue)){throw "Missing environment variable $name"}}
$env:KAFKA_BOOTSTRAP_SERVERS=$Kafka;$env:KAFKA_RAW_TOPIC=$Topic;$env:SIM_VEHICLES="$Vehicles";$env:SIM_LOOPS="1"
if($RunId){$env:SIM_RUN_ID=$RunId}else{$env:SIM_RUN_ID=[guid]::NewGuid().ToString()};if($BaseTime){$env:SIM_BASE_TIME=$BaseTime}
$safeRunId=($env:SIM_RUN_ID -replace '[^A-Za-z0-9]','');$platePrefix="赣Z"+$safeRunId.Substring(0,[Math]::Min(8,$safeRunId.Length));$env:SIM_PLATE_PREFIX=$platePrefix
mvn -B -ntp -f car-monit-flink/pom.xml clean package -DskipTests
if($LASTEXITCODE -ne 0){throw "Build failed"}
java -cp car-monit-flink/target/car-monit-flink-1.0.0.jar com.ruoyi.vehicle.flink.TrafficSimulatorProducer
if($LASTEXITCODE -ne 0){throw "Producer failed"}
Write-Host "Waiting $WaitSeconds seconds for Flink consumption and GaussDB writes..."
Start-Sleep -Seconds $WaitSeconds
$env:PGPASSWORD=$env:GAUSSDB_PASSWORD
$psql=@("-h",$env:GAUSSDB_HOST,"-p",$(if($env:GAUSSDB_PORT){$env:GAUSSDB_PORT}else{"5432"}),"-U",$env:GAUSSDB_USERNAME,"-d",$env:GAUSSDB_DATABASE,"-At","-v","ON_ERROR_STOP=1")
$raw=[int](& psql @psql -c "SELECT count(*) FROM jl_data01.iot_traffic_raw_event WHERE source_system='IOTDA_SIMULATOR' AND plate_key LIKE '$platePrefix%';")
$types=[int](& psql @psql -c "SELECT count(DISTINCT source_type) FROM jl_data01.iot_traffic_raw_event WHERE source_system='IOTDA_SIMULATOR' AND plate_key LIKE '$platePrefix%';")
$mappedTypes=[int](& psql @psql -c "SELECT count(DISTINCT source_table) FROM jl_data01.iot_traffic_raw_event WHERE source_system='IOTDA_SIMULATOR' AND plate_key LIKE '$platePrefix%' AND source_table NOT IN ('UNKNOWN','UNMAPPED_SERVICE_AREA_SOURCE');")
$trails=[int](& psql @psql -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE envehicleid LIKE '$platePrefix%';")
$bad=[int](& psql @psql -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE envehicleid LIKE '$platePrefix%' AND (trailpoints IS NULL OR cardinality(trailpoints)=0);")
$versions=[int](& psql @psql -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting_version WHERE plate_key LIKE '$platePrefix%';")
$registry=[int](& psql @psql -c "SELECT count(*) FROM jl_data01.zdata_trail_version_uuid_registry WHERE trajectory_id IN (SELECT trajectory_id FROM jl_data01.zdata_trail_fitting_version WHERE plate_key LIKE '$platePrefix%');")
$badVersions=[int](& psql @psql -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting_version WHERE plate_key LIKE '$platePrefix%' AND (version_uuid IS NULL OR content_hash IS NULL OR point_count<>cardinality(trailpoints));")
$duplicates=[int](& psql @psql -c "SELECT count(*) FROM (SELECT trajectory_id,version_no,extime FROM jl_data01.zdata_trail_fitting_version WHERE plate_key LIKE '$platePrefix%' GROUP BY trajectory_id,version_no,extime HAVING count(*)>1) d;")
Write-Host "raw_events=$raw source_types=$types mapped_source_tables=$mappedTypes latest_trails=$trails invalid_latest=$bad immutable_versions=$versions uuid_registry=$registry invalid_versions=$badVersions duplicate_versions=$duplicates"
if($raw -lt ($Vehicles*20)){throw "Raw event count below expected minimum"}
if($types -lt 8){throw "Not all eight logical source families reached the raw landing table"}
if($mappedTypes -lt 7){throw "Not all seven confirmed physical source tables were represented in the raw landing table; ServiceAreaCapture remains a candidate mapping"}
if($trails -lt $Vehicles){throw "Latest fitted trail count below vehicle count"}
if($versions -lt $Vehicles -or $registry -lt $Vehicles){throw "Immutable version or UUID registry count below vehicle count"}
if($bad -gt 0 -or $badVersions -gt 0 -or $duplicates -gt 0){throw "Data consistency checks failed"}
Write-Host "E2E data consistency checks passed."
