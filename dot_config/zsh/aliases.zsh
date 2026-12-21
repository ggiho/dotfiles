alias ls="eza --icons=always"
alias ll="eza -al --icons=always --total-size"
alias vi="nvim"
alias cat="bat -p"
alias e="exit"
alias c="clear"
alias zshrc="vi ~/.zshrc"
alias lg="lazygit"
alias doc="cd ~/Documents/"
alias dow="cd ~/Downloads/"
alias tf="terraform"
alias chz="chezmoi"
alias tconf="vi ~/.config/tmux/tmux.conf"
unalias so 2>/dev/null
function so {
  local -a popup=(tmux display-popup -w 70% -h 90% -E 'sesh picker -i -H')
  if [[ -n $TMUX ]]; then
    "${popup[@]}"
  else
    tmux new-session -- "${popup[@]}"
  fi
}
alias ali="vi ~/.config/zsh/aliases.zsh"
alias mk="make"
alias ibd="./ibdNinja"
alias sz="source ~/.zshrc"
alias python="python3"
alias ob="obsidian"
alias cc="claude --dangerously-skip-permissions"
# fd/fzf/bat file finders that open results in nvim (from Sin-cy/dotfiles)
alias nzo="~/.config/zsh/scripts/zoxide_openfiles_nvim.sh"
alias nlof="~/.config/zsh/scripts/fzf_listoldfiles.sh"
# throwaway nvim config (~/.config/nvim-scratch) for trying plugins without touching the real one
alias nvim-scratch="NVIM_APPNAME=nvim-scratch nvim"
# create a private GitHub repo from cwd, push everything, open it (fails if `origin` already exists)
alias gh-create='gh repo create --private --source=. --remote=origin && git push -u --all && gh browse'

function yz() {
  local tmp cwd
  tmp="$(mktemp -t yazi-cwd.XXXXXX)" || return

  yazi "$@" --cwd-file="$tmp"

  cwd="$(cat -- "$tmp" 2>/dev/null)"
  rm -f -- "$tmp"

  if [[ -n "$cwd" && "$cwd" != "$PWD" ]]; then
    cd -- "$cwd"
  fi
}

alias ..="cd .."
alias ...="cd ../.."
alias ....="cd ../../.."
alias .....="cd ../../../.."
alias ......="cd ../../../../.."

# Git
alias gc="git commit -m"
alias gca="git commit -a -m"
alias gp="git push origin HEAD"
alias gpu="git pull origin"
alias gst="git status"
alias glog="git log --graph --topo-order --pretty='%w(100,0,6)%C(yellow)%h%C(bold)%C(black)%d %C(cyan)%ar %C(green)%an%n%C(bold)%C(white)%s %N' --abbrev-commit"
alias gdiff="git diff"
alias gco="git checkout"
alias gb='git branch'
alias gba='git branch -a'
alias gadd='git add'
alias ga='git add -p'
alias gcoall='git checkout -- .'
alias gr='git remote'
alias gre='git reset'

# asurion
ASURION_HOME="${ASURION_HOME:-$HOME/20_Work/01_Asurion}"
if [[ -d "$ASURION_HOME" ]]; then
  export ASURION_HOME
  alias asurion_claude_login="$HOME/.claude/claude_login.sh"
  alias db="$HOME/.local/bin/db-connect.sh"
  alias aa="source $ASURION_HOME/utils/aws-switch.sh"
  alias tag="$ASURION_HOME/utils/tag"
  alias decrypt="noglob $ASURION_HOME/utils/voltage/d"
  alias encrypt="noglob $ASURION_HOME/utils/voltage/e"
  alias encrypt-soho="noglob $ASURION_HOME/utils/voltage/e-soho"
  alias decrypt-soho="noglob $ASURION_HOME/utils/voltage/d-soho"
  alias encrypt-otg="noglob $ASURION_HOME/utils/voltage/e-otg"
  alias decrypt-otg="noglob $ASURION_HOME/utils/voltage/d-otg"
  alias encrypt-otg-dev="noglob $ASURION_HOME/utils/voltage/e-otg-dev"
  alias decrypt-otg-dev="noglob $ASURION_HOME/utils/voltage/d-otg-dev"
  alias encrypt-hz-uat="noglob $ASURION_HOME/utils/voltage/e-hz-uat"
  alias decrypt-hz-uat="noglob $ASURION_HOME/utils/voltage/d-hz-uat"

  source "${${(%):-%x}:A:h}/just.zsh"
fi

source "${${(%):-%x}:A:h}/notes.zsh"
