# Understudy for Mac

A stand-in that knows your work.

Send your coordinator a direct message in Slack. Ask “What needs me?” or “How did the picnic invitation turn out?” Follow up in the same conversation. You can ask in your own words.

Coworkers mention your coordinator in an internal Slack channel. It answers and asks for missing details in that thread. Routine replies need no approval. Your private conversation stays separate.

Your Mac or Mac mini runs the agents. Understudy saves completed steps and checks for replies. If you quit and reopen the app, it can continue from the last saved step.

## Set up your Mac

Open Understudy. It asks each available agent for a short reply. This uses a small amount of your agent quota. Codex and Antigravity use their local sign-ins. Claude Code needs an Anthropic API key in restricted mode. The circular arrow checks all three again.

1. Pick one ready agent in **Coordinator**. You can use Claude Code or Antigravity without installing Codex.
2. Under **Subagents**, turn on any agents you want to take assignments. You can choose none, all three, or just the coordinator. Each assignment runs separately.
3. Choose **Connect Slack**. If your workspace is ready, macOS opens Slack sign-in. Review Slack’s permissions. Once Slack connects, choose **Open Slack**.

Understudy saves your choices on this Mac before you connect Slack. Changing the coordinator keeps your subagent choices. Changing the coordinator or turning off a subagent pauses affected work.

Keep your Mac signed in, awake and online. You can close the window. Click the theater masks in the menu bar and choose **Settings** to reopen it. Understudy has no Dock icon. Choose **Open at login** if this Mac should start Understudy when you sign in.

### First setup for a workspace

Register [Understudy Setup](https://docs.slack.dev/app-management/add-to-slack/) once per workspace. It can create and install your personal agent. Your workspace’s app approval rules apply.

**Connect Slack** opens a prefilled Slack form in your default browser. If you use another browser for Slack, choose **… → Copy Setup Link** and open the link there. Select your workspace and review the app. After you create it, copy the public **Client ID** from **Basic Information**. Return to Understudy and choose **Paste Client ID** to start Slack sign-in. Keep your client secret private.

If someone already registered Understudy Setup, choose **… → Use Existing Setup** and use its public Client ID. You can correct an ID after a failed sign-in with **… → Change Client ID**. For an internal build, set `UNDERSTUDY_SLACK_CLIENT_ID` to this public ID before building. This lets everyone with that build skip registration and go straight to Slack consent. The app keeps the installer grant only in memory.

For existing personal bots, ask your agent to reuse the connection with the [setup steps](../AGENTS.md). A local build uses an ad hoc signature. Keychain may ask for access again after a rebuild.

Slack Socket Mode uses an outbound connection. There is no public server, tunnel or inbound port. An offline Mac cannot receive live Slack events. Run one copy for a given Slack app.

## Include recent Slack updates

To include recent Slack updates in your private answers, turn on **My Slack mentions and DMs** in Understudy. This uses the Slack connection in the signed-in Codex app. It checks the owner and workspace. The Mac checks for recent mentions and incoming messages about every three minutes. The first check looks back one day. A message in this feed never starts work or grants permission. You can still talk to the coordinator in Slack with this setting off.

The Mac keeps up to 150 notification previews for up to seven days. The coordinator can use up to 30 recent notices, your recent conversation and a sample of work when you ask a question. Your selected coordinator can send this information to its model provider. Subagent assignments exclude your inbox. Turning the feed off removes its local previews. It leaves your past conversation and replies intact.

## Try a channel request

Mention the actual app from Slack’s picker. For example, send “@understudy.agent Ask me for a day, then have Claude draft a picnic invitation and Antigravity check it.” Reply to its question in the thread. Mention the app again to request a change or if another person replied first.

| What you want | What to send |
| --- | --- |
| Check progress | Mention the app and ask “What are you working on?” |
| Pause, continue or stop | Mention it in the original thread with `pause`, `resume` or `cancel`. You can also add the task code from status. |
| Start later | Start the request with `in 15 minutes, ` and describe the work. |

Channel status is visible only to the person who asked. The owner can see progress across requests. Each other person sees their own requests. Understudy keeps conversations separate by requester and thread. Each plan can contain up to three ordered subagent steps. Later steps can use earlier results.

## When Codex can act

Your coordinator answers routine questions, drafts text and asks for missing details without waiting for approval. For account tasks, choose Codex as coordinator or turn it on as a subagent. Use the same Slack account in Codex and Understudy.

Understudy can do these checks in the background.

- Ask for the status of a Linear issue by its key. If the team is public in your connected Linear workspace, Understudy can share the key and status in Slack.
- Ask how Clerky invitations work. Understudy reads the public help page directly.

For work that needs a browser, mention the coordinator in an internal channel. For example, to invite a teammate, name the service, team, person and role.

1. If a coworker asks to use your account, the coordinator asks you about that specific action in the thread. Reply `go ahead` or `skip` within one hour. Only you can approve. If you ask directly, the coordinator can queue the request without asking again.
2. Tell Codex desktop on your Mac, “Pick up my waiting Understudy task.” Understudy does not launch a browser or run regular desktop checks.
3. Codex checks the original Slack request, your sign-in, the account and the requested access. It stops if details are unclear, the service requires wider access or there is a cost you did not approve. Some services may need you to sign in or finish the task yourself.

## Access and limits

- Only full members of the installed Slack workspace can start work. Guest accounts, other bots and shared channels are excluded.
- Ordinary replies and helper tasks run without account tools. Approval covers one request. Check the service before retrying an action if the result is unclear. Canceling a request cannot undo a change already made.
- Understudy checks for common secrets and sensitive topics. These checks can miss things. Keep private data and credentials out of requests. Local agents can send text to their model providers and use your account quota.
- The Mac stores tokens and an encryption key in the login keychain. The encrypted request history stays in `~/Library/Application Support/Understudy`. Slack and the model providers have their own retention rules.
- To check setup and saved progress from Terminal, run `./scripts/setup.sh --status` in this folder. It shows the saved connection, local agents, task codes and subagent progress. A saved connection does not confirm live access. Check the app for current Slack status.
