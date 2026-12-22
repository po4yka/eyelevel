# Buffer encoded frames on removable volumes

## Context

A flush to an SD card can take longer than the raw capture queue can absorb. In a Full HD test on exFAT, the queue filled at the first recovery marker. A separate test with generated data also showed long delays during synchronization. Average write speed alone cannot predict these delays. In a second test, one compression worker could not keep up with the camera when the size of the encoded frames increased. With two workers, another stall filled a 256 MiB queue after almost eight minutes of capture.

## Decision

Keep the raw capture limit. On removable storage, use two workers to calculate hashes and compress frames. Collect their results in capture order. Pass only the encoded frame and its metadata to a separate bounded serial queue. Allow about 17 s of backlog at 30 frames per second and 1.5 MiB per frame. Cap both bytes and item count. Write frames and drops in order. Flush pixel data in small batches between the mandatory recovery markers. See the [recorder limits](../specs/recorder.md#scenario-absorb-short-stalls-on-a-removable-volume).

## Consequences

The writer can wait for the card while compression continues. The second worker needs separate compression buffers. The queue consumes additional memory during a stall. A slow card can still fill it. Stop the recording in that case. Do not change pixel quality, skip frames or use the internal disk for temporary video.
