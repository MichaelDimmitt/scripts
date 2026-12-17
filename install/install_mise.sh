#!/usr/bin/env bash
# Moves this machine's language runtimes onto mise: writes a mise config built
# from the versions that are *actually live right now*, activates mise in the
# shell RC, and reports every other version manager it found so you can retire
# them deliberately.
#
# Use it once per machine to consolidate nvm/rbenv/asdf/brew runtimes, and
# re-run it any time to re-check -- it converges rather than accumulating.
#
# ADDITIVE BY DESIGN. It writes exactly two things: ~/.config/mise/config.toml
# (its own file) and one activation block in the shell RC. It never edits
# ~/.bash_profile, never uninstalls nvm/rbenv/asdf, and never deletes a brew
# formula. Those are reported as next steps instead, because this script cannot
# know which of them something else on the machine still depends on, and a
# PATH edit that guesses wrong leaves you with no working toolchain and no
# toolchain manager to fix it with. Reporting is the recoverable failure mode.
#
# WHY VERSIONS ARE PROBED, NOT COPIED: a ~/.tool-versions on a long-lived
# machine drifts from reality. This one said `nodejs 12.22.4` while the shell
# was running node 24 via nvm -- so `mise install` against it would have
# "migrated" the machine by downgrading Node eleven major versions. The live
# binary is the source of truth; the old pin file is a historical artifact.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# shellcheck source=resources/lib/colours.sh
source "${SCRIPT_DIR}/../resources/lib/colours.sh"

# SHELL_NAME / SHELL_RC: where the activation hook has to land to take effect.
# shellcheck source=resources/lib/shell_rc.sh
source "${SCRIPT_DIR}/../resources/lib/shell_rc.sh"

# shellcheck source=resources/lib/next_steps.sh
source "${SCRIPT_DIR}/../resources/lib/next_steps.sh"

MISE_CONFIG_DIR="$HOME/.config/mise"
MISE_CONFIG="$MISE_CONFIG_DIR/config.toml"
LEGACY_TOOL_VERSIONS="$HOME/.tool-versions"

# Marker comments delimiting the block this script owns in the RC file. Paired
# markers rather than a single grep -qF on the eval line: the block is three
# lines, and a future change to its contents has to replace the old one rather
# than leave a stale copy above it. Same converge-on-re-run intent as the
# duplicate collapsing in install_aliases.sh.
BEGIN_MARK="# >>> mise (managed by scripts/install/install_mise.sh) >>>"
END_MARK="# <<< mise (managed by scripts/install/install_mise.sh) <<<"

echo "${BLUE}==>${RESET} ${BOLD}Moving dev runtimes onto mise${RESET}"

# ---------------------------------------------------------------------------
# mise itself
# ---------------------------------------------------------------------------

# Install before probing: nothing below needs mise, but failing here after
# writing a config and an RC block would leave the machine referencing a
# binary it does not have.
if ! command -v mise > /dev/null 2>&1; then
  echo "    mise not found -- installing"
  if command -v brew > /dev/null 2>&1; then
    brew install mise
  else
    echo "ERROR: mise is not installed and brew is unavailable to install it."
    echo "       See https://mise.jdx.dev/getting-started.html"
    exit 1
  fi
else
  echo "    mise: $(command -v mise) ($(mise --version 2>/dev/null | head -1))"
fi

# ---------------------------------------------------------------------------
# Probe the live toolchain
# ---------------------------------------------------------------------------

# Each probe prints a bare version for one tool, or nothing if that tool is not
# installed. Kept as one case per tool rather than a clever table because every
# one of these CLIs reports its version in a different shape, and the parsing
# is the actual content.
probe_version() {
  local tool="$1"
  case "$tool" in
    node)   command -v node  > /dev/null 2>&1 && node --version 2>/dev/null | sed 's/^v//' ;;
    ruby)   command -v ruby  > /dev/null 2>&1 && ruby -e 'print RUBY_VERSION' 2>/dev/null ;;
    go)     command -v go    > /dev/null 2>&1 && go version 2>/dev/null | awk '{print $3}' | sed 's/^go//' ;;
    rust)   command -v rustc > /dev/null 2>&1 && rustc --version 2>/dev/null | awk '{print $2}' ;;
    python) command -v python3 > /dev/null 2>&1 && python3 --version 2>&1 | awk '{print $2}' ;;
    java)
      # java -version goes to stderr, and the version sits in quotes on line 1:
      #   openjdk version "21.0.2" 2024-01-16
      command -v java > /dev/null 2>&1 &&
        java -version 2>&1 | head -1 | sed -n 's/.*"\([0-9][^"]*\)".*/\1/p'
      ;;
    opam)   command -v opam  > /dev/null 2>&1 && opam --version 2>/dev/null ;;
  esac
}

# Tools to put under mise, in the order they appear in the generated config.
#
# rust is included because it was asked for, but see the next_step_note at the
# bottom: mise's own docs point at rustup for Rust, and mise currently reports
# rust as a symlink to the rustup install rather than a version it manages.
TOOLS=(node ruby go rust python java opam)

# Turns a probed full version into the pin written to config.toml.
#
# Pins are deliberately looser than the probe: an exact pin like "24.3.0"
# leaves `mise upgrade` (and so `mup`) nowhere to move, which makes the update
# alias a silent no-op. Each tool is pinned at the level where its upgrades
# stop being safe to take unattended:
#   node, java       major        -- majors are the breaking line
#   ruby, python,    major.minor  -- minors break (3.12 -> 3.13 drops APIs,
#   opam                             native extensions need rebuilding)
#   go, rust         major        -- both promise 1.x compatibility, so "1"
#                                    tracks the latest release
pin_version() {
  local tool="$1" version="$2"
  case "$tool" in
    ruby|python|opam) printf '%s' "$version" | cut -d. -f1-2 ;;
    *)                printf '%s' "$version" | cut -d. -f1 ;;
  esac
}

echo ""
echo "${BLUE}==>${RESET} ${BOLD}Probing live versions${RESET}"

# Parallel arrays rather than an associative array: bash 3.2 ships on macOS and
# has no `declare -A`, and this script has to run under /bin/bash.
FOUND_TOOLS=()
FOUND_VERSIONS=()

# Falls back to the highest version mise already has installed for a tool.
#
# Needed because PATH and mise can disagree: this machine had two mise-managed
# Go versions and no `go` on PATH at all, so probing alone would have dropped
# Go from a config whose whole job is to manage it. Sorted with `sort -V` so
# "1.27.1" beats "1.23.12" -- a lexical sort gets that backwards.
mise_installed_version() {
  local tool="$1"
  command -v mise > /dev/null 2>&1 || return 0
  mise ls --installed 2>/dev/null |
    awk -v t="$tool" '$1 == t && $2 != "" { print $2 }' |
    grep -E '^[0-9]' |
    sort -V |
    tail -1
}

for tool in "${TOOLS[@]}"; do
  version="$(probe_version "$tool" || true)"
  source_label="live on PATH"

  # Only consult mise when the tool is genuinely absent from PATH, so a live
  # binary always wins: that is the version the machine actually runs today,
  # and silently pinning something else is the downgrade this script exists to
  # avoid.
  if [[ -z "$version" ]]; then
    version="$(mise_installed_version "$tool" || true)"
    source_label="not on PATH -- carried over from mise"
  fi

  if [[ -n "$version" ]]; then
    FOUND_TOOLS+=("$tool")
    FOUND_VERSIONS+=("$version")
    printf '    %-8s %-10s (%s)\n' "$tool" "$version" "$source_label"
  else
    printf '    %-8s %s\n' "$tool" "(not installed -- skipping)"
  fi
done

if [[ ${#FOUND_TOOLS[@]} -eq 0 ]]; then
  echo "ERROR: probed every tool and found none installed."
  echo "       That is almost certainly a broken PATH rather than an empty machine."
  exit 1
fi

# ---------------------------------------------------------------------------
# The legacy pin file
# ---------------------------------------------------------------------------

# ~/.tool-versions is read by mise as a global config, so a stale pin there
# silently overrides the config.toml written below. Report it rather than
# deleting it -- asdf may still be reading the same file.
if [[ -f "$LEGACY_TOOL_VERSIONS" ]]; then
  echo ""
  echo "${BLUE}==>${RESET} ${BOLD}Legacy ~/.tool-versions found${RESET}"
  while IFS= read -r line; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    pin_tool="${line%% *}"
    pin_version="${line##* }"

    # Compare each pin against what is actually running, since that mismatch is
    # the whole reason this file is reported instead of trusted.
    live=""
    for i in "${!FOUND_TOOLS[@]}"; do
      # `nodejs` is asdf's old name for the node plugin; mise renames it to
      # `node`, which is why this file can look unrelated to its own output.
      probe_name="$pin_tool"
      [[ "$probe_name" == "nodejs" ]] && probe_name="node"
      if [[ "${FOUND_TOOLS[$i]}" == "$probe_name" ]]; then
        live="${FOUND_VERSIONS[$i]}"
        break
      fi
    done

    if [[ -n "$live" && "$live" != "$pin_version" ]]; then
      echo "    ${YELLOW}STALE${RESET} $pin_tool pinned $pin_version, but $live is live"
    else
      echo "    $pin_tool $pin_version"
    fi
  done < "$LEGACY_TOOL_VERSIONS"

  next_step_note "Retire ~/.tool-versions -- mise reads it as global config and its pins override ~/.config/mise/config.toml."
  next_step "mv ~/.tool-versions ~/.tool-versions.bak"
fi

# ---------------------------------------------------------------------------
# Write the mise config
# ---------------------------------------------------------------------------

echo ""
echo "${BLUE}==>${RESET} ${BOLD}Writing $MISE_CONFIG${RESET}"

mkdir -p "$MISE_CONFIG_DIR"

# Build into a temp file so the comparison below is against a complete config,
# and a failure midway leaves the existing one untouched.
TMP_CONFIG="$(mktemp "${TMPDIR:-/tmp}/mise-config.XXXXXX")"
trap 'rm -f "$TMP_CONFIG"' EXIT

{
  echo "# Generated by scripts/install/install_mise.sh -- re-run it to refresh."
  echo "#"
  echo "# Versions were probed from the live toolchain at generation time, not"
  echo "# copied from ~/.tool-versions, then loosened to the major (or"
  echo "# major.minor) line so \`mise upgrade\` / \`mup\` can move within it."
  echo "# Edit freely; a re-run reports a diff rather than overwriting silently."
  echo ""
  echo "[tools]"
  for i in "${!FOUND_TOOLS[@]}"; do
    printf '%s = "%s"\n' "${FOUND_TOOLS[$i]}" \
      "$(pin_version "${FOUND_TOOLS[$i]}" "${FOUND_VERSIONS[$i]}")"
  done
} > "$TMP_CONFIG"

if [[ -f "$MISE_CONFIG" ]] && diff -q "$TMP_CONFIG" "$MISE_CONFIG" > /dev/null 2>&1; then
  echo "    SKIP: already current"
elif [[ -f "$MISE_CONFIG" ]]; then
  # An existing config is hand-editable, so a re-run that would change it shows
  # the diff and leaves it alone. Overwriting here is how a generator eats a
  # pin someone set on purpose.
  echo "    ${YELLOW}DIFFERS${RESET} from the probed toolchain:"
  diff "$MISE_CONFIG" "$TMP_CONFIG" | sed 's/^/      /' || true
  echo "    Left your config in place -- it may hold deliberate pins."
  next_step_note "Review the diff above, then overwrite if you want the probed versions:"
  next_step "cp '$TMP_CONFIG' '$MISE_CONFIG'"
  # Keep the temp file around for that command to work after this script exits.
  trap - EXIT
else
  cp "$TMP_CONFIG" "$MISE_CONFIG"
  echo "    Wrote ${#FOUND_TOOLS[@]} tool(s)"
  next_step_note "Install the runtimes mise now manages (downloads them; takes a while):"
  next_step "mise install"
fi

# ---------------------------------------------------------------------------
# Activate mise in the shell RC
# ---------------------------------------------------------------------------

echo ""
if [[ -z "$SHELL_RC" ]]; then
  echo "${BLUE}==>${RESET} ${BOLD}WARN: unsupported shell '$SHELL_NAME' -- not editing any RC file${RESET}"
  next_step_note "Nothing activates mise under $SHELL_NAME -- add its hook to your shell's config. See https://mise.jdx.dev/getting-started.html"
  next_steps_render
  exit 0
fi

echo "${BLUE}==>${RESET} ${BOLD}Activating mise in $SHELL_RC${RESET} (shell: $SHELL_NAME)"

ACTIVATE_BLOCK="$BEGIN_MARK
eval \"\$(mise activate $SHELL_NAME)\"
$END_MARK"

if [[ -f "$SHELL_RC" ]] && grep -qF "$BEGIN_MARK" "$SHELL_RC"; then
  # Replace the whole marked block rather than appending a second one, so a
  # changed hook converges instead of stacking two evals.
  #
  # `\|...|` addresses rather than `/.../`: the markers contain a path, and
  # its slashes would end a /-delimited address early.
  existing="$(sed -n "\|^${BEGIN_MARK}\$|,\|^${END_MARK}\$|p" "$SHELL_RC")"
  if [[ "$existing" == "$ACTIVATE_BLOCK" ]]; then
    echo "    SKIP: already activated"
  else
    sed -i.bak "\|^${BEGIN_MARK}\$|,\|^${END_MARK}\$|d" "$SHELL_RC"
    printf '%s\n' "$ACTIVATE_BLOCK" >> "$SHELL_RC"
    echo "    Updated the mise block (previous $SHELL_RC saved as $SHELL_RC.bak)"
    next_step "source $SHELL_RC"
  fi
else
  printf '\n%s\n' "$ACTIVATE_BLOCK" >> "$SHELL_RC"
  echo "    Added the mise activation block"
  next_step "source $SHELL_RC"
fi

shell_rc_warn_login_profile "mise"

# mise activates by prepending its shims to PATH, so whichever manager's PATH
# entry is set up *later* wins. Under bash that ordering spans two files --
# .bashrc (where the block above landed) and .bash_profile (which a login shell
# reads instead) -- and this is the single most likely reason a correct install
# appears to do nothing.
if [[ "$SHELL_NAME" == "bash" && -f "$HOME/.bash_profile" ]]; then
  if grep -qE '^[^#]*(nvm\.sh|rbenv init|pyenv init|asdf\.sh|jenv init)' "$HOME/.bash_profile"; then
    echo ""
    echo "    ${YELLOW}WARN${RESET} ~/.bash_profile still activates another version manager."
    echo "         A login shell reads it, so that manager can win PATH over mise."
    next_step_note "Comment out the old version-manager lines in ~/.bash_profile (nvm, rbenv, pyenv, asdf) -- mise cannot win PATH while they run."
  fi
fi

# ---------------------------------------------------------------------------
# Report every other manager found
# ---------------------------------------------------------------------------

echo ""
echo "${BLUE}==>${RESET} ${BOLD}Other package and version managers on this machine${RESET}"

# Reported, never touched. The point is a migration checklist you can work
# through, not an automated purge -- see the header.
#
# Callers pass a real path; the $HOME prefix is abbreviated to ~ here, for
# display only. Done in one place rather than by passing literal "~/.nvm"
# strings in, which reads as a path bug at every call site (and is one, if
# anything ever tries to open the value).
report_manager() {
  local name="$1" path="$2" note="$3"
  local shown="$path"
  # Plain string compare and rebuild rather than ${path/#$HOME/~}: in that
  # form the ~ needs escaping to survive the expansion, and the escape itself
  # then prints ("\~/.nvm").
  [[ "$shown" == "$HOME"/* ]] && shown="~${shown#"$HOME"}"
  printf '    %-9s %-28s %s\n' "$name" "$shown" "$note"
}

found_any=0

# Version managers mise is meant to replace. Each is checked as a directory as
# well as a command, since nvm and rbenv are shell functions under some setups
# and so never appear in `command -v` from a non-interactive script.
if [[ -d "$HOME/.nvm" ]]; then
  report_manager "nvm" "$HOME/.nvm" "superseded by mise (node)"
  found_any=1
fi
if [[ -d "$HOME/.rbenv" ]]; then
  report_manager "rbenv" "$HOME/.rbenv" "superseded by mise (ruby)"
  found_any=1
fi
if [[ -d "$HOME/.asdf" ]] || command -v asdf > /dev/null 2>&1; then
  report_manager "asdf" "$HOME/.asdf" "superseded by mise (shares ~/.tool-versions)"
  found_any=1
fi
if [[ -d "$HOME/.pyenv" ]]; then
  report_manager "pyenv" "$HOME/.pyenv" "superseded by mise (python)"
  found_any=1
fi
if [[ -d "$HOME/.jenv" ]]; then
  report_manager "jenv" "$HOME/.jenv" "superseded by mise (java)"
  found_any=1
fi
if [[ -d "$HOME/.volta" ]]; then
  report_manager "volta" "$HOME/.volta" "superseded by mise (node)"
  found_any=1
fi
if [[ -d "$HOME/.rustup" ]] || [[ -d "$HOME/.cargo" ]]; then
  report_manager "rustup" "$HOME/.rustup" "KEEP -- mise defers to rustup for rust"
  found_any=1
fi

if (( found_any == 1 )); then
  next_step_note "Retire the superseded managers above once 'mise doctor' is clean. Keep rustup."
fi

# System package managers. Not superseded by mise at all -- they install
# applications and libraries, not language runtimes -- so they are listed to
# show what else owns part of PATH, which is what makes a runtime migration
# look broken when it is not.
echo ""
echo "    ${BOLD}System managers${RESET} (mise does not replace these)"

command -v brew > /dev/null 2>&1 &&
  report_manager "brew" "$(command -v brew)" "casks + libraries; may also own runtimes"
command -v port > /dev/null 2>&1 &&
  report_manager "port" "$(command -v port)" "MacPorts -- separate /opt/local prefix"
command -v nix > /dev/null 2>&1 &&
  report_manager "nix" "$(command -v nix)" "own store and profile"
command -v choco > /dev/null 2>&1 &&
  report_manager "choco" "$(command -v choco)" "Chocolatey (Windows)"
command -v scoop > /dev/null 2>&1 &&
  report_manager "scoop" "$(command -v scoop)" "Scoop (Windows)"
command -v winget > /dev/null 2>&1 &&
  report_manager "winget" "$(command -v winget)" "winget (Windows)"
command -v apt > /dev/null 2>&1 &&
  report_manager "apt" "$(command -v apt)" "Debian/Ubuntu system packages"
command -v dnf > /dev/null 2>&1 &&
  report_manager "dnf" "$(command -v dnf)" "Fedora system packages"
command -v pacman > /dev/null 2>&1 &&
  report_manager "pacman" "$(command -v pacman)" "Arch system packages"

# Brew-installed runtimes specifically. These are the overlap that actually
# bites: brew's node/python/ruby sit in /opt/homebrew/bin, which is on PATH
# independently of mise, so they shadow mise's shims depending on ordering.
if command -v brew > /dev/null 2>&1; then
  brew_runtimes="$(
    brew list --formula --versions 2>/dev/null |
      grep -iE '^(node|python|ruby|go|rust|openjdk|java|php|deno|bun|elixir|erlang|lua|perl|zig)[@ ]' || true
  )"
  if [[ -n "$brew_runtimes" ]]; then
    echo ""
    echo "    ${BOLD}${YELLOW}Brew formulae that duplicate mise-managed runtimes${RESET}"
    printf '%s\n' "$brew_runtimes" | sed 's/^/      /'
    next_step_note "These brew runtimes shadow mise's shims depending on PATH order. Remove them once mise is working: brew uninstall <formula>"
  fi
fi

# Rust is the one tool asked for that mise does not really want to own.
if command -v rustup > /dev/null 2>&1 || [[ -d "$HOME/.rustup" ]]; then
  next_step_note "Note: mise defers to rustup for rust (it reports rust as a symlink, not a managed version). Keeping rustup is the documented setup."
fi

# ---------------------------------------------------------------------------

echo ""
if next_steps_pending; then
  echo "${BLUE}==>${RESET} ${BOLD}Done.${RESET} Config and activation are on disk, but ${BOLD}this shell${RESET} has not picked them up yet."
  next_step_aside "(Or just open a new terminal, then run 'mise doctor'.)"
else
  echo "${BLUE}==>${RESET} ${BOLD}Done.${RESET} Already current -- nothing to do."
fi

next_steps_render
