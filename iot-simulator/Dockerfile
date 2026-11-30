FROM maven:3.9-eclipse-temurin-8 AS build
WORKDIR /build
COPY . .
RUN mvn -B -ntp -pl iot-simulator -am -DskipTests package

FROM eclipse-temurin:8-jre
WORKDIR /app
COPY --from=build /build/iot-simulator/target/iot-simulator.jar /app/iot-simulator.jar
ENTRYPOINT ["java", "-jar", "/app/iot-simulator.jar"]
