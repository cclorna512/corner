# How Agent Corner sizes a pet

**Every session uses its own reading.** Opening, hiding or rearranging another session cannot rescale it. Installed RAM sets the upper end of the scale. Free memory, Mac usage, memory pressure and the largest current session have no role in sizing.

## What changed

- Up to 120 MiB, pets keep their old dimensions on the tested Macs.
- In the middle range, growth is concentrated around the readings where a taller cloud could obscure the difference between it and a heavier crab. For example, on a 16 GiB Mac, a 430 MiB crab is 10.5% taller than a 288 MiB cloud, up from 4.3%.
- Above 1 GiB, each Mac spreads the remaining width across its own installed capacity. An 8 GiB pet reaches full size on an 8 GiB Mac and has room to grow on a 32 GiB Mac.
- Amber ↑ still appears when a session exceeds 25% of installed RAM. Equality does not trigger it. This threshold flags a large individual footprint. It says nothing about system memory pressure. Hidden sessions use the same individual threshold. A hidden subtotal alone cannot trigger it.

## Target dimensions

All examples are independent simulated readings at 100% zoom, before rounding or suppressing small movements. Dimensions are width × height in points.

| Installed RAM | Session | Pet | Original | Current |
| ---: | ---: | --- | ---: | ---: |
| 32 GiB | 35 MiB | Cloud | 32.51 × 28.61 | 32.51 × 28.61 |
| 32 GiB | 68 MiB | Cloud | 41.51 × 36.53 | 41.51 × 36.53 |
| 32 GiB | 115 MiB | Cloud | 58.38 × 51.38 | 58.38 × 51.38 |
| 16 GiB | 288 MiB | Cloud | 66.87 × 58.85 | 62.50 × 55.00 |
| 16 GiB | 430 MiB | Crab | 83.28 × 61.39 | 82.42 × 60.76 |
| 32 GiB | 1 GiB | Crab | 99.96 × 73.68 | 99.96 × 73.68 |
| 32 GiB | 8 GiB | Crab | 112.20 × 82.71 | 108.30 × 79.84 |
| 32 GiB | 16 GiB ↑ | Crab | 112.20 × 82.71 | 110.31 × 81.32 |
| 32 GiB | 32 GiB ↑ | Crab | 112.20 × 82.71 | 112.20 × 82.71 |
| 64 GiB | 50 MiB | Cloud | 36.15 × 31.81 | 36.15 × 31.81 |
| 64 GiB | 32 GiB ↑ | Crab | 112.20 × 82.71 | 110.64 × 81.55 |

## Formula

[RAMScale and Capacity](Sources/Model.swift) operate in GiB. Let R be the installed physical memory and x the session reading clamped between 0 and R. For R ≤ 0 use the minimum factor 0.45. For R ≥ 2, the fixed points are k = 120/1024, h = 0.5 and g = 1. For smaller synthetic capacities the general definitions are g = min(1, R/2), h = g/2 and k = min(120/1024, h/2).

| Reading | Intermediate value | Width factor |
| --- | --- | --- |
| 0 through k | `t = x/k` | `sqrt(0.45² + (0.95² − 0.45²) × t²)` |
| k through h | `t = (x − k)/(h − k)`, `u = max(0, 2t − 1)` | `0.95 + 0.40 × (0.20t + 0.80u² × (3 − 2u))` |
| h through g | `t = x/h − 1` | `1.35 + 0.12 × t²` |
| g through R | `t = log2(x/g) / log2(R/g)` | `1.47 + 0.18 × t^0.75` |

Multiply the factor by 68 pt for crabs or 63.5 pt for clouds. Height is width times 258/350 or 308/350 respectively. The species have similar visible areas for equal readings. The original artwork, zoom limits, CPU formula, activity state and sampling are unchanged.

The 1 GiB point keeps 89.1% of the maximum width on every tested machine. This leaves 12.24 pt for a crab and 11.43 pt for a cloud. A trial giving 5% more width per doubling made heavy sessions easier to rank, but cost over 6 pt of separation between the 35 MiB cloud and 115 MiB crab on a 32 GiB Mac. The selected curve preserves both light sizes.

## Keeping the panel steady

[SizeTarget](Sources/Presentation.swift) keeps the measured width, the last accepted layout width and the space allowance separate. On an ordinary RAM resize it reserves the larger of the new width and the original formula's width at that reading. The original formula reaches its ceiling at one quarter of RAM. This keeps room for large neighbors to swap. The layout accepts a change of at least 1 pt in RAM or 3 pt in CPU immediately. Smaller changes accumulate from the last accepted layout width. The number and warning follow each reading.

[PanelSizing](Sources/PanelLayout.swift) uses the larger reservation across the two metrics for spacing and headroom. Four-pet centering uses the accepted layout widths from both metrics. The four-pet reference columns moved together by 0.5 pt to 69.5 and 180 pt. Their spacing is unchanged. Zoom scales the whole panel and its hit targets together.

### When a small change settles

The panel can correct a pet's artwork inside its existing slot. All thresholds use unscaled points. This works across agents and poses without any additional polling.

1. If a RAM change stays below the normal 1 pt layout threshold but the target differs from the displayed RAM artwork by at least 0.4 pt, the first complete reading starts a count.
2. Count distinct samples within 0.1 pt of the first target. A reading outside that band starts a fresh count if it still qualifies. A redraw of the same sample adds nothing.
3. On the fifth qualifying sample, try the latest target. A smaller image fits. A larger image must leave at least 2 pt of total horizontal clearance in its slot and fit below the reserved headroom. A blocked change keeps the previous fitting artwork. The next ordinary resize clears any correction immediately.
4. A missing or partial RAM reading, failed scan, wake, backward clock or gap of at least three seconds breaks the sequence. A missing reading retains the last fitting image. State follows each visible session through swaps and is discarded when the session leaves the visible lineup.

Only the returned RAM artwork changes. The saved layout, centering, slot sizes, click targets and CPU sizes use the ordinary thresholds. A drag holds the original grid until release. Reduce Motion applies the new width without animation.

For example, three clouds going from 265, 225 and 512 MiB to 200, 288 and 640 MiB keep their old widths for four polls. At poll five, widths change from 62.204, 61.686 and 85.725 pt to 61.362, 62.502 and 86.201 pt. The first two clouds return to the right size order. The panel dimensions and hit areas stay fixed.

## Limits and checks

Size remains a visual cue. The 200 and 288 MiB clouds are only about 1.14 pt apart in width, or 0.97 pt at 85% zoom. Close readings can appear tied or out of order while settling, when the gap is under 0.4 pt or when growth cannot fit. High values can also look close, especially on large machines. A reading beyond installed RAM retains its number, with the artwork at its maximum target. Use the labels or inspector for exact comparisons.

- `make test` checks both species at every whole MiB through installed RAM for 15 simulated machines from 8 to 512 GiB. It also checks the reversed pair for 600 polls, repeated redraws, missing and partial readings, wake, drift, normal resizing, warnings and the final space available to each pet. Two sets of 7,920 cases cover alternating and same-species neighbors.
- `make window-check` exercises native panel controls, resizing and drag behavior. The fifth sample is queued during a cross-row drag with four or five visible pets. The check covers 85%, 100% and 175% zoom, labels on and off, metric switches, Reduce Motion and an immediate click on the dropped pet.
- `make render` creates `memory-mixed`, `memory-large` and `memory-extreme` at 1× and 2× in `.build/renders`. All readings are synthetic. These examples allocate no test workload.
- `make app preview-check` builds the two apps and verifies the standalone Preview bundle.

## Space above a single row

The panel reserves space for both CPU and memory. With two or three visible pets, at least 24 spare points for a continuous minute can reduce height without changing width, horizontal centers or requested zoom. The panel keeps the tallest baseline required during that minute. The original full refit for at least 15% area savings takes priority even while pending. Both require the last two polls to be complete. Missing readings, wake and polling gaps of three seconds restart the wait. Neither rule changes the RAM formula, size correction or warning threshold. Four or more visible pets still use only the full refit.
