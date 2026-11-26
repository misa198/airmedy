import Foundation

extension SQLiteStore: AnalysisRepository {
    func moodDensityGrid() throws -> MoodDensityGrid {
        let size = MoodDensityGrid.size
        let rows = try database().rows("""
            WITH buckets AS (
                SELECT max(0, min(CAST(danceability * ?1 AS INTEGER), ?1 - 1)) AS x,
                       max(0, min(CAST(energy * ?1 AS INTEGER), ?1 - 1)) AS y,
                       COUNT(*) AS count
                FROM track_features
                WHERE energy IS NOT NULL AND danceability IS NOT NULL
                GROUP BY x, y
            )
            SELECT total.count AS total, buckets.x, buckets.y, buckets.count
            FROM (SELECT COUNT(*) AS count FROM tracks) AS total
            LEFT JOIN buckets ON TRUE
            """, values: [.integer(Int64(size))])
        var counts = Array(repeating: Array(repeating: 0, count: size), count: size)
        var analyzed = 0
        for row in rows where row["count"] != .null {
            let count = Int(row["count"]!.integer)
            counts[Int(row["x"]!.integer)][Int(row["y"]!.integer)] = count
            analyzed += count
        }
        return MoodDensityGrid(counts: counts, analyzedCount: analyzed, totalCount: Int(rows[0]["total"]!.integer))
    }

    func analysisSettings() throws -> AnalysisSettings {
        guard let row = try database().rows("SELECT library_analysis_enabled,library_analysis_workers,mood_derivation_version,analysis_generation,percentile_generation FROM app_settings WHERE id=1").first else {
            throw LibraryError.invalidSettings
        }
        return AnalysisSettings(enabled: row["library_analysis_enabled"]!.integer != 0,
                                workers: Int(row["library_analysis_workers"]!.integer),
                                moodVersion: Int(row["mood_derivation_version"]!.integer),
                                generation: Int(row["analysis_generation"]!.integer),
                                percentileGeneration: Int(row["percentile_generation"]!.integer))
    }

    func saveAnalysisSettings(enabled: Bool?, workers: Int?) throws {
        let db = try database()
        try db.transaction {
            if let enabled {
                try db.run("UPDATE app_settings SET library_analysis_enabled=? WHERE id=1", values: [.integer(enabled ? 1 : 0)])
                if !enabled {
                    var playback = try loadPlayback()
                    playback.normalizationEnabled = false
                    try savePlayback(playback)
                }
            }
            if let workers { try db.run("UPDATE app_settings SET library_analysis_workers=? WHERE id=1", values: [.integer(Int64(workers))]) }
        }
    }

    func markAnalysisChanged() throws {
        try database().run("UPDATE app_settings SET analysis_generation=analysis_generation+1 WHERE id=1")
    }

    func pendingAnalysis(limit: Int) throws -> [String] {
        try database().rows("SELECT id FROM tracks WHERE analysis_pending_mask != 0 ORDER BY created_at,id LIMIT ?",
                            values: [.integer(Int64(limit))]).map { $0["id"]!.string }
    }

    func analysisTrack(id: String) throws -> AnalysisTrack? {
        let sql = """
            SELECT t.id,t.path,t.file_size,t.mtime,t.analysis_pending_mask,
                   w.id AS folder_id,w.path AS folder_path,w.bookmark_data
            FROM tracks t JOIN watched_folders w ON
              (t.path = w.path OR substr(t.path,1,length(w.path)+1) = w.path || '/')
            WHERE t.id=? ORDER BY length(w.path) DESC LIMIT 1
            """
        guard let row = try database().rows(sql, values: [.text(id)]).first else { return nil }
        return AnalysisTrack(id: id, path: row["path"]!.string, size: row["file_size"]!.integer,
                             mtime: row["mtime"]!.integer,
                             folder: AccessibleFolder(id: row["folder_id"]!.string, path: row["folder_path"]!.string,
                                                      bookmark: row["bookmark_data"]!.data),
                             pending: AnalysisComponents(rawValue: Int(row["analysis_pending_mask"]!.integer)))
    }

    func saveFeatures(id: String, stamp: (Int64, Int64), features: TrackFeatures, components: AnalysisComponents) throws -> Bool {
        let db = try database()
        var saved = false
        try db.transaction {
            guard let row = try db.rows("SELECT file_size,mtime FROM tracks WHERE id=?", values: [.text(id)]).first,
                  row["file_size"]!.integer == stamp.0, row["mtime"]!.integer == stamp.1 else { return }
            let fields: [(String, Double)] = components.contains(.ffmpeg) ? [
                ("loudness_lufs", features.loudnessLUFS), ("loudness_range", features.loudnessRange),
                ("true_peak", features.truePeak), ("rms", features.rms), ("crest", features.crest),
                ("spectral_centroid", features.spectralCentroid), ("spectral_rolloff", features.spectralRolloff),
                ("spectral_flatness", features.spectralFlatness), ("spectral_flux", features.spectralFlux), ("zcr", features.zcr)
            ] : []
            let rhythm: [(String, Double)] = components.contains(.aubio) ? [("tempo", features.tempo), ("onset_variance", features.onsetVariance)] : []
            let columns = fields + rhythm
            let names = columns.map(\.0)
            try db.run("INSERT INTO track_features(track_id,analyzed_at,\(names.joined(separator: ","))) VALUES (?,strftime('%Y-%m-%dT%H:%M:%fZ','now'),\(Array(repeating: "?", count: names.count).joined(separator: ","))) ON CONFLICT(track_id) DO UPDATE SET analyzed_at=excluded.analyzed_at,mood_version=0,energy=NULL,danceability=NULL,brightness=NULL,\(names.map { "\($0)=excluded.\($0)" }.joined(separator: ","))",
                       values: [.text(id)] + columns.map { .real($0.1) })
            for (bit, name) in [(AnalysisComponents.ffmpeg, "ffmpeg"), (.aubio, "aubio")] where components.contains(bit) {
                try db.run("INSERT INTO track_analysis_components(track_id,component,version,status) VALUES (?,?,1,'complete') ON CONFLICT(track_id,component) DO UPDATE SET version=1,status='complete'",
                           values: [.text(id), .text(name)])
            }
            try db.run("UPDATE tracks SET analysis_pending_mask=analysis_pending_mask & ? WHERE id=?",
                       values: [.integer(Int64(~components.rawValue)), .text(id)])
            try db.run("UPDATE app_settings SET analysis_generation=analysis_generation+1 WHERE id=1")
            saved = true
        }
        return saved
    }

    func failAnalysis(id: String, stamp: (Int64, Int64), components: AnalysisComponents) throws {
        let db = try database()
        try db.transaction {
            guard let row = try db.rows("SELECT file_size,mtime FROM tracks WHERE id=?", values: [.text(id)]).first,
                  row["file_size"]!.integer == stamp.0, row["mtime"]!.integer == stamp.1 else { return }
            for (bit, name) in [(AnalysisComponents.ffmpeg, "ffmpeg"), (.aubio, "aubio")] where components.contains(bit) {
                try db.run("INSERT INTO track_analysis_components(track_id,component,version,status) VALUES (?,?,1,'failed') ON CONFLICT(track_id,component) DO UPDATE SET version=1,status='failed'",
                           values: [.text(id), .text(name)])
            }
            try db.run("UPDATE tracks SET analysis_pending_mask=analysis_pending_mask & ? WHERE id=?",
                       values: [.integer(Int64(~components.rawValue)), .text(id)])
        }
    }

    func analysisProgress(done: Int, active: Bool) throws -> AnalysisProgress {
        let db = try database()
        let pending = try db.integers("SELECT count(*) FROM tracks WHERE analysis_pending_mask != 0").first ?? 0
        let total = try db.integers("SELECT count(*) FROM tracks").first ?? 0
        let complete = try db.integers("""
            SELECT count(*) FROM tracks t WHERE t.analysis_pending_mask=0
            AND (SELECT count(*) FROM track_analysis_components c WHERE c.track_id=t.id AND c.status='complete' AND c.version=1)=2
            """).first ?? 0
        let failed = try db.integers("SELECT count(DISTINCT track_id) FROM track_analysis_components WHERE status='failed' AND version=1").first ?? 0
        return AnalysisProgress(done: done, total: done + pending, libraryDone: complete,
                                libraryTotal: total, failed: failed, state: active && pending > 0 ? .analyzing : .done)
    }

    func failedAnalysis() throws -> [AnalysisFailure] {
        try database().rows("""
            SELECT t.id,t.title,t.path,
              sum(CASE WHEN c.component='ffmpeg' THEN 1 ELSE 0 END) AS ffmpeg,
              sum(CASE WHEN c.component='aubio' THEN 1 ELSE 0 END) AS aubio
            FROM track_analysis_components c JOIN tracks t ON t.id=c.track_id
            WHERE c.status='failed' AND c.version=1 GROUP BY t.id ORDER BY t.title,t.id
            """).map { row in
            var mask = AnalysisComponents()
            if row["ffmpeg"]!.integer != 0 { mask.insert(.ffmpeg) }
            if row["aubio"]!.integer != 0 { mask.insert(.aubio) }
            return AnalysisFailure(id: row["id"]!.string, title: row["title"]!.string,
                                   path: row["path"]!.string, components: mask)
        }
    }

    func retryAnalysis() throws -> [String] {
        let db = try database()
        var ids: [String] = []
        try db.transaction {
            let failures = try failedAnalysis()
            ids = failures.map(\.id)
            for failure in failures {
                try db.run("UPDATE tracks SET analysis_pending_mask=analysis_pending_mask | ? WHERE id=?",
                           values: [.integer(Int64(failure.components.rawValue)), .text(failure.id)])
                try db.run("DELETE FROM track_analysis_components WHERE track_id=? AND status='failed'", values: [.text(failure.id)])
            }
        }
        return ids
    }

    func rawFeatures() throws -> [(String, TrackFeatures)] {
        try database().rows("""
            SELECT f.* FROM track_features f JOIN tracks t ON t.id=f.track_id
            WHERE t.analysis_pending_mask=0 AND
             (SELECT count(*) FROM track_analysis_components c WHERE c.track_id=t.id AND c.status='complete' AND c.version=1)=2
            ORDER BY t.created_at,t.id
            """).map { row in
            let f = TrackFeatures(loudnessLUFS: row["loudness_lufs"]!.double,
                                  loudnessRange: row["loudness_range"]!.double,
                                  truePeak: row["true_peak"]!.double, rms: row["rms"]!.double,
                                  crest: row["crest"]!.double, spectralCentroid: row["spectral_centroid"]!.double,
                                  spectralRolloff: row["spectral_rolloff"]!.double,
                                  spectralFlatness: row["spectral_flatness"]!.double,
                                  spectralFlux: row["spectral_flux"]!.double, zcr: row["zcr"]!.double,
                                  tempo: row["tempo"]!.double, onsetVariance: row["onset_variance"]!.double)
            return (row["track_id"]!.string, f)
        }
    }

    func saveMood(_ values: [(String, Double, Double, Double)], version: Int, generation: Int) throws -> Bool {
        let db = try database()
        var saved = false
        try db.transaction {
            guard try db.integers("SELECT analysis_generation FROM app_settings WHERE id=1").first == generation else { return }
            for (id, energy, danceability, brightness) in values {
                try Task.checkCancellation()
                try db.run("UPDATE track_features SET energy=?,danceability=?,brightness=?,mood_version=? WHERE track_id=?",
                           values: [.real(energy), .real(danceability), .real(brightness), .integer(Int64(version)), .text(id)])
            }
            saved = true
        }
        return saved
    }

    func savePercentiles(_ values: [String: AnalysisPercentile], moodVersion: Int, generation: Int) throws {
        let db = try database()
        try db.transaction {
            try db.run("DELETE FROM feature_percentiles")
            for (name, p) in values {
                try db.run("INSERT INTO feature_percentiles VALUES (?,?,?,?,?,?,strftime('%Y-%m-%dT%H:%M:%fZ','now'))",
                           values: [.text(name), .real(p.p1), .real(p.p5), .real(p.p50), .real(p.p95), .real(p.p99)])
            }
            try db.run("UPDATE app_settings SET mood_derivation_version=? WHERE id=1", values: [.integer(Int64(moodVersion))])
            try db.run("UPDATE app_settings SET percentile_generation=? WHERE id=1", values: [.integer(Int64(generation))])
        }
    }

    func percentiles() throws -> ([String: AnalysisPercentile], Date?) {
        let rows = try database().rows("SELECT * FROM feature_percentiles")
        let values = Dictionary(uniqueKeysWithValues: rows.map { row in
            (row["feature_name"]!.string, AnalysisPercentile(p1: row["p1"]!.double, p5: row["p5"]!.double,
                                                              p50: row["p50"]!.double, p95: row["p95"]!.double,
                                                              p99: row["p99"]!.double))
        })
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = rows.first.flatMap { formatter.date(from: $0["computed_at"]!.string) }
        return (values, date)
    }
}
