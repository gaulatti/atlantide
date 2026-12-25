# UI architecture

Atlantide owns Celesti device state, commands, telemetry, API mapping, and the
operational controllers for remote single-stream, quad, and emergency modes. It
does not own a parallel visual or remote-interaction system. Sabella owns both
presentation and decoder selection for authenticated live-channel playback.

to exact release `0.2.4` (revision `48ed2e8063c03278bad98ce73beb3d7ae5d00ad4`). No sibling checkout
to exact revision `c99caedee5d97a17f5c4a745a9ae3741320315dc`. No sibling checkout
or moving branch participates in clean, CI, or internal builds. This includes
typography, palette, brand assets, ambient and panel surfaces, registration and
standby, loading and failure states, radio
now-playing, callsign, DVR, quad layout, broadcast cells, test patterns,
emergency layout and header, carousel state, marquee, and AVPlayer rendering.
The authenticated browser is `SabellaTVChannelHome`; it owns the pinned Sabella
navigation header, the editorial Home surface, and the complete multi-row
Channels directory. Atlantide persists the current browse page and focused
group, so leaving `SabellaTVLivePlayer` restores the exact group tile and grid
row rather than resetting to the first item. Sabella ignores transient focus
on the first tile while that saved group is scrolled into view and refocused.
Linear playback remains
`SabellaTVLivePlayer`; remote single-stream playback is
`SabellaTVSinglePlayback`. Those components own focus, guide transitions, and
remote gestures. `SabellaTVLivePlayer` also routes raw MPEG-TS, DASH, and RTMP
through Sabella's pinned KSPlayer/FFmpeg path, while HLS remains on AVPlayer;
Atlantide supplies the authoritative stream URL without substituting a player.
During playback entered through a channel group, the connected remote's
Channel + / Channel - commands tune the next / previous channel in
that group's Mattone order. Reaching the end of the loaded page asks Mattone
for the next page before tuning. Channel + on the true final channel wraps to
001; Channel - on 001 loads any remaining pages before wrapping to the true
final channel. The guide's Up / Down focus wraps at those same ends without
tuning, scrolling the opposite end into view before moving focus. Select still
tunes independently. Channel + / Channel - also tune while
the guide is open and then return to full-screen playback. The guide displays
the first numbered channel at the bottom and higher numbers above, while
keeping Mattone's underlying lineup order and page boundaries intact.
After tuning, Sabella briefly identifies the selected channel by its numbered
position and name for five seconds, then clears the notice from playback.

Sabella also owns the header focus route, user/settings button, settings action
presentation, focus geometry, and live status badge. Atlantide supplies only
the registered device identity and real product actions such as refreshing the
channel library.

The user surface displays the nullable nickname returned by Celesti's device
identity endpoint. An absent nickname is rendered as an explicit unavailable
state rather than a fabricated display name.

The device catalog loads Mattone's lightweight summaries for curated
collections, imported M3U categories, and additive smart groups. Atlantide
preserves the response order exactly. When Mattone includes
`smart:most-viewed`, its first position makes it the first non-empty Featured
group on Home and the same summary appears once in Sabella's complete Channels
directory. The smart kind maps to the distinct `chart.bar.fill` ranking icon;
collection and source icon mappings remain unchanged.

Most Viewed eligibility and ranking are server-owned. Mattone omits the summary
until an owner has a current channel with more than 300 cumulative active
seconds, so Atlantide has no threshold, local ranking, placeholder, or parallel
cache. Selecting the summary uses the generic group endpoint. Channels are
fetched in pages only after a viewer opens a group, each page remains in
Mattone's order, and the Sabella guide requests subsequent pages as focus
reaches the end of the loaded lineup. Atlantide must not download the full
library at Home.

Each channel page and remote playback command carries Mattone's authoritative
`television`, `radio`, or `automatic` medium. Atlantide maps it directly to
Sabella: radio opts into audio-first now-playing and background audio,
television remains video-first and suspends in the background, and only
automatic may use ready-media detection. Names, categories, logos, file
extensions, and URLs never determine the medium.

Remote quad and emergency commands also carry that medium into each visible
player. An explicit radio pane displays the Sabella audio test pattern as soon
as playback starts, including while the stream resolver is loading. The pane
retains the medium through restart, recovery, offline probes, and emergency
carousel rotation; track discovery cannot replace an explicit radio or
television designation. Automatic panes continue to use detected media.
An automatic AVPlayer pane with an unknown MIME type switches to the radio
test pattern after three consecutive samples show audio and no video. The
ongoing 750 ms playback refresh observes the current item for its full lifetime,
including when the initial asset inspection fails or tracks appear after its
startup probe. Positive tracks from a completed asset inspection also remain
item-scoped evidence when selected item tracks or video size lag. Unknown samples interrupt an unconfirmed streak but preserve an
already confirmed radio presentation. Positive video evidence keeps or restores
the video surface; replacing the playback item resets confirmation.
Remote single streams using KSPlayer make the same presentation decision from
the player reports: a confirmed audio track with no video shows radio
now-playing, while a video track or video size shows the video surface. Until
tracks are known, the current presentation remains stable. Explicit medium
always takes precedence.

While the on-device live player confirms that the selected channel is playing
and the app is active, Atlantide disables the tvOS idle timer so the TV keeps
showing the video or radio now-playing screen without remote input. Starting,
buffering, pause, failure, channel exit, and app inactivity release the idle
timer. Background radio audio remains allowed by Sabella's audio-session policy;
it does not keep the TV display awake.

Leaving on-device group playback first waits for queued viewing events, converts
any automatic retry loop into one bounded delivery attempt, and serializes that
attempt with the durable outbox. A retryable failure remains persisted for the
normal background schedule instead of delaying the browser through its 1, 2,
4, 8, 16, or 30-second backoff. Atlantide then refreshes summaries without
replacing the restored browser with a loading screen. The browse page and
focused group ID remain stable when the group still exists, allowing a newly
eligible or re-ranked Most Viewed group to appear without relaunching. Manual
refresh and retry continue to expose the established loading and failure
states; a removed group clears a now-invalid focus ID.

Atlantide view files are intentionally thin adapters. They translate Celesti
presentation state into Sabella component inputs and attach product-specific
remote actions. New visual primitives must be added to Sabella with a catalog
fixture before Atlantide consumes them; do not add local fonts, colors, view
modifiers, component styling, or brand artwork here.

## Local API verification

Release builds always use `https://api.celesti.gaulatti.com`. Debug builds may
set `CELESTI_API_BASE_URL` to an absolute HTTP(S) base such as
`http://localhost:3000` so a named tvOS simulator can exercise Mattone's root
Compose stack. Invalid, credential-bearing, query-bearing, or fragment-bearing
overrides fail startup instead of falling back. The override is compiled out of
Release builds and changes the shared base for registration, channel browsing,
viewing delivery, telemetry, SSE, and device actions together.

## Stream stall watchdog

Every AVPlayer-backed player runs its own `StreamStallWatchdog`, a pure state
machine with an injected clock, sampled every 0.75 s: each quad and emergency
pane (`QuadrantPlayer`, sampled by its update loop) and the single-player view
(`CelestiStore`, on a dedicated timer beside its 3 s health check). While a player is meant to be playing, a
stream is stale when its position has not advanced for 8 s, or when no new video
frame arrived for 8 s. Frames come from an `AVPlayerItemVideoOutput` on the
AVPlayer path (`hasNewPixelBuffer`, consumed with `copyPixelBuffer`); audio-only
streams and the KSPlayer path expose no frame signal and are judged on the clock
alone (the single-player view does not run the watchdog on the KSPlayer path,
which has no health timer there). A paused player, including one the user paused,
is never restarted, and a stream that has never played
since it was started is left to connect.

A stale stream restarts only that player: the same URL is released and prepared
again. The first restart is immediate; each next one waits 5 s, then 15 s, then
60 s, then 60 s again after the previous one (staleness needs 8 s of silence
after every restart, so the effective gaps are 8, 15, 60 s). Two minutes of
continuous healthy playback reset the sequence. The tile shows a "Reconnecting…"
badge from the restart until the clock has moved again and, where there is a
frame signal, a frame has arrived. Each restart is logged
(`event=stall_restart`) and reported as a `live_recovery` telemetry event with
`reason`, `attempt` and `restarts` metadata. The single-player view's old
position-only `frozen_playback` recovery is replaced by this watchdog; its
buffering-stall recovery and offline probes are unchanged. A restart there
re-resolves and prepares the same URL again.

## Command connection and playback commands

The device keeps one server-sent-events connection to Mattone for its commands. Mattone re-sends a
device's current stream commands (the single stream, or one per quad slot) every time that connection
opens. Two rules keep a reconnect from touching playback:

- A play command for the stream already playing, with the same channel, on a player that is active and
  not failed, is ignored (`PlaybackCommandPolicy`). Recovery, the offline probe and an explicit
  `restart_stream` still start the stream over. Before this, each reconnect stopped and restarted the
  player, so a connection the server closed every two seconds made the picture rebuffer about every
  three.
- A connection that the server closed is reopened after one second when it had lasted ten seconds or
  more, and after 1, 2, 4, 8, 16 then 30 seconds while connections keep ending sooner
  (`CommandStreamReconnectPolicy`); it was reopened at once with no wait.

Telemetry follows Mattone's DTO: the app never sends `streamUrl` (stream URLs can carry credentials),
and event metadata is limited to Mattone's typed keys, converted by `TelemetryPrivacy.backendMetadata`
(for example `observedBitrate` is sent as `throughputBps` and the player state as `isPlaying`). An
event outside the DTO is rejected as a whole with HTTP 400, which had left Mattone with no playback
telemetry from tvOS.

## Device-state talkback

Without it, every reconnect (a Mattone restart, an app restart) put the TV back on what the server ordered last: a
channel the viewer picked on the TV itself never reached Mattone. `DeviceStateSync.swift` (in the tested package)
implements the pinned contract shared with Mattone and the Android client:

- The command stream opens with `state_sync=1`. A server that knows it sends one `state` event after `connected`
  instead of the `m3u` replay; an older server ignores the query and replays as before, which is handled as before.
- Each change made on the TV (a channel picked in the channel library, leaving the library, leaving playback with
  Menu/Back from single, quad or emergency) is sent as `PUT /devices/me/state` with `X-Device-ID` and the device
  credential when there is one. Changes that came from the server (`m3u`, `stop`, `seize`, layout commands, a
  `state` event, a 409 body) are never reported. Device controls act through Mattone's own routes, so they report
  nothing either.
- The unacknowledged report is kept in `UserDefaults` (`celesti.device-state-pending-report`), together with the
  `m3u`-style commands that play it (channel, url, title, logo, medium, layout and slot), across restarts and
  sent again on every new connection and with backoff (1 s doubling to 60 s) until Mattone answers. 200
  acknowledges; 409 carries the server's newer state, which the TV applies; 404 or 405 (a server without the route)
  and 400 drop the report without retrying.
- On a `state` event the TV keeps an unacknowledged change newer than `stateUpdatedAt` (or any, when it is null) and
  reports it again; otherwise it drops the change and applies the server's state: it switches layout when that
  differs, stops slots the server no longer lists, and plays the commands through the normal `m3u` path, which leaves
  a healthy stream of the same channel alone. The channel library already playing the server's channel is left as it
  is. Single with no command stops.
- On a cold start with a pending report, the stored commands are played at once through the server-command path,
  before the command stream opens and whatever its `state` event decides, and are not reported again. The commands
  are cleared with the report: on a 200, on a 409 (the server's state is then applied), or when a newer server
  `state` wins.

## Device controls and credential

`DeviceCredential.swift` (pairing, keychain, rotation, the command stream's request) and `DeviceControl.swift` (state,
actions, view model) are in the tested package; `DeviceControlView.swift` is the screen, native focusable lists reached
from the home screen's user menu. Controls act only through Mattone and then read `GET /devices/whoami` back; the
screen keeps no state of its own. See [`device-control-capabilities.md`](device-control-capabilities.md).

## Channel viewing history

`ChannelViewingHistoryController` owns each active channel's attribution. The
on-device browser passes Sabella's semantic `SabellaTVPlaybackActivity` callback
into it. Remote single playback reports the same product states only when a
command includes an authoritative channel UUID. Quad and emergency players
report each visible pane separately after the engine's media position advances;
muting or changing audio focus does not remove a visible pane from viewing.
Expanding one quad pane pauses attribution for the three hidden panes until
the quad view returns.
Concurrent panes with the same channel ID share one active interval on that TV,
while distinct channels accrue independently. Emergency offline probe players
do not count. Per-request generation guards prevent older asynchronous stream
resolution from replacing newer media and attributing it to the newer channel.
Demo, guide focus, and preview paths never enter the controller.

Only engine-confirmed advancing media in an active application counts. Starting,
buffering, pause, app inactivity or background, recovery delay, failure, stop,
and channel changes close the current interval immediately. Foreground radio can
therefore count, while background radio cannot. A source switch claims the
tracker before the new stream can become active, and every late callback from
the replaced source is ignored. The accumulator uses monotonic time for duration;
wall time only anchors the API timestamps.

While playback remains active, a task checkpoints no later than every 60
seconds. Each successful checkpoint first atomically persists segments of at
most 60 seconds to `DurableChannelViewingOutbox`; a stopping transition flushes
the whole-second remainder and discards only sub-second residue. The production
outbox is stored as versioned data under the app-private
`celesti.channel-viewing-outbox` user-defaults key because tvOS denies ordinary
file creation in its app-data Documents and Application Support directories. It
uses schema version `1`, a 1,000-segment bound, verified preference writes,
and stable client-generated `segmentId` values across retries and relaunches.
Corrupt or future schemas fail closed instead of being overwritten.

`MattoneChannelViewingTransport` posts the exact landed DTO to
`https://api.celesti.gaulatti.com/channel-viewing/segments` with the registered
`X-Device-ID`. The outbox starts draining after device registration, when the
network becomes available, on app activation, and after enqueue. `recorded` and
`duplicate` are terminal success. Network errors, HTTP 408/425/429, and 5xx
responses retain the segment and retry with bounded 1, 2, 4, 8, 16, then
30-second delays. Other HTTP rejections remain durable and are skipped so one
foreign or invalid channel cannot block unrelated segments.

Viewing delivery is separate from playback reliability telemetry. Protected
unified logs expose only bounded results (`recorded`, `duplicate`, `retry`,
`terminal_rejection`, or persistence failure) and retry timing. They never log
device, channel, segment, URL, timestamp, or payload values. Mattone owns the
server-side viewing counter and database aggregate.

Signed Release creation, physical-device installation, production smoke,
rollback, and the destructive uninstall boundary are documented in
[`internal-distribution.md`](internal-distribution.md).

## Remote stop routing

A remote `stop` applies where its position says, by the layout the device is in
(`StopCommandPolicy`), the same as on Android TV: a position 0 to 7 in emergency
stops that pool slot; a position 0 to 3 in quad stops that quadrant; a position
0 to 3 in single (or any layout without quadrants) changes nothing, because
Mattone sends a quadrant stop before every quad play and from "stop this
quadrant" and it must not end a stream that is not in a quadrant; a stop with
no position, or a position that is not a slot, stops everything and returns to
single. The legacy `layout`, `quad` and `quad_stop` commands remain handled but
are not sent by Mattone.
