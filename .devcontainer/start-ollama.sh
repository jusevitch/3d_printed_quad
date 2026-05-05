#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# postStartCommand: runs every time the container starts.
#
# Boots `ollama serve` as a detached background process (no systemd in
# containers), waits for the API to be reachable, and optionally pulls the
# default model in the background. Designed to be idempotent and never block
# container start on a model download.
# -----------------------------------------------------------------------------
set -u

OLLAMA_LOG_DIR="$HOME/.ollama"
OLLAMA_LOG="$OLLAMA_LOG_DIR/serve.log"
OLLAMA_API="${OLLAMA_HOST:-http://127.0.0.1:11434}"
DEFAULT_MODEL_TAG="gemma4:e2b"

# Extract just the model tag from DEEPAGENT_MODEL ("ollama:gemma4:e2b" -> "gemma4:e2b").
DEEPAGENT_MODEL="${DEEPAGENT_MODEL:-ollama:${DEFAULT_MODEL_TAG}}"
case "$DEEPAGENT_MODEL" in
    ollama:*) MODEL_TAG="${DEEPAGENT_MODEL#ollama:}" ;;
    *)        MODEL_TAG="$DEFAULT_MODEL_TAG" ;;
esac

mkdir -p "$OLLAMA_LOG_DIR"

# -----------------------------------------------------------------------------
# 1. If ollama is already running, do nothing.
# -----------------------------------------------------------------------------
if pgrep -x ollama >/dev/null 2>&1; then
    echo "[start-ollama] ollama already running."
else
    echo "[start-ollama] launching: ollama serve  (logs: $OLLAMA_LOG)"
    nohup ollama serve > "$OLLAMA_LOG" 2>&1 &
    disown || true
fi

# -----------------------------------------------------------------------------
# 2. Wait for the API (up to ~15s).
# -----------------------------------------------------------------------------
ready=0
for i in $(seq 1 30); do
    if curl -fsS "${OLLAMA_API}/api/version" >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 0.5
done

if [ "$ready" -eq 1 ]; then
    VERSION_JSON="$(curl -fsS "${OLLAMA_API}/api/version" 2>/dev/null || echo '{}')"
    echo "[start-ollama] OK -- API reachable at ${OLLAMA_API} :: ${VERSION_JSON}"
else
    echo "[start-ollama] ERROR: ollama did not become ready within 15s." >&2
    echo "[start-ollama] See log: ${OLLAMA_LOG}" >&2
    # Don't fail the postStartCommand -- the container should still come up.
fi

# -----------------------------------------------------------------------------
# 3. Optional default-model pull (background, non-blocking).
#    Skip if OLLAMA_AUTO_PULL=0.
# -----------------------------------------------------------------------------
AUTO_PULL="${OLLAMA_AUTO_PULL:-1}"
if [ "$AUTO_PULL" = "1" ] && [ "$ready" -eq 1 ]; then
    if ollama list 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$MODEL_TAG"; then
        echo "[start-ollama] model '${MODEL_TAG}' already present."
    else
        echo "[start-ollama] pulling '${MODEL_TAG}' in background (logs: ${OLLAMA_LOG_DIR}/pull.log)"
        nohup bash -c "ollama pull '${MODEL_TAG}' >> '${OLLAMA_LOG_DIR}/pull.log' 2>&1 || \
            echo '[start-ollama] WARN: background pull of ${MODEL_TAG} failed.' >> '${OLLAMA_LOG_DIR}/pull.log'" \
            > /dev/null 2>&1 &
        disown || true
    fi
else
    echo "[start-ollama] OLLAMA_AUTO_PULL=${AUTO_PULL}; skipping default-model pull."
fi

# -----------------------------------------------------------------------------
# 4. Status hint.
# -----------------------------------------------------------------------------
if command -v ollama >/dev/null 2>&1; then
    ollama ps || true
fi
echo "[start-ollama] Run 'nvidia-smi' to confirm the GPU is visible to the container."
