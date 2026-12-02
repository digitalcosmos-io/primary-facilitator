#@ session Agent sessions on this machine that keep running after you log out (tmux)
.PHONY: session-attach session-list session-start session-stop

session-attach: ## Open a running session in this terminal: NAME=<session>   (leave it running with Ctrl-b d)
	@scripts/session.sh attach

session-list: ## The sessions this tool started: age, whether someone is attached, directory
	@scripts/session.sh list

session-start: ## Start the agent in a project's checkout, detached: NAME=<session> [PROJECT=… DIR=<worktree> PROMPT='…']
	@scripts/session.sh start

session-stop: ## Stop a session and what it is doing: NAME=<session> [CONFIRM=yes]
	@scripts/session.sh stop
