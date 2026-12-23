import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var documents: FlutterMethodChannel?
  private var pendingPaths: [String] = []
  private var ready = false
  private let outputQueue = DispatchQueue(label: "moye.output-access")
  private var outputScope: URL?

  @IBAction func showMoyeHelp(_ sender: Any?) {
    documents?.invokeMethod("help", arguments: nil)
  }

  func registerDocuments(with messenger: FlutterBinaryMessenger) {
    documents = FlutterMethodChannel(name: "moye/documents", binaryMessenger: messenger)
    documents?.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "ready":
        self.ready = true
        result(self.pendingPaths)
        self.pendingPaths.removeAll()
      case "reveal":
        guard let path = call.arguments as? String else {
          return result(FlutterError(code: "path", message: "缺少文件路径", details: nil))
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        result(nil)
      case "copyPageImage":
        guard let png = call.arguments as? FlutterStandardTypedData,
              Self.copyPageImage(png.data, to: .general) else {
          return result(FlutterError(code: "clipboard", message: "未能复制书页图片，请尝试保存 PNG。", details: nil))
        }
        result(nil)
      case "bookmarkOutput", "startOutputAccess", "stopOutputAccess":
        self.outputQueue.async {
          let response = self.outputAccess(call)
          DispatchQueue.main.async { result(response) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func copyPageImage(_ png: Data, to pasteboard: NSPasteboard) -> Bool {
    let item = NSPasteboardItem()
    guard let tiff = NSImage(data: png)?.tiffRepresentation,
          item.setData(png, forType: .png),
          item.setData(tiff, forType: .tiff) else { return false }
    pasteboard.clearContents()
    return pasteboard.writeObjects([item])
  }

  private func outputAccess(_ call: FlutterMethodCall) -> Any? {
    let unavailable = FlutterError(
      code: "output_access", message: "保存文件夹不可用或授权已失效，请重新选择保存文件夹。", details: nil)
    do {
      switch call.method {
      case "bookmarkOutput":
        guard let path = call.arguments as? String, path.hasPrefix("/") else { return unavailable }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil,
                                        relativeTo: nil)
        return FlutterStandardTypedData(bytes: data)
      case "startOutputAccess":
        guard outputScope == nil, let bookmark = call.arguments as? FlutterStandardTypedData else {
          return unavailable
        }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark.data,
                          options: [.withSecurityScope, .withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale, url.isFileURL, url.startAccessingSecurityScopedResource() else {
          return unavailable
        }
        var directory: ObjCBool = false
        let files = FileManager.default
        guard files.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue,
              files.isWritableFile(atPath: url.path) else {
          url.stopAccessingSecurityScopedResource()
          return unavailable
        }
        outputScope = url
        return url.path
      case "stopOutputAccess":
        outputScope?.stopAccessingSecurityScopedResource()
        outputScope = nil
        return nil
      default:
        return FlutterMethodNotImplemented
      }
    } catch {
      return FlutterError(code: "output_access", message: "无法授权保存文件夹，请重新选择。\(error.localizedDescription)",
                          details: nil)
    }
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    let paths = urls.filter(\.isFileURL).map(\.path)
    if ready {
      documents?.invokeMethod("open", arguments: paths)
    } else {
      pendingPaths.append(contentsOf: paths)
    }
    mainFlutterWindow?.makeKeyAndOrderFront(nil)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
