# Pairing

Pairing binds one Airmedy mobile installation to one Mac. Android's `SyncViewModel` and iOS's `SyncModel` own the connection beyond Sync Settings. An approved binding survives offline use and lets the client reconnect for library sync. [Android SyncViewModel](../../androidApp/src/main/kotlin/me/misa198/airmedy/SyncViewModel.kt) · [iOS SyncModel](../../iosApp/iosApp/Sync/SyncModel.swift)

## Platform status

| Capability | Shared | Android | iOS |
| --- | --- | --- | --- |
| Pair once | One desktop binding, QR and link validation, signed approval | Scanner page, clipboard, or link | Scanner sheet with camera, photo picker, clipboard, or link |
| Reconnect | Discovery record validation and sync compatibility | HiveMQ, Android NSD, default-network callbacks | `MQTTClient`, Bonjour, `NWPathMonitor` |
| Local Network | Platform owns consent | Runtime permission on Android 17 and newer | System Local Network prompt and Settings |

## Ownership and data flow

| Owner | Responsibility |
| --- | --- |
| Shared `PairingQrParser`, `PairingProtocol`, `MobilePairingUseCase` | Validate input, sign the request through the identity port, verify the reply, and save the binding through the store port. [Protocol](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/PairingProtocol.kt) · [Use case and ports](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCase.kt) |
| Android `MainActivity` and `SyncViewModel` | Route incoming links to Sync Settings, bind permission and lifecycle events, and coordinate the shared use case and the session. `HiveMqPairingTransport` handles the initial exchange. `HiveMqSyncSession` carries sync traffic after approval. [MainActivity](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [Pairing transport](../../androidApp/src/main/kotlin/me/misa198/airmedy/pairing/HiveMqPairingTransport.kt) · [Sync session](../../androidApp/src/main/kotlin/me/misa198/airmedy/pairing/HiveMqSyncSession.kt) |
| iOS app root and `SyncModel` | Route incoming links and coordinate the shared use case, connection, and lifecycle. `MQTTPairingTransport` and `SyncSession` use `MQTTClient` for the initial exchange and the ongoing session respectively. [iOSApp](../../iosApp/iosApp/iOSApp.swift) · [Pairing transport](../../iosApp/iosApp/Sync/Pairing/MQTTPairingTransport.swift) · [Sync session](../../iosApp/iosApp/Sync/Session/SyncSession.swift) · [MQTTClient](../../iosApp/iosApp/Sync/MQTT/MQTTClient.swift) |

## Shared contract

The desktop QR encodes the same `airmedy://pair/v2?...` URI as the copyable link. Scanning, pasting, and opening the link use `PairingQrParser`. The parser requires an IPv4 address, a valid port, a lowercase desktop UUID, and a 32-byte desktop public key. For example, a valid URI without `desktop_name` displays **Airmedy Desktop**. A v1 URI fails validation. [PairingQrParser](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/PairingProtocol.kt) · [Parser examples](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCaseTest.kt)

The transport subscribes to the response topic before sending the signed request and waits up to 135 seconds for a reply. The use case checks the response's protocol version, type, request and desktop IDs, decision, timestamp, and signature against the original request and QR key. For example, an approval for a previous request leaves the client unpaired even if it came from the same Mac. A verified rejection or expiration also leaves the binding empty. [MobilePairingUseCase](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCase.kt) · [Desktop approval and wire contract](../../../catalog/mobile-sync/README.md#pairing)

## Behavior

### Pair from Sync Settings

Open Settings → Sync to scan the Mac's QR or paste its copied link in the scanner. Opening a pairing link from another app also takes the user to Sync Settings. A valid approval displays the desktop and starts a separate attempt to bring the sync session online. If a desktop is already bound, the user must remove that binding before pairing again. [Android scanner](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/SyncScannerContent.kt) · [iOS Sync Settings](../../iosApp/iosApp/Features/Settings/SyncSettingsView.swift)

```mermaid
sequenceDiagram
    autonumber
    actor U as Mobile user
    participant M as Sync model
    participant P as MobilePairingUseCase
    participant T as Pairing transport
    participant D as Mac
    U->>M: Scan or paste a valid QR link
    M->>P: Pair using the QR link
    P->>P: Parse endpoint and sign request
    P->>T: Exchange signed pairing messages
    T->>D: Subscribe for the response, then publish the request
    alt Mac approves and mobile verifies the reply
        D-->>T: Signed approval
        T-->>P: Deliver response
        P->>P: Save desktop binding through store port
        P-->>M: Paired desktop
        M-->>U: Show desktop and attempt sync connection
    else Rejection, expiration, invalid reply, or transport failure
        T-->>P: Reply or transport outcome
        P-->>M: Pairing failure
        M-->>U: Show failure
    end
```

### Reconnect after a network change

While the app is visible, startup or foreground return, network availability or change, session loss, and opening Sync Settings can trigger reconnection. After about 750 ms of quiet, the model tries the last verified route once. It uses the QR route when there is no verified route. In parallel, it browses `_airmedy-pair._tcp` for up to 15 seconds. The shared resolver accepts a v2 record with a token matching the saved desktop public key, a valid IPv4 address, and a port that agrees with the advertised service port. A matching discovery route can retry while browsing is active. Connection or backgrounding stops the browse and its retries. [Android discovery](../../androidApp/src/main/kotlin/me/misa198/airmedy/pairing/TrustedDesktopDiscovery.kt) · [iOS discovery](../../iosApp/iosApp/Sync/Session/TrustedDesktopDiscovery.swift) · [Resolver examples](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/pairing/PairingBroadcastResolverTest.kt)

```mermaid
sequenceDiagram
    participant M as Sync model
    participant S as Sync session
    participant N as DNS-SD browser
    participant D as Mac
    Note over M: App returns to foreground after the Mac changes address
    par Saved route
        M->>S: Try last verified route once
        S->>D: Connect at old address
    and Discovery
        M->>N: Browse for up to 15 seconds
        D-->>N: Advertise new address
        N-->>M: Matching desktop endpoint
    end
    M->>S: Connect on the discovered route
    S->>D: Connect with sync compatibility hello
    D-->>S: Accept connection
    S-->>M: Connected endpoint
    M->>N: Stop discovery
    M->>M: Save new verified route
```

For example, if a router gives the same Mac a new IP, the phone can reconnect through discovery and try that new endpoint first next time. An accepted MQTT connection drives the Online state and updates the verified route. An incompatible connection refusal tells the user which app needs updating and keeps the binding. An idle session uses a 15-second MQTT keep-alive. Losing or replacing the network can close it before the keep-alive detects the loss. An active foreground transfer handles its own disconnect. [Android reconnection](../../androidApp/src/main/kotlin/me/misa198/airmedy/SyncViewModel.kt) · [iOS reconnection](../../iosApp/iosApp/Sync/SyncModel.swift) · [SyncCompatibility](../../sharedLogic/src/commonMain/kotlin/me/misa198/airmedy/sync/SyncCompatibility.kt)

## Android

On Android 17 and newer, `MainActivity` and Sync Settings request `ACCESS_LOCAL_NETWORK` before the client can pair, discover, open MQTT, or start sync. A valid incoming link can wait in the ViewModel until permission is granted. If Android stops offering the prompt, Sync Settings offers system app settings. Returning to the app refreshes access. For example, revoking permission stops discovery, MQTT, and active sync work while preserving the binding and downloaded music for offline playback. Android 12–16 have no separate LAN permission gate. [LocalNetworkAccess](../../androidApp/src/main/kotlin/me/misa198/airmedy/LocalNetworkAccess.kt) · [Android Sync Settings](../../androidApp/src/main/kotlin/me/misa198/airmedy/ui/screens/SyncContent.kt) · [AndroidNetworkChanges](../../androidApp/src/main/kotlin/me/misa198/airmedy/pairing/AndroidNetworkChanges.kt)

## iOS

iOS handles Local Network consent on first LAN access. `Info.plist` declares the prompt text and Bonjour service. The SwiftUI route passes a valid link directly to `SyncModel`. The system can block the exchange or browse if access is denied. For example, opening a link after denying Local Network can reach Sync Settings but cannot complete the MQTT exchange until access is allowed in system Settings. The scanner sheet also accepts a QR from a selected photo. [Info.plist](../../iosApp/iosApp/Info.plist) · [PairingScannerSheet](../../iosApp/iosApp/Features/Settings/PairingScannerSheet.swift) · [iOS link routing](../../iosApp/iosApp/iOSApp.swift)

## Persistence and lifecycle

| Platform | Mobile identity | Desktop binding and verified route |
| --- | --- | --- |
| Android | Pairing DataStore stores the mobile UUID and Ed25519 seed. An Android Keystore AES-GCM key encrypts the seed. | The same DataStore stores the approved desktop and the last accepted endpoint separately. [PairingPreferences](../../androidApp/src/main/kotlin/me/misa198/airmedy/pairing/PairingPreferences.kt) |
| iOS | A device-only Keychain item for each of the mobile UUID and Ed25519 private key, scoped by the app's bundle identity. | `UserDefaults` stores the approved desktop and the last accepted endpoint separately. A backup restored onto another device needs a new pairing. [PairingIdentityStore](../../iosApp/iosApp/Sync/Pairing/PairingIdentityStore.swift) |

Backgrounding stops normal reconnection. An open session has a five-minute idle timeout unless library transfer, playlist reconciliation, or a pending sync plan holds it. For example, when a signed desktop abort ends the plan wait in the background, the full idle timeout starts again if no other hold remains. Android uses its `dataSync` foreground service for transfer and plan wait. iOS requests finite system background time during a hold, so suspension or expiration can affect session availability. [Android session holds](../../androidApp/src/main/kotlin/me/misa198/airmedy/SyncViewModel.kt) · [Android transfer handoff](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [iOS session holds](../../iosApp/iosApp/Sync/SyncModel.swift)

Removing the desktop from mobile Sync Settings clears the binding, verified route, last sync time, and local library mirror, and closes the session. It keeps the mobile UUID and signing key. Both platforms block this action during an active transfer. For example, pairing again with the same Mac can receive automatic approval if that Mac still trusts the mobile identity. [Android Unpair](../../androidApp/src/main/kotlin/me/misa198/airmedy/SyncViewModel.kt) · [Android mirror cleanup](../../androidApp/src/main/kotlin/me/misa198/airmedy/MainActivity.kt) · [iOS Unpair](../../iosApp/iosApp/Sync/SyncModel.swift)

## Desktop interop

macOS owns approval, revocation, the MQTT wire contract, and the discovery record. Revoking a device on the Mac removes server-side trust and disconnects its session. The mobile binding and offline mirror remain until removed locally. To pair again after desktop revocation, remove the old binding in mobile Sync Settings and open a fresh QR or link. [Desktop pairing contract](../../../catalog/mobile-sync/README.md#pairing) · [Desktop revocation](../../../catalog/mobile-sync/README.md#revoke-a-trusted-device)

## Invariants

- Only a valid signed approval for the current request can commit a binding. QR and discovery data supply endpoints.
- Store the last accepted route against the bound desktop ID and retain the original QR endpoint. Neither a route change nor a connection refusal replaces the desktop identity.
- Permission denial, network loss, and temporary incompatibility preserve the binding. Local removal clears the mirror and route while retaining the installation's signing identity.

## Verification

From the repository root, the shared host suite exercises request topics, binding persistence, and discovery record validation. The Android host selectors cover deferred links, permission revocation, trusted route selection, background timing, network loss, and cleanup using test doubles. [Shared pairing tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/pairing/MobilePairingUseCaseTest.kt) · [Discovery resolver tests](../../sharedLogic/src/commonTest/kotlin/me/misa198/airmedy/pairing/PairingBroadcastResolverTest.kt) · [Android SyncViewModelTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/SyncViewModelTest.kt) · [LocalNetworkAccessTest](../../androidApp/src/test/kotlin/me/misa198/airmedy/LocalNetworkAccessTest.kt)

```bash
rtk proxy ./mobile/gradlew -p mobile :sharedLogic:testAndroidHostTest
rtk proxy ./mobile/gradlew -p mobile :androidApp:testDevDebugUnitTest --tests 'me.misa198.airmedy.SyncViewModelTest' --tests 'me.misa198.airmedy.LocalNetworkAccessTest'
```

With a Mac and an authorized device on each platform, exercise QR and link approval, Local Network denial and recovery, a changed Mac address, and desktop revocation. Check that a downloaded track still plays after permission denial or desktop revocation, and that local Unpair clears the mirror. On iOS, check the system prompt, photo import, and recovery after suspension on a physical device. [Mobile build and test setup](../build-and-release/README.md)
