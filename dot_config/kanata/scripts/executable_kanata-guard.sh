#!/bin/zsh
# kanata-guard
# ─────────────────────────────────────────────────────────────────────────────
# 회사 MDM이 Karabiner-Elements를 주기적으로 재설치/업데이트하면, grabber
# (org.pqrs.service.daemon.Karabiner-Core-Service, 시스템 데몬)가 되살아나
# 물리 키보드를 선점(exclusive grab)하고 자체 VHID 데몬까지 다시 올려서
# kanata가 device를 못 잡거나 가상 키보드 등록이 실패한다.
#
# 이 스크립트는 root LaunchDaemon(local.kanata.guard)에서 WatchPaths + StartInterval로
# 주기 실행되며, grabber가 감지될 때만 그것을 죽이고 kanata를 재연결한다.
# grabber가 없으면 즉시 종료하므로 평상시엔 아무 것도 건드리지 않는다(idempotent).
#
# 출력(가상 키보드)은 우리쪽 local.kanata.vhid 데몬만 쓴다 (README / install-launchd.sh
# Option A와 동일). 회사 VHID 데몬이 같이 뜨면 두 데몬이 충돌(flapping)하므로 회사 것을 끈다.
# Karabiner-Elements 17.0.0부터 grabber가 Karabiner-Elements.app/Contents/Helpers/ 아래로
# 옮겨졌고 사용자 agent 이름에 -v3이 붙는다 (옛 경로 패턴으론 감지 못 함).
set -uo pipefail

GRABBER_DAEMON=org.pqrs.service.daemon.Karabiner-Core-Service
CONSOLE_USER=$(stat -f '%Su' /dev/console 2>/dev/null)
CUID=$(id -u "$CONSOLE_USER" 2>/dev/null || echo "")

grabber_alive() { pgrep -f 'Karabiner-Elements.*Karabiner-Core-Service' >/dev/null 2>&1; }

# grabber가 없으면 정상 상태 → 아무 것도 안 함
grabber_alive || exit 0

logger -t kanata-guard "Karabiner grabber detected — suppressing and reconnecting kanata"

# 1) 시스템 도메인 grabber 데몬 정지 + 비활성화
launchctl bootout "system/$GRABBER_DAEMON" 2>/dev/null || true
launchctl disable "system/$GRABBER_DAEMON" 2>/dev/null || true

# 2) 사용자 도메인 grabber 에이전트 정지 + 비활성화
if [[ -n "$CUID" ]]; then
  for svc in \
    org.pqrs.service.agent.karabiner_console_user_server \
    org.pqrs.service.agent.Karabiner-Console-User-Server \
    org.pqrs.service.agent.Karabiner-Console-User-Server-v3 \
    org.pqrs.service.agent.Karabiner-Menu \
    org.pqrs.service.agent.Karabiner-NotificationWindow \
    org.pqrs.service.agent.karabiner_session_monitor \
    org.pqrs.service.agent.Karabiner-Core-Service-rev2 \
    org.pqrs.service.agent.Karabiner-Core-Service-v3 \
    org.pqrs.service.agent.Karabiner-Core-Service; do
    launchctl bootout "gui/$CUID/$svc" 2>/dev/null || true
    launchctl disable "gui/$CUID/$svc" 2>/dev/null || true
  done
fi

# 3) 잔존 grabber 프로세스 강제 종료
pkill -f 'Karabiner-Elements.*Karabiner-Core-Service' 2>/dev/null || true
pkill -f 'Karabiner-Elements.*Karabiner-Console-User-Server' 2>/dev/null || true
pkill -f 'bin/karabiner_console_user_server' 2>/dev/null || true

# 4) 회사 VHID 데몬 정지 + 비활성화 (우리 local.kanata.vhid만 쓴다)
launchctl bootout system/org.pqrs.service.daemon.Karabiner-VirtualHIDDevice-Daemon 2>/dev/null || true
launchctl disable system/org.pqrs.service.daemon.Karabiner-VirtualHIDDevice-Daemon 2>/dev/null || true

# 5) 우리 VHID 데몬이 내려가 있으면(Karabiner 설치가 bootout 하는 경우) 올리고, 소켓 재생성을 위해 재시작
launchctl print system/local.kanata.vhid >/dev/null 2>&1 \
  || launchctl bootstrap system /Library/LaunchDaemons/local.kanata.vhid.plist 2>/dev/null || true
launchctl kickstart -k system/local.kanata.vhid 2>/dev/null || true
sleep 2

# 6) kanata 재연결 (우리 VHID 데몬에 다시 붙도록)
launchctl kickstart -k system/local.kanata 2>/dev/null || true
logger -t kanata-guard "suppression complete"
