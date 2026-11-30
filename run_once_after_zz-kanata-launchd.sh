#!/bin/bash
# kanata launchd 서비스 설치. apply 의 맨 마지막에 돈다 (after_ 스크립트는 이름순, zz- 가 마지막).
# Karabiner VirtualHIDDevice 시스템 확장을 활성화하는 단계가 시스템 설정에서 사용자가 승인할
# 때까지 블로킹한다. 중간에 두면 승인 전까지 뒤의 스크립트가 전부 멈추고, 승인 없이 중단하면
# apply 전체가 실패하므로 다른 설정을 모두 끝낸 뒤 마지막에 한다.
# run_onchange_after_install-kanata.sh(바이너리 설치)보다 뒤라서 데몬은 최종 바이너리로 등록된다.
# 승인 없이 중단하면 실패로 끝나고 chezmoi 가 기록하지 않으므로 다음 apply 에서 다시 시도한다.
# 수동 재실행: sudo ~/.config/kanata/scripts/install-launchd.sh
set -e

if command -v kanata &>/dev/null && [ -f "$HOME/.config/kanata/scripts/install-launchd.sh" ]; then
  echo "Installing Kanata VirtualHIDDevice and launchd services..."
  echo "  (시스템 설정 > 일반 > 로그인 항목 및 확장 프로그램 에서 Karabiner VirtualHIDDevice 를 승인할 때까지 기다립니다)"
  sudo "$HOME/.config/kanata/scripts/install-launchd.sh"
fi
