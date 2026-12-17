# Understudy for Mac

A stand-in that knows your work.

Give your coworkers one Slack name for your personal agents. Your Mac or Mac mini keeps the queue. Choose a coordinator and the helpers it can use. Talk with the coordinator in one private conversation on the Mac. Your own direct messages to the bot use that conversation too. Coworkers have separate conversations.

A teammate can ask for a draft, answer a question later and get the finished draft in the same thread. The Mac saves completed steps and checks for replies. If you quit and reopen Understudy, it can continue from the last saved step.

## Set up your Mac

1. Use macOS 14 or later and the Swift command line tools. Install at least one supported native agent in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`. Sign in to Codex or Antigravity on the Mac. Claude Code needs an Anthropic API key for its restricted mode.
2. Run `./scripts/build.sh` from this folder. Move `dist/Understudy.app` to Applications and open it. This is a local build with an ad hoc signature. Keychain can ask for access again when you rebuild.
3. [Create a Slack app](https://api.slack.com/apps) from [the manifest](../slack-manifest.json). Replace both instances of `understudy.agent` with your chosen Slack name. Install it in your workspace.
4. In Slack’s **Basic Information**, generate an app token with only `connections:write`. Get the bot token from **Install App**. In your own Slack profile, use **More → Copy member ID**.
5. In Understudy, open **Settings → Connect**. Enter your own member ID and the two tokens. Add your Claude API key if needed. Connect and check the status. In **Coordinator** and **Helpers**, choose the agents that can take work.
6. Invite the app to an internal channel. Keep the Mac awake, signed in and online. You can close the window and use the menu bar. Use **Understudy → Open at Login** to start the app when you sign in.

Slack Socket Mode uses an outbound connection. There is no public server, tunnel or inbound port. An offline Mac cannot receive live Slack events. Run one copy for a given Slack app.

## Talk to your coordinator

Ask “What needs me?” in the Mac window. You can ask the coordinator to draft something, involve helpers or check on Slack work. Replies to you stay in your conversation. The **Approvals** button opens a panel on the right. A badge shows how many requests need your decision.

In Settings you can turn on **My Slack mentions and DMs**. This uses the Slack connection in the signed-in Codex app. It checks the owner and workspace. The Mac checks for recent mentions and incoming messages about every three minutes. The first check looks back one day. The owner can ask for a summary. A message in this feed never starts work or grants permission.

The Mac keeps up to 150 notification previews for up to seven days. The coordinator can use up to 30 recent notices, your recent conversation and a sample of work when you ask a question. Your selected coordinator can send this information to its model provider. Helper assignments exclude your inbox. Turning the feed off removes its local previews. It leaves your past conversation and replies intact.

## Try a request

Mention the actual app from Slack’s picker. For example, send “@understudy.agent Ask me for a day, then have Claude draft a picnic invitation and Antigravity check it.” Reply to its question in the thread. Mention the app again to request a change or if another person replied first.

| What you want | What to send |
| --- | --- |
| Check progress | Mention the app with `status` or send it a direct message. |
| Pause, continue or stop | Mention it in the original thread with `pause`, `resume` or `cancel`. You can also add the task code from status. |
| Start later | Start the request with `in 15 minutes, ` and describe the work. |
| Review sensitive work | The owner can reply `approve` or `skip` to the question in the original channel thread, or decide in the Mac app. |

Channel status is visible only to the person who asked. The owner can see progress across requests. Each other person sees their own requests. Understudy keeps conversations separate by requester and thread. Each plan can contain up to three ordered helper steps. Later steps can use earlier results.

## Access and limits

- Only full members of the installed Slack workspace can start work. Guest accounts, other bots and shared channels are excluded. The Mac owner can see the requests on the Mac.
- This version works with text and the Slack context you enable. It does not open Slack files, browse your Mac, read company repositories, log in to other services or take outside actions. Approval covers a text draft in that thread only.
- Understudy checks for common secrets and sensitive topics. These checks can miss things. Keep private data and credentials out of requests. Local agents can send text to their model providers and use your account quota.
- The Mac stores tokens and an encryption key in the login keychain. The encrypted request history stays in `~/Library/Application Support/Understudy`. Slack and the model providers have their own retention rules.
- To see saved progress from Terminal, run `/Applications/Understudy.app/Contents/MacOS/Understudy --status` with the installed path. This shows task codes, states and helper progress. The app shows live connectivity.
