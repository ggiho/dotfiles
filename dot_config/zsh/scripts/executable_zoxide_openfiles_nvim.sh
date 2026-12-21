#!/bin/bash
# Adapted from github.com/Sin-cy/dotfiles. Alias: nzo

search_with_zoxide() {
    local file zdir
    local -a matches=() search=(fd -0 --type f -I -H -E .git -E .git-crypt -E .cache -E .backup)
    local -a picker=(fzf --read0 --print0 --height=70% --preview='bat -n --color=always --line-range :500 -- {}')

    if [[ -z $1 ]]; then
        IFS= read -r -d '' file < <("${search[@]}" | "${picker[@]}") || return 0
    else
        while IFS= read -r -d '' file; do
            matches+=("$file")
        done < <(
            while IFS= read -r zdir; do
                "${search[@]}" -E .vscode -- "$1" "$zdir"
            done < <(zoxide query -l)
        )
        case ${#matches[@]} in
            0) echo "No matches found." >&2; return 1 ;;
            1) file=${matches[0]} ;;
            *) IFS= read -r -d '' file < <(
                printf '%s\0' "${matches[@]}" | "${picker[@]}" --query="$1" --no-sort
            ) || return 0 ;;
        esac
    fi

    if [[ $file == */* ]]; then
        cd -- "${file%/*}/" || return 1
    fi
    nvim -- "${file##*/}"
}

search_with_zoxide "$@"
