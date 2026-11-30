#!/usr/bin/env bash
set -euo pipefail

DOTFILES_REPO="${DOTFILES_REPO:-ggiho}"

load_homebrew() {
  if command -v brew >/dev/null 2>&1; then
    return 0
  fi

  for brew_bin in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -x "$brew_bin" ]]; then
      eval "$("$brew_bin" shellenv)"
      return 0
    fi
  done

  return 1
}

# Ask for the sudo password once, here, and keep it valid until this script exits.
# Homebrew's installer drops the sudo ticket when it finishes, and the cask installs and the kanata
# step that follow run unattended for a long time; without this each of them stops at its own prompt.
if sudo -v; then
  ( while kill -0 "$$" 2>/dev/null; do sudo -n -v 2>/dev/null; sleep 50; done ) &
  sudo_keepalive=$!
  trap 'kill "$sudo_keepalive" 2>/dev/null || true' EXIT
  # Homebrew resets the sudo ticket (sudo --reset-timestamp) the first time a cask needs sudo and asks again
  # in the middle of the run. The ticket here is the one the user just typed for this install, so tell brew
  # it was already checked. If a future brew ignores this it only asks once more, as it did before.
  export HOMEBREW_SUDO_CHECKED=1
fi

if ! load_homebrew; then
  echo 'Installing Homebrew...'
  # Download first: inside "$(...)" a failed curl hands bash an empty script, which looks like success.
  brew_installer="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || {
    echo 'Could not download the Homebrew installer. Check the network/DNS and rerun this script.' >&2
    exit 1
  }
  # `curl ... | bash` leaves stdin as a pipe, so Homebrew switches to non-interactive mode and
  # cannot ask for the sudo password. Give it the terminal when there is one.
  brew_stdin=/dev/stdin
  if { : </dev/tty; } 2>/dev/null; then brew_stdin=/dev/tty; fi
  /bin/bash -c "$brew_installer" <"$brew_stdin"
  load_homebrew || {
    echo 'Homebrew was installed, but brew is still not on PATH.' >&2
    echo 'Open a new shell or add brew shellenv to your shell profile, then rerun this script.' >&2
    exit 1
  }
fi

if ! command -v chezmoi >/dev/null 2>&1; then
  echo 'Installing chezmoi...'
  brew install chezmoi
fi

source_dir="$(chezmoi source-path 2>/dev/null || true)"
if [[ -n "$source_dir" && -d "$source_dir/.git" ]]; then
  echo 'Updating existing chezmoi source and applying dotfiles...'
  chezmoi update --apply
else
  echo "Initializing chezmoi from $DOTFILES_REPO and applying dotfiles..."
  chezmoi init --apply "$DOTFILES_REPO"
fi

if command -v kanata >/dev/null 2>&1 && [[ -x "$HOME/.config/kanata/scripts/install-launchd.sh" ]]; then
  echo 'Ensuring Kanata launchd services are installed...'
  sudo "$HOME/.config/kanata/scripts/install-launchd.sh"
fi
