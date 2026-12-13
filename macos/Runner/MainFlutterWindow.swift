import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var sessionFile: URL?

  @objc private func clearSession() {
    if let file = sessionFile { try? FileManager.default.removeItem(at: file) }
    sessionFile = nil
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    NotificationCenter.default.addObserver(self, selector: #selector(clearSession),
      name: NSApplication.willTerminateNotification, object: nil)
    FlutterMethodChannel(
      name: "moneyfy/mcp",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    ).setMethodCallHandler { [weak self] call, result in
      guard call.method == "setSession" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let fm = FileManager.default
      do {
        let docs = try fm.url(for: .documentDirectory, in: .userDomainMask,
                              appropriateFor: nil, create: true)
        let file = docs.appendingPathComponent(".moneyfy-mcp-session.json")
        if let config = call.arguments as? String {
          let tmp = docs.appendingPathComponent(UUID().uuidString)
          guard fm.createFile(atPath: tmp.path, contents: nil,
                              attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
          }
          defer { try? fm.removeItem(at: tmp) }
          let handle = try FileHandle(forWritingTo: tmp)
          handle.write(Data(config.utf8))
          handle.closeFile()
          guard rename(tmp.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
          self?.sessionFile = file
        } else if fm.fileExists(atPath: file.path) {
          try fm.removeItem(at: file)
          self?.sessionFile = nil
        }
        result(nil)
      } catch {
        result(FlutterError(code: "session", message: "MCP 설정 저장 실패", details: nil))
      }
    }

    super.awakeFromNib()
  }
}
