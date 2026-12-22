# Create metadata files exclusively on removable storage

## Context

The recorder publishes a complete temporary file with an exclusive rename. The Python launcher links a complete temporary file to the catalog name. A local exFAT card can reject both operations. A check for an existing path followed by a normal rename can overwrite a file that another writer created after the check.

## Decision

Keep the existing publication methods where available. Only when the file system reports that the operation is unsupported, create the destination with `O_CREAT | O_EXCL`. Write the same bytes and flush the file. Keep the catalog lock until publication ends. Keep atomic replacement for edits to the collection program.

## Consequences

A second writer cannot replace a report or catalog. On the fallback path, another reader can see a file before the write ends. A failed write triggers cleanup. An interruption can leave an incomplete file. Stop on an invalid catalog. Inspect the attempt and verify the stream before recovery.
