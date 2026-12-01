param(
  [int]$Vehicles = 10000,
  [int]$Loops = 1,
  [string]$Kafka = "localhost:9092",
  [string]$Topic = "device-raw-data"
)
$ErrorActionPreference = "Stop"
$env:KAFKA_BOOTSTRAP_SERVERS = $Kafka
$env:KAFKA_RAW_TOPIC = $Topic
$env:SIM_VEHICLES = "$Vehicles"
$env:SIM_LOOPS = "$Loops"
mvn -B -ntp -f car-monit-flink/pom.xml clean package -DskipTests
if ($LASTEXITCODE -ne 0) { throw "Flink module build failed" }
java -cp car-monit-flink/target/car-monit-flink-1.0.0.jar com.ruoyi.vehicle.flink.TrafficSimulatorProducer
if ($LASTEXITCODE -ne 0) { throw "Kafka simulator failed" }
Write-Host "Published synthetic events for $Vehicles vehicles x $Loops loops."
