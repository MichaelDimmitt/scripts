default:
    @just --list

# Report installed SaaS AI tools
tell-ai-tools:
    bash tell/tell_ai_tools.sh

# Report installed Homebrew casks
tell-casks:
    bash tell/tell_casks.sh

# Report shell RC files
tell-rcs:
    bash tell/tell_rcs.sh

# Report cloned skill repos under ~/skills
tell-skills:
    bash tell/tell_skills.sh

# Snapshot Claude Code skills and plugins to a dated file
tell-claude-skills:
    bash tell/tell_claude_skills.sh

# List the shell aliases this project installs and whether they are live
tell-aliases:
    bash tell/tell_aliases.sh

# List every installed SKILL.md skill across Claude and Cursor
tell-installed-skills:
    bash tell/tell_installed_skills.sh

# Explain every segment of the status line, one line each
tell-statusline:
    bash tell/tell_statusline.sh

# Explain every segment of the Antigravity status line, one line each
tell-statusline-antigravity:
    bash tell/tell_statusline_antigravity.sh

# Generate shell aliases for every installed Homebrew cask
generate-cask-aliases:
    bash generate/generate_cask-aliases.sh

# Wire up latest_release and git checkout release* intercept
install-checkout-release:
    bash install/install_checkout_release.sh

# Copy the status line to ~/.claude and repoint settings.json if it runs an older copy
install-statusline:
    bash install/install_statusline.sh

# Copy the status line to ~/.gemini/antigravity-cli and configure settings.json
install-statusline-antigravity:
    bash install/install_statusline_antigravity.sh

# Install the /prompt skill to Claude Code and Antigravity CLI
install-prompt-skill:
    bash install/install_prompt_skill.sh

# Install cl/cx/cresume/cresumef aliases and source them from your shell RC
install-aliases:
    bash install/install_aliases.sh

# Copy the session-index skill to ~/.claude/skills
install-session-index:
    bash install/install_session_index.sh

# Move dev runtimes onto mise and report the managers it supersedes
install-mise:
    bash install/install_mise.sh

# Run every install-* script in one pass
install-all:
    bash install/install_all.sh

# Check repo conventions (installer contract, shebangs, exec bits)
check-conventions:
    bash check/check_conventions.sh

# End-to-end: install into a throwaway HOME, assert the aliases come out live
check-install:
    bash check/check_install.sh

# Run shellcheck over every script in the repo
lint: check-conventions
    shellcheck -x bin/latest_release install/*.sh tell/*.sh generate/*.sh check/*.sh resources/lib/*.sh resources/templates/*.sh

# Run the Claude Code status line test suite
test-statusline:
    bash resources/extras/statusline-tests/run-tests.sh

# Run the Antigravity status line test suite
test-statusline-antigravity:
    bash resources/extras/statusline-tests/run-antigravity-tests.sh
