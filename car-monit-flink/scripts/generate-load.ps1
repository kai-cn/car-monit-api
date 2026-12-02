param([int]$Vehicles=10000,[int]$Loops=1,[string]$Kafka="localhost:9092",[string]$Topic="device-raw-data",[string]$PlatePrefix="赣Z",[string]$RunId="",[string]$BaseTime="")
$ErrorActionPreference="Stop"
$env:KAFKA_BOOTSTRAP_SERVERS=$Kafka;$env:KAFKA_RAW_TOPIC=$Topic;$env:SIM_VEHICLES="$Vehicles";$env:SIM_LOOPS="$Loops";$env:SIM_PLATE_PREFIX=$PlatePrefix
if($RunId){$env:SIM_RUN_ID=$RunId};if($BaseTime){$env:SIM_BASE_TIME=$BaseTime}
mvn -B -ntp -f car-monit-flink/pom.xml clean package -DskipTests
if($LASTEXITCODE -ne 0){throw "Flink module build failed"}
java -cp car-monit-flink/target/car-monit-flink-1.0.0.jar com.ruoyi.vehicle.flink.TrafficSimulatorProducer
if($LASTEXITCODE -ne 0){throw "Kafka simulator failed"}
Write-Host "Published synthetic route events. Each vehicle produces 20 messages; 10,000,000 vehicles means about 200,000,000 Kafka records."
