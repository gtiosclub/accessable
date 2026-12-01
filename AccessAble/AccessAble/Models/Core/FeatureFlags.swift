/// Features that can be switched off for a build.
enum FeatureFlags {
    /// NFC tag reading. Set by `ENABLE_NFC` in Config/Shared.xcconfig, which also adds the NFC
    /// entitlement; change it there, not here.
    #if NFC
    static let nfc = true
    #else
    static let nfc = false
    #endif
}
