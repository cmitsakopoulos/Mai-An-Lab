# 5.3 Companion login import

Opening the status page can trigger migration before anyone attempts a
login. A failed read, invalid record or failed write leaves the legacy
Soulseek entry available for another attempt at the next launch. A failed
legacy read in a Mac development build also leaves the copy marker unset.

An existing catalogue entry wins, including a removal. Import copies the
legacy entry and leaves the original in its vault even after success.
Removing the catalogue login does not erase that original. A new, empty
catalogue using the same vault could therefore import it again. Retired
providers still follow the 5.3 cleanup path.

The tests use fake vaults, temporary files and an in-memory catalogue on
the Companion host. There is no change to the phone or the sync protocol.
