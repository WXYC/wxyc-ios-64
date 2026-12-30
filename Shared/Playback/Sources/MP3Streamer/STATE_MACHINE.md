# MP3Streamer State Machine

How the streamer, HTTP client, decoder, and audio player interact.

## Component Interaction

```mermaid
stateDiagram-v2
    direction TB

    state "MP3Streamer (StreamingAudioState)" as Streamer {
        [*] --> idle
        idle --> connecting : play()
        connecting --> buffering : HTTP .connected
        buffering --> playing : buffer threshold reached
        playing --> stalled : player .stalled event
        stalled --> playing : buffer threshold reached
        playing --> idle : stop()
        buffering --> idle : stop()
        connecting --> idle : stop()
        stalled --> idle : stop()
        playing --> error : player .error
        connecting --> error : connect() throws
        error --> idle : stop()
        error --> connecting : play() [calls stop() first]
        stalled --> connecting : play() [calls stop() first]
        connecting --> connecting : play() [calls stop() first]
        buffering --> connecting : play() [calls stop() first]
        playing --> playing : play() [no-op]
        paused --> playing : play() [resume]
        playing --> paused : pause()

        state "Reconnect Logic" as Reconnect {
            playing --> reconnecting : HTTP .disconnected / .error
            buffering --> reconnecting : HTTP .disconnected / .error / startup timeout
            stalled --> reconnecting : HTTP .disconnected / .error
            connecting --> reconnecting : HTTP .error / startup timeout
            reconnecting --> reconnecting : HTTP .error / startup timeout
            reconnecting --> buffering : HTTP .connected
            reconnecting --> error : backoff exhausted, no audio played yet
        }

        note right of idle
            .disconnected events are
            IGNORED in connecting,
            reconnecting, idle, paused,
            and error states.
            EVERY HTTP and player event
            is ignored in idle
        end note
    }
```

## HTTP Client Events

```mermaid
stateDiagram-v2
    [*] --> disconnected
    disconnected --> connected : connect()
    connected --> streaming : data arrives
    streaming --> disconnected : disconnect() / network loss
    connected --> disconnected : disconnect()
```

Events emitted: `.connected`, `.data(Data)`, `.disconnected`, `.error(Error)`

## Audio Engine Player

```mermaid
stateDiagram-v2
    [*] --> stopped
    stopped --> playing : play()
    playing --> stopped : stop()
    playing --> paused : pause()
    paused --> playing : play()
```

`stop()` sets `isPlaying = false` before draining the scheduling queue via `schedulingQueue.sync {}`, then calls `playerNode.stop()` inside that sync block. The `scheduleBuffers()` async block guards on `isPlaying` as defense-in-depth.

Events emitted: `.started`, `.stopped`, `.paused`, `.stalled`, `.recoveredFromStall`, `.needsMoreBuffers`, `.error(Error)`

## Decoder Lifecycle

```mermaid
stateDiagram-v2
    [*] --> waiting
    waiting --> decoding : decode\(data)
    decoding --> waiting : yields PCM buffer
    decoding --> [*] : stop() replaces decoder
```

On `stop()`, the decoder is replaced with a fresh instance. The old decoder's `deinit` calls `bufferContinuation.finish()`, terminating its `AsyncStream` and discarding up to 32 stale PCM buffers.

The same replacement happens in three other places. Two go through `resetStreamIO()`: when `play()` is called from a stuck state, and when the startup watchdog escalates. The watchdog case exists because a decoder that connected and still produced no audio may itself be what is broken, and a reconnect that reused it would time out again (#1130). The third is when a reconnect opens (`.connected`): only the decoder is replaced, and the engine keeps running, so what the old decoder has not delivered yet cannot count toward the new connection's threshold. Until then, a reconnect after a mid-playback HTTP drop keeps its decoder (see [Audio Received Before the Drop](#audio-received-before-the-drop)).

## Data Flow

```mermaid
flowchart LR
    Server["HTTP Server"]
    HTTP["HTTPStreamClient"]
    Decoder["MP3StreamDecoder"]
    Streamer["MP3Streamer"]
    Player["AudioEnginePlayer"]
    Queue["PCMBufferQueue"]

    Server -- "MP3 bytes" --> HTTP
    HTTP -- ".data(Data)" --> Streamer
    HTTP -- ".connected / .disconnected / .error" --> Streamer
    Streamer -- "decode(data:)" --> Decoder
    Decoder -- "decodedBufferStream<br>(PCM buffers)" --> Streamer
    Streamer -- "enqueue<br>(buffering/stalled)" --> Queue
    Queue -- "dequeueAll" --> Streamer
    Streamer -- "scheduleBuffer()<br>(playing: direct)" --> Player
    Streamer -- "scheduleBuffers()<br>(from queue)" --> Player
    Player -- ".stalled / .recoveredFromStall<br>.needsMoreBuffers / .error" --> Streamer
    Streamer -- "connect() / disconnect()" --> HTTP
    Streamer -- "play() / stop()" --> Player
    Streamer -- "reset() / replace" --> Decoder
```

## PlayerStateBox (AudioEnginePlayer internal)

Thread-safe atomic state inside `AudioEnginePlayer` that drives stall detection and the scheduling queue guard.

```mermaid
stateDiagram-v2
    state "isPlaying" as IP {
        [*] --> false_p
        false_p --> true_p : play()
        true_p --> false_p : stop() / pause()
    }

    state "isStalled" as IS {
        [*] --> false_s
        false_s --> true_s : setStalledIfPlaying()<br>[count == 0 && isPlaying]
        true_s --> false_s : clearStalledIfSet()<br>[new buffers arrive]
    }
```

The `stop()` sequence depends on this ordering:
1. `stateBox.isPlaying = false` -- in-flight scheduling blocks see this immediately
2. `schedulingQueue.sync { playerNode.stop() }` -- drains queue, then clears buffers
3. `scheduleBuffers()` guards on `stateBox.isPlaying` as defense-in-depth

## Reconnect Attempts

`.reconnecting` covers the whole ramp: every backoff wait and every attempt. The streamer never publishes `.error` between attempts, because `AudioPlayerController` reads `.error` as a request that has ended. It would show play instead of pause, treat a tap as a new play, and restart the ramp when the app is foregrounded.

`HTTPStreamClient.connect()` never throws: it starts the request and returns, and the outcome arrives later as an event. Each attempt arms the startup watchdog as it starts, so an attempt that gets no answer also counts against the ramp. The watchdog is disarmed during backoff waits.

How an exhausted ramp ends depends on whether this session has played audio:

| Audio played? | State | Event | What happens next |
|---------------|-------|-------|-------------------|
| No | `.error` | `.error` | The start failed. The listener can retry. |
| Yes | `.reconnecting` | `.stall` | The controller takes over with its own ramp and then its uncapped holding pattern. |

The two ramps run one after the other. The controller's `play()` starts a fresh session, so the same outage is not handed over twice.

The ramp resets when the server responds (`.connected`), on `stop()`, on a `play()` that replaces a stuck session, and after exhaustion.

## Audio Received Before the Drop

Decoding is asynchronous, so the last chunks received before a disconnect arrive as buffers when the state is already `.reconnecting`. If the connection was lost during `.playing`, the streamer schedules them directly, which plays out everything that was received. They change no state, disarm nothing, and do not count as recovery.

This ends at the first of:

- **The engine runs dry** (`.stalled`). Later buffers are dropped: the listener has already heard the gap, and a fraction of a second of old audio inside it would be a blip.
- **The next connection opens** (`.connected`), which replaces the decoder.
- **Stream I/O is reset**, by `stop()`, a new `play()`, or the startup watchdog.

## Events Queued Across stop()

`stop()` cannot retract events that the HTTP client or the audio player has already queued, so an `.idle` streamer drops every event it receives. If `stop()` lands while `connect()` is still running, the connection may open afterwards; the streamer then disconnects it as soon as `connect()` returns.

## State Mapping

`StreamingAudioState` (internal, 9 cases) is projected to `PlayerState` (public, 5 cases) for consumers.

```mermaid
flowchart LR
    subgraph "StreamingAudioState (MP3Streamer)"
        idle["idle"]
        paused["paused"]
        connecting["connecting"]
        buffering["buffering"]
        reconnecting["reconnecting"]
        playing_s["playing"]
        stalled_s["stalled"]
        error_s["error"]
    end

    subgraph "PlayerState (public API)"
        ps_idle["idle"]
        ps_loading["loading"]
        ps_playing["playing"]
        ps_stalled["stalled"]
        ps_error["error"]
    end

    idle --> ps_idle
    paused --> ps_idle
    connecting --> ps_loading
    buffering --> ps_loading
    reconnecting --> ps_loading
    playing_s --> ps_playing
    stalled_s --> ps_stalled
    error_s --> ps_error
```

## Reconnect Guard

The `.disconnected` handler only triggers `attemptReconnect()` from these states:

| State | Reconnect? | Reason |
|-------|-----------|--------|
| `.playing` | Yes | Unexpected disconnect during playback |
| `.buffering` | Yes | Connection lost while buffering |
| `.stalled` | Yes | Connection lost while stalled |
| `.connecting` | No | Stale event from stop()/play() cycle |
| `.reconnecting` | No | Already reconnecting |
| `.idle` | No | Intentional stop |
| `.paused` | No | User paused |
| `.error` | No | The session has already ended |
