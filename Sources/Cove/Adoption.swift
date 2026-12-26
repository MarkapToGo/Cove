import Foundation

/// The app was called Hutch before. Its settings are taken over once, so nothing has to be set up again.
enum Adoption {
    static func run(from old: String = "app.hutch.Hutch", into defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: "AdoptedSettings") == nil else { return }
        defaults.set(true, forKey: "AdoptedSettings")
        for (key, value) in defaults.persistentDomain(forName: old) ?? [:] where defaults.object(forKey: key) == nil {
            switch (key, value) {
            case ("AppIcon", let icon as String): defaults.set(icon == "hutch" ? "standard" : icon, forKey: key)
            case ("DriveIconChoices", let icons as [String: String]):
                defaults.set(icons.mapValues { $0.hasPrefix("hutch.") ? "cove." + $0.dropFirst(6) : $0 }, forKey: key)
            default: defaults.set(value, forKey: key)
            }
        }
    }
}
