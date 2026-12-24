# Changelog

## Unreleased

- **2026-12-24**:
  - License the app under the GNU General Public License version 3, and show it in About.
  - Correct the homepage and source code links in About.
- **2026-12-22**:
  - Record a downloaded cloud revision only after the settings are stored on the device, so a failed save can no longer lead to older settings replacing newer ones in the cloud.
  - Ask for the code shown in the browser to finish a passkey sign-in, so a passkey link sent to someone else cannot be used to sign in as them.
  - Stop the app from hanging at its first launch after a fresh install.
  - Keep AI output capture working in long sessions, and stop it when the request is cancelled.
  - Open file connections reliably, and notice a closed jump host connection instead of waiting on it.
  - Start tunnels and database forwards behind a jump host without probing the target directly.
  - Keep the local encryption key when the Keychain is temporarily unavailable, instead of replacing it.
  - Leave a disconnected terminal disconnected when its persistent session is ended.
  - Hide credentials inside URLs, Basic authorization headers and prefixed variable names from AI providers.
  - Show control characters in database results as escapes, and export whole numbers for ports and timeouts in the connections CSV.

- **2026-12-10**:
  - Update SwiftTerm to 1.99.6 and MariaDB Connector/C to 3.4.12.
  - Stop a multi-step action when one of its middle steps fails, and wait for its last command before reporting it finished.
  - Draw terminals with the GPU where Metal is available.

- **2026-12-03**:
  - Update SwiftTerm to 1.99.5 and MariaDB Connector/C to 3.4.11.

- **2026-11-29**:
  - Show a plus after the first host when a connection has multiple hosts.

- **2026-11-25**:
  - Update the SwiftTerm terminal library to version 1.99.4.
  - Display terminal connection-close times as YYYY-MM-DD HH:mm:ss.

- **2026-11-02**:
  - Run every result from semicolon-separated MySQL and MariaDB statements in the database terminal, including `\\G;` vertical output.

- **2026-10-30**:
  - Separate SSH terminal sessions, SFTP transfers, database forwards, and tunnel servers into focused source files.

- **2026-10-28**:
  - Keep output from post-connection actions visible while hiding KaiTerm's command wrapper and status marker.

- **2026-10-25**:
  - Avoid cloud sync conflicts caused by settings defaults added after the last sync.
  - Keep commands KaiTerm types for you (actions, AI assistant) out of the shell history on bash and zsh; the first one of a session may stay recorded on zsh.
  - Add a "Hide KaiTerm commands from shell history" terminal setting, on by default.
  - Replace the per-AI "Suppress commands from Bash history" setting with it.
  - Add a "Retain terminal history on reconnect" terminal setting; with it off, restarting an SSH connection clears the previous output.

- **2026-10-23**:
  - Document the future iPhone and iPad app, its development workflow, and its planned public release status.

- **2026-10-20**:
  - Hide keyboard shortcut bindings from iPhone and iPad settings.
  - Show only the first host in the connection list when a connection has several comma-separated hosts, as an IP address in full or a name without its domain.
  - Make all connection, automation, tunnel, Runbook, host failover, and AI features available for every iPhone and iPad user.
  - Give every signed-in account access to encrypted cloud sync, including its passphrase and configuration download/upload controls.
  - Show correct singular and plural counts on the home, runbook and automation lists, and use the right capitalization in empty automation lists such as "No AI".
  - Use correct singular and plural wording in backup restore and import messages.
  - Show the terminal tab bar only for clusters, so a single terminal opens without tabs and no longer lists other open terminals.

- **2026-10-19**:
  - Keep mobile warning acknowledgements on this device so they do not create unnecessary cloud sync revisions or conflicts.

- **2026-10-10**:
  - Show the Run card when an AI model writes its proposed command as JSON text instead of a tool call, as some Cloudflare Workers AI models do.
  - Add NVIDIA (Nemotron and other NVIDIA-hosted models) and Groq as AI providers.
  - Add Cloudflare Workers AI as an AI provider; it needs your Cloudflare account ID alongside the API token.
  - Add a Refresh button that loads the available models from the AI provider.

- **2026-10-08**:
  - Show a terminal's own title (set by the remote shell) on its tab.
  - Give a light haptic tap when a terminal bell rings.
  - Open only http, https and mailto links from terminal output.
  - Copy the selected terminal text for the AI assistant without touching the clipboard.
  - Make the floating terminal toolbar buttons at least 44 points.
  - Let VoiceOver move the floating terminal toolbar with swipe up and down.
  - Scale terminal toolbar and home icons with Dynamic Type.
  - Add VoiceOver labels to icon-only buttons.
  - Turn off autocorrect and auto capitalization in path, name, command and action fields.
  - Add a Done button above number pads and other keyboards in forms and settings.
  - Use consistent success and runbook status colors.
  - Treat backslashes in action folders like the desktop app.
  - Check open SSH connections when returning to the app and offer to reconnect if one has dropped.
  - Swipe from the left edge of a terminal to get the leave terminal prompt.
  - Keep the terminal prompt visible above the keyboard.
  - Edit file permissions in a sheet with a Done button above the number pad.
  - Use rounded corners that match the rest of the app on sync fields, runbook results and home icons.

- **2026-10-05**:
  - Open the simulator's own window with `devices://device/open` after the app launches (Xcode 27 has no Simulator.app).
  - Make the whole Open terminals row tappable, not just its icon and text, and show the terminal tab strip only for clusters and several terminals.
  - Run Fleet Runbooks with the shared engine the desktop and Android use; this app only connects to each host and runs the action.
  - Support explicit FTPS (AUTH TLS, certificate pinned like an SSH host key and checked by the host key checking setting, encrypted data connections) instead of refusing connections that require TLS, warn when an FTP connection is not encrypted, and add Rename and Permissions (chmod) to remote files for SFTP and FTP.
  - Run local (-L) and SOCKS (-D) tunnels from Settings > Tunnels while the app is open (one SSH connection, a channel per client), with host key checks and a Start/Stop button; remote (-R) tunnels still run only on the desktop.
  - Show the desktop's Fleet Runbook messages (cancelled before this action finished) and status roll-up, from the shared library.
  - Resolve connections, expand action variables, validate connections, secrets and automation rows, pick runbook targets and cluster members, search, normalise folders, and apply Standard limits through the shared Kotlin library, so iOS follows the desktop app's rules and messages.
  - Remove the Bitwarden and Keeper secret types (a leftover secret of those types now reports an unsupported type for SSH).
  - Read the shared host key checking (ask, accept-new, strict, off), keepalive (30 seconds by default), cipher, MAC, key exchange and host key algorithm settings, including for SFTP, so settings made on another device apply here.
  - Remove the X11 forwarding and unique SOCKS proxy settings, which have no effect on iOS, and verify the jump host with its own host key policy even when it was reached through a failover address.
  - Run on the shared Kotlin library for startup and saved actions, runbook commands, the AI assistant, cloud sync, backups and CSV import: the same prompt-driven action engine, AI chat session (full prompts, tools, redaction), sync engine (conflicts, session refresh, safeguards) and backup and CSV formats as Android and the desktop app. Runbook actions can now answer password prompts.
  - Refuse an FTP connection set to require TLS instead of sending its password in the clear, and sign in anonymously when an FTP connection has no username.

- **2026-10-03**:
  - Limit Standard workspaces to two saved tunnels and two Fleet Runbooks and one host per connection.
  - Keep only the first host when Standard restores a backup with multi-host connections.
  - Reject CSV imports that would exceed Standard workspace limits.
  - Require Pro for AI mode, startup automation, advanced proxy controls, and host probing.
  - Require an active Pro entitlement before saving a sync passphrase or using encrypted cloud sync.

- **2026-10-02**:
  - Pause between cluster connections with the "Connections and commands stagger" setting.
  - Recognise `>` and `%` (and a bare `$`, `#`, `>` or `%`) as shell prompts and any line mentioning a password or passphrase followed by a colon as a password prompt in post-connection and remote actions.
  - Rename the "Connection stagger" setting to "Connections and commands stagger" and also use it as the pause between commands of an action.

- **2026-09-18**:
  - Stop saved actions at the first failed command, including startup and runbook actions.
  - Continue runbooks on remaining hosts after a host or action fails.
  - Group runbook results into collapsed Connection and action panels.
  - Use consistent passed, skipped, and failed colors in runbook results.
  - Expand individual hosts to show command output and failure details.
  - Keep captured action output visible after failures, timeouts, and cancellation.
  - Hide internal printf probes from terminal and runbook output.
  - Keep one shell prompt without extra blank lines after post-SSH password actions.
  - Keep automated password input invisible, matching manual password entry.
  - Wait for the shell prompt before starting the next remote action command.
  - Preserve terminal output colors in runbook results.

- **2026-09-17**:
  - Show complete IP addresses and concise first-label hostnames in connection lists.

- **2026-09-16**:
  - Open Account & Data from the home sync control when sync reports an error.

- **2026-09-11**:
  - Connect to MySQL and MariaDB directly or through a saved SSH connection.
  - Configure verified TLS, trust-all TLS, CA certificates, connection timeouts, and a dedicated MySQL tree color.
  - Run SQL in terminal tabs and clusters with history, cursor editing, vertical results, custom delimiters, warnings, source files, output logs, and reconnect handling.
  - Manage separate SSH and SQL actions and run SQL actions from database terminals.
  - Keep hidden remote command echoes out of the terminal and transcript, including fragmented and ANSI-styled echoes.
  - Show MySQL query errors without crashing the application.
  - Display MySQL results and initial terminal output at the correct width.
  - Use the native MariaDB Connector/C client and shared database result formatting.
  - Honor disabled TLS when connecting to database servers without SSL support.
  - Close database terminals with exit, quit, \\q, or Ctrl+D.
  - Replace automatic reconnect with consistent Wait for key and Close immediately disconnect choices.

- **2026-09-04**:
  - Add `{host_rslv}` for actions that need the selected host as a resolved IP address.

- **2026-08-26**:
  - Add Text, Hidden, and password-prompt-only modes to each remote Action Library command.
  - Show a safe placeholder when an Action Library password is sent.

- **2026-08-25**:
  - Reload the latest saved connection settings before retrying a disconnected terminal.
  - Return scrolled terminal output to the prompt when typing if Scroll on keystroke is enabled.
  - Download connections and plaintext credentials as an importable CSV file.

- **2026-08-21**:
  - Prevent simultaneous sync checks from reusing a rotating refresh token and revoking the saved iOS session.

- **2026-08-20**:
  - Add an organized Action Library with folders, search, command details, and context-menu visibility controls.
  - Let Fleet Runbooks select saved remote actions for each fleet workflow.
  - Keep Runbooks before Tunnels in the Automation settings section.

- **2026-08-12**:
  - Match Electron's closed-terminal prompt and let Esc close a terminated terminal while keeping the floating close button available.
  - Require matching password and confirmation fields before exporting a backup.
  - Show backup password mismatch feedback inside the export dialog.
  - Replicate terminal input, selected Remote Actions, and approved startup actions across saved clusters, close every cluster connection from the floating close control, and keep visible spacing between cluster tabs.
  - Record opened clusters as recent items without recording their member connections.
  - Let clusters remain open in the background and restore their complete terminal workspace from Open terminals.
  - Exclude deleted connections and clusters from Recent.
  - Present connection and cluster leave choices with the same native confirmation layout.

- **2026-08-09**:
  - Open clusters as tabbed terminal workspaces on phones and automatically show two terminals for split clusters when at least 700 points of width is available.
  - Let terminal workspaces switch between tabs and a two-pane layout on wide screens while retaining every session when the window becomes narrow.
  - Add Local and Remote tabs to the SFTP/FTP screen, with a folder picker for browsing and transferring files anywhere on the device.
  - Support creating folders, and downloading, uploading, and deleting files with a long press, on both the local and remote side.
  - Show transfer progress in a queue panel, allow cancelling an in-progress upload or download, and keep concurrent same-name downloads separate.
  - Add a "Connect and remember" option to the unsupported mobile SSH options prompt, alongside Connect and Cancel, so the same connection stops warning on future opens.
  - Move the terminal's floating close button to the bottom of its button stack, matching the SFTP/FTP screen's toolbar order.
  - Move Show connection type and Show connection host to the Appearance panel, after the Accent color setting, instead of the Connections panel.
  - Move Theme after Color mode in the Appearance panel.

- **2026-08-06**:
  - Require OK or Cancel before opening connections or runbooks that contain unsupported mobile SSH options.
  - Match Recent connection rows to Fleetbook protocol labels, icons, configured colors, and connection behavior.
  - Present SFTP and FTP directory entries as compact single-line listings.
  - Make Upload Local always replace the cloud document, including when only the sync passphrase is being replaced.
  - Keep saved account details and the sync passphrase available after sync errors.
  - Show the terminal close choices in an unanchored alert instead of a misleading center-anchored popover.
  - Apply portable SSH additional options and notify when unavailable options are ignored without blocking the connection.
  - Include one-shot, redacted terminal selections with AI messages and show the included character count.
  - Let approved AI commands run without a completion timeout and provide repeatable Ctrl+C abort controls until the shell returns.
  - Support active FTP directory transfers on IPv4 and IPv6 while keeping passive mode as the default when both modes are enabled.
  - Probe comma-separated hosts in parallel and connect to the first reachable host by configured priority for SSH, SFTP, FTP, and proxy jumps.
  - Add a global setting to show or hide hosts in Fleetbook, Recent, and Open terminals, capped at 15 characters when visible.
  - Preserve action boundaries and run startup and context-menu actions sequentially, stopping at interactive prompts and reporting hidden exit statuses with the failed action and command.
  - Honor Ask, Run remote, and Never run for after-connection actions using the same startup prompt as Android.
  - Require a recorded common revision before automatic sync can download or upload existing cloud settings, leaving unrelated histories for explicit Download Cloud or Upload Local resolution.
  - Reuse the same simulator from the development launcher and keep saved sync state through temporary account-server refresh failures.
  - Replace the cramped AI terminal split with a chat-first full-screen view that switches to a terminal-only view on demand.
  - Preserve the active AI conversation while switching views and place the return-to-chat icon in the floating terminal dock.
  - Keep AI chat scrolled to each newly added message, command proposal, or memory proposal.
  - Hide terminal capture controls, keep command output in the terminal instead of chat, and stop repeating approved commands.
  - Run approved AI commands without interactive input or pagers so they cannot become trapped in Less, More, or confirmation prompts.
  - Show remote discovery progress, block message entry until it finishes, and place Send inside the AI message field.
  - Make the floating terminal toolbar draggable and remember its position, matching Android.
  - Apply the configured accent color throughout native controls, primary icons, cards, AI, Fleetbook, Runbooks, and sync actions.
  - Use invisible terminal status probes for runbooks.
  - Discover the remote environment automatically for AI sessions while keeping the discovery command and output hidden.
  - Offer to background non-persistent terminals from the floating close button while closing persistent or already terminated terminals directly.
  - Ignore unavailable mobile X11, unique SOCKS proxy, and SSH agent-forwarding settings instead of failing otherwise supported SSH connections.
  - Add an explicit terminal back action that offers Background or Close connection, make backgrounded sessions resumable from Open terminals, and add Android-style five-item recent connection tracking.
  - Add None, screen, and tmux connection persistence modes with a separate named remote session for every terminal.
  - Reattach persistent sessions after SSH reconnects and terminate only the matching remote session when its terminal is explicitly closed.
  - Disconnect and remove local tmux or screen terminals when they are backgrounded, leaving persistence to the remote session.
  - Place connection persistence below Proxy jump and isolate each tmux terminal on its own server socket.
  - Start tmux and screen as direct SSH remote commands instead of typing them into an interactive login shell.
  - Add optional action folders, group terminal actions by folder, and rename right-click action settings to context menu.

- **2026-08-03**:
  - Point Account & Data sync at the new api.kaiterm.dev endpoint.
  - Replace the terminal Disconnect button with a floating close and remote-actions control, matching Android; closing now asks whether to keep the connection running in the background or close it.
  - Add an Android-aligned Open terminals list, remove disconnected sessions, provide a long-press Close connection action, and request the system background execution time available to active sessions.
  - Keep Save, Download Cloud, and Upload Local visible beside one sync passphrase field; Save stores the passphrase and attempts a normal sync, while manual upload and download become available only after saving and always use the stored passphrase.
  - Attach Save to the sync passphrase field, publish its saved state immediately, run the normal sync away from the interface, and show a clear loading screen during encryption and cloud checks.
  - Match Android Fleetbook folder hierarchy, expansion behavior, configurable folder and protocol colors, type labels, and row indentation.
  - Keep terminated terminals open for Enter-to-reconnect, exclude them from Open terminals, and make the floating X close them directly without a background prompt.

- **2026-07-30**:
  - Move Account & Data, New Connection, and New Cluster error messages to the top of their screens so they are visible without scrolling.
  - Add the Android-aligned mobile workspace home layout with Quick start and Workspace sections.
  - Keep the working SSH connection and SwiftTerm terminal flow available from New Connection.
  - Add Account & Data with email, recovery-code, and passkey account access.
  - Add encrypted cloud download, local upload, revision conflict detection, and automatic remote checks.
  - Store account tokens, sync passphrases, and local secrets in the iOS Keychain.
  - Add desktop-compatible encrypted backup, restore, CSV import, and CSV template export.
  - Add the complete Android-aligned settings hierarchy for appearance, terminal, connections, protocols, automation, variables, and About.
  - Add editable Actions, Tunnels, Runbooks, AI configurations, and Keychain-encrypted Secrets backed by the shared workspace document.
  - Match Android setting semantics with native color pickers, searchable choices, toggles, bounded numeric fields, multi-select targets, platform checkboxes, and structured list editors.
  - Allow Ollama configurations to be edited and synced while clearly marking them as unavailable for AI sessions on this device.
  - Check sync after network recovery, refresh open settings after downloads, and immediately prompt to download or upload when a revision conflict is detected.
  - Label retained passwords, private keys, passphrases, and AI API keys as saved without redundant blank-field instructions.
  - Keep exported backup settings readable while requiring a password and encrypting every password, private key, passphrase, and API key field.
  - Place Runbooks, Settings, and status-aware Sync now controls together in one inline home-page action row, with unconfigured sync opening Account & Data.
  - Add working Fleetbook, connection, and cluster panels backed by the synced workspace document.
  - Match Android by placing Fleetbook connection and cluster Edit, Clone, and Delete actions in long-press menus instead of swipe actions.
  - Add General, Connection, Startup, and Actions panels to the connection editor.
  - Place New connection and New cluster between Fleetbook and the home-page action row.
  - Keep persistent labels visible beside every connection text and numeric input.
  - Run saved Fleet Runbooks across their SSH targets with host-key approval, live status, output, stop-on-failure, and cancellation.
  - Replace the local-terminal placeholder with an interactive terminal for the app Documents sandbox.
  - Apply saved SSH ports, password and private-key identities, global overrides, timeouts, compression, algorithm preferences, keepalives, agent forwarding, host-key policy, and remote after-connection actions to iOS terminal sessions.
  - Connect iOS SSH terminals through saved proxy-jump connections with separate credentials, settings, and host-key verification.
  - Open saved SFTP and FTP connections from Fleetbook with remote directory browsing and protocol-specific settings.
  - Open SSH connections in AI mode from Fleetbook with the same provider picker, assistant, approved-command, and connection-memory flow as Android.
