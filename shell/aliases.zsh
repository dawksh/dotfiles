# Personal shortcuts loaded after Oh My Zsh's Git plugin.
alias vi=nvim
alias taa='tmux attach-session'
alias tdd='tmux detach'
alias commit='yarn prettify && yarn lint --fix && yarn typecheck'
alias gc='git checkout'
alias gp='git pull --rebase --autostash origin'
alias glg='git log --oneline'
alias gs='git show'
alias rb='gp dev && git push --force-with-lease'

# Replace the Git plugin's grb alias with a rebase onto the remote base.
unalias grb 2>/dev/null || true
grb() {
  local base="${1:-dev}"
  git fetch origin "$base" || return 1
  if git rebase --autostash "origin/$base"; then
    print -r -- "grb: rebased onto origin/$base"
    return 0
  fi

  # Leave other rebase failures and machines without Claude Code to the user.
  [[ -n $(git diff --name-only --diff-filter=U) ]] || return 1
  if ! command -v claude >/dev/null 2>&1; then
    print -u2 'grb: resolve conflicts manually and run git rebase --continue'
    return 1
  fi
  print 'grb: conflicts — starting Claude Code'
  claude "I'm mid-rebase of this branch onto origin/$base and it stopped on conflicts. Resolve each conflicted file, keeping both sides' intent, then 'git add' them and run 'git rebase --continue'. Repeat until the rebase finishes. Do not run 'git rebase --abort', do not push, do not amend unrelated commits. If a conflict is ambiguous, stop and ask me."
}
