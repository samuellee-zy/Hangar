import CryptoKit
import Foundation

// Compile the release receiver and registration codec with fixture resources. This executable
// never creates a registration, opens a socket or reads a Keychain item.
struct LabError: Error {
  let detail: String
  init(_ detail: String) { self.detail = detail }
}
final class NoRedirects: NSObject, URLSessionTaskDelegate {}
func digest(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
func bundledText(_ name: String, _ ext: String) throws -> String {
  try String(
    contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(
      name + "." + ext), encoding: .utf8)
}
@main struct PushContract {
  @MainActor static func main() throws {
    // Public test vector from RFC 8291, section 5 and Appendix A.
    let key = Data(pushBase64: "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94")!
    let auth = Data(pushBase64: "BTBZMqHH6r4Tts7J_aSIgg")!
    let header = Data(
      pushBase64:
        "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8"
    )!
    let cipher = Data(
      pushBase64: "8pfeW0KbunFT06SuDKoJH9Ql87S1QUrdirN6GcG7sFz1y1sqLgVi1VhjVkHsUoEsbI_0LpXMuGvnzQ")!
    let r = PushRegistration(
      project: "fixture", origin: "https://example.test", vapid: "", device: "2",
      securityToken: "3", installation: "", refreshToken: "", installationToken: "",
      expires: .distantPast, token: "fixture", privateKey: key, auth: auth, seen: [])
    let clear = try PushEncryption.open(
      ["rawData": (header + cipher).base64EncodedString()], registration: r)
    guard Data(clear.utf8).pushBase64 == "V2hlbiBJIGdyb3cgdXAsIEkgd2FudCB0byBiZSBhIHdhdGVybWVsb24"
    else { throw LabError("RFC 8291 vector failed") }
    var corrupted = header + cipher
    corrupted[corrupted.count - 1] ^= 1
    guard
      (try? PushEncryption.open(["rawData": corrupted.base64EncodedString()], registration: r))
        == nil
    else { throw LabError("Invalid authentication tag accepted") }
    let codec = try PushRegistrationAPI()
    let login = try codec.bytes("login", ["1844674407370955", "137", ["seen"]])
    let heartbeat = try codec.bytes("heartbeat", [1, 3, 0])
    guard login.prefix(2) == Data([41, 2]), heartbeat.first == 1 else {
      throw LabError("Invalid MCS framing")
    }
    print("Passed RFC 8291 decryption, authentication rejection and bundled MCS encoding.")
  }
}
