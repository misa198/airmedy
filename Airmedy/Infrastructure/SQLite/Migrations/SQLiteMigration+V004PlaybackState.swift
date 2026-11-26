import Foundation

// Shipped migrations are immutable. Change the schema by adding a new version.
nonisolated extension SQLiteMigration {
    static let v004PlaybackState = SQLiteMigration(version: 4, name: "playback_state", sql: """
        CREATE TABLE playback_state (id INTEGER PRIMARY KEY CHECK (id=1), state TEXT NOT NULL);
        INSERT INTO playback_state(id,state) VALUES(1,'{"original":[],"order":[],"position":0,"volume":1,"muted":false,"shuffle":false,"repeatMode":"off","crossfadeSeconds":0,"maxQueueSize":1000,"eqEnabled":false,"activeEQ":"flat","eqPreamp":0,"stereoWidth":100,"eqOverrides":{},"customEQ":[],"normalizationEnabled":false,"normalizationMode":"track","normalizationTarget":-14,"normalizationPreventClip":true,"preventSleep":false,"autoAdvanceNotifications":true}');
        """)
}
