import Darwin
import Foundation
import Testing

struct RunnerTests {
  @Test func loadsEmbeddedRustBridge() throws {
    let frameworks = try #require(Bundle.main.privateFrameworksURL)
    let path = frameworks.appendingPathComponent("libmoye_bridge.dylib").path
    let loaded = dlopen(path, RTLD_NOW | RTLD_LOCAL)
    let library = try #require(loaded)
    defer { dlclose(library) }
    for name in ["moye_abi_version", "moye_request", "moye_free"] {
      let symbol = dlsym(library, name)
      #expect(symbol != nil)
    }
  }
}
