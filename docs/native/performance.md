# Signed Mac workspace comparison

The comparison on 22 November 2026 used the local arm64 Electron package in `dist/mac-arm64/Hangar.app` and the certificate-signed native release in `native/.build/Hangar.app`. Both ran on the same Mac with macOS 27.2.1. The code directory hashes were `5a0bc84fbb0c574b42e9d73b57034821242938cf` for Electron and `0b51209e6456a4e43fbb7a6f809090db45c04de8` for native.

Each round launched Electron followed by native, first with one visible pane and then with four. Each launch started in a fresh temporary profile with the same five loopback services, account-sharing policy and disabled blocking, notifications and keep-running options. The benchmark kept the display awake during the final comparison. Real provider pages, calls and a paired messaging helper were outside this fixture.

Launch time runs from process creation until every visible page reports its second animation frame and the control socket is usable. Switch time runs from the focus command to the newly focused document's next frame, measured after warming both services. Four-pane resizing measures maximising and restoring the focused pane through the public control socket. Direct window-drag latency requires a separate measurement.

Idle samples sum RSS and CPU over the app and its descendant processes after two seconds of settling. Each launch has three samples about 0.6 seconds apart. CPU is expressed as a percentage of one core. Wake peak is the largest sampled process-tree RSS from selection of a previously sleeping service through its first second of wake and first new rendered frame. Samples are roughly 0.1 seconds apart. Summed RSS includes shared pages and can differ from physical memory use.

## Results

Values are medians, with the minimum and maximum in parentheses. Each row includes three launches, six warm switches, nine idle samples and three wakes. The four-pane rows also include six maximise or restore operations. Every warm switch in the final comparison produced a focused-page frame. [Individual samples](performance-samples.json)

| Build | Panes | Launch (ms) | Warm switch (ms) | Pane resize (ms) | Idle CPU (%) | Idle RSS (MiB) | Wake peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Electron | 1 | 343 (338–350) | 9.5 (8–15) | — | 0 (0–0) | 521.4 (518.9–521.5) | 721.8 (721.4–722.4) |
| Native | 1 | 699 (631–943) | 19.5 (17–28) | — | 4.4 (0–10.9) | 888.9 (888.6–891.7) | 1,237.4 (1,235.4–1,240.1) |
| Electron | 4 | 372 (366–383) | 8.5 (5–11) | 3.5 (2–7) | 0 (0–1.5) | 1,083.4 (1,082.8–1,084.6) | 1,191.4 (1,191.1–1,191.5) |
| Native | 4 | 807 (801–899) | 8 (6–14) | 12 (8–28) | 4.4 (0–10.9) | 1,459.9 (1,457.3–1,465.4) | 1,580.2 (1,574.8–1,583.3) |

The first measurements exposed two issues. Hangar parsed the full EasyList when every account had blocking disabled, and cached browser views could reattach after the focus callback had already run. The release defers building the bundled filter index until a connection needs it and restores focus when the selected browser view reattaches. The filter contract checks the first blocked request, allowed requests and cosmetic filtering in both modes.

Native still took longer to launch and used more memory at idle and on wake in every round. Its one-pane process tree contained eight processes against Electron’s five. Its four-pane tree contained thirteen against eleven. The remaining memory difference needs per-process profiling on real services. Four-pane warm-switch timing overlapped across builds. Window-drag timing, sustained idle behavior under daily load and battery impact remain unmeasured.
