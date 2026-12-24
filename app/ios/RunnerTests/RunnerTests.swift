import Darwin
import Testing

struct RunnerTests {
  @Test func exportsRustBridgeFromRunner() throws {
    let loaded = dlopen(nil, RTLD_NOW)
    let process = try #require(loaded)
    defer { dlclose(process) }
    for name in ["moye_abi_version", "moye_request", "moye_free"] {
      let symbol = dlsym(process, name)
      #expect(symbol != nil)
    }
  }
}
