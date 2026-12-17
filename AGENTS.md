# Set up Understudy for the Mac owner

When the owner asks for setup, do the work on their Mac. The Mac window is for setup and settings. All requests, replies and decisions happen in Slack. Give the owner the Slack name and a link to any test you completed. Keep credentials out of chat, source, arguments and logs. Follow the owner's access rules. Stop for any consent or authentication only the owner can give.

1. Run `./scripts/setup.sh --status` in the owner's normal workspace and build wrapper. It leaves the app and its data alone. If there is a saved Slack connection, open Understudy with `./scripts/setup.sh`, check the account and go to step 5. Keep existing work and settings.
2. For a new installation, check the Swift command line tools and at least one native agent. Codex needs its local sign-in, Antigravity uses Keychain and Claude Code needs an Anthropic API key for restricted mode. Prefer the owner's choice of coordinator. Use only helpers the owner permits.
3. Confirm the signed-in owner and workspace. Reuse their existing Slack app if available. Otherwise, at https://api.slack.com/apps choose **Create New App → Paste a manifest**. Use `slack-manifest.json` with both names set to the owner's requested handle or their Slack username plus `.agent`. Install it in the correct workspace. Create an app token with only `connections:write`.
4. If the owner started **Set up with** from the Mac window, keep Understudy open until you are ready to connect. Quit it only when safe. With the app closed, pipe one JSON object from the authorized credential source into `./scripts/setup.sh --connect`. This builds and installs the app if missing, saves the first connection and opens Understudy. If it must stay open, use the secure fields in **Manual setup**. Never put tokens in a prompt, argument or file.

   | Field | Value |
   | --- | --- |
   | `owner`, `app`, `bot` | Signed-in owner's Slack member ID, app token and bot token from the same installation. |
   | `claude` | Optional API key for Claude Code. |
   | `coordinator` | Optional `codex`, `claude` or `agy`. The installer can choose a local agent. |
   | `helpers` | Optional list of other agent names. Send `[]` to disable delegation. |
   | `personalSlack` | Set to `true` only if the owner asked for their own mentions and DMs. By default this is off. |

5. Check **Connected**, **Coordinator** and **Helpers**. Use **Edit connection** for repairs. Turn on **Open at login** or **My Slack mentions and DMs** only with the owner's permission. If personal Slack is on, check the sync time.
6. With permission, invite the bot to a private test channel. Send a fictional task from a human account. Have it ask for one missing detail before drafting and reviewing. Reopen Understudy while the question is waiting and reply. Check the final text in that Slack thread and saved progress with `./scripts/setup.sh --status`. Approvals belong in the original channel thread. Only the owner can decide.
7. If authorized, choose **Open Slack** and send a direct message from the owner's account to the coordinator. Ask how the fictional task went. Verify a private reply in Slack. Report which checks you could not run.

Use [the guide](docs/guide.md) for troubleshooting. The Mac stores its own encrypted history. Never upload that history to the repo.
