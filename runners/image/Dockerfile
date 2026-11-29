# The image a test job runs in: a base system, git, the Docker client (for stages that start
# containers on the job's private daemon), the project's toolchain, and the stage runner.
# No source code and no credentials: the commit is fetched and secrets are mounted when a job starts.
# Built by `make image-build`, which assembles the context (this file, run-stage.sh, setup.sh).
ARG BASE=ubuntu:24.04
ARG DOCKER_CLI=docker:27-cli

FROM ${DOCKER_CLI} AS docker-cli

FROM ${BASE}
ARG APT_PACKAGES=""
ENV DEBIAN_FRONTEND=noninteractive
# hadolint ignore=DL3008
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends ca-certificates curl git make bash ${APT_PACKAGES} \
 && rm -rf /var/lib/apt/lists/*
COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker-cli /usr/local/libexec/docker/cli-plugins /usr/local/libexec/docker/cli-plugins

# The project's own toolchain steps (profile: image_setup); an empty script when it has none.
COPY setup.sh /opt/primary-facilitator/setup.sh
RUN sh /opt/primary-facilitator/setup.sh && rm -rf /var/lib/apt/lists/*

COPY run-stage.sh /opt/primary-facilitator/run-stage
RUN chmod 0755 /opt/primary-facilitator/run-stage \
 && useradd --create-home --uid 10001 --shell /bin/bash runner \
 && install -d -o runner -g runner /work
USER runner
WORKDIR /work
ENTRYPOINT ["/opt/primary-facilitator/run-stage"]
