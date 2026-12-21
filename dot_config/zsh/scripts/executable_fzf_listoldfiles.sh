#!/bin/bash
# Adapted from github.com/Sin-cy/dotfiles (scripts/scripts/fzf_listoldfiles.sh); alias: nlof

list_oldfiles() {
    local file
    local -a files=()
    # Keep NUL delimiters through fzf, including multi-selection on macOS Bash 3.
    while IFS= read -r -d '' file; do
        files+=("$file")
    done < <(
        nvim -u NONE -n --headless \
            +'lua for _,f in ipairs(vim.v.oldfiles) do if vim.fn.filereadable(f) == 1 then io.write(f, string.char(0)) end end' +qa! |
        fzf --read0 --print0 --multi --height=70% --layout=default \
            --preview 'bat -n --color=always --line-range=:500 -- {} 2>/dev/null || echo "Error previewing file"'
    )
    (( ${#files[@]} )) || return 0
    cd -- "$(dirname -- "${files[0]}")" || return 1
    nvim -- "${files[@]}"
}

list_oldfiles "$@"
