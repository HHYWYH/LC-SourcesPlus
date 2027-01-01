// TEMPORARY (signing probe, build 87): placeholder. CI overwrites this
// file in scripts/validate.py with base64 of two sample dylibs compiled
// on the macOS runner (thin arm64, and arm64+arm64e fat). Remove with
// the probe after testing.
enum ProbeSamples {
    static let arm64Base64 = ""
    static let fatBase64 = ""
}
