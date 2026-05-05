# syntax=docker/dockerfile:1.7
#
# CUDA 12.6 + cuDNN (devel) on Ubuntu 24.04 (Noble) -- the only base that gives us:
#   - GPU support via the nvidia-container-toolkit runtime
#   - Noble (24.04), which is REQUIRED by ROS 2 Jazzy
#   - System Python 3.12, which rclpy is built against
#   - nvcc + headers (devel tag), in case any pip wheel needs to compile against CUDA
#
# This image bundles ROS 2 Jazzy, PX4 Autopilot (SITL), Micro-XRCE-DDS-Agent,
# QGroundControl, Ollama, and Node.js for an integrated UAV / autonomy
# development environment.
#
# Do NOT downgrade to ubuntu22.04 -- Jazzy is Noble-only.
# Do NOT switch to a `runtime` tag -- we want nvcc/headers available.
FROM nvidia/cuda:12.6.3-cudnn-devel-ubuntu24.04

ARG DEBIAN_FRONTEND=noninteractive
# TZ is set up-front so any apt-installed package that pulls in tzdata
# (notably some of PX4's dependencies) doesn't try to prompt during build.
ENV TZ=UTC
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# ---------------------------------------------------------------------------
# Enable persistent apt cache between builds.
#
# Debian/Ubuntu base images ship /etc/apt/apt.conf.d/docker-clean, which runs
# `rm -f /var/cache/apt/archives/*.deb` after every apt-get install. That
# defeats BuildKit's --mount=type=cache: the .debs get deleted before the
# cache mount can persist them. We delete that file and explicitly tell apt
# to keep downloaded packages so the cache mount works.
# ---------------------------------------------------------------------------
RUN rm -f /etc/apt/apt.conf.d/docker-clean \
 && echo 'Binary::apt::APT::Keep-Downloaded-Packages "true";' \
        > /etc/apt/apt.conf.d/keep-cache

# ---------------------------------------------------------------------------
# Locales -- the NVIDIA base image is minimal POSIX. ROS 2 apt installs and
# colcon both misbehave without a real UTF-8 locale.
#
# All apt steps below use BuildKit cache mounts on /var/cache/apt and
# /var/lib/apt/lists. These are persistent across builds even when the
# surrounding RUN layer is invalidated -- so a layer rebuild re-extracts
# from cached .debs instead of re-downloading them. Removes the need for
# `rm -rf /var/lib/apt/lists/*` (the cache mount handles cleanup outside
# the image filesystem).
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update \
 && apt-get install -y --no-install-recommends locales \
 && locale-gen en_US en_US.UTF-8 \
 && update-locale LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8

ENV LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8

# ---------------------------------------------------------------------------
# Base system packages
#
# zstd is required by the Ollama installer's tarball extraction step (it
# switched from gzip to zstd in late 2025). Keeping it in this base block
# (rather than inline next to the ollama install) makes it available to any
# future tooling that needs it.
#
# wget is here because the QGroundControl AppImage fetch below uses it.
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update \
 && apt-get install -y --no-install-recommends \
        curl \
        wget \
        ca-certificates \
        gnupg \
        lsb-release \
        software-properties-common \
        sudo \
        build-essential \
        cmake \
        git \
        python3 \
        python3-pip \
        python3-venv \
        python3-dev \
        pkg-config \
        tmux \
        ripgrep \
        vim \
        zstd

# ---------------------------------------------------------------------------
# ROS 2 Jazzy via the official ros-apt-source deb
# This is the modern (2024+) recommended installation path -- it manages the
# apt key + sources list as a single deb that auto-updates.
#
# This is the heaviest layer (~2 GB of debs). The cache mount is what makes
# rebuilds tolerable when something above this layer changes.
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    add-apt-repository universe \
 && export ROS_APT_SOURCE_VERSION=$(curl -s https://api.github.com/repos/ros-infrastructure/ros-apt-source/releases/latest | grep -F "tag_name" | awk -F'"' '{print $4}') \
 && curl -L -o /tmp/ros2-apt-source.deb \
      "https://github.com/ros-infrastructure/ros-apt-source/releases/download/${ROS_APT_SOURCE_VERSION}/ros2-apt-source_${ROS_APT_SOURCE_VERSION}.noble_all.deb" \
 && dpkg -i /tmp/ros2-apt-source.deb \
 && rm -f /tmp/ros2-apt-source.deb \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
        ros-jazzy-desktop \
        ros-dev-tools \
        python3-colcon-common-extensions \
        python3-rosdep \
        python3-argcomplete

# Initialize rosdep at build time so the first user-level `rosdep update` is fast.
RUN rosdep init && rosdep update

# ---------------------------------------------------------------------------
# GUI / GStreamer / QGroundControl runtime dependencies
#
# Placed AFTER the heavy ROS layer so adding/removing GUI bits doesn't
# invalidate the ROS apt layer cache.
#   - x11-apps + xterm + libgl/libxext: minimal X11/GL runtime
#   - libfuse2: required to extract / run the QGC AppImage
#   - libxcb-* / libxkbcommon-*: Qt6 runtime deps QGC links against
#   - gstreamer1.0-*: QGC's video pipeline (camera streams, RTSP)
#   - speech-dispatcher: QGC speech announcement support
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    apt-get update \
 && apt-get install -y --no-install-recommends \
        x11-apps \
        libgl1-mesa-dev \
        libgl1-mesa-dri \
        libxext6 \
        libx11-6 \
        xterm \
        libfuse2 \
        libxcb-xinerama0 \
        libxkbcommon-x11-0 \
        libxcb-cursor-dev \
        gstreamer1.0-plugins-bad \
        gstreamer1.0-libav \
        gstreamer1.0-gl \
        speech-dispatcher

# ---------------------------------------------------------------------------
# Ollama (official installer)
#   The script will warn that systemd is not present in the container -- this
#   is expected. The `ollama` binary lands in /usr/local/bin and we run
#   `ollama serve` explicitly via postStartCommand instead of as a systemd unit.
# ---------------------------------------------------------------------------
RUN curl -fsSL https://ollama.com/install.sh | sh

# ---------------------------------------------------------------------------
# Node.js 22 via NodeSource (needed for the OpenAI Codex CLI).
# Doing this in the image avoids the need for a devcontainer "node" feature.
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
 && apt-get install -y --no-install-recommends nodejs

# ---------------------------------------------------------------------------
# `ubuntu` user (UID/GID 1000) -- shipped by default in the Noble base image.
#
# This block is positioned BEFORE the PX4 install so PX4 can be cloned
# directly into /home/ubuntu and owned by ubuntu (see next layer).
#
# We do NOT create our own user here in normal cases. Noble's base image
# already ships a `ubuntu` user at UID 1000, which is what we'll use as the
# container user (see devcontainer.json). This step:
#   1. Defensively re-creates the user if a future base image ever drops it.
#   2. Makes sure the login shell is bash (cloud-init defaults sometimes vary).
#   3. Adds it to the `dialout` group so it can talk to a flight controller
#      over /dev/ttyUSB* / /dev/ttyACM* without sudo.
#   4. Adds it to passwordless sudo so in-container `sudo apt install ...` works.
# ---------------------------------------------------------------------------
RUN if ! id ubuntu >/dev/null 2>&1; then \
        groupadd --gid 1000 ubuntu && \
        useradd  --uid 1000 --gid 1000 -m -s /bin/bash ubuntu; \
    fi \
 && usermod -s /bin/bash ubuntu \
 && usermod -aG dialout ubuntu \
 && echo "ubuntu ALL=(root) NOPASSWD:ALL" > /etc/sudoers.d/ubuntu \
 && chmod 0440 /etc/sudoers.d/ubuntu

# ---------------------------------------------------------------------------
# PX4 Autopilot
#
# Cloned into /home/ubuntu/PX4-Autopilot (the user's home) so the `ubuntu`
# user can `git pull`, edit, and rebuild without git's "dubious ownership"
# warning or chowning gymnastics. The ubuntu.sh setup script installs PX4's
# build toolchain (Python deps, ninja, gz-sim, etc.) -- this part runs as
# root because it apt-installs system-wide. --no-nuttx skips the embedded
# NuttX cross-toolchain since this image targets SITL.
#
# After the setup script runs, we hand the entire tree to ubuntu so all
# subsequent build artifacts (build/, .cache/, etc.) belong to the user.
# ---------------------------------------------------------------------------
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked \
    git clone https://github.com/PX4/PX4-Autopilot.git --recursive /home/ubuntu/PX4-Autopilot \
 && bash /home/ubuntu/PX4-Autopilot/Tools/setup/ubuntu.sh --no-nuttx \
 && chown -R ubuntu:ubuntu /home/ubuntu/PX4-Autopilot

# ---------------------------------------------------------------------------
# Micro-XRCE-DDS-Agent (PX4 <-> ROS 2 uORB bridge)
#
# Built in /opt/Micro-XRCE-DDS-Agent and `make install`ed system-wide.
# `ldconfig /usr/local/lib/` registers the freshly-installed shared libs so
# the agent can find them at runtime without LD_LIBRARY_PATH gymnastics.
# ---------------------------------------------------------------------------
RUN git clone https://github.com/eProsima/Micro-XRCE-DDS-Agent.git /opt/Micro-XRCE-DDS-Agent \
 && cd /opt/Micro-XRCE-DDS-Agent \
 && mkdir build \
 && cd build \
 && cmake .. \
 && make -j"$(nproc)" \
 && make install \
 && ldconfig /usr/local/lib/

# ---------------------------------------------------------------------------
# QGroundControl (extracted AppImage, system-wide)
#
# We extract rather than run the AppImage directly because containers
# typically don't have FUSE available. The extracted squashfs-root is moved
# to /opt/QGroundControl and a symlink in /usr/local/bin makes
# `qgroundcontrol` available on PATH for any user.
# ---------------------------------------------------------------------------
RUN cd /tmp \
 && wget -O QGroundControl.AppImage https://github.com/mavlink/qgroundcontrol/releases/download/v5.0.4/QGroundControl-x86_64.AppImage \
 && chmod +x QGroundControl.AppImage \
 && ./QGroundControl.AppImage --appimage-extract \
 && mv squashfs-root /opt/QGroundControl \
 && rm QGroundControl.AppImage \
 && ln -s /opt/QGroundControl/AppRun /usr/local/bin/qgroundcontrol

# ---------------------------------------------------------------------------
# PX4 ROS 2 message packages, pre-staged at /opt/px4_ros_packages/src/
#
# Three packages are baked into the image here:
#   - px4_msgs:        cloned from upstream at branch release/1.15
#   - px4_msgs_old:    extracted from PX4-Autopilot via copy_to_ros_ws.sh
#   - translation_node: same -- extracted by copy_to_ros_ws.sh
#
# Why /opt and not /workspaces: at container start, the host project gets
# bind-mounted onto /workspaces, which would shadow anything we stashed
# there. /opt is outside the bind mount and survives.
#
# A postCreateCommand in .devcontainer/devcontainer.json is responsible for
# copying these into ${containerWorkspaceFolder}/src/ on first container
# launch (see note below this layer).
#
# Size hygiene: .git directories are stripped after extraction in the same
# RUN layer, so they never become part of any image layer. --depth 1 on the
# px4_msgs clone keeps the clone itself small in the first place. Net result
# is ~5 MB of msg files instead of ~150 MB of git history.
# ---------------------------------------------------------------------------
RUN mkdir -p /opt/px4_ros_packages/src \
 && git clone --depth 1 -b release/1.15 https://github.com/PX4/px4_msgs.git \
        /opt/px4_ros_packages/src/px4_msgs \
 && /home/ubuntu/PX4-Autopilot/Tools/copy_to_ros_ws.sh /opt/px4_ros_packages \
 && find /opt/px4_ros_packages -type d -name '.git' -prune -exec rm -rf {} + \
 && chown -R ubuntu:ubuntu /opt/px4_ros_packages

# /workspaces normally gets replaced by a host bind mount at container start
# (DevPod/devcontainers behavior), in which case ownership comes from the
# host. This chown only matters if someone runs the image without a bind
# mount -- it ensures the ubuntu user can still write to the WORKDIR.
RUN mkdir -p /workspaces && chown ubuntu:ubuntu /workspaces

# Pre-source ROS in /etc/bash.bashrc so every shell -- including the
# non-interactive ones VS Code spawns for tasks -- has `ros2` available.
RUN echo 'source /opt/ros/jazzy/setup.bash' >> /etc/bash.bashrc

# ---------------------------------------------------------------------------
# Image-level environment
# ---------------------------------------------------------------------------
ENV ROS_DISTRO=jazzy \
    OLLAMA_HOST=http://127.0.0.1:11434 \
    DEBIAN_FRONTEND=noninteractive \
    NVIDIA_VISIBLE_DEVICES=all \
    NVIDIA_DRIVER_CAPABILITIES=compute,utility,graphics

USER ubuntu
WORKDIR /workspaces
CMD ["/bin/bash"]