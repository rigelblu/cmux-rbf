# scrub-env.zsh — sourced by run-tests.sh's per-run script inside the "cm-142 tests" tab.
# Unsets every exported CMUX_* but the three kept ones, and every cmux_*, HERDR_*, CLAUDE_* and CLAUDECODE,
# so a test host started from this tab can't resolve this tab's pane (brief 16_verification).
for v in ${(k)parameters[(R)*export*]}; do
  case $v in
    CMUX_ZIG|CMUX_DEV_CODESIGN_IDENTITY|CMUX_TUI_CLIENT_LOCAL) ;;
    CMUX_*|cmux_*|HERDR_*|CLAUDE_*|CLAUDECODE) unset $v ;;
  esac
done
