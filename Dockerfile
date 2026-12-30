# syntax=docker/dockerfile:1

### Dev Stage
FROM openmrs/openmrs-core:2.8.x-dev-amazoncorretto-21 AS dev
WORKDIR /openmrs_distro

# Keep repo.local: a mounted ~/.m2/settings.xml drops the image's pre-filled repository otherwise
ARG MVN_ARGS="-s /usr/share/maven/ref/settings-docker.xml -Dmaven.repo.local=/usr/share/maven/ref/repository -U -P distro"
ARG MVN_COMMAND="install"

# Copy build files
COPY pom.xml ./
COPY distro ./distro/

# Keep: a push to ACT Core's main changes this ref, so the mvn step refetches the new SNAPSHOT
ADD https://github.com/DIGI-UW/openmrs-module-actcore.git#main /tmp/actcore-main

# Until reporting releases them, REPORT-931's change that lets a report descriptor default a date to the server's
# today (AR-192), and the fix for queuing a report that maps a parameter to null, built from their pull requests
ADD https://github.com/mherman22/openmrs-module-reporting/archive/b8ad39d80c085cac75cb99ccd7ecfdc0eb0c4df0.tar.gz /tmp/reporting.tar.gz
ADD https://github.com/mherman22/openmrs-module-reporting/compare/fe606575...7fd7f112.diff /tmp/reporting-null-mapping.diff

ARG CACHE_BUST
# Build the distro, but only deploy from the amd64 build
RUN --mount=type=secret,id=m2settings,target=/usr/share/maven/ref/settings-docker.xml \
    if [ "$(arch)" != "x86_64" ]; then MVN_ARGS="$MVN_ARGS -Dmaven.deploy.skip=true"; fi && \
    mvn $MVN_ARGS $MVN_COMMAND

# Replace the published reporting snapshot with the build above, under the same file name
RUN --mount=type=secret,id=m2settings,target=/usr/share/maven/ref/settings-docker.xml \
    MODULES=/openmrs_distro/distro/target/sdk-distro/web/openmrs_modules && \
    mkdir /tmp/reporting && tar -xzf /tmp/reporting.tar.gz -C /tmp/reporting --strip-components=1 && \
    git -C /tmp/reporting apply --include='api/*' /tmp/reporting-null-mapping.diff && \
    mvn -s /usr/share/maven/ref/settings-docker.xml -Dmaven.repo.local=/usr/share/maven/ref/repository -B -DskipTests \
      -f /tmp/reporting/pom.xml package && \
    built=$(ls /tmp/reporting/omod/target/reporting-*.omod) && \
    test -f "$MODULES/$(basename "$built")" && cp "$built" "$MODULES/"

RUN cp /openmrs_distro/distro/target/sdk-distro/web/openmrs_core/openmrs.war /openmrs/distribution/openmrs_core/

RUN cp /openmrs_distro/distro/target/sdk-distro/web/openmrs-distro.properties /openmrs/distribution/
RUN cp -R /openmrs_distro/distro/target/sdk-distro/web/openmrs_modules /openmrs/distribution/openmrs_modules/
RUN cp -R /openmrs_distro/distro/target/sdk-distro/web/openmrs_owas /openmrs/distribution/openmrs_owas/
RUN cp -R /openmrs_distro/distro/target/sdk-distro/web/openmrs_config /openmrs/distribution/openmrs_config/

# Clean up after copying needed artifacts
RUN mvn $MVN_ARGS clean

### Run Stage
# Replace '2.7.x' with the exact version of openmrs-core built for production (if available)
FROM openmrs/openmrs-core:2.8.x-amazoncorretto-21

# Do not copy the war if using the correct openmrs-core image version
COPY --from=dev /openmrs/distribution/openmrs_core/openmrs.war /openmrs/distribution/openmrs_core/

COPY --from=dev /openmrs/distribution/openmrs-distro.properties /openmrs/distribution/
COPY --from=dev /openmrs/distribution/openmrs_modules /openmrs/distribution/openmrs_modules
COPY --from=dev /openmrs/distribution/openmrs_owas /openmrs/distribution/openmrs_owas
COPY --from=dev  /openmrs/distribution/openmrs_config /openmrs/distribution/openmrs_config

# The audit log module reads Envers' revisions, so Envers is on; hbm2ddl.auto=update creates the audit tables
# before the first audited write, as the module prescribes
ENV OMRS_EXTRA_HIBERNATE_INTEGRATION_ENVERS_ENABLED="true"
ENV OMRS_EXTRA_HIBERNATE_HBM2DDL_AUTO="update"
