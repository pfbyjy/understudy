# Understudy for Mac

A stand-in that knows your work.

Send your coordinator a direct message in Slack. Ask “What needs me?” or “How did the picnic invitation turn out?” Follow up in the same conversation. You can ask in your own words.

Coworkers mention your coordinator in an internal Slack channel. It asks for missing details and posts the answer in that thread. If a request needs your approval, it tags you there. Only you can reply `approve` or `skip` to decide. Your private conversation stays separate.

Your Mac or Mac mini runs the agents. Understudy saves completed steps and checks for replies. If you quit and reopen the app, it can continue from the last saved step.

## Set up your Mac

Open Understudy. It asks each available agent for a short reply. This uses a small amount of your agent quota. The first agent that replies successfully in the list can coordinate. Choose **Connect Slack** and review Slack’s permissions. Once Slack connects, choose **Open Slack**.

Choose one agent in **Coordinator**. Use the switches under **Helpers** for the other agents. When you change coordinators, the previous one turns off until you enable it again. Codex and Antigravity use their local sign-ins. Claude Code needs an Anthropic API key in restricted mode. The circular arrow checks all three again. Changing the coordinator or turning off a helper pauses affected work.

Keep your Mac signed in, awake and online. You can close the window and use the menu bar. Choose **Open at login** if this Mac should start Understudy when you sign in.

### First setup for a workspace

The [Slack installer](https://docs.slack.dev/app-management/add-to-slack/) is for internal use. Register Understudy Setup once with the workspace’s permission. In the setup window, review Slack’s form and copy the public Client ID from Basic Information. Use **Paste Client ID** to continue. This belongs to the installer. No one needs to type a personal Slack ID. If your sign-in requires a separate website, a workspace admin can [register the installer](https://api.slack.com/apps) with [this manifest](../manager-manifest.json).

For an internal Mac build, set `UNDERSTUDY_SLACK_CLIENT_ID` to that public ID before running `./scripts/setup.sh` on a new Mac. Then the owner can go straight to Slack consent. Never put a Slack secret in a build. The installer can create and install personal agent apps. Slack’s workspace approval rules still apply. The app keeps the installer grant only in memory.

For existing personal bots, ask your agent to reuse the connection with the [setup steps](../AGENTS.md). A local build uses an ad hoc signature. Keychain may ask for access again after a rebuild.

Slack Socket Mode uses an outbound connection. There is no public server, tunnel or inbound port. An offline Mac cannot receive live Slack events. Run one copy for a given Slack app.

## Include recent Slack updates

To include recent Slack updates in your private answers, turn on **My Slack mentions and DMs** in Understudy. This uses the Slack connection in the signed-in Codex app. It checks the owner and workspace. The Mac checks for recent mentions and incoming messages about every three minutes. The first check looks back one day. A message in this feed never starts work or grants permission. You can still talk to the coordinator in Slack with this setting off.

The Mac keeps up to 150 notification previews for up to seven days. The coordinator can use up to 30 recent notices, your recent conversation and a sample of work when you ask a question. Your selected coordinator can send this information to its model provider. Helper assignments exclude your inbox. Turning the feed off removes its local previews. It leaves your past conversation and replies intact.

## Try a channel request

Mention the actual app from Slack’s picker. For example, send “@understudy.agent Ask me for a day, then have Claude draft a picnic invitation and Antigravity check it.” Reply to its question in the thread. Mention the app again to request a change or if another person replied first.

| What you want | What to send |
| --- | --- |
| Check progress | Mention the app and ask “What are you working on?” |
| Pause, continue or stop | Mention it in the original thread with `pause`, `resume` or `cancel`. You can also add the task code from status. |
| Start later | Start the request with `in 15 minutes, ` and describe the work. |

Channel status is visible only to the person who asked. The owner can see progress across requests. Each other person sees their own requests. Understudy keeps conversations separate by requester and thread. Each plan can contain up to three ordered helper steps. Later steps can use earlier results.

## Access and limits

- Only full members of the installed Slack workspace can start work. Guest accounts, other bots and shared channels are excluded.
- This version works with text and the Slack context you enable. It does not open Slack files, browse your Mac, read company repositories, log in to other services or take outside actions. Approval covers a text draft in that thread only.
- Understudy checks for common secrets and sensitive topics. These checks can miss things. Keep private data and credentials out of requests. Local agents can send text to their model providers and use your account quota.
- The Mac stores tokens and an encryption key in the login keychain. The encrypted request history stays in `~/Library/Application Support/Understudy`. Slack and the model providers have their own retention rules.
- To check setup and saved progress from Terminal, run `./scripts/setup.sh --status` in this folder. It shows the saved connection, local agents, task codes and helper progress. A saved connection does not confirm live access. Check the app for current Slack status.
