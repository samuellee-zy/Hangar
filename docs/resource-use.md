# Mac resource use

[WorkspaceLifecycle](../native/mac/Sources/Lifecycle.swift) keeps visible panes and **Keep running** connections out of the background cache. The defaults are six cached background connections and a 30-minute idle interval. The sweep considers the least recently visible connections first. A disabled limit leaves the time-based rule independent.

Allowing sleep for a connection makes it eligible for eviction. A call, active media, download or edited page may keep it awake. After a refused automatic sleep the app waits 30 seconds before checking that pane again. Manual Sleep checks immediately. Save important drafts before relying on a site to restore them.

## Reproduce the measurements

On a Mac with the [prerequisites](../native/README.md#build-and-verify), run the following from the repository root. The benchmark uses one and four loopback pages. The endurance test hides a separate test app, uses 16 synthetic connections and checks the cache, draft, active pages and clean shutdown.

```sh
export HANGAR_NATIVE_APP_DIR="$PWD/native/.build/check"
native/build.sh --fixture
native/acceptance/build-contract.sh
python3 -B native/acceptance/workspace.py --benchmark --rounds 3 --output native/.build/benchmark.json
python3 -B native/acceptance/connection_scale.py --app "$HANGAR_NATIVE_APP_DIR/Hangar.app" --report native/.build/scale.json
python3 -B native/acceptance/endurance.py --app "$HANGAR_NATIVE_APP_DIR/Hangar.app" --seconds 7200 --report native/.build/endurance.json
```

Keep the Mac awake. Use the normal desktop for window and focus measurements. The hidden endurance test is independent of foreground input. Results under `native/.build` stay local.

Report elapsed time, page count, awake connections, process count, CPU and physical footprint together. Summed resident set sizes include shared browser library pages in multiple processes. Empty pages, a full mailbox, a video call and a sleeping account can have very different costs. Use the [connection review](native/connection-readiness.md#performance-and-remaining-work) for the available evidence and remaining real-account checks.
