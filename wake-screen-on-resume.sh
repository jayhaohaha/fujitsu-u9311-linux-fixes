#!/usr/bin/env bash
set -u

export DISPLAY="${DISPLAY:-:0.0}"
LOG_DIR="${HOME}/.local/state"
LOG_FILE="${LOG_DIR}/wake-screen.log"
mkdir -p "${LOG_DIR}"

wake_screen() {
  local reason="$1"
  echo "$(date '+%F %T') wake triggered (${reason})" >> "${LOG_FILE}"
  xset dpms force on >>"${LOG_FILE}" 2>&1 || true
  xfce4-screensaver-command --poke >>"${LOG_FILE}" 2>&1 || true
  (
    sleep 0.25
    xset dpms force on >>"${LOG_FILE}" 2>&1 || true
    xfce4-screensaver-command --poke >>"${LOG_FILE}" 2>&1 || true
  ) &
}

echo "$(date '+%F %T') wake-screen-on-resume started (DISPLAY=${DISPLAY})" >> "${LOG_FILE}"

trap 'jobs -p | xargs -r kill 2>/dev/null || true' EXIT INT TERM

# 1. Watch UPower LidIsClosed -> false (instant wake when lid opens on AC without suspend)
stdbuf -oL gdbus monitor --system --dest org.freedesktop.UPower --object-path /org/freedesktop/UPower 2>>"${LOG_FILE}" | \
while IFS= read -r line; do
  if [[ "$line" == *"'LidIsClosed': <false>"* ]]; then
    wake_screen "lid-open"
  fi
done &

# 2. Watch systemd-logind PrepareForSleep(false) (instant wake after battery suspend resume)
stdbuf -oL gdbus monitor --system --dest org.freedesktop.login1 --object-path /org/freedesktop/login1 2>>"${LOG_FILE}" | \
while IFS= read -r line; do
  if [[ "$line" == *"PrepareForSleep"* && "$line" == *"(false,"* ]]; then
    wake_screen "resume"
  fi
done &

wait
