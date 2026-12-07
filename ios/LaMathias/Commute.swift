import Foundation
import MapKit
import UserNotifications
import BackgroundTasks

/// 3.7 : trajets domicile ↔ travail. Avant chaque départ prévu, l'appli demande à Apple Plans le temps de trajet
/// avec le trafic du moment et envoie une notification. Si iOS ne réveille pas l'appli à temps, une notification
/// de secours part quand même à l'heure prévue (touche-la pour avoir le temps en direct).
final class Commute {
    static let shared = Commute()
    static let taskId = "fr.lamathias.app.commute"

    struct Place: Codable { var lat: Double; var lon: Double; var label: String }
    struct Slot: Codable { var dow: Int; var h: Int; var m: Int; var dir: String }   // dow : 1 = dimanche … 7 = samedi (Calendar)
    struct Cfg: Codable { var on: Bool; var home: Place?; var work: Place?; var slots: [Slot]; var lead: Int }

    private let ud = UserDefaults.standard
    var cfg: Cfg? {
        get { ud.data(forKey: "commute").flatMap { try? JSONDecoder().decode(Cfg.self, from: $0) } }
        set { ud.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "commute") }
    }

    // MARK: - Tâche de fond

    func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Commute.taskId, using: nil) { task in
            self.scheduleBG()
            let done = { task.setTaskCompleted(success: true) }
            task.expirationHandler = done
            self.tick(force: false) { done() }
        }
    }

    /// prochains départs (date de notification = départ − avance)
    private func upcoming(_ c: Cfg, days: Int = 8) -> [(Date, Slot)] {
        var out: [(Date, Slot)] = []
        let cal = Calendar.current, now = Date()
        for d in 0..<days {
            guard let day = cal.date(byAdding: .day, value: d, to: cal.startOfDay(for: now)) else { continue }
            let w = cal.component(.weekday, from: day)
            for s in c.slots where s.dow == w {
                if let dep = cal.date(bySettingHour: s.h, minute: s.m, second: 0, of: day), dep > now.addingTimeInterval(-60) { out.append((dep, s)) }
            }
        }
        return out.sorted { $0.0 < $1.0 }
    }

    func apply() {
        let nc = UNUserNotificationCenter.current()
        nc.getPendingNotificationRequests { reqs in
            nc.removePendingNotificationRequests(withIdentifiers: reqs.map { $0.identifier }.filter { $0.hasPrefix("commute-") })
            guard let c = self.cfg, c.on, c.home != nil, c.work != nil else { return }
            for (dep, s) in self.upcoming(c).prefix(30) {
                let at = dep.addingTimeInterval(-Double(c.lead) * 60)
                if at < Date() { continue }
                let n = UNMutableNotificationContent()
                n.title = s.dir == "go" ? "🚗 Départ pour le travail" : "🏠 Retour à la maison"
                n.body = "Touche pour voir le temps de trajet avec les bouchons du moment."
                n.sound = .default
                n.userInfo = ["commute": s.dir]
                let comp = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at)
                nc.add(UNNotificationRequest(identifier: "commute-\(Int(at.timeIntervalSince1970))", content: n, trigger: UNCalendarNotificationTrigger(dateMatching: comp, repeats: false)))
            }
        }
        scheduleBG()
    }

    func scheduleBG() {
        guard let c = cfg, c.on, let nx = upcoming(c).first else { return }
        let dep = nx.0
        let r = BGAppRefreshTaskRequest(identifier: Commute.taskId)
        r.earliestBeginDate = max(Date().addingTimeInterval(60), dep.addingTimeInterval(-Double(c.lead + 20) * 60))
        try? BGTaskScheduler.shared.submit(r)
    }

    // MARK: - Calcul et notification

    /// appelé par la tâche de fond et à chaque réveil de l'appli : si un départ approche, on calcule et on prévient
    func tick(force: Bool, done: (() -> Void)? = nil) {
        guard let c = cfg, c.on, let home = c.home, let work = c.work else { done?(); return }
        let now = Date()
        guard let nx = upcoming(c, days: 2).first(where: { force || ($0.0.timeIntervalSince(now) <= Double(c.lead + 25) * 60 && $0.0.timeIntervalSince(now) > -300) }) else { done?(); return }
        let dep = nx.0, s = nx.1
        let key = "commuteSent-\(Int(dep.timeIntervalSince1970))"
        if !force && ud.bool(forKey: key) { done?(); return }
        let from = s.dir == "go" ? home : work, to = s.dir == "go" ? work : home
        eta(from: from, to: to) { sec, km in
            guard let sec = sec else { done?(); return }
            self.ud.set(true, forKey: key)
            let min = Int((sec / 60).rounded())
            let hk = "commuteHist-\(s.dir)-\(s.h)-\(s.m)"
            var hist = self.ud.array(forKey: hk) as? [Double] ?? []
            let usual = hist.count >= 3 ? hist.sorted()[hist.count / 2] : nil
            hist.append(sec); if hist.count > 20 { hist.removeFirst(hist.count - 20) }
            self.ud.set(hist, forKey: hk)
            let leave = max(now, dep)
            let arr = leave.addingTimeInterval(sec)
            let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR"); f.dateFormat = "HH'h'mm"
            var body = "\(min) min jusqu'à " + to.label + " avec le trafic actuel · arrivée vers " + f.string(from: arr)
            if let u = usual {
                let d = Int(((sec - u) / 60).rounded())
                body += d >= 3 ? " · +\(d) min de bouchons par rapport à d'habitude" : d <= -3 ? " · \(-d) min de mieux que d'habitude" : " · comme d'habitude"
            }
            if let km = km { body += String(format: " (%.1f km)", km).replacingOccurrences(of: ".", with: ",") }
            let n = UNMutableNotificationContent()
            n.title = (s.dir == "go" ? "🚗 Travail : " : "🏠 Maison : ") + "\(min) min"
            n.body = body
            n.sound = .default
            let nc = UNUserNotificationCenter.current()
            // la notification de secours de ce départ n'a plus lieu d'être
            let at = Int(dep.addingTimeInterval(-Double(c.lead) * 60).timeIntervalSince1970)
            nc.removePendingNotificationRequests(withIdentifiers: ["commute-\(at)"])
            nc.add(UNNotificationRequest(identifier: "commute-now-\(Int(now.timeIntervalSince1970))", content: n, trigger: nil))
            LMLog.add("Trajet " + (s.dir == "go" ? "aller" : "retour") + " : \(min) min (Plans, trafic actuel)")
            Core.shared.js("window.LMN&&LMN.commuteRes&&LMN.commuteRes(" + Core.json(["dir": s.dir, "min": min, "body": body]) + ")")
            done?()
        }
    }

    func eta(from: Place, to: Place, _ cb: @escaping (Double?, Double?) -> Void) {
        let r = MKDirections.Request()
        r.source = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: from.lat, longitude: from.lon)))
        r.destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: to.lat, longitude: to.lon)))
        r.transportType = .automobile
        r.departureDate = Date()
        MKDirections(request: r).calculate { resp, _ in
            if let rt = resp?.routes.min(by: { $0.expectedTravelTime < $1.expectedTravelTime }) { DispatchQueue.main.async { cb(rt.expectedTravelTime, rt.distance / 1000) } }
            else { DispatchQueue.main.async { cb(nil, nil) } }
        }
    }

    /// recherche d'adresse (Plans)
    func search(_ q: String, _ cb: @escaping ([[String: Any]]) -> Void) {
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = q
        r.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 43.3, longitude: 5.4), latitudinalMeters: 200000, longitudinalMeters: 200000)
        MKLocalSearch(request: r).start { resp, _ in
            let o: [[String: Any]] = (resp?.mapItems ?? []).prefix(6).map { it in
                let p = it.placemark
                let addr = [p.subThoroughfare, p.thoroughfare, p.postalCode, p.locality].compactMap { $0 }.joined(separator: " ")
                return ["lat": p.coordinate.latitude, "lon": p.coordinate.longitude, "name": it.name ?? addr, "addr": addr]
            }
            DispatchQueue.main.async { cb(o) }
        }
    }
}
