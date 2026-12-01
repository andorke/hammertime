# HammertimeCLI

Command-line entrypoint (`hammer`) for emitting agent lifecycle events, running hook adapters, installing hooks, and triggering Hammertime workspace actions.

## Antigravity Hooks
- Usage text documents `hook <claude|agy|codex> [--session <uuid>] [--socket <path>]` and `install-hooks <claude|agy|codex> [--uninstall]`.
- `hammer hook agy [--session <uuid>] [--socket <path>]` reads stdin once, computes `AgyHookMapper.stdoutResponse(for:)`, sends any mapped `ControlAgentEvent` from `AgyHookMapper.mapHookPayload(_:sessionID:)` to `--socket` or `HAMMERTIME_SOCKET` (without default socket symlink fallback, `1.0` s timeout, ignoring send errors), always prints the JSON response (`{"decision":"allow"}` for `PreToolUse`, `{}` otherwise including empty or malformed input or missing `HAMMERTIME_SOCKET`) to stdout, and always exits `0` because `agy` requires valid JSON stdout on every hook call even outside Hammertime.
- `hammer install-hooks agy [--uninstall]` calls `AgyHooksInstaller.install(hammerExecutablePath:)` (using the resolved executable path) or `AgyHooksInstaller.uninstall()` on `~/.gemini/config/hooks.json`, printing a confirmation message and exiting `0` on success or writing errors to stderr and exiting `1` on failure.

## Codex Hooks
- `hammer hook codex [--session <uuid>] [--socket <path>]` resolves `--socket` or `HAMMERTIME_SOCKET` (without default socket symlink fallback), exits `0` silently when no socket is set, otherwise reads stdin once, maps the payload via `CodexHookMapper.mapHookPayload(_:sessionID:)`, sends any resulting `ControlAgentEvent` with a `1.0` s timeout ignoring send errors, prints nothing to stdout, and exits `0` (Codex treats exit `0` with empty stdout as allow/continue).
- `hammer install-hooks codex [--uninstall]` resolves the hooks file via `CodexHooksInstaller.hooksURL(environment:)` (`$CODEX_HOME/hooks.json` or `~/.codex/hooks.json`) and calls `CodexHooksInstaller.install(hooksURL:hammerExecutablePath:)` (using the resolved executable path) or `CodexHooksInstaller.uninstall(hooksURL:)`, printing a confirmation message and exiting `0` on success or writing errors to stderr and exiting `1` on failure.

## Socket Resolution
- `HammertimeCLI` resolves sockets for all socket-communicating subcommands (`event`, `hook`, `open`, `open-stage`, `diff`, `notify`) through `HammertimeCLIParser.resolveSocketPath(for:environment:)`, ensuring `event` and `hook <claude|agy|codex>` never fall back to the default control socket symlink (`hammertime.sock`) while `open`, `open-stage`, `diff`, and `notify` do.
- `hammer open-stage <url-or-path> [--tab preview|diff|source|web] [--session <uuid>]` validates targets via `StageTargetValidator` (resolving relative paths against `currentDirectory`, allowing `http`, `https`, and local file paths, and rejecting `javascript:`/`data:`/unsafe inputs with non-zero exit) before sending `ControlRequest.openStage` (`cmd = "open_stage"`).
