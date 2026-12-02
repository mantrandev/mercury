# Mercury

> Mercury was born because Proxyman got too heavy.

A small, fast proxy for macOS that shows you the HTTP and HTTPS traffic of your apps. Each request also shows the path it took, so you can see why it was decrypted, tunneled or failed. The interface is in Vietnamese.

## What you can do

- Record HTTP, HTTPS, HTTP/2, WebSocket and SSE traffic.
- Decrypt HTTPS for the domains or apps you choose. Everything else passes through untouched.
- Change traffic with rules: Map Local, Map Remote, Block, Breakpoint and JavaScript scripts.
- Compose a request, send it again, or compare two flows.
- Slow the network down, spoof DNS, chain to another proxy, or run a reverse proxy.
- Send a client certificate (mTLS) to the hosts that ask for one. Takes a `.p12` file or a PEM pair.
- Capture from iOS Simulator, Android Emulator and real devices on the same network.
- Read bodies as JSON, GraphQL, gRPC, Protobuf, MessagePack, images or hex.
- Copy a request as cURL, Swift, Python, JavaScript, Kotlin, Go or HTTPie.
- Save a session and open it later. Sessions are HAR files.
- Run the same engine from the terminal with `mercury`.
- Send one terminal window through the proxy with `eval "$(mercury env)"`. Works for curl, Node and Python.
- Pause recording or turn the system proxy on and off from the menu bar.

## Run

Needs macOS 14 or newer and Swift 6.2.

```bash
swift build
swift test
./scripts/make-app.sh
```

`make-app.sh` puts `Mercury.app` in `build/`. Set `MERCURY_APP_DIR=/Applications` to install it.

To see HTTPS, trust the Mercury Root CA once. The app asks on first launch.

## Keys

| Keys | Action |
| --- | --- |
| ⌘ N | New request |
| ⌘ R | Send again |
| ⌘ F | Find a flow |
| ⌘ I | Show the path of a flow |
| ⌥ ⌘ R | Rules |
| ⌥ ⌘ D | Compare two flows |
| ⇧ ⌘ C | Copy as cURL |
| ⇧ ⌘ R | Pause or resume recording |
| ⌘ S | Save the session |

## Your data

Everything is saved in `~/Library/Application Support/Mercury/`: the Root CA, `rules.json` and `network.json`. Nothing leaves your computer.

Not supported yet: HTTP/3, auto-update.
