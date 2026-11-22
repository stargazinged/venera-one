import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  var flutterResult: FlutterResult?
  /// Currently held security-scoped URLs (app-scoped bookmarks + open-panel access).
  private var securedURLs: [URL] = []
  private static let localPathBookmarkKey = "venera.localPathBookmark"

  override func applicationDidFinishLaunching(_ notification: Notification) {
      let controller: FlutterViewController = mainFlutterWindow?.contentViewController as! FlutterViewController
      let methodChannel = FlutterMethodChannel(name: "venera/method_channel", binaryMessenger: controller.engine.binaryMessenger)

      // Restore access to previously chosen local comic path as early as possible.
      _ = self.restoreLocalPathBookmark()

      methodChannel.setMethodCallHandler { (call, result) in
        switch call.method {
        case "getProxy":
            if let proxySettings = CFNetworkCopySystemProxySettings()?.takeUnretainedValue() as NSDictionary? {
                if let httpProxy = proxySettings[kCFNetworkProxiesHTTPProxy] as? String,
                   let httpPort = proxySettings[kCFNetworkProxiesHTTPPort] as? Int {
                    let proxyConfig = "\(httpProxy):\(httpPort)"
                    result(proxyConfig)
                } else if let socksProxy = proxySettings[kCFNetworkProxiesSOCKSProxy] as? String,
                          let socksPort = proxySettings[kCFNetworkProxiesSOCKSPort] as? Int {
                    let proxyConfig = "\(socksProxy):\(socksPort)"
                    result(proxyConfig)
                } else {
                    result("")
                }
            } else {
                result("")
            }
        case "getDirectoryPath":
          self.flutterResult = result
          self.getDirectoryPath()
        case "stopAccessingSecurityScopedResource":
          // Keep app-scoped bookmark access for the whole session.
          // Only release transient open-panel access that is not bookmarked.
          result(nil)
        case "saveLocalPathBookmark":
          guard let path = call.arguments as? String else {
            result(false)
            return
          }
          result(self.saveLocalPathBookmark(path: path))
        case "restoreLocalPathBookmark":
          result(self.restoreLocalPathBookmark())
        case "clearLocalPathBookmark":
          self.clearLocalPathBookmark()
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }

      let clipboardChannel = FlutterMethodChannel(name: "venera/clipboard", binaryMessenger: controller.engine.binaryMessenger)

      clipboardChannel.setMethodCallHandler { (call, result) in
        switch call.method {
        case "writeImageToClipboard":
          guard let arguments = call.arguments as? [String: Any],
            let data = arguments["data"] as? FlutterStandardTypedData else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Invalid arguments", details: nil))
            return
          }

          guard let image = NSImage(data: data.data) else {
            result(FlutterError(code: "INVALID_IMAGE", message: "Could not create image from data", details: nil))
            return
          }

          let pasteboard = NSPasteboard.general
          pasteboard.clearContents()
          pasteboard.writeObjects([image])
          result(true)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }

  func getDirectoryPath() {
      let openPanel = NSOpenPanel()
      openPanel.canChooseDirectories = true
      openPanel.canChooseFiles = false
      openPanel.allowsMultipleSelection = false

      openPanel.begin { (result) in
          if result == .OK {
              guard let url = openPanel.urls.first else {
                  self.flutterResult?(nil)
                  return
              }
              if !url.startAccessingSecurityScopedResource() {
                  self.flutterResult?(nil)
                  return
              }
              self.securedURLs.append(url)
              // Persist so next launch can access the same path under sandbox.
              _ = self.saveLocalPathBookmark(url: url)
              self.flutterResult?(url.path)
          } else {
              self.flutterResult?(nil)
          }
      }
  }

  @discardableResult
  private func saveLocalPathBookmark(path: String) -> Bool {
      let url = URL(fileURLWithPath: path, isDirectory: true)
      return saveLocalPathBookmark(url: url)
  }

  @discardableResult
  private func saveLocalPathBookmark(url: URL) -> Bool {
      do {
          let data = try url.bookmarkData(
              options: [.withSecurityScope],
              includingResourceValuesForKeys: nil,
              relativeTo: nil
          )
          UserDefaults.standard.set(data, forKey: Self.localPathBookmarkKey)
          return true
      } catch {
          NSLog("venera: failed to save security-scoped bookmark: \(error)")
          return false
      }
  }

  /// Restore sandbox access for the saved local comics directory.
  /// Returns the restored absolute path, or nil if none / failed.
  @discardableResult
  private func restoreLocalPathBookmark() -> String? {
      guard let data = UserDefaults.standard.data(forKey: Self.localPathBookmarkKey) else {
          return nil
      }
      do {
          var isStale = false
          let url = try URL(
              resolvingBookmarkData: data,
              options: [.withSecurityScope],
              relativeTo: nil,
              bookmarkDataIsStale: &isStale
          )
          if !url.startAccessingSecurityScopedResource() {
              NSLog("venera: startAccessingSecurityScopedResource failed for \(url.path)")
              return nil
          }
          securedURLs.append(url)
          if isStale {
              _ = saveLocalPathBookmark(url: url)
          }
          return url.path
      } catch {
          NSLog("venera: failed to restore security-scoped bookmark: \(error)")
          return nil
      }
  }

  private func clearLocalPathBookmark() {
      for url in securedURLs {
          url.stopAccessingSecurityScopedResource()
      }
      securedURLs.removeAll()
      UserDefaults.standard.removeObject(forKey: Self.localPathBookmarkKey)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
