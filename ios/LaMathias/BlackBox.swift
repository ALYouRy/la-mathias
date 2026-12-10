import Foundation
import CoreLocation

/// 4.7 : boîte noire — tout ce que le boîtier OBD lit pendant un trajet, seconde par seconde,
/// dans un fichier CSV par trajet (Documents/obd), à partager depuis la fiche du trajet.
enum BlackBox {
    static let cols = ["rpm", "speed", "maf", "map", "thr", "iat", "coolant", "load", "stft", "ltft", "timing", "eq", "fr", "fuel", "fss", "volt", "lph", "cons"]
    private static var fh: FileHandle?
    private static var cur: Double = 0
    private static var t0s: Double = 0
    private static var buf = ""
    private static var lastFlush = Date()
    private static let keep = 40

    static var dir: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("obd", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func file(_ t0: Double) -> URL {
        let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR"); f.dateFormat = "yyyy-MM-dd_HH'h'mm"
        return dir.appendingPathComponent("obd_" + f.string(from: Date(timeIntervalSince1970: t0 / 1000)) + "_\(Int(t0)).csv")
    }

    static func begin(t0: Double, header: [String]) {
        end()
        let u = file(t0)
        let fresh = !FileManager.default.fileExists(atPath: u.path)
        if fresh {
            var h = header.map { "# " + $0 }.joined(separator: "\n") + "\n"
            h += "t_s," + cols.joined(separator: ",") + ",cut,lat,lon,gps_kmh,gps_prec_m,autres_pids\n"
            try? h.data(using: .utf8)?.write(to: u)
            prune()
        }
        fh = try? FileHandle(forWritingTo: u)
        fh?.seekToEndOfFile()
        cur = t0; t0s = t0 / 1000; buf = ""; lastFlush = Date()
    }

    private static func num(_ v: Double?) -> String {
        guard let v = v, v.isFinite else { return "" }
        return abs(v - v.rounded()) < 0.0001 ? String(Int(v.rounded())) : String(format: "%.2f", v)
    }

    static func sample(_ d: [String: Double], cut: Bool, gps: CLLocation?, extra: [String: String]) {
        guard fh != nil else { return }
        var r = String(format: "%.1f", Date().timeIntervalSince1970 - t0s)
        for c in cols { r += "," + num(d[c]) }
        r += "," + (cut ? "1" : "0")
        if let g = gps, Date().timeIntervalSince(g.timestamp) < 5 {
            r += String(format: ",%.5f,%.5f,%@,%.0f", g.coordinate.latitude, g.coordinate.longitude, g.speed >= 0 ? String(format: "%.1f", g.speed * 3.6) : "", g.horizontalAccuracy)
        } else { r += ",,,," }
        r += "," + extra.keys.sorted().map { "01" + $0 + "=" + (extra[$0] ?? "") }.joined(separator: " ")
        buf += r + "\n"
        if Date().timeIntervalSince(lastFlush) >= 10 { flush() }
    }

    /// événement (démarrage, coupure, codes défaut…) en ligne de commentaire
    static func note(_ s: String) {
        guard fh != nil else { return }
        buf += String(format: "# %.1f ", Date().timeIntervalSince1970 - t0s) + s.replacingOccurrences(of: "\n", with: " ") + "\n"
    }

    static func flush() {
        guard let f = fh, !buf.isEmpty, let d = buf.data(using: .utf8) else { return }
        f.write(d); buf = ""; lastFlush = Date()
    }

    static func end() {
        flush(); try? fh?.close(); fh = nil; cur = 0
    }

    private static func prune() {
        let L = all()
        if L.count > keep { for u in L.prefix(L.count - keep) { try? FileManager.default.removeItem(at: u) } }
    }

    static func all() -> [URL] {
        let L = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return L.filter { $0.pathExtension == "csv" }.sorted { t0($0) < t0($1) }
    }
    static func t0(_ u: URL) -> Double { Double(u.deletingPathExtension().lastPathComponent.split(separator: "_").last ?? "0") ?? 0 }

    /// fichier du trajet (le t0 de la page est arrondi à la seconde)
    static func url(near t: Double) -> URL? {
        if cur > 0, abs(cur - t) < 3000 { flush() }
        return all().min { abs(t0($0) - t) < abs(t0($1) - t) }.flatMap { abs(t0($0) - t) < 3000 ? $0 : nil }
    }

    static func list() -> [[String: Any]] {
        if cur > 0 { flush() }
        return all().reversed().map { u in
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return ["t0": t0(u), "size": size, "name": u.lastPathComponent]
        }
    }
}
