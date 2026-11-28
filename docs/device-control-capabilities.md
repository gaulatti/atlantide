# Apple TV device control: capability table (gaulatti/atlantide#26)

Each row maps a web action to its endpoint and says whether this client offers it.

## Legend

- **On this client**: whether the Apple TV app offers it. Every control calls Mattone's own route, so the web console
  and other devices stay in step through the command stream; the app reads the server's state back after each one.
- **Needs**: the permission the owner grants the TV's credential in the web console (Devices). A new credential has
  `celesti:device:playback` only.

## Pairing and the credential

The TV pairs from **Device controls** (home screen, user menu): `POST /devices/pairing`, the owner enters the code on
the web, `POST /devices/pairing/claim`. The credential is kept in the keychain, sent on the command stream and on the
controls below, and rotated with `POST /devices/me/credential/rotate` on start, once a day, and after a refused permission. If the
server answers `401`, it is dropped and the TV keeps streaming as an unpaired one. Mattone allows five claims in ten
minutes, so the TV checks a few times on its own and when the viewer says the code was entered.

A TV that is not registered yet also offers pairing (#41): its registration screen shows an 8-character pairing code
beside the device code, renewed every nine minutes. Entering both under "Add a screen" on the web registers and pairs
it; the TV claims once `whoami` says it is registered, never before. Adding by the device code alone works as before.

## Capabilities

| # | Web action (`frontend/app/routes/`) | On this client | Endpoint used | Needs |
|---|---|---|---|---|
| 1 | Switch single and quad layout (`devices.tsx`) | yes | `POST /devices/:id/quad/enable`, `…/quad/disable` | `celesti:layout:quad` |
| 2 | Choose each quadrant's channel (`channels.tsx`) | yes, with stop and audio | `POST /devices/:id/quad/play`, `…/quad/stop/:q`, `…/quad/focus-audio/:q` | `celesti:layout:quad` |
| 3 | Emergency mode on and off (`devices.tsx`) | yes | `POST /devices/:id/emergency/enable`, `…/disable` | `celesti:layout:emergency` |
| 4 | Emergency slot and audio (`devices.tsx`) | yes, with stop and unblock | `POST /devices/:id/emergency/stop/:q`, `…/focus-audio/:q`, `…/unblock/:q` | `celesti:layout:emergency` |
| 5 | Add a channel to the emergency pool (`channels.tsx`) | yes, in emergency mode; the server picks the slot | `POST /devices/:id/emergency/play` | `celesti:layout:emergency` |
| 6 | Play and stop per device (`home.tsx`) | yes, this device | `POST /devices/:id/play`, `…/stop` | `celesti:device:playback` |
| 7 | Browse channel groups (`groups.tsx`) | yes | `GET /channel-groups/for-device…` | device id |
| 8 | Add a channel to a group (`groups.tsx`) | yes, to the owner's own groups | `POST /channel-groups/:id/channels/:channelId` | `celesti:groups:write` |
| 9 | Remove a channel; create, rename, delete groups | no (not named in #26) | `DELETE …`, `POST /channel-groups`, `PATCH`, `DELETE` | `celesti:groups:write` |
| 10 | Create custom channels (`groups.tsx`) | no (not named in #26) | `POST /channels` | `celesti:channels:write` |
| 11 | Register or delete devices; import playlists | no, web only (#26) | | |

Not yet verified on a physical Apple TV: pairing in production waits for Pompeii's Celesti settings.

## Out of scope

The Android TV client (its own ticket), the phone app, and any change to the web console.
