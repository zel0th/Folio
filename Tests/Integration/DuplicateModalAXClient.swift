import AppKit
import ApplicationServices
import Foundation

@main struct DuplicateModalAXClient {
    static func get(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        let code = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return code == .success ? (value as? String ?? "") : ""
    }

    static func report(_ value: [String: Any]) {
        let bytes = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data("{}".utf8)
        FileHandle.standardOutput.write(bytes + Data([10]))
    }

    @MainActor static func main() throws {
        // Never prompt for or alter accessibility trust. If the authorized
        // hosted environment does not already permit AX, report the blocker.
        let args = CommandLine.arguments
        if args.count == 2 && args[1] == "--trust-only" {
            report(["status": AXIsProcessTrusted() ? "trusted" : "permission_unavailable"])
            return
        }
        guard AXIsProcessTrusted() else {
            report(["status":"permission_unavailable"])
            return
        }
        guard args.count==2,
              let request=try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath:args[1]))) as? [String:Any],
              let rawPID=request["pid"] as? Int, rawPID > 0, rawPID <= Int(Int32.max),
              let bundle=request["bundle"] as? String,
              bundle.hasPrefix("com.zel0th.Folio.DuplicateModalProbe."),
              NSRunningApplication(processIdentifier:pid_t(rawPID))?.bundleIdentifier == bundle,
              let targets=request["targets"] as? [[String:Any]], (1...3).contains(targets.count) else {
            report(["status":"invalid_fixture_request"])
            return
        }
        let pid = pid_t(rawPID)
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 5)
        var rows: [[String:Any]]=[]
        for target in targets {
            guard let x=target["x"] as? Double, let y=target["y"] as? Double,
                  let tag=target["tag"] as? String, let role=target["role"] as? String,
                  let label=target["label"] as? String, let identifier=target["identifier"] as? String else {
                report(["status":"invalid_fixture_target"])
                return
            }
            var hit: AXUIElement?
            let code=AXUIElementCopyElementAtPosition(app, Float(x), Float(y), &hit)
            var verified=false
            var details: [[String:String]]=[]
            if code == .success {
                var node=hit
                for _ in 0..<4 {
                    guard let element=node else { break }
                    var observed: pid_t=0
                    guard AXUIElementGetPid(element,&observed) == .success, observed==pid else { break }
                    let entry=["role":get(element,kAXRoleAttribute), "identifier":get(element,kAXIdentifierAttribute),
                               "title":get(element,kAXTitleAttribute),"label":get(element,kAXDescriptionAttribute),
                               "value":get(element,kAXValueAttribute)]
                    details.append(entry)
                    let textMatches=[entry["title"],entry["label"],entry["value"]].compactMap { $0 }.contains(label)
                    let idMatches = !identifier.isEmpty && entry["identifier"] == identifier
                    if entry["role"]==role && (textMatches || idMatches) { verified=true; break }
                    var parent: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(element,kAXParentAttribute as CFString,&parent) == .success,
                          let parent, CFGetTypeID(parent)==AXUIElementGetTypeID() else { break }
                    node=unsafeBitCast(parent,to:AXUIElement.self)
                }
            }
            rows.append(["tag":tag,"code":code.rawValue,"verified":verified,"elements":details])
            if code != .success { break }
        }
        let verified = rows.count==targets.count && rows.allSatisfy { ($0["verified"] as? Bool)==true }
        report(["status":verified ? "trusted_hits_verified" : "trusted_hit_failed","targets":rows])
    }
}
