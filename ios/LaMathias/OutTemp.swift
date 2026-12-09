import Foundation
import CoreLocation

/// 4.5 : température extérieure (Open-Meteo, à l'endroit où tu es), rafraîchie toutes les 10 min au plus
enum OutTemp {
    private static var busy = false
    private static var lastTry = Date.distantPast

    /// dernière température connue (gardée 3 h)
    static var value: Int? {
        let ud = UserDefaults.standard
        guard let t = ud.object(forKey: "outT") as? Double,
              Date().timeIntervalSince1970 - ud.double(forKey: "outTt") < 3 * 3600 else { return nil }
        return Int(t.rounded())
    }

    static func refresh(_ loc: CLLocation?) {
        guard Thread.isMainThread else { DispatchQueue.main.async { refresh(loc) }; return }
        let ud = UserDefaults.standard
        if busy || Date().timeIntervalSince1970 - ud.double(forKey: "outTt") < 600 || Date().timeIntervalSince(lastTry) < 120 { return }
        guard let l = loc ?? CLLocationManager().location else { return }
        let s = String(format: "https://api.open-meteo.com/v1/forecast?latitude=%.3f&longitude=%.3f&current=temperature_2m", l.coordinate.latitude, l.coordinate.longitude)
        guard let u = URL(string: s) else { return }
        busy = true; lastTry = Date()
        var rq = URLRequest(url: u); rq.timeoutInterval = 15
        URLSession.shared.dataTask(with: rq) { d, _, _ in
            var t: Double? = nil
            if let d = d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let c = j["current"] as? [String: Any], let v = c["temperature_2m"] as? Double { t = v }
            DispatchQueue.main.async {
                busy = false
                if let t = t {
                    ud.set(t, forKey: "outT"); ud.set(Date().timeIntervalSince1970, forKey: "outTt")
                    LMLog.add("Température dehors : \(Int(t.rounded()))°")
                }
            }
        }.resume()
    }
}
