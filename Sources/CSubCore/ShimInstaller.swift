import Foundation

public enum ShimInstaller {
    public static let shimMarker = "csub-claude-shim"
    public static let codexShimMarker = "csub-codex-shim"

    public struct ShimStatus: Codable, Equatable, Sendable {
        public let shimPath: String
        public let shimInstalled: Bool
        public let realClaudePath: String?
        public let claudeVersion: String?
        public let supportsRateLimits: Bool
        public let shimFirstOnPath: Bool
        public let t3CodeBinaryPath: String?
        public let t3CodePointsToShim: Bool?
        public let codexShimInstalled: Bool
        public let realCodexPath: String?
    }


    /// Shell functions both launchers use for project pins (`csub pin`, `ProjectPins`): after a
    /// call to `csub_find_pin <pins file>`, `PIN_ID` and `PIN_DIR` name the pinned account of the
    /// current folder, or of the main checkout when the folder is a git worktree. A call to
    /// `csub_find_route <pin-routes file>` then names the account the rules moved that project to
    /// while its own is out (`ROUTE_ID`, `ROUTE_DIR`) and the one for its Fable sessions.
    static let pinLookupScript = """
        # Project pins (csub pin): <folder>TAB<profile id>TAB<account folder> per line, longest first.
        CSUB_TAB="$(printf '\\t')"
        PIN_ID=""
        PIN_DIR=""
        PIN_FOLDER=""
        csub_pin_in() {
          while IFS="$CSUB_TAB" read -r csub_pin_folder csub_pin_id csub_pin_dir; do
            [ -n "$csub_pin_folder" ] || continue
            case "$2/" in
              "$csub_pin_folder"/*) PIN_ID="$csub_pin_id"; PIN_DIR="$csub_pin_dir"; PIN_FOLDER="$csub_pin_folder"; return 0 ;;
            esac
          done < "$1"
          return 1
        }
        # Pinned projects whose account ran out (csub rules):
        # <folder>TAB<account id>TAB<its folder>TAB<Fable account id>TAB<its folder> per line.
        ROUTE_ID=""
        ROUTE_DIR=""
        ROUTE_FABLE_ID=""
        ROUTE_FABLE_DIR=""
        csub_find_route() {
          [ -n "$PIN_FOLDER" ] || return 0
          [ -s "$1" ] || return 0
          while IFS="$CSUB_TAB" read -r csub_route_folder csub_route_id csub_route_dir csub_route_fable_id csub_route_fable_dir; do
            [ "$csub_route_folder" = "$PIN_FOLDER" ] || continue
            ROUTE_ID="$csub_route_id"
            ROUTE_DIR="$csub_route_dir"
            ROUTE_FABLE_ID="$csub_route_fable_id"
            ROUTE_FABLE_DIR="$csub_route_fable_dir"
            return 0
          done < "$1"
          return 0
        }
        # A git worktree's .git file says: gitdir: <main checkout>/.git/worktrees/<name>
        csub_main_checkout() {
          csub_d="$1"
          while [ -n "$csub_d" ] && [ "$csub_d" != "/" ]; do
            if [ -e "$csub_d/.git" ]; then
              [ -f "$csub_d/.git" ] || return 1
              csub_gd="$(sed -n 's/^gitdir: //p' "$csub_d/.git" 2>/dev/null | head -n 1)"
              case "$csub_gd" in
                */.git/worktrees/*) (cd "$csub_d" 2>/dev/null && cd "${csub_gd%%/.git/worktrees/*}" 2>/dev/null && pwd -P); return $? ;;
              esac
              return 1
            fi
            csub_d="${csub_d%/*}"
          done
          return 1
        }
        csub_find_pin() {
          [ -s "$1" ] || return 0
          csub_here="$(pwd -P 2>/dev/null || printf '%s' "${PWD:-}")"
          [ -n "$csub_here" ] || return 0
          csub_pin_in "$1" "$csub_here" && return 0
          csub_main="$(csub_main_checkout "$csub_here" || true)"
          [ -n "$csub_main" ] && csub_pin_in "$1" "$csub_main" && return 0
          return 0
        }
        """

    /// The `codex` launcher: reads `active-codex(-dir)`, sets `CODEX_HOME` unless it is already set
    /// or the account is `~/.codex` itself, notes the session and execs the real Codex CLI.
    public static func codexShimScript() -> String {
        return """
        #!/bin/sh
        # \(codexShimMarker) — thin PATH shim for switching OpenAI (ChatGPT) accounts in Codex.
        # Reads ~/.config/csub/active-codex(-dir), sets CODEX_HOME unless already set,
        # and execs the real unmodified codex binary. No token reads, no API calls, no proxy.
        set -eu

        SELF_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
        SELF_PATH="$SELF_DIR/$(basename -- "$0")"

        is_shim_file() {
          [ "$1" = "$SELF_PATH" ] && return 0
          [ "$1" -ef "$SELF_PATH" ] 2>/dev/null && return 0
          head -n 5 "$1" 2>/dev/null | grep -q "\(codexShimMarker)" && return 0
          return 1
        }

        REAL_CODEX=""
        if [ -n "${CSUB_REAL_CODEX:-}" ] && [ -x "${CSUB_REAL_CODEX}" ] && ! is_shim_file "${CSUB_REAL_CODEX}"; then
          REAL_CODEX="${CSUB_REAL_CODEX}"
        fi
        if [ -z "$REAL_CODEX" ]; then
          OLD_IFS="$IFS"
          IFS=":"
          for dir in ${PATH:-}; do
            [ -z "$dir" ] && continue
            cand="$dir/codex"
            if [ -x "$cand" ] && [ ! -d "$cand" ] && ! is_shim_file "$cand"; then
              REAL_CODEX="$cand"
              break
            fi
          done
          IFS="$OLD_IFS"
        fi
        if [ -z "$REAL_CODEX" ]; then
          for cand in "$HOME/.local/bin/codex" "/opt/homebrew/bin/codex" "/usr/local/bin/codex"; do
            if [ -x "$cand" ] && [ ! -d "$cand" ] && ! is_shim_file "$cand"; then
              REAL_CODEX="$cand"
              break
            fi
          done
        fi
        if [ -z "$REAL_CODEX" ]; then
          echo "csub shim error: could not find real 'codex' binary on PATH or standard install paths." >&2
          exit 127
        fi

        CONFIG_ROOT="${CSUB_CONFIG_DIR:-$HOME/.config/csub}"
        # Off (S8 was quit, or `csub off`): start codex as if csub were not installed.
        if [ -e "$CONFIG_ROOT/off" ]; then
          exec "$REAL_CODEX" "$@"
        fi
        SESSION_PROFILE=""
        SESSION_PINNED=""
        \(pinLookupScript)
        # Commands that set an account up start no session: they use the pinned account itself.
        case "${1:-}" in
          --version|-V|--help|-h|help|login|logout|mcp|completion|update|doctor|features|debug|sandbox|apply|plugin) CSUB_SESSION="" ;;
          *) CSUB_SESSION="yes" ;;
        esac
        # A pinned project keeps its own account, whatever account is selected. While that account
        # is out, the rules name the one its sessions use meanwhile (pin-routes-codex).
        if [ -z "${CODEX_HOME:-}" ]; then
          csub_find_pin "$CONFIG_ROOT/pins-codex"
          if [ -n "$PIN_ID" ] && [ -n "$PIN_DIR" ]; then
            if [ -n "$CSUB_SESSION" ]; then
              csub_find_route "$CONFIG_ROOT/pin-routes-codex"
              if [ -n "$ROUTE_ID" ] && [ -n "$ROUTE_DIR" ]; then
                PIN_ID="$ROUTE_ID"
                PIN_DIR="$ROUTE_DIR"
              fi
            fi
            SESSION_PROFILE="$PIN_ID"
            SESSION_PINNED="pinned"
            if [ "$PIN_DIR" != "$HOME/.codex" ] && [ "$PIN_DIR" != "$HOME/.codex/" ]; then
              export CODEX_HOME="$PIN_DIR"
            fi
          fi
        fi
        if [ -z "${CODEX_HOME:-}" ] && [ -z "$SESSION_PROFILE" ] && [ -r "$CONFIG_ROOT/active-codex" ]; then
          ACTIVE_ID="$(tr -d '\\r\\n ' < "$CONFIG_ROOT/active-codex")"
          TARGET_DIR=""
          if [ -r "$CONFIG_ROOT/active-codex-dir" ]; then
            TARGET_DIR="$(tr -d '\\r\\n' < "$CONFIG_ROOT/active-codex-dir")"
          fi
          if [ -n "$ACTIVE_ID" ] && [ -n "$TARGET_DIR" ]; then
            SESSION_PROFILE="$ACTIVE_ID"
            if [ "$TARGET_DIR" != "$HOME/.codex" ] && [ "$TARGET_DIR" != "$HOME/.codex/" ]; then
              export CODEX_HOME="$TARGET_DIR"
            fi
          fi
        fi

        # Note which account this session starts on; the pid survives the exec below.
        if [ -n "$SESSION_PROFILE" ] && [ -n "$CSUB_SESSION" ]; then
          mkdir -p "$CONFIG_ROOT/sessions" 2>/dev/null \\
            && printf '%s\\n%s\\n%s\\n' "$SESSION_PROFILE" "$SESSION_PINNED" "$(pwd -P 2>/dev/null || true)" > "$CONFIG_ROOT/sessions/$$" 2>/dev/null || true
        fi

        exec "$REAL_CODEX" "$@"
        """ + "\n"
    }

    @discardableResult
    public static func installCodexShim(paths: CSubPaths = .live()) throws -> URL {
        let target = paths.shimExecutable(for: .codex)
        try AtomicFile.writeString(codexShimScript(), to: target, permissions: 0o755)
        return target
    }

    public static func shimScript(defaultCsubPath: String? = nil) -> String {
        let embeddedCsubLiteral = defaultCsubPath.flatMap { $0.isEmpty ? nil : TerminalApp.shellQuote($0) } ?? "''"
        return """
        #!/bin/sh
        # \(shimMarker) — thin PATH shim for Claude Code multi-subscription switching.
        # Reads ~/.config/csub/active(-dir), sets CLAUDE_CONFIG_DIR unless already set,
        # and execs the real unmodified claude binary.
        # Zero OAuth scraping, zero API polling, zero proxying.
        set -eu

        CSUB_SHIM_MARKER="\(shimMarker)"
        SELF_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
        SELF_PATH="$SELF_DIR/$(basename -- "$0")"

        is_shim_file() {
          [ "$1" = "$SELF_PATH" ] && return 0
          [ "$1" -ef "$SELF_PATH" ] 2>/dev/null && return 0
          if head -n 5 "$1" 2>/dev/null | grep -q "$CSUB_SHIM_MARKER"; then
            return 0
          fi
          return 1
        }

        REAL_CLAUDE=""
        if [ -n "${CSUB_REAL_CLAUDE:-}" ] && [ -x "${CSUB_REAL_CLAUDE}" ] && ! is_shim_file "${CSUB_REAL_CLAUDE}"; then
          REAL_CLAUDE="${CSUB_REAL_CLAUDE}"
        fi

        if [ -z "$REAL_CLAUDE" ]; then
          OLD_IFS="$IFS"
          IFS=":"
          for dir in ${PATH:-}; do
            [ -z "$dir" ] && continue
            cand="$dir/claude"
            if [ -x "$cand" ] && [ ! -d "$cand" ] && ! is_shim_file "$cand"; then
              REAL_CLAUDE="$cand"
              break
            fi
          done
          IFS="$OLD_IFS"
        fi

        if [ -z "$REAL_CLAUDE" ]; then
          for cand in "$HOME/.local/bin/claude" "/opt/homebrew/bin/claude" "/usr/local/bin/claude"; do
            if [ -x "$cand" ] && [ ! -d "$cand" ] && ! is_shim_file "$cand"; then
              REAL_CLAUDE="$cand"
              break
            fi
          done
        fi

        if [ -z "$REAL_CLAUDE" ]; then
          echo "csub shim error: could not find real 'claude' binary on PATH or standard install paths." >&2
          exit 127
        fi

        CONFIG_ROOT="${CSUB_CONFIG_DIR:-$HOME/.config/csub}"
        # Off (S8 was quit, or `csub off`): start claude as if csub were not installed.
        if [ -e "$CONFIG_ROOT/off" ]; then
          exec "$REAL_CLAUDE" "$@"
        fi
        SESSION_PROFILE=""
        SESSION_PINNED=""
        \(pinLookupScript)
        # Commands that set an account up start no session: they use the pinned account itself.
        case "${1:-}" in
          --version|-v|--help|-h|auth|mcp|doctor|update|install|plugin|config|setup-token) CSUB_SESSION="" ;;
          *) CSUB_SESSION="yes" ;;
        esac

        # Inspect --model <id>, --model=<id> or ANTHROPIC_MODEL without mutating "$@" or spawning subshells.
        REQUESTED_MODEL=""
        csub_find_model() {
          csub_prev=""
          for csub_arg in "$@"; do
            if [ "$csub_prev" = "--model" ]; then
              REQUESTED_MODEL="$csub_arg"
              return 0
            fi
            case "$csub_arg" in
              --model=*)
                REQUESTED_MODEL="${csub_arg#--model=}"
                return 0
                ;;
              --model)
                csub_prev="--model"
                ;;
              --)
                break
                ;;
              *)
                csub_prev=""
                ;;
            esac
          done
          if [ -z "$REQUESTED_MODEL" ] && [ -n "${ANTHROPIC_MODEL:-}" ]; then
            REQUESTED_MODEL="$ANTHROPIC_MODEL"
          fi
        }

        # A pinned project keeps its own account, whatever account is selected. While that account
        # is out, the rules name the one its sessions use meanwhile, and the one for Fable sessions
        # when the account in use is out of Fable only (pin-routes).
        if [ -z "${CLAUDE_CONFIG_DIR:-}" ]; then
          csub_find_pin "$CONFIG_ROOT/pins"
          if [ -n "$PIN_ID" ] && [ -n "$PIN_DIR" ]; then
            if [ -n "$CSUB_SESSION" ]; then
              csub_find_route "$CONFIG_ROOT/pin-routes"
              if [ -n "$ROUTE_ID" ] && [ -n "$ROUTE_DIR" ]; then
                PIN_ID="$ROUTE_ID"
                PIN_DIR="$ROUTE_DIR"
                if [ -n "$ROUTE_FABLE_ID" ] && [ -n "$ROUTE_FABLE_DIR" ] && [ "$ROUTE_FABLE_ID" != "$ROUTE_ID" ]; then
                  csub_find_model "$@"
                  case "$REQUESTED_MODEL" in
                    *[Ff][Aa][Bb][Ll][Ee]*)
                      PIN_ID="$ROUTE_FABLE_ID"
                      PIN_DIR="$ROUTE_FABLE_DIR"
                      ;;
                  esac
                fi
              fi
            fi
            SESSION_PROFILE="$PIN_ID"
            SESSION_PINNED="pinned"
            if [ "$PIN_DIR" != "$HOME/.claude" ] && [ "$PIN_DIR" != "$HOME/.claude/" ]; then
              export CLAUDE_CONFIG_DIR="$PIN_DIR"
            fi
          fi
        fi

        if [ -z "${CLAUDE_CONFIG_DIR:-}" ] && [ -z "$SESSION_PROFILE" ]; then
          ACTIVE_ID=""
          TARGET_DIR=""
          # When Fable is routed to a separate account, send Fable sessions there while regular
          # models stay on `active`. Pinned projects and explicit CLAUDE_CONFIG_DIR win above.
          if [ "${1:-}" != "auth" ] && [ -r "$CONFIG_ROOT/active-fable" ] && [ -r "$CONFIG_ROOT/active-fable-dir" ]; then
            csub_find_model "$@"
            case "$REQUESTED_MODEL" in
              *[Ff][Aa][Bb][Ll][Ee]*)
                ACTIVE_ID="$(tr -d '\\r\\n ' < "$CONFIG_ROOT/active-fable")"
                TARGET_DIR="$(tr -d '\\r\\n' < "$CONFIG_ROOT/active-fable-dir")"
                ;;
            esac
          fi
          if [ -z "$ACTIVE_ID" ] || [ -z "$TARGET_DIR" ]; then
            ACTIVE_ID=""
            TARGET_DIR=""
            if [ -r "$CONFIG_ROOT/active" ]; then
              ACTIVE_ID="$(tr -d '\\r\\n ' < "$CONFIG_ROOT/active")"
            fi
            if [ -n "$ACTIVE_ID" ]; then
              # `csub switch` writes the active profile's folder next to `active`.
              if [ -r "$CONFIG_ROOT/active-dir" ]; then
                TARGET_DIR="$(tr -d '\\r\\n' < "$CONFIG_ROOT/active-dir")"
              fi
              if [ -z "$TARGET_DIR" ]; then
                PROFILES_ROOT="${CSUB_PROFILES_DIR:-$HOME/.claude-profiles}"
                if [ -d "$PROFILES_ROOT/$ACTIVE_ID" ]; then
                  TARGET_DIR="$PROFILES_ROOT/$ACTIVE_ID"
                else
                  CSUB_BIN="$(command -v csub 2>/dev/null || true)"
                  EMBEDDED_CSUB=\(embeddedCsubLiteral)
                  if [ -z "$CSUB_BIN" ] && [ -n "$EMBEDDED_CSUB" ] && [ -x "$EMBEDDED_CSUB" ]; then
                    CSUB_BIN="$EMBEDDED_CSUB"
                  fi
                  if [ -z "$CSUB_BIN" ] && [ -x "$HOME/.local/bin/csub" ]; then
                    CSUB_BIN="$HOME/.local/bin/csub"
                  fi
                  if [ -n "$CSUB_BIN" ]; then
                    TARGET_DIR="$("$CSUB_BIN" resolve-dir "$ACTIVE_ID" 2>/dev/null || true)"
                  fi
                fi
              fi
            fi
          fi

          if [ -n "$ACTIVE_ID" ] && [ -n "$TARGET_DIR" ]; then
            SESSION_PROFILE="$ACTIVE_ID"
            DEFAULT_CLAUDE_DIR="$HOME/.claude"
            if [ "$TARGET_DIR" != "$DEFAULT_CLAUDE_DIR" ] && [ "$TARGET_DIR" != "$DEFAULT_CLAUDE_DIR/" ]; then
              export CLAUDE_CONFIG_DIR="$TARGET_DIR"
            fi
          fi
        fi

        # Note which account this session starts on, so the menu bar can show what is
        # still running where. The pid survives the exec below.
        if [ -n "$SESSION_PROFILE" ] && [ -n "$CSUB_SESSION" ]; then
          mkdir -p "$CONFIG_ROOT/sessions" 2>/dev/null \\
            && printf '%s\\n%s\\n%s\\n' "$SESSION_PROFILE" "$SESSION_PINNED" "$(pwd -P 2>/dev/null || true)" > "$CONFIG_ROOT/sessions/$$" 2>/dev/null || true
        fi

        # `claude auth login` signs in whichever folder this shell resolves to: a pinned project's
        # account, else the selected one. Run outside the pinned folder it replaces the selected
        # account's login (2026-11-25), so say which account it is and how to pick another.
        if [ "${1:-}" = "auth" ] && { [ "${2:-}" = "login" ] || [ "${2:-}" = "logout" ]; }; then
          if [ "$2" = "login" ]; then csub_verb="Signing in"; else csub_verb="Signing out"; fi
          if [ -n "$SESSION_PROFILE" ]; then
            printf 'csub: %s account "%s" (%s).\\n' "$csub_verb" "$SESSION_PROFILE" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" >&2
          else
            printf 'csub: %s the Claude folder %s.\\n' "$csub_verb" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" >&2
          fi
          printf 'csub: For another account, press Ctrl-C and run: csub login <account>\\n' >&2
        fi

        exec "$REAL_CLAUDE" "$@"
        """ + "\n"
    }

    public static func isShimFile(at path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path),
              let handle = FileHandle(forReadingAtPath: path) else {
            return false
        }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 512)) ?? Data()
        guard let text = String(data: prefix, encoding: .utf8) else { return false }
        return text.contains(shimMarker) || text.contains(codexShimMarker)
    }

    public static func findRealClaudeBinary(
        paths: CSubPaths = .live(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        findRealBinary(named: "claude", override: "CSUB_REAL_CLAUDE", paths: paths, environment: environment)
    }

    public static func findRealCodexBinary(
        paths: CSubPaths = .live(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        findRealBinary(named: "codex", override: "CSUB_REAL_CODEX", paths: paths, environment: environment)
    }

    /// The first executable called `name` on PATH (then in the usual install folders) that is not a csub launcher.
    static func findRealBinary(
        named name: String,
        override overrideKey: String,
        paths: CSubPaths,
        environment: [String: String]
    ) -> String? {
        if let override = environment[overrideKey], !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override),
           !isShimFile(at: override) {
            return override
        }

        let pathEnv = environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":").map(String.init) where !dir.isEmpty {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir),
               !isDir.boolValue,
               FileManager.default.isExecutableFile(atPath: candidate),
               !isShimFile(at: candidate) {
                return candidate
            }
        }

        let fallbacks = [
            paths.homeDirectory.appendingPathComponent(".local/bin/\(name)").path,
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
        ]
        for candidate in fallbacks {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir),
               !isDir.boolValue,
               FileManager.default.isExecutableFile(atPath: candidate),
               !isShimFile(at: candidate) {
                return candidate
            }
        }
        return nil
    }

    @discardableResult
    public static func installShim(
        paths: CSubPaths = .live(),
        csubExecutablePath: String? = nil
    ) throws -> URL {
        let script = shimScript(defaultCsubPath: csubExecutablePath)
        try AtomicFile.writeString(script, to: paths.shimExecutable, permissions: 0o755)
        return paths.shimExecutable
    }

    public static func uninstallShim(paths: CSubPaths = .live()) throws -> Bool {
        guard FileManager.default.fileExists(atPath: paths.shimExecutable.path) else {
            return false
        }
        guard isShimFile(at: paths.shimExecutable.path) else {
            throw CSubError.ioError("Refusing to delete \(paths.shimExecutable.path): file is not a csub shim.")
        }
        try FileManager.default.removeItem(at: paths.shimExecutable)
        return true
    }

    public static func detectClaudeVersion(realClaudePath: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: realClaudePath)
        process.arguments = ["--version"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }

    public static func versionSupportsRateLimits(_ versionString: String?) -> Bool {
        guard let versionString else { return false }
        // Parse leading semver like "2.1.329 (Claude Code)" -> (2, 1, 329)
        let tokens = versionString.split(whereSeparator: { !$0.isNumber && $0 != "." })
        guard let first = tokens.first else { return false }
        let parts = first.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 3 else { return false }
        let (major, minor, patch) = (parts[0], parts[1], parts[2])
        if major != 2 { return major > 2 }
        if minor != 1 { return minor > 1 }
        return patch >= 80
    }

    public static func inspectT3CodeBinaryPath(paths: CSubPaths = .live()) -> String? {
        guard FileManager.default.fileExists(atPath: paths.t3SettingsFile.path),
              let data = try? Data(contentsOf: paths.t3SettingsFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let instances = root["providerInstances"] as? [String: Any],
              let claudeAgent = instances["claudeAgent"] as? [String: Any],
              let config = claudeAgent["config"] as? [String: Any],
              let binaryPath = config["binaryPath"] as? String else {
            return nil
        }
        return binaryPath
    }

    public static func status(
        paths: CSubPaths = .live(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ShimStatus {
        let shimInstalled = FileManager.default.isExecutableFile(atPath: paths.shimExecutable.path)
            && isShimFile(at: paths.shimExecutable.path)
        let realClaude = findRealClaudeBinary(paths: paths, environment: environment)
        let version = realClaude.flatMap { detectClaudeVersion(realClaudePath: $0) }
        let supports = versionSupportsRateLimits(version)

        let canonicalShim = CSubPaths.canonicalPath(paths.shimExecutable.path, home: paths.homeDirectory)
        var shimFirst = false
        let pathEnv = environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":").map(String.init) where !dir.isEmpty {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent("claude").path
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir),
               !isDir.boolValue,
               FileManager.default.isExecutableFile(atPath: candidate) {
                shimFirst = CSubPaths.canonicalPath(candidate, home: paths.homeDirectory) == canonicalShim
                break
            }
        }

        let t3Binary = inspectT3CodeBinaryPath(paths: paths)
        let t3PointsToShim: Bool? = t3Binary.map {
            CSubPaths.canonicalPath($0, home: paths.homeDirectory) == canonicalShim
        }

        let codexShim = paths.shimExecutable(for: .codex).path
        return ShimStatus(
            shimPath: paths.shimExecutable.path,
            shimInstalled: shimInstalled,
            realClaudePath: realClaude,
            claudeVersion: version,
            supportsRateLimits: supports,
            shimFirstOnPath: shimFirst,
            t3CodeBinaryPath: t3Binary,
            t3CodePointsToShim: t3PointsToShim,
            codexShimInstalled: FileManager.default.isExecutableFile(atPath: codexShim) && isShimFile(at: codexShim),
            realCodexPath: findRealCodexBinary(paths: paths, environment: environment)
        )
    }
}
