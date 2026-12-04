FROM debian:13-slim

ARG VERSION=
ARG TEDGE_CHANNEL=release

ENV INSTALL="false"
# ENV BOOTSTRAP="false"

# Install
RUN apt-get -y update --allow-releaseinfo-change \
    && DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends install \
        locales \
        wget \
        curl \
        gnupg2 \
        sudo \
        apt-transport-https \
        ca-certificates \
        systemd \
        systemd-sysv \
        ssh \
        logrotate \
        # shells
        bash \
        bash-completion \
        zsh \
        fish \
        collectd-core \
        # extra collectd shared libraries
        libmnl0 \
        # collectd mqtt plugin (previously pulled in by the Debian mosquitto packages)
        libmosquitto1 \
        vim.tiny \
        jq

# Remove unnecessary systemd services
RUN rm -f /lib/systemd/system/multi-user.target.wants/* \
    /etc/systemd/system/*.wants/* \
    /lib/systemd/system/local-fs.target.wants/* \
    /lib/systemd/system/sockets.target.wants/*udev* \
    /lib/systemd/system/sockets.target.wants/*initctl* \
    /lib/systemd/system/systemd-update-utmp* \
    # Remove policy-rc.d file which prevents services from starting
    && echo "exit 0" | tee /usr/sbin/policy-rc.d \
    && chmod +x /usr/sbin/policy-rc.d

# journald settings
COPY common/config/journald/storage-limits.conf /etc/systemd/journald.conf.d/config.conf

# Install base files to help with bootstrapping and common settings
WORKDIR /root
COPY common/bootstrap.sh /usr/bin/bootstrap.sh

# startup-notifier
COPY common/utils/startup-notifier/startup-notifier.service /lib/systemd/system/
COPY common/utils/startup-notifier/startup-notifier /usr/bin/
RUN chmod a+x /usr/bin/startup-notifier \
    && systemctl enable startup-notifier.service

# Shutdown handler
COPY common/utils/on_shutdown.sh /usr/bin/on_shutdown.sh

# Mosquitto (from the thin-edge.io community repository)
# * tedge-mosquitto-gnu: newer mosquitto (2.1.x) than the Debian package, it provides mosquitto and mosquitto-clients
# * mosquitto-log-plugin: broker plugin which logs all MQTT messages to /var/log/mosquitto/mqtt-messages-*.log
# * mosquitto-log-client: mqtt-log cli to query the MQTT message logs
# It is installed before thin-edge.io so that the tedge mosquitto dependency is already satisfied
RUN curl -1sLf 'https://dl.cloudsmith.io/public/thinedge/community/setup.deb.sh' | bash \
    && DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends install \
        tedge-mosquitto-gnu \
        mosquitto-log-plugin \
        mosquitto-log-client \
    && systemctl enable mosquitto.service

RUN echo "running" \
    && wget -O - thin-edge.io/install.sh | sh -s -- --channel "$TEDGE_CHANNEL" \
    && systemctl enable collectd \
    && DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends install \
        tedge-inventory-plugin \
        tedge-parameter-plugin \
        tedge-monit-setup \
        tedge-nodered-plugin \
        # Local PKI service for easy child device registration
        tedge-pki-smallstep-ca \
    # Only install tedge-command-plugin when tedge does not provide the shell_execute operation itself
    && if ! tedge config get agent.enable.shell_execute >/dev/null 2>&1; then \
        DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends install tedge-command-plugin; \
    fi \
    && systemctl disable c8y-firmware-plugin.service \
    && systemctl mask c8y-firmware-plugin.service

COPY common/config/sshd_config /etc/ssh/sshd_config

# Optional installations
COPY common/optional-installer.sh .
RUN ./optional-installer.sh \
    && rm optional-installer.sh

# Podman config
COPY common/config/podman/docker.conf /etc/containers/registries.conf.d/

# Device bootstrap (to run one-off commands on first boot)
COPY common/utils/configure-device/runner.sh /usr/share/configure-device/
COPY common/utils/configure-device/configure-device.service /lib/systemd/system/
RUN mkdir -p /usr/share/configure-device/scripts.d/ \
    && systemctl enable configure-device.service

# Configure device hooks
COPY common/utils/init-pki/init-pki.sh /usr/share/configure-device/scripts.d/30_init-pki
COPY common/utils/set-startup-info /usr/share/configure-device/scripts.d/90_set-startup-info

# Copy bootstrap script hooks
COPY common/config/bootstrap /etc/bootstrap

COPY common/config/tedge-container-plugin.env /etc/tedge-container-plugin/env

COPY common/config/system.toml /etc/tedge/
COPY common/config/tedge.toml /etc/tedge/
COPY --chown=tedge:tedge common/mappers /etc/tedge/mappers/
COPY common/config/tedge-configuration-plugin.toml /etc/tedge/plugins/
COPY common/config/tedge-log-plugin.toml /etc/tedge/plugins/
COPY common/utils/workflows/firmware_update.toml /etc/tedge/operations/

# Cumulocity Deployment Manager flows (latest releases, unless pinned, e.g. "c8y-deploy-poll@0.6.1").
# c8y-deploy-poll checks for the "demo" deployment, and only checks occasionally
# whether the deployment service exists on tenants which do not have it
ARG DEPLOY_FLOWS="c8y-deploy-poll c8y-deploy-status c8y-deploy-operation"
COPY common/utils/install-flows.sh /usr/bin/install-flows.sh
RUN chmod a+x /usr/bin/install-flows.sh \
    && install-flows.sh $DEPLOY_FLOWS
COPY common/config/collectd.conf /etc/collectd/collectd.conf
COPY common/config/collectd.conf.d /etc/collectd/collectd.conf.d
COPY common/utils/collectd-cgroup-memory /usr/share/collectd/cgroup-memory
COPY common/utils/collectd-cgroup-cpu /usr/share/collectd/cgroup-cpu
RUN chmod a+x /usr/share/collectd/cgroup-memory /usr/share/collectd/cgroup-cpu

# Add additional ca certificates used by various Cumulocity instances
COPY common/config/certificates/*.crt /usr/local/share/ca-certificates/
RUN update-ca-certificates -f

# Custom mosquitto config
COPY common/config/mosquitto.conf /etc/mosquitto/mosquitto.conf
COPY common/config/mosquitto-conf/tedge-networkcontainer.conf /etc/tedge/mosquitto-conf/
COPY common/config/mosquitto-conf.d/30_message_logger.conf /etc/mosquitto/conf.d/

# sudoers
COPY common/config/sudoers.d/* /etc/sudoers.d/

# systemd config
COPY common/config/systemd/container-environment.conf /etc/systemd/system/service.d/container-environment.conf
COPY common/config/systemd/entrypoint-systemd.sh /usr/bin/entrypoint-systemd.sh

# Reference: https://developers.redhat.com/blog/2019/04/24/how-to-run-systemd-in-a-container#enter_podman
# STOPSIGNAL SIGRTMIN+3 (=37)
STOPSIGNAL 37

CMD ["/usr/bin/entrypoint-systemd.sh"]
