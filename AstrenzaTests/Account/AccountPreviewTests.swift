import Testing

@testable import Astrenza

/// Which avatar URLs a profile may make the device load.
struct AccountPreviewTests {
  @Test(arguments: [
    "https://images.example.com/a.png", "HTTPS://images.example.com/a.png", "https://images.example.com:8443/a.png",
  ])
  func anHTTPSAvatarOnAPublicHostIsLoaded(text: String) {
    #expect(AccountPreview.avatarURL(text)?.absoluteString == text)
  }

  @Test(arguments: [
    "http://images.example.com/a.png", "https://localhost/a.png", "https://127.0.0.1/a.png",
    "https://192.168.1.20/a.png", "https://10.0.0.1:8443/a.png", "https://[::1]/a.png", "https://[fd00::1]/a.png",
    "https://printer.local/a.png", "https://nas.lan/a.png", "https://router/a.png", "https://0x7f000001/a.png",
    "https://user@10.0.0.1/a.png", "https://127.0.0.%31/a.png", "https://images.example.com%2elocal/a.png",
    "https:///a.png", "not a url",
  ])
  func anAvatarOffThePublicNetworkIsNotLoaded(text: String) {
    #expect(AccountPreview.avatarURL(text) == nil)
  }
}
