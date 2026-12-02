# Security policy

## Supported versions

Only the latest release gets security fixes. SimpleMuteMac updates itself (**Settings ›
About**), so please check you are on the latest version before reporting.

## Reporting a vulnerability

Please report it privately, not in a public issue: on GitHub, open the **Security** tab of
this repository and choose **Report a vulnerability**. Say what is affected, how to
reproduce it, and what an attacker could do with it.

You can expect a first reply within a week. Once it is fixed, the release notes credit
you, unless you'd rather not be named.

## In scope

- **The app:** anything that leaves a microphone live while SimpleMuteMac shows it muted,
  or lets another process change its mute without the user.
- **The updater:** installing anything that is not a release signed with SimpleMuteMac's
  update key, or an install that can be tampered with between download and launch.
- **The browser bridge:** the native messaging host (`SimpleMuteBridge`) and the app's
  socket accepting anything other than the SimpleMuteMac extension and relay.
- **The browser extension:** anything beyond its stated permissions, or a page other than
  a meeting page of a site it supports reaching it.
- **Diagnostics:** a report that leaks more than its documentation says.

Out of scope: problems that need an attacker already running code as your user (they could
mute or unmute the microphone directly), and the Gatekeeper prompt that comes with not being
notarized by Apple.
