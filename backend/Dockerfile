# Production image for the Synapse API. Multi-arch: builds on x86_64 and ARM64 (Oracle Ampere).
# glibc base images on purpose: the tree-sitter native libraries are built for linux-gnu, not musl/Alpine.
FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /build
COPY pom.xml .
RUN mvn -q -B dependency:go-offline
COPY src ./src
RUN mvn -q -B -DskipTests package && cp target/*.jar app.jar

FROM eclipse-temurin:21-jre
WORKDIR /app
RUN useradd --system --create-home synapse
COPY --from=build /build/app.jar app.jar
USER synapse
EXPOSE 8080
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=50", "-jar", "app.jar"]
