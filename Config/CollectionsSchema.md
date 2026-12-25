# Collections schema deployment

Container: `iCloud.com.aydinsareffhibbert.cleaningparty`, team `Z8RNM9MW75`.

Preserve the existing `CPTask` and `CPSession` production schema. Add these record types in Development, then deploy their additive definitions to Production before distributing the collections build:

| Record type | Custom fields | Stable record name |
| --- | --- | --- |
| CPQuickCompletion | payload: Bytes; modifiedAt: Date/Time | quick-UUID |
| CPRewardEvent | payload: Bytes; modifiedAt: Date/Time | reward-source-event-ID |
| CPCollectionLedger | payload: Bytes; modifiedAt: Date/Time | household-collection-ledger |
| CPStickerAward | payload: Bytes; modifiedAt: Date/Time | award-source-event-ID or recovery-ID |
| CPShowcaseUnlock | payload: Bytes; modifiedAt: Date/Time | showcase-milestone-ID |
| CPTimingEstimateExclusion | payload: Bytes; modifiedAt: Date/Time | estimate-UUID |
| CPGuestResetRoutine | payload: Bytes; modifiedAt: Date/Time | routine-guest-reset |

The free-release round starts fresh `CleaningPartyRelease3-UUID` household zones and a new local snapshot/context namespace. The owners explicitly excluded legacy beta-data migration. Both testers update before joining the new household; the historical fixed beta zone is not discovered or imported. Task support fields are stored directly in CPTask payloads. Timing exclusions/Undo are immutable policy events and never timing/completion records. The guest reset uses deterministic timestamp plus sorted-JSON conflict ordering. Deploy/read back the two additional production definitions before distributing the free-release candidate; the prior five types are already deployed with build 3 evidence.

The `payload` field holds the versioned Codable data. Custom fields are optional in CloudKit. `modifiedAt` is informational, not the concurrency mechanism: writes use CloudKit's record change tag and `ifServerRecordUnchanged`. The app reads custom-zone change feeds, so it does not need new public database queries or public access grants. Preserve private/shared zone permissions and the existing container identity.

Check the custom zone's atomic capability before multi-record transactions. The app keeps rewards pending if atomic writes or schema access fail; it must not manufacture local cloud-safe inventory as a fallback.

Retain before/after schema exports or console evidence, plus deployment confirmation and production read-back, with the release records. No reset-schema or destructive database action belongs to this migration. Real household account and offline/conflict acceptance follows the focused automated checks and remains separately recorded.
