bindkey -v
export KEYTIMEOUT=1
alias g='git'
alias ga='git add'
alias gb='git branch'
alias gc='git commit'
alias gco='git checkout'
alias gs='git status -sb'
alias gst='git status'
if (( $+commands[delta] )); then
    export GIT_PAGER=delta
fi
