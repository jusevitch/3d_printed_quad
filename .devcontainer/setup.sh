#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# postCreateCommand: runs once, the first time the container is created.
#
# This script:
#   1. Configures user-local npm prefix (so we don't need sudo for global installs).
#   2. Installs uv, Claude Code, and the OpenAI Codex CLI.
#   3. Creates the project venv with --system-site-packages so rclpy works.
#   4. Resolves rosdeps and builds the ROS 2 workspace.
#   5. Wires shell startup (bashrc + .bash_aliases) idempotently.
#
# Every install step is gated by `command -v` so the script is safe to re-run.
# -----------------------------------------------------------------------------
#
# We deliberately use `set -eo pipefail` and NOT `set -u` (nounset).
#
# ROS 2's /opt/ros/<distro>/setup.bash and uv's .venv/bin/activate both
# reference variables that aren't always defined (e.g. AMENT_TRACE_SETUP_FILES,
# _OLD_VIRTUAL_PATH, COLCON_CURRENT_PREFIX). Under nounset the very first
# such reference aborts the shell, which is what was breaking this script
# previously. Dropping nounset is the right tradeoff: the script is short,
# every variable we reference is one we set ourselves a few lines above, and
# fail-on-error (-e) plus pipefail still catch the failures that matter.
set -eo pipefail

# Resolve repo root: prefer git, fall back to the directory the script lives in.
if REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)"; then
    :
else
    REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
cd "$REPO_ROOT"

echo "=== Setup starting (repo root: $REPO_ROOT) ==="

# -----------------------------------------------------------------------------
# uv (Astral)
# -----------------------------------------------------------------------------
if ! command -v uv >/dev/null 2>&1; then
    echo "--- Installing uv"
    curl -LsSf https://astral.sh/uv/install.sh | sh
fi
export PATH="$HOME/.local/bin:$PATH"

# -----------------------------------------------------------------------------
# Claude Code -- official native installer (NOT npm)
# -----------------------------------------------------------------------------
if ! command -v claude >/dev/null 2>&1; then
    echo "--- Installing Claude Code"
    curl -fsSL https://claude.ai/install.sh | bash || {
        echo "WARN: Claude Code install failed; you can rerun this script later." >&2
    }
fi

# -----------------------------------------------------------------------------
# Python venv -- THE critical step.
#
# We must use --system-site-packages AND --python 3.12 so that the venv can
# `import rclpy` from /opt/ros/jazzy/lib/python3.12/site-packages.
# Combined with `[tool.uv] python-preference = "system"` in pyproject.toml,
# this is the only known-working configuration for uv-managed Python deps to
# coexist with ROS 2's rclpy.
# -----------------------------------------------------------------------------
if [ ! -d "$REPO_ROOT/.venv" ]; then
    echo "--- Creating uv venv (.venv) with --system-site-packages"
    uv venv --python 3.12 --system-site-packages "$REPO_ROOT/.venv"
fi

# Source ROS before sync so rclpy is on PYTHONPATH and uv won't try to install it.
# shellcheck disable=SC1091
source /opt/ros/jazzy/setup.bash
# shellcheck disable=SC1091
source "$REPO_ROOT/.venv/bin/activate"

if [ -f "$REPO_ROOT/pyproject.toml" ]; then
    echo "--- uv sync --inexact"
    # --inexact: leave system-site packages alone (rclpy must remain visible).
    uv sync --inexact || {
        echo "WARN: uv sync failed; rerun manually after fixing pyproject.toml." >&2
    }
else
    echo "--- skipping uv sync: no pyproject.toml at $REPO_ROOT"
fi

# -----------------------------------------------------------------------------
# rosdep + colcon build
# -----------------------------------------------------------------------------

# Stage pre-baked PX4 ROS 2 message packages into the workspace's src/.
# The Dockerfile clones px4_msgs (+ px4_msgs_old + translation_node) into
# /opt/px4_ros_packages/src/ because /workspaces gets bind-mounted at container
# start, which would otherwise shadow anything stashed there. Copy them in
# now so colcon picks them up alongside the user's packages and rosdep is
# happy about the px4_msgs <depend> in package.xml.
if [ -d /opt/px4_ros_packages/src ]; then
    mkdir -p "$REPO_ROOT/src"
    for pkg_dir in /opt/px4_ros_packages/src/*/; do
        pkg_name="$(basename "$pkg_dir")"
        if [ ! -d "$REPO_ROOT/src/$pkg_name" ]; then
            echo "--- staging $pkg_name -> $REPO_ROOT/src/"
            cp -r "$pkg_dir" "$REPO_ROOT/src/"
        fi
    done
fi

echo "--- rosdep update (best effort)"
rosdep update || echo "WARN: rosdep update failed; continuing." >&2

echo "--- rosdep install for src"
# px4_msgs is a source package (not on rosdistro). It's now staged into src/
# above so colcon can build it; rosdep still needs --skip-keys to ignore the
# unresolvable apt lookup. rclpy comes from /opt/ros/jazzy, not from rosdep.
rosdep install \
    --from-paths "$REPO_ROOT/src" \
    --ignore-src -r -y \
    --skip-keys "rclpy px4_msgs" \
    || echo "WARN: rosdep install reported issues; continuing." >&2

echo "--- colcon build"
(
    cd "$REPO_ROOT"
    colcon build --symlink-install
) || {
    echo "###################################################################"
    echo "### WARNING: colcon build failed.                                   "
    echo "### The container is still usable; rerun:                           "
    echo "###     cd $REPO_ROOT && colcon build --symlink-install             "
    echo "### after resolving the underlying issue.                           "
    echo "###################################################################"
}

# -----------------------------------------------------------------------------
# Bashrc wiring (idempotent)
# -----------------------------------------------------------------------------
BASHRC_MARKER="# --- ros2_deepagent devcontainer (managed) ---"
if ! grep -qF "$BASHRC_MARKER" "$HOME/.bashrc" 2>/dev/null; then
    cat >> "$HOME/.bashrc" <<EOF

$BASHRC_MARKER
source /opt/ros/jazzy/setup.bash
if [ -f "$REPO_ROOT/install/setup.bash" ]; then
    source "$REPO_ROOT/install/setup.bash"
fi
if [ -f "$REPO_ROOT/.venv/bin/activate" ]; then
    # shellcheck disable=SC1091
    source "$REPO_ROOT/.venv/bin/activate"
fi
export PATH="\$HOME/.local/bin:\$HOME/.npm-global/bin:\$PATH"
export OLLAMA_HOST="http://127.0.0.1:11434"
# Make uv-managed packages (e.g. deepagents) importable by the system Python
# that 'ros2 run' invokes via the entry-point shebang (#!/usr/bin/python3).
# Required because ament_python hardcodes /usr/bin/python3 in console_scripts.
__VENV_SITE="$REPO_ROOT/.venv/lib/python3.12/site-packages"
case ":\${PYTHONPATH:-}:" in
    *":\${__VENV_SITE}:"*) ;;
    *) export PYTHONPATH="\${__VENV_SITE}\${PYTHONPATH:+:\${PYTHONPATH}}" ;;
esac
unset __VENV_SITE
# --- end ros2_deepagent devcontainer ---
EOF
fi

# -----------------------------------------------------------------------------
# .bash_aliases (optional -- repo may not ship one)
# -----------------------------------------------------------------------------
if [ -f "$REPO_ROOT/.devcontainer/.bash_aliases" ]; then
    cp -f "$REPO_ROOT/.devcontainer/.bash_aliases" "$HOME/.bash_aliases"
else
    echo "--- no .devcontainer/.bash_aliases in repo; skipping"
fi
if ! grep -qF 'source ~/.bash_aliases' "$HOME/.bashrc" 2>/dev/null; then
    cat >> "$HOME/.bashrc" <<'EOF'

if [ -f "$HOME/.bash_aliases" ]; then
    # shellcheck disable=SC1091
    source "$HOME/.bash_aliases"
fi
EOF
fi

echo ""
echo "=== Setup Complete ==="
echo "Next steps:"
echo "  1. Ollama starts automatically on container start (postStartCommand)."
echo "  2. Pull a model:        ollama pull gemma4:e2b"
echo "  3. Verify GPU:          nvidia-smi"
echo "  4. Run the agent:       ros2 run ros2_deepagent agent_node"