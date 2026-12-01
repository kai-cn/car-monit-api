FROM maven:3.9-eclipse-temurin-8 AS build
WORKDIR /build

COPY pom.xml pom.xml
COPY pro-base-common/pom.xml pro-base-common/pom.xml
COPY pro-business-api/pom.xml pro-business-api/pom.xml
COPY iot-simulator/pom.xml iot-simulator/pom.xml

RUN mvn -q -B -pl iot-simulator -am dependency:go-offline

COPY iot-simulator/src iot-simulator/src

RUN mvn -q -B -pl iot-simulator -am package -DskipTests

FROM eclipse-temurin:8-jre
WORKDIR /app
COPY --from=build /build/iot-simulator/target/iot-simulator.jar /app/app.jar
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
