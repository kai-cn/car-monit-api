param([int]$Vehicles=1000,[string]$Kafka="localhost:9092",[string]$Topic="device-raw-data",[int]$WaitSeconds=180)
$ErrorActionPreference="Stop"
foreach($name in @("GAUSSDB_HOST","GAUSSDB_DATABASE","GAUSSDB_USERNAME","GAUSSDB_PASSWORD")){if(-not (Get-Item "Env:$name" -ErrorAction SilentlyContinue)){throw "Missing environment variable $name"}}
$env:KAFKA_BOOTSTRAP_SERVERS=$Kafka;$env:KAFKA_RAW_TOPIC=$Topic;$env:SIM_VEHICLES="$Vehicles";$env:SIM_LOOPS="1";$env:SIM_PLATE_PREFIX="赣Z"
mvn -B -ntp -f car-monit-flink/pom.xml clean package -DskipTests
if($LASTEXITCODE -ne 0){throw "Build failed"}
java -cp car-monit-flink/target/car-monit-flink-1.0.0.jar com.ruoyi.vehicle.flink.TrafficSimulatorProducer
if($LASTEXITCODE -ne 0){throw "Producer failed"}
Write-Host "Waiting $WaitSeconds seconds for Flink consumption and GaussDB writes..."
Start-Sleep -Seconds $WaitSeconds
$env:PGPASSWORD=$env:GAUSSDB_PASSWORD
$psql=@("-h",$env:GAUSSDB_HOST,"-p",$(if($env:GAUSSDB_PORT){$env:GAUSSDB_PORT}else{"5432"}),"-U",$env:GAUSSDB_USERNAME,"-d",$env:GAUSSDB_DATABASE,"-At","-v","ON_ERROR_STOP=1")
$raw=[int]( & psql @psql -c "SELECT count(*) FROM jl_data01.iot_traffic_raw_event WHERE source_system='IOTDA_SIMULATOR' AND plate_key LIKE '赣Z%';" )
$types=[int]( & psql @psql -c "SELECT count(DISTINCT source_table) FROM jl_data01.iot_traffic_raw_event WHERE source_system='IOTDA_SIMULATOR' AND plate_key LIKE '赣Z%';" )
$trails=[int]( & psql @psql -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE envehicleid LIKE '赣Z%';" )
$bad=[int]( & psql @psql -c "SELECT count(*) FROM jl_data01.zdata_trail_fitting WHERE envehicleid LIKE '赣Z%' AND (trailpoints IS NULL OR cardinality(trailpoints)=0);" )
Write-Host "raw_events=$raw source_tables=$types fitted_trails=$trails invalid_trails=$bad"
if($raw -lt ($Vehicles*20)){throw "Raw event count below expected minimum"}
if($types -lt 8){throw "Not all eight logical source families reached the raw landing table"}
if($trails -lt $Vehicles){throw "Fitted trail count below vehicle count"}
if($bad -gt 0){throw "Found fitted trails with empty trailpoints"}
Write-Host "E2E data consistency checks passed."
