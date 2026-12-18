/// The product name before the rename to Cinevia (server session 77, owner 14.12.2026), for old installations.
extension LegacyV1 {
    /// The old lowercase identifier: the server takes over data under /var/lib/filmhort or ~/.filmhort on first start
    /// (`Move`), and self-update still accepts archives named `filmhort-<version>-...`.
    static let productId = "filmhort"   // wire-compat for app build 18, remove after 2.0.0
    /// Also announced, so that apps from before the rename find the server (the app searches both, engine 55).
    static let bonjourServices = ["_\(productId)._tcp"]   // wire-compat for app build 18, remove after 2.0.0
    /// Name suffix of the converter binary in archives from before the rename (`filmhort-umwandler`).
    static let converterSuffix = "umwandler"   // wire-compat for app build 18, remove after 2.0.0
}
