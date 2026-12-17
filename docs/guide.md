# Understudy for Mac

A stand-in that knows your work.

Send your coordinator a direct message in Slack. Ask “What needs me?” or “How did the picnic invitation turn out?” Follow up in the same conversation. You can ask in your own words.

Coworkers mention your coordinator in an internal Slack channel. It asks for missing details and posts the answer in that thread. If a request needs your approval, it tags you there. Only you can reply `approve` or `skip` to decide. Your private conversation stays separate.

Your Mac or Mac mini runs the agents. Understudy saves completed steps and checks for replies. If you quit and reopen the app, it can continue from the last saved step.

## Set up your Mac

In Understudy, choose **Set up with** followed by the name of your agent. Your agent opens in Terminal. Review its requests there. When Slack connects, choose **Open Slack** to message your coordinator.

On a new Mac, give your personal agent the [setup request](../README.md). It can install Understudy and connect Slack in one pass.

Use **Coordinator** to choose who plans work and replies. Use **Helpers** to choose which other agents can help. Turn on **Open at login** to start Understudy when you sign in. Keep your Mac awake, signed in and online.

### Manual setup

1. Use macOS 14 or later and the Swift command line tools. Install at least one supported native agent in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`. Sign in to Codex or Antigravity on the Mac. Claude Code needs an Anthropic API key for its restricted mode.
2. Run `./scripts/setup.sh` from this folder. It opens Understudy in `~/Applications` and builds it if missing. This is a local build with an ad hoc signature. Keychain can ask for access again when you rebuild.
3. [Create a Slack app](https://api.slack.com/apps) from [the manifest](../slack-manifest.json). Replace both instances of `understudy.agent` with your chosen Slack name. Install it in your workspace.
4. In Slack’s **Basic Information**, generate an app token with only `connections:write`. Get the bot token from **Install App**. In your own Slack profile, use **More → Copy member ID**.
5. In Understudy, choose **Manual setup**. Enter your member ID and the two tokens. Add your Claude API key if needed. Connect and check the status. Use **Edit connection** to update saved credentials.
6. Invite the app to an internal channel where coworkers can mention it.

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
