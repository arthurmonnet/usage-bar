# Usage Bar personal

Implements the approved November 9 workspace mockup. Native single-line menu bar: Claude 5h and Codex weekly, each with its brand icon. The popover shows collapsible Obvious and Personal workspaces with Claude session/weekly limits, Codex weekly limits, monthly credits when reported, and other Claude limits on demand. Pace markers are elapsed time / actual provider window duration. Expired or unknown reset dates have no pace marker. Provider errors keep last known usage and mark it cached.

Codex discovery includes the ChatGPT app's embedded CodexCLI.app. Four read-only account probes follow the configurations in T3. The menu bar displays one workspace selected from the footer settings menu. This preference is independent of CLI login switching. Automatic upstream updates are off to preserve this customization. Account and launch settings remain accessible from the footer gear or a right-click on the menu-bar item.

Run `./script/build_and_run.sh --verify` to build, install and launch in the background. First install saves the original signed app in `local-backups/Usage Bar.original.app`. To revert, quit UsageBar and copy that bundle back to `/Applications/Usage Bar.app`. This local build is ad-hoc signed.

The app contains an opt-in `--capture-live <directory>` flag to render its actual live panel offscreen in both appearances. It does not activate the app or capture other apps.

Validation: parser tests, account discovery/credential-selection tests, presentation selection and pace boundary tests, AppKit rendering tests; live Codex app-server probe.

## Token activity (November 4)

Added common D/W/M segmented control and combined total at the bottom, plus one token/cost row for Claude and Codex. The token-only incremental index is described in ACTIVITY.md. The panel defaults to dark appearance; provider logos and progress bars use matching colors.
